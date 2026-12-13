package application

import (
	"reflect"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestWealthReportTransactionsBeforeSameDayArchive(t *testing.T) {
	ctx := t.Context()
	s, _, owner, now := overviewFixture(t)
	bank := overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "1000").Account
	wallet := overviewAccount(t, s, owner, "Wallet", "bank_account", "asset", "balance", "CNY", "60").Account
	loan := overviewAccount(t, s, owner, "Loan", "loan", "liability", "balance", "CNY", "100").Account
	origin, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore")
	if err != nil {
		t.Fatal(err)
	}
	*now = now.AddDate(0, 0, 1)
	fee := mustMoney(t, "3", "CNY")
	pay, err := s.RecordChange(ctx, domain.DebtPaymentInput{HouseholdID: origin.HouseholdID, DebtAccountID: loan.ID, CashAccountID: bank.ID, Principal: mustMoney(t, "100", "CNY"), InterestOrFee: &fee, EffectiveAt: *now})
	if err != nil {
		t.Fatal(err)
	}
	*now = now.Add(time.Minute)
	amount := mustMoney(t, "60", "CNY")
	move, err := s.RecordChange(ctx, domain.CashTransferInput{HouseholdID: origin.HouseholdID, FromAccountID: wallet.ID, ToAccountID: bank.ID, Sent: amount, Received: amount, EffectiveAt: *now})
	if err != nil {
		t.Fatal(err)
	}
	for _, id := range []domain.AccountID{loan.ID, wallet.ID} {
		*now = now.Add(time.Minute)
		if err := s.ArchiveAccount(ctx, id, true); err != nil {
			t.Fatal(err)
		}
	}
	*now = now.AddDate(0, 1, 0)
	result, err := s.GenerateWealthReport(ctx, "month/2026-08-01/2026-08-31/", false)
	if err != nil {
		t.Fatal(err)
	}
	if len(result.Debt) != 2 || result.Events == nil || len(result.Events.Household) != 1 || result.Events.Household[0].ActivityID != move.Activity.ID.String() {
		t.Fatal("same-day archive hid an earlier transfer or debt", result.Events, result.Debt)
	}
	for _, scope := range result.Debt {
		if len(scope.Accounts) != 1 || scope.PrincipalPaid.Amount != "100" || scope.InterestAndFees.Amount != "3" ||
			scope.Accounts[0].Closing.Amount != "0" || len(scope.Accounts[0].Events) != 2 ||
			scope.Accounts[0].Events[0].ActivityID != pay.Activity.ID.String() {
			t.Fatal("missing repayment immediately before archive", scope)
		}
	}
	// Unarchiving later cannot change this month's transaction scope.
	*now = now.Add(time.Hour)
	for _, id := range []domain.AccountID{loan.ID, wallet.ID} {
		if err := s.ArchiveAccount(ctx, id, false); err != nil {
			t.Fatal(err)
		}
	}
	again, err := s.GenerateWealthReport(ctx, result.Period.ID, false)
	if err != nil || !reflect.DeepEqual(again.Events, result.Events) || !reflect.DeepEqual(again.Debt, result.Debt) {
		t.Fatal("later account state changed old transactions", err, again.Version)
	}
	original, err := s.ReadWealthReport(ctx, result.Period.ID, 1)
	if err != nil || !reflect.DeepEqual(original.WealthReportContent, result.WealthReportContent) {
		t.Fatal("later account state changed the archived report", err)
	}
}

func TestWealthReportAccountScopeAtTransactionTime(t *testing.T) {
	start := time.Date(2026, 9, 14, 5, 0, 0, 0, time.UTC)
	a := analysisAccount(domain.NewHouseholdID(), "CNY", domain.TrackingBalance, domain.RoleAsset)
	a.CreatedAt = start
	history := reportAccountHistory{a.ID: {changes: []domain.AccountStateObservation{
		{AccountID: a.ID, EffectiveAt: start, IncludeInNetWorth: true},
		{AccountID: a.ID, EffectiveAt: start.Add(time.Hour), IncludeInNetWorth: false},
		{AccountID: a.ID, EffectiveAt: start.Add(2 * time.Hour), IncludeInNetWorth: true},
	}}}
	if !history.includes(a, start.Add(-time.Hour), false) || history.includes(a, start.Add(time.Hour), true) || !history.includes(a, start.Add(2*time.Hour), false) {
		t.Fatal("backdating, exclusion or readmission ignored")
	}
}
