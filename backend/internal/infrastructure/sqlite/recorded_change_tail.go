package sqlite

import (
	"context"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

// CanAppendRecordedChange checks whether the current projections can serve as
// the input to a dated change. The caller holds the application's ledger gate
// across this check and its use of the current state.
func (r *Repository) CanAppendRecordedChange(ctx context.Context, household domain.HouseholdID, at time.Time) (bool, error) {
	// First rule out same-second/later activity and independent baselines with
	// the native time indexes. Raw activities include the original time of each
	// correction chain and all reversals. This is a rejection test only.
	floor := at.UTC().Format("2006-01-02T15:04:05")
	// The Wails importer preserves source text, including offsets and variable
	// precision. An older-looking timestamp can denote a later instant. Even
	// before the insertion point, a mixed format can change which value the
	// current snapshot selects via ORDER BY effective_at, created_at. Verify
	// the native YYYY-MM-DDTHH:MM:SS.sssZ shape of both sort keys before using
	// the snapshot. Within that format, valid instants sort chronologically.
	const digit = "[0-9]"
	const two = digit + digit
	const nativeStamp = two + two + "-" + two + "-" + two + "T" + two + ":" + two + ":" + two + "." + two + digit + "Z"
	var safe bool
	err := r.database.SQL.QueryRowContext(ctx, `WITH stored_times AS (
		SELECT effective_at, created_at FROM activities WHERE household_id = ?1
		UNION ALL SELECT v.effective_at, v.created_at FROM accounts a JOIN account_values v ON v.account_id = a.id WHERE a.household_id = ?1
		UNION ALL SELECT v.effective_at, v.created_at FROM accounts a JOIN account_cash_values v ON v.account_id = a.id WHERE a.household_id = ?1
		UNION ALL SELECT v.effective_at, v.created_at FROM accounts a JOIN holdings h ON h.account_id = a.id
			JOIN holding_quantity_values v ON v.holding_id = h.id WHERE a.household_id = ?1
	) SELECT CASE WHEN
		EXISTS (SELECT 1 FROM activities WHERE household_id = ?1 AND effective_at >= ?2)
		OR EXISTS (SELECT 1 FROM accounts a WHERE a.household_id = ?1 AND EXISTS (
			SELECT 1 FROM account_values v WHERE v.account_id = a.id AND v.effective_at >= ?2 AND v.projection_kind = 'baseline'))
		OR EXISTS (SELECT 1 FROM accounts a WHERE a.household_id = ?1 AND EXISTS (
			SELECT 1 FROM account_cash_values v WHERE v.account_id = a.id AND v.effective_at >= ?2 AND v.projection_kind = 'baseline'))
		OR EXISTS (SELECT 1 FROM accounts a JOIN holdings h ON h.account_id = a.id WHERE a.household_id = ?1 AND EXISTS (
			SELECT 1 FROM holding_quantity_values v WHERE v.holding_id = h.id AND v.effective_at >= ?2 AND v.projection_kind = 'baseline'))
		THEN 0 ELSE NOT EXISTS (SELECT 1 FROM stored_times
			WHERE effective_at NOT GLOB ?3
			OR (created_at <> effective_at AND created_at NOT GLOB ?3))
		END`, household.String(), floor, nativeStamp).Scan(&safe)
	return safe, err
}
