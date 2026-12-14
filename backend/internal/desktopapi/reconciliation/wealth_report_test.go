package reconciliation

import (
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture"
)

func TestReconciliationPreviewsPreserveWealthReportFreshness(t *testing.T) {
	ctx := t.Context()
	app, owner := reconciliationPresentationFixture(t)
	bank, err := account.NewService(app).CreateAccount(ctx, account.CreateAccountRequest{
		Name: "Household savings", AccountType: "bank_account", BalanceSheetRole: "asset",
		TrackingMode: "balance", DefaultCurrency: "USD", InitialAmount: "100",
		OwnerIDs: []string{owner}, IncludeInNetWorth: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	const month = "month/2026-09-01/2026-09-30/"
	now := time.Date(2026, 10, 1, 12, 0, 0, 0, time.UTC)
	testfixture.SetClock(app, func() time.Time { return now })
	report, err := app.GenerateWealthReport(ctx, month, false)
	if err != nil {
		t.Fatal(err)
	}
	check := func(stage string) {
		t.Helper()
		got, err := app.ReadWealthReport(ctx, month, 0)
		if err != nil || got.Stale || got.Version != report.Version || got.VerifiedAt != report.VerifiedAt {
			t.Fatalf("%s: stale=%v reason=%q version=%d verified=%s err=%v", stage, got.Stale, got.StaleReason, got.Version, got.VerifiedAt, err)
		}
	}

	api := NewService(app)
	start := application.ReconciliationAction{Action: "start", AccountIDs: []string{bank.Account.ID}}
	if _, err = api.Preview(ctx, start); err != nil {
		t.Fatal(err)
	}
	// Cancelling a native preview drops the UI reference without committing.
	check("cancel")
	var session domain.ReconciliationSession
	for _, action := range []application.ReconciliationAction{start, {Action: "pause"}, {Action: "resume"}} {
		action.SessionID, action.ExpectedRevision = session.ID, session.Revision
		plan, err := api.Preview(ctx, action)
		if err != nil {
			t.Fatal(err)
		}
		session, err = NewService(app).Commit(ctx, plan.PlanID)
		if err != nil {
			t.Fatal(err)
		}
		check(action.Action)
	}
	// Simulate a clock correction so the real adjustment is inside the
	// saved period. Read the report only once the period has closed again.
	now = now.AddDate(0, 0, -1)
	adjust, err := api.PreviewAdjustment(ctx, AdjustmentRequest{
		AccountID: bank.Account.ID, Balance: "110", Currency: "USD", Link: domain.ReconciliationLink{
			SessionID: session.ID, AccountID: bank.Account.ID, ItemID: "balance",
			ExpectedRevision: session.Revision, FinancialRevision: session.Accounts[0].FinancialRevision,
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	now = now.AddDate(0, 0, 1)
	check("adjustment preview")
	now = now.AddDate(0, 0, -1)
	if _, err := NewService(app).CommitAdjustment(ctx, adjust.PlanID); err != nil {
		t.Fatal(err)
	}
	now = now.AddDate(0, 0, 1)
	// The next preview must carry the committed adjustment's actual date
	// forward, without clearing the warning or invalidating all history.
	session, err = api.Get(ctx, session.ID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := api.Preview(ctx, application.ReconciliationAction{
		Action: "pause", SessionID: session.ID, ExpectedRevision: session.Revision,
	}); err != nil {
		t.Fatal(err)
	}
	got, err := app.ReadWealthReport(ctx, month, 0)
	if err != nil || !got.Stale || got.StaleFrom != "2026-09-30" || got.StaleReason != "valuation" {
		t.Fatalf("committed adjustment: stale=%v from=%s reason=%q err=%v", got.Stale, got.StaleFrom, got.StaleReason, err)
	}
}
