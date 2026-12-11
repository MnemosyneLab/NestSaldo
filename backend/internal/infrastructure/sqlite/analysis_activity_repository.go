package sqlite

import (
	"context"
	"database/sql"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

const analysisActivityColumns = `SELECT id, household_id, kind, reason, effective_at, effective_local_date, created_at, note,
 reverses_activity_id, correction_group_id, transaction_fx_rate, ordering_id FROM economic_activities
 WHERE household_id = ?1`

// Look up an activity for each admitted correction ID. Letting the planner
// start at the household index here can scan the entire ledger again.
const analysisCorrectionTimeline = correctionTimelineProjection +
	"correction_times t CROSS JOIN activities a ON a.id = t.id" + economicActivityConstraints

// The indexed root probe is a coarse superset even for imported offsets. The
// final test uses the resolved economic time, at nanosecond precision.
const analysisActivityWindowSQL = correctionRoots + `
 AND a.household_id = ?1 AND a.effective_at >= ?2 AND a.effective_at < ?3` + analysisCorrectionTimeline +
	analysisActivityColumns + ` AND nestsaldo_instant_key(effective_at) BETWEEN ?4 AND ?5`

// Start from in-range activities and account-existence evidence. Follow undo
// links to their economic sources. Only absolute balance observations need
// the pre-window money history, and only for their exact replay endpoints.
// Full activity legs are kept for these IDs, including fees and transfers.
const analysisActivityDependenciesSQL = correctionRoots + ` AND a.household_id = ?1` + analysisCorrectionTimeline + `,
 timeline AS MATERIALIZED (
  SELECT id, kind, reverses_activity_id, nestsaldo_instant_key(effective_at) AS instant
  FROM economic_activities WHERE household_id = ?1 AND nestsaldo_instant_key(effective_at) <= ?3
 ), existence_accounts(id) AS (SELECT value FROM json_each(?4)),
 seeds(id) AS (
  SELECT id FROM timeline WHERE instant >= ?2
  UNION
  SELECT t.id FROM existence_accounts a JOIN activity_effects e ON e.account_id = a.id
  JOIN timeline t ON t.id = e.activity_id WHERE t.instant < ?2
  UNION
  SELECT t.id FROM existence_accounts a JOIN holdings h ON h.account_id = a.id
  JOIN activity_effects e ON e.holding_id = h.id JOIN timeline t ON t.id = e.activity_id WHERE t.instant < ?2
 ), sources(id) AS (
  SELECT id FROM seeds
  UNION
  SELECT original.id FROM sources s JOIN timeline t ON t.id = s.id JOIN timeline original ON original.id = t.reverses_activity_id
 ), replay_keys AS (
  SELECT DISTINCT e.account_id, e.target, e.currency FROM sources s
  JOIN timeline t ON t.id = s.id AND t.kind = 'value_update'
  JOIN activity_effects e ON e.activity_id = s.id AND e.amount IS NOT NULL
 ), dependencies(id) AS (
  SELECT id FROM sources
  UNION
  SELECT t.id FROM replay_keys k JOIN activity_effects e
   ON e.account_id = k.account_id AND e.target = k.target AND e.currency = k.currency
  JOIN timeline t ON t.id = e.activity_id WHERE t.instant < ?2
  UNION
  SELECT original.id FROM dependencies d JOIN timeline t ON t.id = d.id JOIN timeline original ON original.id = t.reverses_activity_id
 )
 ` + analysisActivityColumns + ` AND id IN (SELECT id FROM dependencies)
 AND (?5 OR nestsaldo_instant_key(effective_at) < ?2)`

func (r *Repository) LoadAnalysisActivities(ctx context.Context, household domain.HouseholdID, from, through time.Time, existence []domain.AccountID) ([]domain.Activity, error) {
	tx, err := r.database.SQL.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()

	var activities []domain.Activity
	if len(existence) == 0 {
		activities, err = readOrderedActivities(ctx, tx, analysisActivityWindowSQL,
			[]any{household.String(), from.UTC().AddDate(0, 0, -2).Format(time.DateOnly),
				through.UTC().AddDate(0, 0, 3).Format(time.DateOnly), instantKey(from), instantKey(through)}, through)
		if err != nil {
			return nil, err
		}
	}
	needsPrior := len(existence) > 0
	for _, activity := range activities {
		needsPrior = needsPrior || activity.Kind == domain.ActivityValueUpdate || activity.ReversesActivityID != nil
	}
	if needsPrior {
		accounts, err := jsoncodec.Marshal(existence)
		if err != nil {
			return nil, err
		}
		dependencies, err := readOrderedActivities(ctx, tx, analysisActivityDependenciesSQL,
			[]any{household.String(), instantKey(from), instantKey(through), string(accounts), len(existence) != 0}, through)
		if err != nil {
			return nil, err
		}
		// With an existing window read, every dependency precedes it. Each
		// half is already sorted by instant and original correction tie key.
		activities = append(dependencies, activities...)
	}
	if len(activities) > 0 {
		if err := hydrateAnalysisActivities(ctx, tx, activities); err != nil {
			return nil, err
		}
		hasObservation := false
		for _, activity := range activities {
			hasObservation = hasObservation || activity.Kind == domain.ActivityValueUpdate
		}
		if hasObservation {
			activities, err = replayActivitiesFromOrigin(ctx, tx, household, activities)
		} else {
			activities, err = domain.ReplayMoneyEffectsContext(ctx, activities, nil)
		}
		if err != nil {
			return nil, err
		}
		for index := range activities {
			activities[index].Resulting = nil
		}
	}
	if err := tx.Commit(); err != nil {
		return nil, err
	}
	return activities, nil
}

// Both replay and analysis need absolute observations for value updates;
// other Resulting rows are user-facing projection evidence.
func hydrateAnalysisActivities(ctx context.Context, query queryer, activities []domain.Activity) error {
	const batchSize = 900
	for start := 0; start < len(activities); start += batchSize {
		if err := hydrateActivitiesMode(ctx, query, activities[start:min(start+batchSize, len(activities))], true); err != nil {
			return err
		}
	}
	return ctx.Err()
}
