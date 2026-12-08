package main

import (
	"bytes"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apitest"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/history"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/reconciliation"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture"
)

func TestAccountReconciliationSummaryKeepsSessionsScoped(t *testing.T) {
	ctx := t.Context()
	app := apitest.NewService(t)
	if err := app.CompleteOnboarding(ctx, application.OnboardingInput{
		HouseholdName: "Account reconciliation QA", BaseCurrency: "USD", MemberNames: []string{"Owner"},
	}); err != nil {
		t.Fatal(err)
	}
	members, err := app.ListMembers(ctx, false)
	if err != nil || len(members) != 1 {
		t.Fatalf("members: %+v, %v", members, err)
	}
	create := func(name string) string {
		t.Helper()
		account, err := app.CreateAccount(ctx, application.AccountInput{
			Name: name, AccountType: "bank_account", BalanceSheetRole: "asset", TrackingMode: "balance",
			DefaultCurrency: "USD", InitialAmount: "20",
			OwnerIDs: []domain.MemberID{members[0].ID},
		})
		if err != nil {
			t.Fatal(err)
		}
		return account.Account.ID.String()
	}
	first, second := create("Savings"), create("Checking")
	service := reconciliation.NewService(app)
	start := func(accountID string) reconciliation.SessionPreview {
		t.Helper()
		plan, err := service.Preview(ctx, application.ReconciliationAction{Action: "start", AccountIDs: []string{accountID}})
		if err != nil {
			t.Fatal(err)
		}
		return plan
	}
	check := func(accountID string, want []string) {
		t.Helper()
		raw, err := readAccountReconciliation(ctx, service, accountToolsKey{ID: accountID})
		if err != nil {
			t.Fatal(err)
		}
		summary := raw.(accountReconciliationSummary)
		if summary.Last != nil || len(summary.Sessions) != len(want) {
			t.Fatalf("account summary = %+v, want sessions %q and no successful record", summary, want)
		}
		for i, item := range summary.Sessions {
			if item.ID != want[i] || item.Status != "in_progress" {
				t.Fatalf("account summary row = %+v, want in-progress session %q", item, want[i])
			}
		}
	}
	unconfirmed := start(first)
	check(first, nil)
	check(second, nil)
	right := start(second)
	if _, err := service.Commit(ctx, unconfirmed.PlanID); err != nil {
		t.Fatal(err)
	}
	saved, err := service.Commit(ctx, right.PlanID)
	if err != nil {
		t.Fatal(err)
	}
	replayed, err := service.Commit(ctx, right.PlanID)
	if err != nil || replayed.ID != saved.ID {
		t.Fatalf("same plan returned %+v, %v", replayed, err)
	}
	check(first, []string{unconfirmed.Result.ID})
	check(second, []string{right.Result.ID})
}

