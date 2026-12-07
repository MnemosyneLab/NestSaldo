package application

import (
	"errors"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestReconciliationQuickCheckDateOnlyAndExplicitScope(t *testing.T) {
	s, _, accountID := reconciliationFixtureInZone(t, "Asia/Tokyo")
	ctx := t.Context()
	now := time.Date(2026, 9, 1, 14, 59, 0, 0, time.UTC)
	s.SetClock(func() time.Time { return now })
	started := recAction(t, s, ReconciliationAction{Action: "start", AccountIDs: []string{accountID}})
	before, err := s.ListActivities(ctx, 100)
	if err != nil {
		t.Fatal(err)
	}
	check := ReconciliationAction{Action: "check_today", SessionID: started.ID, ExpectedRevision: started.Revision,
		AccountID: accountID, ItemID: "balance", FinancialRevision: started.Accounts[0].FinancialRevision, Outcome: "confirmed"}
	if _, err := s.PreviewReconciliationSession(ctx, check); err == nil {
		t.Fatal("quick confirmation accepted a missing date")
	}
	check.Source.AsOfDate = "2026-09-01"
	plan, err := s.PreviewReconciliationSession(ctx, check)
	if err != nil {
		t.Fatal(err)
	}
	now = now.Add(time.Minute)
	if _, err := s.CommitReconciliationSession(ctx, plan); err == nil {
		t.Fatal("quick confirmation accepted yesterday's ledger date after local midnight")
	} else {
		var conflict *domain.Error
		if !errors.As(err, &conflict) || conflict.Code != domain.ErrConflict || conflict.Field != "asOfDate" {
			t.Fatalf("wrong midnight conflict: %v", err)
		}
	}
	check.Source.AsOfDate = "2026-09-02"
	saved := recAction(t, s, check)
	read, err := s.GetReconciliationSession(ctx, saved.ID)
	if err != nil {
		t.Fatal(err)
	}
	points := read.Accounts[0].Items
	if read.Revision != started.Revision+1 || len(points) != 2 || points[0].ID != "balance" ||
		points[0].Outcome != "confirmed" || len(points[0].Attempts) != 1 ||
		points[0].Attempts[0].Source != (domain.ReconciliationSource{AsOfDate: "2026-09-02"}) ||
		points[0].Attempts[0].Value != "100" || points[0].Attempts[0].Note != "" ||
		points[1].ID != "scope" || points[1].Outcome != "pending" || len(points[1].Attempts) != 0 {
		t.Fatalf("wrong readback: %+v", points)
	}
	after, err := s.ListActivities(ctx, 100)
	if err != nil || len(after) != len(before) {
		t.Fatalf("quick confirmation changed activity count %d -> %d: %v", len(before), len(after), err)
	}
	check.ExpectedRevision = read.Revision
	check.ItemID = "scope"
	check.Action, check.Outcome = "check", "unresolved"
	check.Source = domain.ReconciliationSource{}
	if _, err = s.PreviewReconciliationSession(ctx, check); err == nil {
		t.Fatal("unresolved check accepted without an explanation")
	}
}
