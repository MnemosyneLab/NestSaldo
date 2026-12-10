package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"slices"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

// This optional port is specific to the trend. P1 and snapshot loaders keep
// their existing behavior. All preflight and hydration use the same read tx.
func (r *Repository) LoadHistoricalOverviewSeriesBatch(ctx context.Context, cutoff time.Time, limits domain.HistoricalSeriesLimits, endAt func(domain.HistoryOrigin) (time.Time, error)) (domain.HistoricalSnapshotBatch, domain.HistoricalSeriesWork, error) {
	var work domain.HistoricalSeriesWork
	tx, err := r.database.SQL.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, work, err
	}
	defer tx.Rollback()
	q := &seriesQueryCounter{queryer: tx, work: &work}
	if limits.MaxFacts <= 0 || limits.MaxLeaves <= 0 || limits.MaxBytes <= 0 {
		return domain.HistoricalSnapshotBatch{}, work, &domain.Error{Code: domain.ErrHistoricalSeriesBudget, Message: "invalid series input budget"}
	}
	// Authoritative date validation reads only origin metadata, in this same
	// transaction, before budget scans or financial hydration can mask bad dates.
	origin, err := scanHistoryOrigin(q.QueryRowContext(ctx, `SELECT id,household_id,timezone,started_at,created_at FROM history_origins WHERE household_id=(SELECT id FROM households WHERE singleton_key=1)`))
	if errors.Is(err, sql.ErrNoRows) {
		return domain.HistoricalSnapshotBatch{}, work, &domain.Error{Code: domain.ErrMissingHistoryOrigin, Message: "history origin was not found"}
	}
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, work, err
	}
	if endAt != nil {
		cutoff, err = endAt(origin)
		if err != nil {
			return domain.HistoricalSnapshotBatch{}, work, err
		}
	}
	location, err := time.LoadLocation(origin.Timezone)
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, work, err
	}
	marketDate := cutoff.In(location).Format(time.DateOnly)
	if err := checkHistoricalSeriesFacts(ctx, q, origin.HouseholdID, cutoff, marketDate, limits); err != nil {
		return domain.HistoricalSnapshotBatch{}, work, err
	}
	leaves, err := q.QueryContext(ctx, `SELECT 1 FROM (
 SELECT id FROM holdings UNION ALL SELECT id FROM accounts WHERE tracking_mode != 'holdings'
 UNION ALL SELECT account_id FROM account_cash_values GROUP BY account_id,currency) LIMIT ?`, limits.MaxLeaves+1)
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, work, err
	}
	for leaves.Next() {
		work.Leaves++
	}
	err = leaves.Err()
	leaves.Close()
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, work, err
	}
	if work.Leaves > limits.MaxLeaves {
		return domain.HistoricalSnapshotBatch{}, work, &domain.Error{Code: domain.ErrHistoricalSeriesBudget, Message: "retained component count exceeds the initial local trend input budget"}
	}
	batch, err := loadHistoricalSeriesBatchQuery(ctx, q, origin, cutoff, marketDate)
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, work, err
	}
	if err := ctx.Err(); err != nil {
		return domain.HistoricalSnapshotBatch{}, work, err
	}
	if err := tx.Commit(); err != nil {
		return domain.HistoricalSnapshotBatch{}, work, err
	}
	return batch, work, nil
}

type seriesQueryCounter struct {
	queryer
	work *domain.HistoricalSeriesWork
}

func (q *seriesQueryCounter) QueryContext(ctx context.Context, sql string, args ...any) (*sql.Rows, error) {
	q.work.Queries++
	return q.queryer.QueryContext(ctx, sql, args...)
}
func (q *seriesQueryCounter) QueryRowContext(ctx context.Context, sql string, args ...any) *sql.Row {
	q.work.Queries++
	return q.queryer.QueryRowContext(ctx, sql, args...)
}

// Historical replay does not use current quote selection. Avoid its potentially
// quadratic latest-FX query entirely, while retaining the same entity readers.
func readHistoricalSeriesPortfolio(ctx context.Context, q queryer, id domain.HouseholdID) (domain.PortfolioSnapshot, error) {
	var p domain.PortfolioSnapshot
	var err error
	p.Household, err = scanHousehold(q.QueryRowContext(ctx, `SELECT id,name,base_currency,created_at,updated_at FROM households WHERE singleton_key=1`))
	if err != nil {
		return p, err
	}
	p.Origin, err = historyOriginQuery(ctx, q, id)
	if err != nil {
		return p, err
	}
	p.Members, err = listMembersQuery(ctx, q, true)
	if err != nil {
		return p, err
	}
	p.Institutions, err = listInstitutionsQuery(ctx, q, true)
	if err != nil {
		return p, err
	}
	p.Groups, err = listGroupsQuery(ctx, q, true)
	if err != nil {
		return p, err
	}
	p.Accounts, err = listAccountRecordsWithValues(ctx, q, id, domain.AccountFilter{IncludeArchived: true}, false)
	if err != nil {
		return p, err
	}
	p.Instruments, err = listInstrumentsQuery(ctx, q, id, true)
	if err != nil {
		return p, err
	}
	p.Holdings, err = listHoldingsQuery(ctx, q, id, true)
	if err != nil {
		return p, err
	}
	p.InstrumentClosures, err = listAgentClosuresQuery(ctx, q, id)
	return p, err
}

