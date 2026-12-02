package main

import (
	"testing"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apitest"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/reconciliation"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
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