func TestReconciliationHistoryKeepsEvidenceAndHydratesActivity(t *testing.T) {
	ctx := t.Context()
	app := apitest.NewService(t)
	now := time.Date(2026, 12, 3, 10, 0, 0, 0, time.UTC)
	testfixture.SetClock(app, func() time.Time { return now })
	if err := app.CompleteOnboarding(ctx, application.OnboardingInput{
		HouseholdName: "Synthetic reconciliation history", BaseCurrency: "USD", MemberNames: []string{"Owner"}, Timezone: "UTC",
	}); err != nil {
		t.Fatal(err)
	}
	members, err := app.ListMembers(ctx, false)
	if err != nil || len(members) != 1 {
		t.Fatalf("members: %+v, %v", members, err)
	}
	card, err := app.CreateAccount(ctx, application.AccountInput{
		Name: "Synthetic Card", AccountType: "credit_card", BalanceSheetRole: "liability", TrackingMode: "balance",
		DefaultCurrency: "USD", InitialAmount: "10", OwnerIDs: []domain.MemberID{members[0].ID},
	})
	if err != nil {
		t.Fatal(err)
	}
	account := card.Account.ID.String()
	s := &managementSession{reconciliation: reconciliation.NewService(app), ledger: history.NewService(app)}
	plan, err := s.reconciliation.Preview(ctx, application.ReconciliationAction{Action: "start", AccountIDs: []string{account}})
	if err != nil {
		t.Fatal(err)
	}
	session, err := s.reconciliation.Commit(ctx, plan.PlanID)
	if err != nil {
		t.Fatal(err)
	}
	now = now.Add(time.Minute)
	link := domain.ReconciliationLink{SessionID: session.ID, AccountID: account, ItemID: "balance", ExpectedRevision: session.Revision, FinancialRevision: session.Accounts[0].FinancialRevision}
	adjustment, err := s.reconciliation.PreviewAdjustment(ctx, reconciliation.AdjustmentRequest{
		Link: link, AccountID: account, Balance: "12.0001", Currency: "USD", Note: "Synthetic adjustment evidence",
	})
	if err != nil {
		t.Fatal(err)
	}
	committed, err := s.reconciliation.CommitAdjustment(ctx, adjustment.PlanID)
	if err != nil || len(committed) != 1 {
		t.Fatalf("adjustment: %+v, %v", committed, err)
	}
	session, err = s.reconciliation.Get(ctx, session.ID)
	if err != nil {
		t.Fatal(err)
	}
	act := func(action application.ReconciliationAction) domain.ReconciliationSession {
		t.Helper()
		action.SessionID = session.ID
		action.ExpectedRevision = session.Revision
		plan, err := s.reconciliation.Preview(ctx, action)
		if err != nil {
			t.Fatal(err)
		}
		result, err := s.reconciliation.Commit(ctx, plan.PlanID)
		if err != nil {
			t.Fatal(err)
		}
		return result
	}
	for _, item := range []string{"balance", "scope"} {
		session = act(application.ReconciliationAction{
			Action: "check", AccountID: account, ItemID: item, Outcome: "confirmed",
			FinancialRevision: session.Accounts[0].FinancialRevision,
			Source:            domain.ReconciliationSource{AsOfDate: now.Format(time.DateOnly)},
		})
	}
	session = act(application.ReconciliationAction{Action: "finish"})
	now = now.Add(time.Minute)
	amount, err := domain.ParseMoney("2.3456", "USD")
	if err != nil {
		t.Fatal(err)
	}
	purchase, err := app.RecordChange(ctx, domain.MoneyAddedInput{
		HouseholdID: card.Account.HouseholdID, AccountID: card.Account.ID, Amount: amount, EffectiveAt: now,
		Reason: domain.ReasonCardPurchase,
	})
	if err != nil {
		t.Fatal(err)
	}
	now = now.Add(time.Minute)
	refund, err := app.RecordChange(ctx, domain.MoneyRemovedInput{
		HouseholdID: card.Account.HouseholdID, AccountID: card.Account.ID, Amount: amount, EffectiveAt: now,
		Reason: domain.ReasonCardRefund,
	})
	if err != nil {
		t.Fatal(err)
	}
	now = now.Add(time.Minute)
	reversal, err := app.UndoChange(ctx, refund.Activity.ID)
	if err != nil {
		t.Fatal(err)
	}

	got, err := readReconciliationHistory(ctx, s, session.ID)
	if err != nil {
		t.Fatal(err)
	}
	adjustmentID := committed[0].Activity.ID
	if len(got.Links) != 1 || got.Links[0].OperationID != adjustmentID ||
		!bytes.Contains(got.Links[0].Evidence, []byte("12.0001")) || got.Activities[adjustmentID].ID != adjustmentID {
		t.Fatalf("linked activity lost its evidence or original record: %+v", got)
	}
	for _, want := range []struct {
		id, reason, direction string
	}{
		{purchase.Activity.ID.String(), "card_purchase", "added"},
		{refund.Activity.ID.String(), "card_refund", "removed"},
		{reversal.Activity.ID.String(), string(reversal.Activity.Reason), "added"},
	} {
		record := got.Activities[want.id]
		if record.ID != want.id || record.Reason != want.reason || len(record.Effects) != 1 ||
			record.Effects[0].Direction != want.direction || record.Effects[0].Money == nil ||
			record.Effects[0].Money.Amount != "2.3456" {
			t.Errorf("history activity %s = %+v", want.id, record)
		}
		found := false
		for _, change := range got.Changes {
			if change.AfterCompletion && bytes.Contains(change.Evidence, []byte(want.id)) {
				found = true
				break
			}
		}
		if !found {
			t.Errorf("period evidence missing for %s", want.id)
		}
	}
	reversed := got.Activities[reversal.Activity.ID.String()].ReversesActivityID
	if reversed == nil || *reversed != refund.Activity.ID.String() {
		t.Fatalf("reversal link = %v", reversed)
	}
}
