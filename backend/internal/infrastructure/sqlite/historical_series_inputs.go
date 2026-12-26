package sqlite

import (
	"context"
	"fmt"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

// Stored manual values are effective at an instant. Market observations are
// eligible by their economic date even when a later fetch corrected the close.
const seriesQuoteBeforeEnd = `((q.source_kind = 'manual' AND julianday(COALESCE(NULLIF(q.value_effective_at,''),q.quoted_at)) <= julianday(?1))
 OR (q.source_kind <> 'manual' AND trim(q.effective_date) <= ?2))`

// Agent carry can be verified by a later close bracketing a missing day.
// The domain resolver also checks provenance and retractions. Keep its entire
// close evidence set even though it never uses a later price to value a day.
const seriesInstrumentQuoteScope = "(" + seriesQuoteBeforeEnd + " OR (q.source_kind='agent' AND q.observation_kind='close'))"

func seriesInstrumentQuotes(ctx context.Context, q queryer, id domain.HouseholdID, cutoff time.Time, marketDate string) ([]domain.InstrumentQuote, error) {
	rows, err := q.QueryContext(ctx, `SELECT `+marketInstrumentQuoteColumns+` FROM instrument_quotes q JOIN instruments i ON i.id=q.instrument_id
 WHERE i.household_id=?3 AND `+seriesInstrumentQuoteScope+` AND NOT EXISTS (SELECT 1 FROM agent_quote_records withdrawn WHERE withdrawn.target_type='instrument' AND withdrawn.target_quote_id=q.id)
 ORDER BY q.instrument_id,q.quoted_at,q.created_at,q.id`, formatTimestamp(cutoff), marketDate, id.String())
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	return scanInstrumentQuotes(rows)
}

func seriesFXQuotes(ctx context.Context, q queryer, id domain.HouseholdID, cutoff time.Time, marketDate string) ([]domain.FXQuote, error) {
	rows, err := q.QueryContext(ctx, `SELECT `+marketFXQuoteColumns+` FROM fx_quotes q
 WHERE q.household_id=?3 AND `+seriesQuoteBeforeEnd+` AND NOT EXISTS (SELECT 1 FROM agent_quote_records withdrawn WHERE withdrawn.target_type='fx' AND withdrawn.target_quote_id=q.id)
 ORDER BY q.base_currency,q.quote_currency,q.quoted_at,q.created_at,q.id`, formatTimestamp(cutoff), marketDate, id.String())
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	return scanFXQuotes(rows)
}

func checkHistoricalSeriesFacts(ctx context.Context, q *seriesQueryCounter, household domain.HouseholdID, cutoff time.Time, marketDate string, limits domain.HistoricalSeriesLimits) error {
	// Only the provider-selection namespace of app_configuration contributes
	// historical facts. Exclude unrelated settings, credentials and receipts.
	tables := strings.Fields(`households members institutions account_groups accounts account_ownership account_values
 instruments holdings account_cash_values instrument_quotes fx_quotes fx_preferences history_origins history_origin_components
 history_origin_account_states history_origin_ownership history_origin_instrument_preferences history_origin_fx_preferences
 activities activity_effects activity_trade_details activity_dividend_details activity_correction_groups holding_quantity_values
 account_state_observations account_state_ownership instrument_preference_observations fx_preference_observations history_snapshot_state
 instrument_state_observations holding_state_observations instrument_provider_bindings instrument_provider_binding_revisions
 instrument_observation_slots fx_observation_slots market_data_day_status product_contracts product_operation_activities agent_instrument_closures app_configuration`)
	marks, args := sqlInArgs(tables)
	metadata, err := q.QueryContext(ctx, `SELECT t.name,c.name FROM sqlite_schema t,pragma_table_info(t.name) c WHERE t.type='table' AND t.name IN (`+marks+`) ORDER BY t.name,c.cid`, args...)
	if err != nil {
		return err
	}
	defer metadata.Close()
	columns := make(map[string][]string, len(tables))
	for metadata.Next() {
		var table, column string
		if err := metadata.Scan(&table, &column); err != nil {
			return err
		}
		column = `q."` + strings.ReplaceAll(column, `"`, `""`) + `"`
		columns[table] = append(columns[table], `COALESCE(octet_length(`+column+`),0)`)
	}
	if err := metadata.Err(); err != nil {
		return err
	}
	if err := metadata.Close(); err != nil {
		return err
	}
	// This indexed probe avoids building large ID sets when the whole activity
	// history precedes the requested endpoint. The two-day margin covers legacy
	// RFC3339 records with offsets, independently of lexical timestamp precision.
	var mayHaveLaterActivities bool
	if err := q.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM activities WHERE household_id=? AND effective_at>=?)`, household.String(), cutoff.UTC().AddDate(0, 0, -2).Format(time.DateOnly)).Scan(&mayHaveLaterActivities); err != nil {
		return err
	}
	terms := make([]string, 0, len(tables))
	for _, table := range tables {
		if len(columns[table]) == 0 {
			return fmt.Errorf("missing historical source table %s", table)
		}
		terms = append(terms, `SELECT `+strings.Join(columns[table], "+")+` AS bytes FROM `+table+` q`+seriesBudgetWhere(table, mayHaveLaterActivities))
	}
	// Keep the bounded lookahead inside the SQL aggregate. The reader resolves
	// a replacement at its root time even if its audit timestamp is later.
	stmt := `SELECT count(*),COALESCE(sum(bytes),0) FROM (` + strings.Join(terms, " UNION ALL ") + ` LIMIT ?3)`
	if mayHaveLaterActivities {
		stmt = `WITH selected_activities AS MATERIALIZED (
 SELECT id FROM activities WHERE julianday(effective_at)<=julianday(?1)
 OR id IN (SELECT replacement_activity_id FROM activity_correction_groups) LIMIT ?3),
 selected_effects AS MATERIALIZED (SELECT id FROM activity_effects WHERE activity_id IN selected_activities LIMIT ?3) ` + stmt
	}
	if err := q.QueryRowContext(ctx, stmt, formatTimestamp(cutoff), marketDate, limits.MaxFacts+1).Scan(&q.work.CandidateFacts, &q.work.CandidateBytes); err != nil {
		return err
	}
	if q.work.CandidateFacts > limits.MaxFacts || q.work.CandidateBytes > limits.MaxBytes {
		return &domain.Error{Code: domain.ErrHistoricalSeriesBudget, Message: "retained facts exceed the initial local trend input budget"}
	}
	return nil
}

func seriesBudgetWhere(table string, scopeActivities bool) string {
	switch table {
	case "app_configuration":
		return " WHERE q.key GLOB '" + providerSelectionPrefix + "*'"
	case "instrument_quotes":
		return " WHERE " + seriesInstrumentQuoteScope
	case "fx_quotes":
		return " WHERE " + seriesQuoteBeforeEnd
	}
	if !scopeActivities {
		switch table {
		case "account_values", "account_cash_values", "holding_quantity_values":
			return " WHERE q.projection_kind IN ('baseline','event')"
		}
		return ""
	}
	switch table {
	case "activities":
		return " WHERE q.id IN selected_activities"
	case "activity_effects", "activity_trade_details", "activity_dividend_details", "product_operation_activities":
		return " WHERE q.activity_id IN selected_activities"
	case "account_values", "account_cash_values", "holding_quantity_values":
		return " WHERE q.projection_kind='baseline' OR (q.projection_kind='event' AND q.activity_effect_id IN selected_effects)"
	default:
		return ""
	}
}
