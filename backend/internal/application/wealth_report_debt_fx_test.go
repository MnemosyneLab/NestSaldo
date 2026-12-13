package application

import (
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestWealthReportDebtInverseFXRoundsAtEachReportingBoundary(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, _, owner, now := overviewFixture(t)
	cash := overviewAccount(t, s, owner, "Cash", "bank_account", "asset", "balance", "SGD", "1000").Account
	loans := []domain.Account{
		overviewAccount(t, s, owner, "Loan A", "loan", "liability", "balance", "SGD", "500").Account,
		overviewAccount(t, s, owner, "Loan B", "loan", "liability", "balance", "SGD", "500").Account,
	}
	if _, err := s.fixtureSetFXPreference(ctx, "SGD", "CNY", "manual"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore"); err != nil {
		t.Fatal(err)
	}
	*now = now.AddDate(0, 0, 1)
	if _, err := s.AppendManualFXQuote(ctx, "CNY", "SGD", "6", "2026-08-01T12:00:00Z"); err != nil {
		t.Fatal(err)
	}
	fee := mustMoney(t, "0.0003", "SGD")
	for _, loan := range loans {
		for range 3 {
			if _, err := s.RecordChange(ctx, domain.DebtPaymentInput{
				HouseholdID: loan.HouseholdID, DebtAccountID: loan.ID, CashAccountID: cash.ID,
				Principal: mustMoney(t, "60.0001", "SGD"), InterestOrFee: &fee, EffectiveAt: *now,
			}); err != nil {
				t.Fatal(err)
			}
			*now = now.Add(time.Minute)
		}
		*now = now.AddDate(0, 0, 1)
	}
	// Three inverse conversions are exactly 30.00005, a half-even tie.
	// The charges independently tie at 0.00015 and round upwards.
	day := captureDebtReport(t, s, "2026-08-02", "2026-08-02")
	requireWealthAmount(t, day[0].PrincipalPaid, "CNY", "30", "ok", false)
	requireWealthAmount(t, day[0].InterestAndFees, "CNY", "0.0002", "ok", false)
	both := captureDebtReport(t, s, "2026-08-02", "2026-08-03")
	if len(both) != 2 || len(both[0].Accounts) != 2 {
		t.Fatal(both)
	}
	for _, account := range both[0].Accounts {
		requireWealthAmount(t, account.PrincipalPaid, "CNY", "30", "ok", false)
		requireWealthAmount(t, account.InterestAndFees, "CNY", "0.0002", "ok", false)
		requireWealthAmount(t, account.Events[0].Amount, "CNY", "10", "ok", false)
	}
	// Neither rounded events nor rounded account subtotals are additive.
	requireWealthAmount(t, both[0].PrincipalPaid, "CNY", "60.0001", "ok", false)
	requireWealthAmount(t, both[0].InterestAndFees, "CNY", "0.0003", "ok", false)
	requireWealthAmount(t, both[1].PrincipalPaid, "SGD", "360.0006", "ok", false)
	requireWealthAmount(t, both[1].InterestAndFees, "SGD", "0.0018", "ok", false)
}
