package reconciliation

import (
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apitest"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/directory"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture"
)

func reconciliationPresentationFixture(t *testing.T) (*application.Service, string) {
	t.Helper()
	app := apitest.NewService(t)
	ctx := t.Context()
	testfixture.SetClock(app, func() time.Time { return time.Date(2026, 9, 29, 12, 0, 0, 0, time.UTC) })
	if err := app.CompleteOnboarding(ctx, application.OnboardingInput{
		HouseholdName: "Synthetic", BaseCurrency: "USD", MemberNames: []string{"Tester"},
		Timezone: "UTC", HistoryStartDate: "2026-09-01",
	}); err != nil {
		t.Fatal(err)
	}
	members, err := app.ListMembers(ctx, false)
	if err != nil || len(members) != 1 {
		t.Fatalf("synthetic members: %v, %v", members, err)
	}
	return app, members[0].ID.String()
}

func TestDesktopReconciliationAccountChoicesUseCanonicalIconMetadata(t *testing.T) {
	app, owner := reconciliationPresentationFixture(t)
	ctx := t.Context()
	bank, err := directory.NewService(app).CreateInstitution(ctx, "Synthetic bank", "bank", "")
	if err != nil {
		t.Fatal(err)
	}
	accounts := account.NewService(app)
	makeAccount := func(in account.CreateAccountRequest) wire.AccountRecordDTO {
		t.Helper()
		in.BalanceSheetRole, in.DefaultCurrency = "asset", "USD"
		in.OwnerIDs = []string{owner}
		row, err := accounts.CreateAccount(ctx, in)
		if err != nil {
			t.Fatal(err)
		}
		return row
	}
	checking := makeAccount(account.CreateAccountRequest{Name: "Synthetic checking", AccountType: "bank_account",
		TrackingMode: "balance", InitialAmount: "125.005", InstitutionID: &bank.ID})
	custom := "wallet-cards"
	broker := makeAccount(account.CreateAccountRequest{Name: "Synthetic brokerage", AccountType: "brokerage",
		TrackingMode: "holdings", InstitutionID: &bank.ID, IconKey: &custom})
	auto := makeAccount(account.CreateAccountRequest{Name: "Synthetic brokerage fallback", AccountType: "brokerage",
		TrackingMode: "holdings"})
	choiceService := NewService(app)
	rows, err := choiceService.AccountChoices(ctx, AccountChoiceRequest{})
	if err != nil || len(rows) != 3 {
		t.Fatalf("account choices: %+v, %v", rows, err)
	}
	want := map[string]wire.AccountRecordDTO{checking.Account.ID: checking, broker.Account.ID: broker, auto.Account.ID: auto}
	for _, row := range rows {
		record := want[row.ID]
		if row.DisplayIconKey != record.DisplayIconKey || row.UsesTypeIcon != record.UsesTypeIcon ||
			row.InstitutionIconType != record.InstitutionIconType || row.AccountType != record.Account.AccountType {
			t.Fatalf("account icon metadata differs: %+v vs %+v", row, record)
		}
		if row.ID == broker.Account.ID && (row.DisplayIconKey != custom || row.UsesTypeIcon || row.InstitutionIconType != "") {
			t.Fatalf("explicit brokerage artwork was replaced: %+v", row)
		}
	}
	details, err := jsoncodec.Marshal(rows)
	if err != nil || strings.Contains(string(details), "125.005") || strings.Contains(string(details), "latestValue") {
		t.Fatalf("selection data included a balance: %s, %v", details, err)
	}
	if err := accounts.ArchiveAccount(ctx, auto.Account.ID, true); err != nil {
		t.Fatal(err)
	}
	active, err := choiceService.AccountChoices(ctx, AccountChoiceRequest{})
	if err != nil || len(active) != 2 {
		t.Fatalf("archived account selectable: %+v, %v", active, err)
	}
	history, err := choiceService.AccountChoices(ctx, AccountChoiceRequest{IncludeArchived: true})
	if err != nil || len(history) != 3 {
		t.Fatalf("historic identity missing: %+v, %v", history, err)
	}
}

