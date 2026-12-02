//go:build wailsledgerimport

package main

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/url"
	"path/filepath"
	"reflect"
	"strings"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/settings"
)

// Tables shared by both schemas whose persisted facts, IDs and references are
// transferable. Order also satisfies the native revision triggers.
var copiedTables = strings.Fields(`
	households members institutions account_groups accounts account_ownership
	instruments holdings history_origins history_origin_components history_origin_account_states
	history_origin_ownership history_origin_instrument_preferences history_origin_fx_preferences
	activities activity_effects activity_trade_details activity_dividend_details activity_correction_groups
	account_values account_cash_values holding_quantity_values account_state_observations account_state_ownership
	instrument_state_observations holding_state_observations instrument_preference_observations fx_preference_observations
	instrument_quotes fx_quotes fx_preferences instrument_provider_bindings instrument_provider_binding_revisions
	instrument_observation_slots fx_observation_slots market_data_day_status
	agent_quote_batches agent_quote_records agent_instrument_closures
	activity_mutation_keys change_batch_mutation_keys
	product_operations product_contracts
	product_operation_products product_operation_activities
	reconciliation_sessions reconciliation_accounts reconciliation_items reconciliation_receipts reconciliation_links
	account_financial_revisions reconciliation_financial_changes
	investment_review_rule_versions investment_review_rule_targets investment_review_suppressions
	investment_review_position_epochs investment_review_episodes investment_review_episode_events
	investment_review_mutation_receipts
`)

// Native projections and publication state are initialized independently of
// the old resolver runs and review certificates.
var rebuiltTables = strings.Fields(`
	daily_valuation_snapshots daily_valuation_snapshot_items history_snapshot_state
	financial_source_revision financial_source_changes review_temporal_checkpoints
	investment_review_daily_inputs investment_review_daily_results investment_review_evaluation_state
`)

var transformedTables = strings.Fields(`
	investment_review_control investment_review_rules app_configuration
`)

var wailsOnlyColumns = map[string]string{
	"liquidity_policies":                  "id household_id source_kind account_id holding_id currency access_kind unlock_on settlement_days day_basis receipt_on_override accessible_amount_cap normal_exit_fee early_kind early_settlement_days early_day_basis early_fee early_amount_mode early_gross_amount confirmed_at note revision created_at updated_at",
	"liquidity_reservations":              "id household_id source_kind account_id holding_id currency label amount revision created_at updated_at released_at",
	"product_operation_reservations":      "operation_id reservation_id previous_released_at resulting_released_at resulting_revision",
	"investment_review_rule_priorities":   "rule_id priority",
	"investment_review_legacy_state":      "household_id source_key raw_json raw_sha256 migration_version status error imported_at",
	"investment_review_legacy_quarantine": "source_key raw_json raw_sha256 migration_version reason imported_at",
}

type column struct {
	name       string
	dataType   string
	notNull    int
	primaryKey int
}

func copyLedger(ctx context.Context, db *sqlite.DB, source string, report *Report) (settings.Settings, error) {
	conn, err := db.SQL.Conn(ctx)
	if err != nil {
		return settings.Settings{}, err
	}
	defer conn.Close()
	sourceURI := url.URL{Scheme: "file", Path: filepath.ToSlash(source), RawQuery: "mode=ro"}
	if _, err := conn.ExecContext(ctx, "ATTACH DATABASE ? AS wails", sourceURI.String()); err != nil {
		return settings.Settings{}, fmt.Errorf("open read-only source: %w", err)
	}
	// The source read lock/snapshot and the destination write transaction are on
	// the same connection. No source SQL definitions are executed or imported.
	tx, err := conn.BeginTx(ctx, nil)
	if err != nil {
		return settings.Settings{}, err
	}
	defer tx.Rollback()

	columns, err := inspectSource(ctx, tx, report)
	if err != nil {
		return settings.Settings{}, err
	}
	if err := validateLinks(ctx, tx); err != nil {
		return settings.Settings{}, err
	}
	prefs, err := sourceSettings(ctx, tx, report)
	if err != nil {
		return settings.Settings{}, err
	}
	if _, err := tx.ExecContext(ctx, "PRAGMA defer_foreign_keys=ON"); err != nil {
		return settings.Settings{}, err
	}
	if err := transformLedger(ctx, tx, columns, prefs, report); err != nil {
		return settings.Settings{}, err
	}
	if err := tx.Commit(); err != nil {
		return settings.Settings{}, fmt.Errorf("commit imported facts: %w", err)
	}
	if _, err := conn.ExecContext(ctx, "DETACH DATABASE wails"); err != nil {
		return settings.Settings{}, fmt.Errorf("release source snapshot: %w", err)
	}
	return prefs, nil
}