func loadHistoricalSeriesBatchQuery(ctx context.Context, query queryer, origin domain.HistoryOrigin, cutoff time.Time, marketDate string) (domain.HistoricalSnapshotBatch, error) {
	householdID := origin.HouseholdID
	if cutoff.IsZero() {
		return domain.HistoricalSnapshotBatch{}, &domain.Error{Code: domain.ErrValidation, Field: "cutoff", Message: "historical batch cutoff is required"}
	}
	portfolio, err := readHistoricalSeriesPortfolio(ctx, query, householdID)
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	originData, err := historyOriginDataQuery(ctx, query, origin.ID)
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	zeroBaselines, err := listZeroAccountBaselines(ctx, query, householdID, origin.StartedAt)
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	accountObservations, err := listAccountStateObservationsQuery(ctx, query, householdID)
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	instrumentStateObservations, err := listInstrumentStateObservationsQuery(ctx, query, householdID)
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	holdingStateObservations, err := listHoldingStateObservationsQuery(ctx, query, householdID)
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	instrumentPreferences, err := listInstrumentPreferenceObservationsQuery(ctx, query, householdID)
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	instrumentProviderBindings, err := listInstrumentProviderBindingRevisionsQuery(ctx, query, householdID)
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	fxPreferences, err := listFXPreferenceObservationsQuery(ctx, query, householdID)
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	currentFXPreferences, err := listFXPreferencesQuery(ctx, query, householdID)
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	activities, err := listHistoricalSeriesActivities(ctx, query, householdID, cutoff, originData.Components)
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	instrumentQuotes, err := seriesInstrumentQuotes(ctx, query, householdID, cutoff, marketDate)
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	fxQuotes, err := seriesFXQuotes(ctx, query, householdID, cutoff, marketDate)
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	instrumentCoverage, err := listHistoricalInstrumentHistoryCoverageQuery(ctx, query, householdID)
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	fxCoverage, err := listFXHistoryCoverageQuery(ctx, query, householdID)
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	var generation int
	var resolverPolicy sql.NullString
	if err := query.QueryRowContext(ctx, `SELECT input_generation, resolver_policy_version FROM history_snapshot_state WHERE household_id = ?`, householdID.String()).Scan(&generation, &resolverPolicy); err != nil {
		if !errors.Is(err, sql.ErrNoRows) {
			return domain.HistoricalSnapshotBatch{}, err
		}
	}
	return domain.HistoricalSnapshotBatch{
		ZeroAccountBaselines:           zeroBaselines,
		Origin:                         origin,
		OriginData:                     originData,
		Portfolio:                      portfolio,
		AccountStateObservations:       accountObservations,
		InstrumentStateObservations:    instrumentStateObservations,
		HoldingStateObservations:       holdingStateObservations,
		InstrumentPreferenceFacts:      instrumentPreferences,
		InstrumentProviderBindingFacts: instrumentProviderBindings,
		FXPreferenceFacts:              fxPreferences,
		FXPreferences:                  currentFXPreferences,
		Activities:                     activities,
		InstrumentQuoteFacts:           instrumentQuotes,
		FXQuoteFacts:                   fxQuotes,
		InstrumentHistoryCoverage:      instrumentCoverage,
		FXHistoryCoverage:              fxCoverage,
		InputGeneration:                generation,
		ResolverPolicyVersion:          resolverPolicy.String,
	}, nil
}

// Bound SQLite variables without partitioning economic replay. Hydrate source
// rows in small batches, then apply absolute observations over the full order.
func listHistoricalSeriesActivities(ctx context.Context, q queryer, id domain.HouseholdID, cutoff time.Time, components []domain.HistoryOriginComponent) ([]domain.Activity, error) {
	const columns = "id,household_id,kind,reason,effective_at,effective_local_date,created_at,note,reverses_activity_id,correction_group_id,transaction_fx_rate"
	var hasCorrections bool
	if err := q.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM activity_correction_groups)`).Scan(&hasCorrections); err != nil {
		return nil, err
	}
	var rows *sql.Rows
	var err error
	if hasCorrections {
		rows, err = q.QueryContext(ctx, scopedCorrectedActivityCTE+"SELECT "+columns+" FROM economic_activities ORDER BY effective_at,created_at,ordering_id", id.String(), formatTimestamp(cutoff))
	} else {
		rows, err = q.QueryContext(ctx, "SELECT "+columns+` FROM activities WHERE household_id=? AND effective_at < ?
 AND julianday(effective_at)<=julianday(?) ORDER BY effective_at,created_at,id`, id.String(), cutoff.UTC().AddDate(0, 0, 2).Format(time.DateOnly), formatTimestamp(cutoff))
	}

	if err != nil {
		return nil, err
	}
	activities := []domain.Activity{}
	for rows.Next() {
		if err := ctx.Err(); err != nil {
			rows.Close()
			return nil, err
		}
		a, err := activityFromScanner(rows)
		if err != nil {
			rows.Close()
			return nil, err
		}
		if !a.EffectiveAt.After(cutoff) {
			activities = append(activities, a)
		}
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, err
	}
	// Legacy RFC3339 records may mix offsets and fractional precision. Keep
	// the correction ordering for ties while ordering the cursor by instant.
	byTime := func(a, b domain.Activity) int { return a.EffectiveAt.Compare(b.EffectiveAt) }
	if !slices.IsSortedFunc(activities, byTime) {
		slices.SortStableFunc(activities, byTime)
	}
	if err := hydrateHistoricalActivities(ctx, q, activities); err != nil {
		return nil, err
	}
	return domain.ReplayMoneyEffectsContext(ctx, activities, components)
}
