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
	// Include the whole effective second conservatively for older timestamps
	// with different fractional precision. Raw activities also include the
	// original timestamp of every correction chain and all reversals.
	floor := at.UTC().Format("2006-01-02T15:04:05")
	var safe bool
	err := r.database.SQL.QueryRowContext(ctx, `SELECT NOT (
		EXISTS (SELECT 1 FROM activities WHERE household_id = ?1 AND effective_at >= ?2)
		OR EXISTS (SELECT 1 FROM accounts a WHERE a.household_id = ?1 AND EXISTS (
			SELECT 1 FROM account_values v WHERE v.account_id = a.id AND v.effective_at >= ?2 AND v.projection_kind = 'baseline'))
		OR EXISTS (SELECT 1 FROM accounts a WHERE a.household_id = ?1 AND EXISTS (
			SELECT 1 FROM account_cash_values v WHERE v.account_id = a.id AND v.effective_at >= ?2 AND v.projection_kind = 'baseline'))
		OR EXISTS (SELECT 1 FROM accounts a JOIN holdings h ON h.account_id = a.id WHERE a.household_id = ?1 AND EXISTS (
			SELECT 1 FROM holding_quantity_values v WHERE v.holding_id = h.id AND v.effective_at >= ?2 AND v.projection_kind = 'baseline'))
	)`, household.String(), floor).Scan(&safe)
	return safe, err
}