func inspectSource(ctx context.Context, tx *sql.Tx, report *Report) (map[string][]column, error) {
	var applicationID, version int
	if err := tx.QueryRowContext(ctx, `PRAGMA wails.application_id`).Scan(&applicationID); err != nil {
		return nil, fmt.Errorf("read source database identity: %w", err)
	}
	if err := tx.QueryRowContext(ctx, `PRAGMA wails.user_version`).Scan(&version); err != nil {
		return nil, fmt.Errorf("read source database identity: %w", err)
	}
	if applicationID != 0 || version != sourceSchema {
		return nil, fmt.Errorf("unsupported Wails database identity (application_id=%#x, user_version=%d); expected application_id=0, user_version=%d", applicationID, version, sourceSchema)
	}
	var integrity string
	if err := tx.QueryRowContext(ctx, "PRAGMA wails.integrity_check").Scan(&integrity); err != nil {
		return nil, fmt.Errorf("check Wails database integrity: %w", err)
	}
	if integrity != "ok" {
		return nil, errors.New("Wails database failed SQLite integrity_check")
	}
	if err := requireNoRows(ctx, tx, "PRAGMA wails.foreign_key_check", "Wails database has foreign-key violations"); err != nil {
		return nil, err
	}

	tables, err := schemaTables(ctx, tx, "wails")
	if err != nil {
		return nil, err
	}
	columns := make(map[string][]column, len(tables))
	for _, group := range [][]string{copiedTables, rebuiltTables, transformedTables} {
		for _, table := range group {
			if !tables[table] {
				return nil, fmt.Errorf("missing source table %s", table)
			}
			from, err := tableColumns(ctx, tx, "wails", table)
			if err != nil {
				return nil, err
			}
			to, err := tableColumns(ctx, tx, "main", table)
			if err != nil {
				return nil, err
			}
			if !reflect.DeepEqual(from, to) {
				return nil, fmt.Errorf("unrecognized columns in %s; review the source and native schema before importing", table)
			}
			columns[table] = from
			delete(tables, table)
		}
	}
	for table, want := range wailsOnlyColumns {
		if !tables[table] {
			return nil, fmt.Errorf("missing source table %s", table)
		}
		from, err := tableColumns(ctx, tx, "wails", table)
		if err != nil {
			return nil, err
		}
		if len(from) != len(strings.Fields(want)) || !sameColumnNames(from, strings.Fields(want)) {
			return nil, fmt.Errorf("unrecognized columns in %s", table)
		}
		delete(tables, table)
	}
	for table := range tables {
		return nil, fmt.Errorf("unclassified source table or view %s", table)
	}
	nativeTables, err := schemaTables(ctx, tx, "main")
	if err != nil {
		return nil, err
	}
	access, err := tableColumns(ctx, tx, "main", "product_access_terms")
	if err != nil {
		return nil, err
	}
	want := strings.Fields("id household_id account_id holding_id access_kind unlock_on settlement_days day_basis receipt_on_override normal_exit_fee early_kind early_settlement_days early_day_basis early_fee early_amount_mode early_gross_amount confirmed_at note revision created_at updated_at")
	if !nativeTables["product_access_terms"] || len(access) != len(want) || !sameColumnNames(access, want) {
		return nil, errors.New("unexpected native product access schema")
	}
	columns["product_access_terms"] = access
	for table := range nativeTables {
		if _, ok := columns[table]; !ok {
			return nil, fmt.Errorf("unclassified native table or view %s", table)
		}
	}
	for _, table := range append(append([]string{}, rebuiltTables...), "investment_review_legacy_state", "investment_review_legacy_quarantine", "liquidity_reservations", "product_operation_reservations") {
		var count int
		if err := tx.QueryRowContext(ctx, "SELECT COUNT(*) FROM wails."+identifier(table)).Scan(&count); err != nil {
			return nil, err
		}
		report.ExcludedRows[table] = count
	}
	for _, problem := range []struct {
		query   string
		message string
	}{
		{`SELECT 1 FROM wails.investment_review_rules WHERE evaluator <> 'daily_predicate_v1'`,
			"legacy investment review rules have no native equivalent"},
		{`SELECT 1 FROM wails.investment_review_rule_priorities WHERE rule_id IS NULL OR rule_id NOT IN (SELECT id FROM wails.investment_review_rules)`,
			"a review priority has no matching rule"},
		{`SELECT 1 FROM wails.investment_review_control WHERE projection_status='needs_repair'`,
			"investment review data requires repair in Wails before migration"},
	} {
		if err := requireNoRows(ctx, tx, problem.query, problem.message); err != nil {
			return nil, err
		}
	}
	return columns, nil
}

func requireNoRows(ctx context.Context, tx *sql.Tx, query, message string) error {
	rows, err := tx.QueryContext(ctx, query)
	if err != nil {
		return err
	}
	defer rows.Close()
	if rows.Next() {
		return errors.New(message)
	}
	return rows.Err()
}

func schemaTables(ctx context.Context, tx *sql.Tx, schema string) (map[string]bool, error) {
	rows, err := tx.QueryContext(ctx, "SELECT name FROM "+schema+".sqlite_schema WHERE type IN ('table','view') AND substr(name,1,7)<>'sqlite_' ORDER BY name")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := map[string]bool{}
	for rows.Next() {
		var name string
		if err := rows.Scan(&name); err != nil {
			return nil, err
		}
		result[name] = true
	}
	return result, rows.Err()
}

func tableColumns(ctx context.Context, tx *sql.Tx, schema, table string) ([]column, error) {
	rows, err := tx.QueryContext(ctx, `SELECT name, type, "notnull", pk, hidden FROM pragma_table_xinfo(?,?) ORDER BY name`, table, schema)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var columns []column
	for rows.Next() {
		var c column
		var hidden int
		if err := rows.Scan(&c.name, &c.dataType, &c.notNull, &c.primaryKey, &hidden); err != nil {
			return nil, err
		}
		if hidden != 0 {
			return nil, fmt.Errorf("unrecognized generated or hidden column in %s", table)
		}
		columns = append(columns, c)
	}
	return columns, rows.Err()
}

func sameColumnNames(columns []column, names []string) bool {
	for _, c := range columns {
		found := false
		for _, name := range names {
			if c.name == name {
				found = true
				break
			}
		}
		if !found {
			return false
		}
	}
	return true
}

func identifier(value string) string {
	return `"` + strings.ReplaceAll(value, `"`, `""`) + `"`
}
