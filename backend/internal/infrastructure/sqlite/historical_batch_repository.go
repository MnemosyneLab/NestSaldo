package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

// LoadHistoricalSnapshotBatch reads every candidate needed by a bounded
// rebuild under one SQLite read transaction. The application deliberately
// filters the returned immutable portfolio/activity input by each day's
// household cutoff while the historical resolver applies each requested
// market-date label to its market data facts, instead of reopening a read
// transaction for every day.
func (r *Repository) LoadHistoricalSnapshotBatch(ctx context.Context, householdID domain.HouseholdID, cutoff time.Time) (domain.HistoricalSnapshotBatch, error) {
	tx, err := r.database.SQL.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	defer tx.Rollback()
	batch, err := loadHistoricalSnapshotBatchQuery(ctx, tx, householdID, cutoff)
	if cancelErr := ctx.Err(); cancelErr != nil {
		return domain.HistoricalSnapshotBatch{}, cancelErr
	}
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	if err := tx.Commit(); err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	return batch, nil
}

// Bound the historical child queries to 900 variables. The resulting-endpoint
// query shares its requested ID set across all four arms. Keep slice order;
// the caller is responsible for supplying a consistent read transaction.
// economic replay must still run once over all hydrated activities afterwards.
func hydrateHistoricalActivities(ctx context.Context, query queryer, activities []domain.Activity) error {
	const batchSize = 900
	for start := 0; start < len(activities); start += batchSize {
		if err := ctx.Err(); err != nil {
			return err
		}
		end := min(start+batchSize, len(activities))
		if err := hydrateActivities(ctx, query, activities[start:end]); err != nil {
			return err
		}
	}
	return ctx.Err()
}

func hydrateReviewHistoricalActivities(ctx context.Context, query queryer, activities []domain.Activity) error {
	// Review hydration omits the four-way Resulting union, so one activity ID
	// appears only once per child query. Keep below SQLite's traditional 999
	// host-parameter ceiling while reducing round trips for large ledgers.
	const batchSize = 900
	for start := 0; start < len(activities); start += batchSize {
		if err := ctx.Err(); err != nil {
			return err
		}
		end := min(start+batchSize, len(activities))
		if err := hydrateReviewActivities(ctx, query, activities[start:end]); err != nil {
			return err
		}
	}
	return ctx.Err()
}

// LoadAnalysisOpeningBatch loads the immutable Starting-point replay inputs for
// analysis without current latest-quote projections, cash values, or
// post-origin activities. When includeQuotes is false, the caller supplies full
// historical instrument and FX quotes already loaded for the analysis run.
func (r *Repository) LoadAnalysisOpeningBatch(ctx context.Context, householdID domain.HouseholdID, cutoff time.Time, includeQuotes bool) (domain.HistoricalSnapshotBatch, error) {
	tx, err := r.database.SQL.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	defer tx.Rollback()
	batch, err := loadHistoricalSnapshotBatchQueryOptions(ctx, tx, householdID, cutoff, false, false, false, includeQuotes, false, nil)
	if cancelErr := ctx.Err(); cancelErr != nil {
		return domain.HistoricalSnapshotBatch{}, cancelErr
	}
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	if err := tx.Commit(); err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	return batch, nil
}

func loadHistoricalSnapshotBatchQuery(ctx context.Context, query queryer, householdID domain.HouseholdID, cutoff time.Time) (domain.HistoricalSnapshotBatch, error) {
	return loadHistoricalSnapshotBatchQueryOptions(ctx, query, householdID, cutoff, false, true, true, true, true, nil)
}

func loadReviewHistoricalSnapshotBatchQuery(ctx context.Context, query queryer, householdID domain.HouseholdID, cutoff time.Time) (domain.HistoricalSnapshotBatch, error) {
	return loadHistoricalSnapshotBatchQueryOptions(ctx, query, householdID, cutoff, true, true, true, true, true, nil)
}

func loadHistoricalSnapshotBatchQueryOptions(ctx context.Context, query queryer, householdID domain.HouseholdID, cutoff time.Time, reviewRead, includePortfolioCurrentQuotes, includeActivities, includeInstrumentQuotes, includeFXQuotes bool, opening *analysisOpeningRead) (domain.HistoricalSnapshotBatch, error) {
	var origin domain.HistoryOrigin
	if _, err := scanHistoryOrigin(query.QueryRowContext(ctx, `SELECT id, household_id, timezone, started_at, created_at FROM history_origins WHERE household_id = ?`, householdID.String()), &origin); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return domain.HistoricalSnapshotBatch{}, &domain.Error{Code: domain.ErrMissingHistoryOrigin, Message: "history origin was not found"}
		}
		return domain.HistoricalSnapshotBatch{}, err
	}
	if cutoff.IsZero() {
		return domain.HistoricalSnapshotBatch{}, &domain.Error{Code: domain.ErrValidation, Field: "cutoff", Message: "historical batch cutoff is required"}
	}
	var portfolio domain.PortfolioSnapshot
	var err error
	switch {
	case opening != nil:
		portfolio = opening.portfolio
	case !includePortfolioCurrentQuotes:
		portfolio, _, err = readPortfolioSnapshotQueryOptions(ctx, query, domain.AccountFilter{IncludeArchived: true}, false, false, false, false)
	case reviewRead:
		portfolio, err = readPortfolioReviewSnapshotQuery(ctx, query, domain.AccountFilter{IncludeArchived: true})
	default:
		portfolio, err = readPortfolioSnapshotQuery(ctx, query, domain.AccountFilter{IncludeArchived: true})
	}
	if err != nil {
		return domain.HistoricalSnapshotBatch{}, err
	}
	return loadHistoricalSnapshotFacts(ctx, query, origin, portfolio, cutoff, reviewRead, includeActivities, includeInstrumentQuotes, includeFXQuotes, opening, false)
}

