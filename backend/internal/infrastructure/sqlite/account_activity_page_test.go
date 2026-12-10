package sqlite

import (
	"context"
	"fmt"
	"testing"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestAccountActivityPageDirectAndHoldingEffects(t *testing.T) {
	db, repository, household, account, instrument := seedPortfolioRepository(t)
	ctx := context.Background()
	const stamp = "2026-08-23T12:00:00.000Z"
	exec := func(stmt string, args ...any) {
		t.Helper()
		if _, err := db.SQL.ExecContext(ctx, stmt, args...); err != nil {
			t.Fatal(err)
		}
	}
	holding := domain.NewHoldingID()
	exec(`INSERT INTO holdings(id,account_id,instrument_id,quantity,created_at,updated_at) VALUES(?,?,?,'10',?,?)`,
		holding.String(), account.ID.String(), instrument.ID.String(), stamp, stamp)
	var activities []domain.ActivityID
	for i := 0; i < 3; i++ {
		id := domain.ActivityID(fmt.Sprintf("00000000-0000-4000-8000-%012d", i+1))
		activities = append(activities, id)
		exec(`INSERT INTO activities(id,household_id,kind,reason,effective_at,effective_local_date,created_at)
			VALUES(?,?,'buy','trade',?,'2026-08-23',?)`, id.String(), household.ID.String(), stamp, stamp)
		// First activity has only a holding effect, second only a direct one,
		// and the third matches both branches but counts once at the page boundary.
		if i != 1 {
			exec(`INSERT INTO activity_effects(id,activity_id,sequence,role,direction,target,classification,holding_id,instrument_id,quantity)
				VALUES(?,?,1,'position','added','holding_quantity','trade',?,?,'1')`, domain.NewActivityEffectID().String(), id.String(), holding.String(), instrument.ID.String())
		}
		if i != 0 {
			exec(`INSERT INTO activity_effects(id,activity_id,sequence,role,direction,target,classification,account_id,amount,currency)
				VALUES(?,?,2,'principal','removed','account_cash','trade',?,'1','CNY')`, domain.NewActivityEffectID().String(), id.String(), account.ID.String())
		}
	}
	for _, corrected := range []bool{false, true} {
		filter := domain.ActivityQuery{AccountID: &account.ID, Limit: 2, ExcludeReversed: corrected}
		first, err := repository.ListActivityPage(ctx, household.ID, filter)
		if err != nil {
			t.Fatal(err)
		}
		if len(first.Activities) != 2 || first.Next == nil || first.Activities[0].ID != activities[2] || first.Activities[1].ID != activities[1] {
			t.Fatalf("corrected=%v first page = %+v", corrected, first)
		}
		filter.After = first.Next
		second, err := repository.ListActivityPage(ctx, household.ID, filter)
		if err != nil {
			t.Fatal(err)
		}
		if len(second.Activities) != 1 || second.HasMore || second.Activities[0].ID != activities[0] {
			t.Fatalf("corrected=%v second page = %+v", corrected, second)
		}
	}
}
