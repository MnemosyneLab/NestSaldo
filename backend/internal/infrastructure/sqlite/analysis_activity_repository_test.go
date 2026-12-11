package sqlite

import (
	"reflect"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestAnalysisActivityRangeReplaysCorrectionAndPriorUndoSource(t *testing.T) {
	db, repo, household, account, _ := seedPortfolioRepository(t)
	ctx := t.Context()
	const start = "2026-08-26T00:00:00Z"
	const end = "2026-08-26T12:00:00.000000000Z"
	var noID domain.ActivityID
	insert := func(kind, at string, reverses domain.ActivityID, amount, result string) domain.ActivityID {
		t.Helper()
		id := domain.NewActivityID()
		var reversed any
		if reverses != "" {
			reversed = reverses.String()
		}
		// Stored date labels are deliberately stale. The imported timestamp is
		// the only source of the window, including after correction merging.
		if _, err := db.SQL.ExecContext(ctx, `INSERT INTO activities(id,household_id,kind,reason,effective_at,effective_local_date,created_at,reverses_activity_id)
 VALUES(?,?,?,'other',?,'2026-08-31',?,?)`, id.String(), household.ID.String(), kind, at, at, reversed); err != nil {
			t.Fatal(err)
		}
		if amount == "" {
			return id
		}
		effect := domain.NewActivityEffectID()
		if _, err := db.SQL.ExecContext(ctx, `INSERT INTO activity_effects(id,activity_id,sequence,role,direction,target,classification,account_id,amount,currency)
 VALUES(?,?,1,'principal','added','account_cash','income',?,?,'CNY')`, effect.String(), id.String(), account.ID.String(), amount); err != nil {
			t.Fatal(err)
		}
		if result != "" {
			if _, err := db.SQL.ExecContext(ctx, `INSERT INTO account_cash_values(id,account_id,amount,currency,effective_at,created_at,activity_effect_id,projection_kind)
 VALUES(?,?,?,'CNY',?,?,?,'event')`, domain.NewAccountCashValueID().String(), account.ID.String(), result, at, at, effect.String()); err != nil {
				t.Fatal(err)
			}
		}
		return id
	}
	prior := insert("cash_in", "2026-08-24T17:00:00+09:00", noID, "100", "")
	observation := insert("value_update", "2026-08-25T16:00:00-05:00", noID, "20", "130")
	insert("cash_in", "2026-08-25T00:00:00Z", noID, "", "") // No relevant endpoint.
	undo := insert("reversal", "2026-08-26T08:00:00.000000001+08:00", observation, "20", "")
	original := insert("cash_in", "2026-08-26T07:59:59.999999999-04:00", noID, "5", "")
	replacement := insert("cash_in", "2026-08-30T00:00:00Z", noID, "7", "")
	insert("cash_in", "2026-08-26T20:00:00.000000001+08:00", noID, "9", "")
	if _, err := db.SQL.ExecContext(ctx, `INSERT INTO activity_correction_groups(id,household_id,original_activity_id,replacement_activity_id,created_at)
 VALUES(?,?,?,?,?)`, domain.NewActivityCorrectionGroupID().String(), household.ID.String(), original.String(), replacement.String(), "2026-08-30T00:00:00Z"); err != nil {
		t.Fatal(err)
	}
	from, _ := time.Parse(time.RFC3339Nano, start)
	through, _ := time.Parse(time.RFC3339Nano, end)
	full, err := repo.ListActivitiesUntil(ctx, household.ID, through)
	if err != nil {
		t.Fatal(err)
	}
	keep := map[domain.ActivityID]bool{prior: true, observation: true, undo: true, replacement: true}
	var want []domain.Activity
	for _, activity := range full {
		if keep[activity.ID] {
			activity.Resulting = nil
			want = append(want, activity)
		}
	}
	got, err := repo.LoadAnalysisActivities(ctx, household.ID, from, through, nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(want) != 4 || !reflect.DeepEqual(got, want) {
		t.Fatalf("scoped replay: got=%+v want=%+v", got, want)
	}
	if got[2].ID != undo || got[2].Effects[0].Money.CanonicalAmount() != "30" || got[2].Effects[0].Direction != domain.EffectRemoved {
		t.Fatalf("undo lost the replayed observation delta: %+v", got[2])
	}
}