func loadHistoricalSnapshotFacts(ctx context.Context, query queryer, origin domain.HistoryOrigin, portfolio domain.PortfolioSnapshot, cutoff time.Time, reviewRead, includeActivities, includeInstrumentQuotes, includeFXQuotes bool, opening *analysisOpeningRead, boundActivities bool) (domain.HistoricalSnapshotBatch, error) {
	householdID := origin.HouseholdID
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
	currentFXPreferences := portfolio.FXPreferences
	var activities []domain.Activity
	if includeActivities {
		if boundActivities {
			activities, err = listHistoricalContextActivities(ctx, query, householdID, cutoff, originData.Components)
		} else if reviewRead {
			activities, err = listReviewActivitiesUntilQuery(ctx, query, householdID, cutoff)
		} else {
			activities, err = listActivitiesUntilQuery(ctx, query, householdID, cutoff)
		}
		if err != nil {
			return domain.HistoricalSnapshotBatch{}, err
		}
	}
	var instrumentQuotes []domain.InstrumentQuote
	if includeInstrumentQuotes {
		instrumentQuotes, err = listAllInstrumentQuotesQuery(ctx, query, householdID, cutoff)
		if err != nil {
			return domain.HistoricalSnapshotBatch{}, err
		}
	}
	var fxQuotes []domain.FXQuote
	if includeFXQuotes {
		fxQuotes, err = listAllFXQuotesQuery(ctx, query, householdID, cutoff)
		if err != nil {
			return domain.HistoricalSnapshotBatch{}, err
		}
	}
	var instrumentCoverage []domain.InstrumentHistoryCoverage
	var fxCoverage []domain.FXHistoryCoverage
	if opening != nil {
		scope, scopeErr := newOpeningMarketScope(portfolio, originData, opening.marketDate)
		if scopeErr != nil {
			return domain.HistoricalSnapshotBatch{}, scopeErr
		}
		instrumentQuotes, fxQuotes, err = scope.loadQuotes(ctx, query, householdID, cutoff, opening.priceDescending)
		if err != nil {
			return domain.HistoricalSnapshotBatch{}, err
		}
		scope.setCoverageStart(instrumentQuotes, fxQuotes)
		instrumentCoverage, err = listInstrumentHistoryCoverageForRouteSet(ctx, query, householdID, true, &scope)
		if err != nil {
			return domain.HistoricalSnapshotBatch{}, err
		}
		fxCoverage, err = listFXHistoryCoverageScoped(ctx, query, householdID, &scope)
	} else {
		instrumentCoverage, err = listHistoricalInstrumentHistoryCoverageQuery(ctx, query, householdID)
		if err != nil {
			return domain.HistoricalSnapshotBatch{}, err
		}
		fxCoverage, err = listFXHistoryCoverageQuery(ctx, query, householdID)
	}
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

// Only explicit zero baselines can seed post-origin accounts. Nonzero initial
// funding is already represented by activities; replay projections are not facts.
func listZeroAccountBaselines(ctx context.Context, query queryer, householdID domain.HouseholdID, origin time.Time) ([]domain.AccountValue, error) {
	rows, err := query.QueryContext(ctx, `SELECT av.account_id, av.currency, av.effective_at
 FROM account_values av JOIN accounts a ON a.id = av.account_id
 WHERE a.household_id = ? AND a.created_at >= ?
 AND av.projection_kind = 'baseline' AND av.activity_effect_id IS NULL AND av.amount = '0'
 AND NOT EXISTS (SELECT 1 FROM account_values earlier WHERE earlier.account_id = av.account_id
 AND (earlier.created_at < av.created_at OR (earlier.created_at = av.created_at AND earlier.id < av.id)))`, householdID.String(), formatTimestamp(origin))
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var result []domain.AccountValue
	for rows.Next() {
		var accountID, currency, effectiveAt string
		if err := rows.Scan(&accountID, &currency, &effectiveAt); err != nil {
			return nil, err
		}
		id, err := domain.ParseAccountID(accountID)
		if err != nil {
			return nil, err
		}
		code, err := domain.ParseCurrency(currency)
		if err != nil {
			return nil, err
		}
		amount, err := domain.ParseMoney("0", code)
		if err != nil {
			return nil, err
		}
		effective, err := time.Parse(time.RFC3339Nano, effectiveAt)
		if err != nil {
			return nil, err
		}
		result = append(result, domain.AccountValue{AccountID: id, Amount: amount, EffectiveAt: effective})
	}
	return result, rows.Err()
}

// Prefix activities are required for exact carry and recalculating reversals.
// Bound the suffix before decoding and reuse the already-read origin balances.
func listHistoricalContextActivities(ctx context.Context, query queryer, householdID domain.HouseholdID, cutoff time.Time, components []domain.HistoryOriginComponent) ([]domain.Activity, error) {
	statement := correctedActivityCTE + `SELECT id, household_id, kind, reason, effective_at, effective_local_date, created_at, note, reverses_activity_id, correction_group_id, transaction_fx_rate, ordering_id FROM economic_activities WHERE household_id = ? AND nestsaldo_instant_key(effective_at) <= ? ORDER BY effective_at, created_at, ordering_id`
	activities, err := readOrderedActivities(ctx, query, statement, []any{householdID.String(), instantKey(cutoff)}, cutoff)
	if err != nil {
		return nil, err
	}
	if err := hydrateAnalysisActivities(ctx, query, activities); err != nil {
		return nil, err
	}
	return domain.ReplayMoneyEffectsContext(ctx, activities, components)
}
