//go:build wailsledgerimport

package main

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

func transformLedger(ctx context.Context, tx *sql.Tx, columns map[string][]column, prefs settings.Settings, report *Report) error {
	for _, table := range copiedTables {
		switch table {
		case "account_financial_revisions", "reconciliation_financial_changes":
			// Core inserts fire native triggers. Replace their bootstrapped
			// audit trail with the original revisions consumed by reconciliation.
			if _, err := tx.ExecContext(ctx, "DELETE FROM main."+identifier(table)); err != nil {
				return fmt.Errorf("reset bootstrap %s: %w", table, err)
			}
		case "investment_review_rule_versions":
			if err := transformReview(ctx, tx, report); err != nil {
				return err
			}
		}
		names := make([]string, 0, len(columns[table]))
		for _, c := range columns[table] {
			names = append(names, identifier(c.name))
		}
		list := strings.Join(names, ",")
		rows, err := copyExact(ctx, tx, table, list, "")
		if err != nil {
			return err
		}
		report.CopiedRows[table] = rows
		if table == "product_contracts" {
			if err := copyProductAccessTerms(ctx, tx, report); err != nil {
				return err
			}
		}
	}
	if err := sqlite.NormalizeLegacyProductOperationEvidence(ctx, tx); err != nil {
		return fmt.Errorf("normalize product evidence: %w", err)
	}

	const productReceipts = " WHERE key GLOB 'product.terms-mutation.*'"
	n, err := copyExact(ctx, tx, "app_configuration", "key,value", productReceipts)
	if err != nil {
		return err
	}
	report.CopiedRows["app_configuration.product_terms_receipts"] = n
	if err := sqlite.NormalizeLegacyProductTermsEvidence(ctx, tx); err != nil {
		return fmt.Errorf("normalize product terms evidence: %w", err)
	}
	// Build the native durable subset from vetted fields. Never persist the
	// original settings blob, even temporarily in the target.
	durable, err := jsoncodec.Marshal(struct {
		Currency        string `json:"currency"`
		Timezone        string `json:"timezone"`
		FXProvider      string `json:"fx_provider"`
		QuoteCacheTTL   string `json:"quote_cache_ttl"`
		CoinGeckoAPIKey string `json:"coingecko_api_key"`
	}{prefs.Currency, prefs.Timezone, prefs.FXProvider, prefs.QuoteCacheTTL, ""})
	if err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, "INSERT INTO main.app_configuration(key,value) VALUES('settings',?)", string(durable)); err != nil {
		return fmt.Errorf("initialize native settings: %w", err)
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO main.history_snapshot_state(household_id,updated_at,resolver_policy_version)
		SELECT household_id,created_at,? FROM main.history_origins`, domain.MarketDataResolverPolicy); err != nil {
		return fmt.Errorf("initialize native snapshot state: %w", err)
	}
	return nil
}

func copyProductAccessTerms(ctx context.Context, tx *sql.Tx, report *Report) error {
	const columns = "id, household_id, account_id, holding_id, access_kind, unlock_on, settlement_days, day_basis, receipt_on_override, normal_exit_fee, early_kind, early_settlement_days, early_day_basis, early_fee, early_amount_mode, early_gross_amount, confirmed_at, note, revision, created_at, updated_at"
	from := `SELECT id, household_id, account_id, holding_id, access_kind, unlock_on, settlement_days, day_basis, receipt_on_override, normal_exit_fee, early_kind, early_settlement_days, early_day_basis, early_fee, early_amount_mode, early_gross_amount, confirmed_at, note, revision, created_at, updated_at FROM wails.liquidity_policies p
		WHERE p.source_kind = 'holding' AND p.currency IS NULL
		  AND EXISTS (SELECT 1 FROM main.product_contracts c WHERE c.holding_id = p.holding_id
		    AND c.account_id=p.account_id AND c.household_id=p.household_id)`
	to := "SELECT " + columns + " FROM main.product_access_terms"
	result, err := tx.ExecContext(ctx, "INSERT INTO main.product_access_terms("+columns+") "+from)
	if err != nil {
		return err
	}
	for _, difference := range []string{from + " EXCEPT " + to, to + " EXCEPT " + from} {
		if err := requireNoRows(ctx, tx, difference, "copied product access terms differ"); err != nil {
			return err
		}
	}
	count, err := result.RowsAffected()
	if err != nil {
		return err
	}
	var total int
	if err := tx.QueryRowContext(ctx, "SELECT COUNT(*) FROM wails.liquidity_policies").Scan(&total); err != nil {
		return err
	}
	report.TransformedRows["product_access_terms"] = int(count)
	report.ExcludedRows["ordinary_access_rules"] = total - int(count)
	return nil
}

func copyExact(ctx context.Context, tx *sql.Tx, table, columns, filter string) (int, error) {
	destTable, sourceTable := "main."+identifier(table), "wails."+identifier(table)
	destQuery, sourceQuery := "SELECT "+columns+" FROM "+destTable+filter, "SELECT "+columns+" FROM "+sourceTable+filter
	result, err := tx.ExecContext(ctx, "INSERT INTO "+destTable+"("+columns+") "+sourceQuery)
	if err != nil {
		return 0, fmt.Errorf("copy %s: %w", table, err)
	}
	count, err := result.RowsAffected()
	if err != nil {
		return 0, err
	}
	// Check the exact SQLite values in both directions. Distinct source rows
	// carry primary keys, so this also checks linked IDs and duplicate identity.
	for _, comparison := range []string{sourceQuery + " EXCEPT " + destQuery, destQuery + " EXCEPT " + sourceQuery} {
		if err := requireNoRows(ctx, tx, comparison, "copied rows differ in "+table); err != nil {
			return 0, err
		}
	}
	return int(count), nil
}

func transformReview(ctx context.Context, tx *sql.Tx, report *Report) error {
	for _, step := range []struct {
		name  string
		query string
	}{
		{"investment_review_rules", `INSERT INTO main.investment_review_rules
			(id,household_id,name,enabled,severity,evaluator,row_revision,current_condition_version,created_at,updated_at,archived_at)
			SELECT r.id,r.household_id,r.name,r.enabled,
				COALESCE(p.priority, CASE r.severity WHEN 'warning' THEN 'p1' WHEN 'notice' THEN 'p2' END),
				r.evaluator,r.row_revision,r.current_condition_version,r.created_at,r.updated_at,r.archived_at
			FROM wails.investment_review_rules r LEFT JOIN wails.investment_review_rule_priorities p ON p.rule_id=r.id`},
		{"investment_review_control", `INSERT INTO main.investment_review_control
			(household_id,enabled,config_revision,review_state_revision,projection_status)
			SELECT household_id,enabled,config_revision,review_state_revision,'pending' FROM wails.investment_review_control`},
	} {
		result, err := tx.ExecContext(ctx, step.query)
		if err != nil {
			return fmt.Errorf("convert %s: %w", step.name, err)
		}
		n, err := result.RowsAffected()
		if err != nil {
			return err
		}
		report.TransformedRows[step.name] = int(n)
	}
	var priorities int
	if err := tx.QueryRowContext(ctx, "SELECT COUNT(*) FROM wails.investment_review_rule_priorities").Scan(&priorities); err != nil {
		return err
	}
	report.TransformedRows["investment_review_rule_priorities"] = priorities
	return nil
}

func sourceSettings(ctx context.Context, tx *sql.Tx, report *Report) (settings.Settings, error) {
	var count int
	var currency, timezone string
	if err := tx.QueryRowContext(ctx, `SELECT COUNT(*),COALESCE(MAX(h.base_currency),''),COALESCE(MAX(o.timezone),'')
		FROM wails.households h JOIN wails.history_origins o ON o.household_id=h.id`).Scan(&count, &currency, &timezone); err != nil {
		return settings.Settings{}, err
	}
	if count != 1 {
		return settings.Settings{}, errors.New("source must have one household with a history starting point")
	}
	location, err := time.LoadLocation(timezone)
	if err != nil || timezone == "" || timezone == "Local" {
		return settings.Settings{}, errors.New("source history origin must specify a fixed ledger time zone")
	}
	if err := validateActivityDates(ctx, tx, location); err != nil {
		return settings.Settings{}, err
	}

	prefs := settings.Default()
	prefs.Currency, prefs.Timezone = currency, timezone
	for _, category := range []struct {
		name   string
		filter string
	}{
		{"mobile_receipts", `key GLOB 'mobile.*'`},
		{"agent_and_assistant", `key GLOB 'mcp.*' OR key GLOB 'builtin_ai.*' OR key GLOB 'assistant.*'`},
		{"uncommitted_reconciliation_plans", `key GLOB 'reconciliation.desktop.*'`},
		{"unclassified", `key<>'settings' AND key NOT GLOB 'product.terms-mutation.*' AND key NOT GLOB 'mobile.*'
			AND key NOT GLOB 'mcp.*' AND key NOT GLOB 'builtin_ai.*' AND key NOT GLOB 'assistant.*'
			AND key NOT GLOB 'reconciliation.desktop.*'`},
	} {
		if err := tx.QueryRowContext(ctx, "SELECT COUNT(*) FROM wails.app_configuration WHERE "+category.filter).Scan(&count); err != nil {
			return settings.Settings{}, err
		}
		switch {
		case count > 0 && category.name == "mobile_receipts":
			return settings.Settings{}, fmt.Errorf("source has %d mobile receipts or audit records without native support", count)
		case count > 0 && category.name == "unclassified":
			return settings.Settings{}, fmt.Errorf("source has %d unclassified application configuration rows", count)
		default:
			report.ExcludedRows["app_configuration."+category.name] = count
		}
	}
	var raw []byte
	err = tx.QueryRowContext(ctx, "SELECT value FROM wails.app_configuration WHERE key='settings'").Scan(&raw)
	switch {
	case err == nil:
		var saved struct {
			FXProvider    string `json:"fx_provider"`
			QuoteCacheTTL string `json:"quote_cache_ttl"`
		}
		if err := jsoncodec.Unmarshal(raw, &saved); err != nil {
			return settings.Settings{}, errors.New("invalid Wails durable settings")
		}
		prefs.FXProvider, prefs.QuoteCacheTTL = saved.FXProvider, saved.QuoteCacheTTL
		report.TransformedRows["app_configuration.settings"] = 1
	case !errors.Is(err, sql.ErrNoRows):
		return settings.Settings{}, err
	}
	if err := prefs.Validate(); err != nil {
		return settings.Settings{}, errors.New("ledger currency, time zone or saved quote policy is incompatible with native settings")
	}
	report.BaseCurrency, report.Timezone = currency, timezone
	return prefs, nil
}

func validateActivityDates(ctx context.Context, tx *sql.Tx, location *time.Location) error {
	rows, err := tx.QueryContext(ctx, "SELECT effective_at,effective_local_date FROM wails.activities")
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var instant, date string
		if err := rows.Scan(&instant, &date); err != nil {
			return err
		}
		at, err := time.Parse(time.RFC3339Nano, instant)
		if err != nil || at.In(location).Format(time.DateOnly) != date {
			return errors.New("an activity's effective time and local date disagree with the ledger time zone")
		}
	}
	return rows.Err()
}

func validateLinks(ctx context.Context, tx *sql.Tx) error {
	for _, projection := range []struct{ table, target, column string }{
		{"account_values", "account_value", "account_id"},
		{"account_cash_values", "account_cash", "account_id"},
		{"holding_quantity_values", "holding_quantity", "holding_id"},
	} {
		table := "wails." + identifier(projection.table)
		endpoint := identifier(projection.column)
		match := fmt.Sprintf(`SELECT 1 FROM %s p LEFT JOIN wails.activity_effects e
			ON e.id=p.activity_effect_id AND e.target='%s' AND e.%s=p.%s
			WHERE e.id IS NULL AND (p.projection_kind='event' OR p.activity_effect_id IS NOT NULL)`, table, projection.target, endpoint, endpoint)
		if err := requireNoRows(ctx, tx, match, "unmatched activity projection in "+projection.table); err != nil {
			return err
		}
		duplicate := "SELECT 1 FROM " + table + " WHERE projection_kind='event' GROUP BY activity_effect_id HAVING COUNT(*)>1"
		if err := requireNoRows(ctx, tx, duplicate, "duplicate activity event projection in "+projection.table); err != nil {
			return err
		}
	}
	return requireNoRows(ctx, tx, `SELECT 1 FROM wails.activity_effects e JOIN wails.activities a ON a.id=e.activity_id
		WHERE a.kind='value_update' AND e.target='account_value' AND NOT EXISTS (
			SELECT 1 FROM wails.account_values v WHERE v.activity_effect_id=e.id AND v.projection_kind='event'
		)`, "a value update is missing its saved absolute target")
}