func TestDesktopReconciliationLiabilityReferencesAndTargetsUseOwedBasis(t *testing.T) {
	app, owner := reconciliationPresentationFixture(t)
	ctx := t.Context()
	debt, err := account.NewService(app).CreateAccount(ctx, account.CreateAccountRequest{
		Name: "Synthetic card", AccountType: "credit_card", BalanceSheetRole: "liability",
		TrackingMode: "balance", DefaultCurrency: "USD", InitialAmount: "100.125", OwnerIDs: []string{owner},
	})
	if err != nil {
		t.Fatal(err)
	}
	id := debt.Account.ID
	service := NewService(app)
	start, err := service.Preview(ctx, application.ReconciliationAction{Action: "start", AccountIDs: []string{id}})
	if err != nil {
		t.Fatal(err)
	}
	session, err := service.Commit(ctx, start.PlanID)
	if err != nil {
		t.Fatal(err)
	}
	check := application.ReconciliationAction{
		Action: "check", SessionID: session.ID, ExpectedRevision: session.Revision, AccountID: id, ItemID: "balance",
		FinancialRevision: session.Accounts[0].FinancialRevision, Outcome: "confirmed",
		Source: domain.ReconciliationSource{AsOfDate: "2026-09-29"}, ReferenceComparable: true, ReferenceValue: "100.1250",
	}
	confirmed, err := service.Preview(ctx, check)
	if err != nil || confirmed.Comparison == nil || *confirmed.Comparison != (CheckComparison{"100.125", "100.1250", "0"}) {
		t.Fatalf("exact owed amount comparison: %+v, %v", confirmed.Comparison, err)
	}
	session, err = service.Commit(ctx, confirmed.PlanID)
	if err != nil {
		t.Fatal(err)
	}
	check.ExpectedRevision, check.ReferenceValue = session.Revision, "-5.25"
	if _, err := service.Preview(ctx, check); err == nil {
		t.Fatal("negative overpayment reference was treated as a match")
	} else if problem, ok := apierror.Parse(err.Error()); !ok || problem.Field != "referenceMismatch" {
		t.Fatalf("missing actionable overpayment mismatch: %v", err)
	}
	check.Note = "Synthetic statement shows an overpayment credit."
	credit, err := service.Preview(ctx, check)
	if err != nil || credit.Comparison == nil || *credit.Comparison != (CheckComparison{"100.125", "-5.25", "-105.375"}) {
		t.Fatalf("credit changed sign in preview: %+v, %v", credit.Comparison, err)
	}
	session, err = service.Commit(ctx, credit.PlanID)
	if err != nil {
		t.Fatal(err)
	}
	request := AdjustmentRequest{AccountID: id, Currency: "USD", Balance: "-5.25", Link: domain.ReconciliationLink{
		SessionID: session.ID, AccountID: id, ItemID: "balance",
		ExpectedRevision: session.Revision, FinancialRevision: session.Accounts[0].FinancialRevision,
	}}
	overpayment, err := service.PreviewAdjustment(ctx, request)
	if err != nil || len(overpayment.Changes) != 1 || len(overpayment.Changes[0].Review) != 1 ||
		overpayment.Changes[0].Review[0].After != "5.25" || overpayment.Changes[0].Resulting[0].Amount != "-5.25" {
		t.Fatalf("negative card debt target: %+v, %v", overpayment, err)
	}
	if _, err := service.CommitAdjustment(ctx, overpayment.PlanID); err != nil {
		t.Fatal(err)
	}
	session, err = service.Get(ctx, session.ID)
	if err != nil {
		t.Fatal(err)
	}
	quickConfirm := func(want string) {
		t.Helper()
		quick := check
		quick.Action, quick.ReferenceValue, quick.ReferenceComparable = "check_today", "", false
		quick.ExpectedRevision, quick.FinancialRevision = session.Revision, session.Accounts[0].FinancialRevision
		quick.Note = ""
		preview, err := service.Preview(ctx, quick)
		if err != nil {
			t.Fatal(err)
		}
		session, err = service.Commit(ctx, preview.PlanID)
		if err != nil {
			t.Fatal(err)
		}
		item := session.Accounts[0].Items[0]
		if item.Outcome != "confirmed" || item.Value != want {
			t.Fatalf("quick confirmation readback: %+v", item)
		}
	}
	quickConfirm("-5.25")
	check.ExpectedRevision, check.FinancialRevision = session.Revision, session.Accounts[0].FinancialRevision
	check.Note = ""
	matched, err := service.Preview(ctx, check)
	if err != nil || matched.Comparison == nil || *matched.Comparison != (CheckComparison{"-5.25", "-5.25", "0"}) {
		t.Fatalf("matched overpayment reference: %+v, %v", matched, err)
	}
	session, err = service.Commit(ctx, matched.PlanID)
	if err != nil {
		t.Fatal(err)
	}
	request.Link.ExpectedRevision, request.Link.FinancialRevision = session.Revision, session.Accounts[0].FinancialRevision
	request.Balance = "0"
	zero, err := service.PreviewAdjustment(ctx, request)
	if err != nil || len(zero.Changes) != 1 || len(zero.Changes[0].Review) != 1 {
		t.Fatalf("missing liability before/after/delta: %+v, %v", zero, err)
	}
	review := zero.Changes[0].Review[0]
	if review.Before != "5.25" || review.After != "0" || review.Delta != "-5.25" {
		t.Fatalf("wrong signed display projection before adapting to owed: %+v", review)
	}
	if _, err := service.CommitAdjustment(ctx, zero.PlanID); err != nil {
		t.Fatal(err)
	}
	session, err = service.Get(ctx, session.ID)
	if err != nil {
		t.Fatal(err)
	}
	row := session.Accounts[0].Items[0]
	if row.ID != "balance" || row.Value != "0" || row.Outcome != "pending" || !row.RecheckRequired ||
		len(row.Attempts) != 4 || row.Attempts[0].ReferenceValue != "100.1250" || row.Attempts[1].ReferenceValue != "-5.25" || row.Attempts[3].Value != "-5.25" {
		t.Fatalf("ledger correction altered or confirmed frozen owed evidence: %+v", row)
	}
	quickConfirm("0")
}
