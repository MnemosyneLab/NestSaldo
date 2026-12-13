package application

import (
	"reflect"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestWealthReportPeriodComparisonsUseLedgerAndFreezeReferences(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, _, owner, now := overviewFixture(t)
	cny := overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "1000").Account
	sgd := overviewAccount(t, s, owner, "Foreign", "bank_account", "asset", "balance", "SGD", "100").Account
	if _, err := s.fixtureSetFXPreference(ctx, "SGD", "CNY", "manual"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore"); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2028, 2, 3, 10, 0, 0, 0, time.UTC)
	if _, err := s.AppendManualFXQuote(ctx, "SGD", "CNY", "5", "2026-12-01T12:00:00Z"); err != nil {
		t.Fatal(err)
	}
	record := func(date string, account domain.Account, amount string, reason domain.ActivityReason) {
		t.Helper()
		at, err := time.Parse(time.DateOnly, date)
		if err != nil {
			t.Fatal(err)
		}
		money := mustMoney(t, amount, account.DefaultCurrency.String())
		var command any = domain.MoneyAddedInput{HouseholdID: account.HouseholdID, AccountID: account.ID, Amount: money, Reason: reason, EffectiveAt: at}
		if reason == domain.ReasonExpense {
			command = domain.MoneyRemovedInput{HouseholdID: account.HouseholdID, AccountID: account.ID, Amount: money, Reason: reason, EffectiveAt: at}
		}
		if _, err := s.RecordChange(ctx, command); err != nil {
			t.Fatal(date, err)
		}
	}
	record("2027-01-02", cny, "50", domain.ReasonIncome)
	record("2027-01-03", sgd, "10", domain.ReasonIncome)
	record("2027-07-02", cny, "300", domain.ReasonIncome)
	record("2027-07-03", cny, "30", domain.ReasonInterest)
	record("2027-07-04", cny, "60", domain.ReasonExpense)
	record("2027-12-02", cny, "60", domain.ReasonIncome)
	record("2027-12-03", sgd, "12", domain.ReasonIncome)
	record("2027-12-04", cny, "6", domain.ReasonInterest)
	record("2027-12-05", cny, "12", domain.ReasonExpense)
	record("2028-01-02", cny, "120", domain.ReasonIncome)
	record("2028-01-03", sgd, "24", domain.ReasonIncome)
	record("2028-01-04", cny, "12", domain.ReasonInterest)
	record("2028-01-05", cny, "24", domain.ReasonExpense)
	comparison := func(r WealthReportDetail, kind, month string) WealthReportPeriodComparison {
		t.Helper()
		for _, c := range r.PeriodComparisons {
			if c.Kind == kind && c.Comparable && c.From == month+"-01" && c.To == month+"-31" {
				return c
			}
		}
		t.Fatalf("missing comparable %s for %s", kind, month)
		return WealthReportPeriodComparison{}
	}
	check := func(rows []WealthReportComparisonMetric, key, current, reference, delta string) *string {
		t.Helper()
		for _, m := range rows {
			if m.Key == key && m.Current != nil && *m.Current == current && m.Reference != nil && *m.Reference == reference && m.Delta != nil && *m.Delta == delta {
				return m.Rate
			}
		}
		t.Fatalf("want %s current %s reference %s delta %s", key, current, reference, delta)
		return nil
	}
	const id = "month/2028-01-01/2028-01-31/"
	first := publishFreshnessReport(t, s, id, 1, "2212")
	prev := comparison(first, "previous", "2027-12")
	check(prev.Household, "netWorth", "2212", "1984", "228")
	if rate := check(prev.Household, "change", "228", "114", "114"); rate == nil || *rate != "1" {
		t.Fatal("expected 100% growth over December")
	}
	check(prev.Household, "income", "240", "120", "120")
	check(prev.Household, "expenses", "24", "12", "12")
	check(prev.Household, "savings", "216", "108", "108")
	if check(prev.Household, "savingsRate", "0.9", "0.9", "0") != nil {
		t.Fatal("a rate difference must not itself have a growth rate")
	}
	check(prev.Household, "investmentReturn", "12", "6", "6")
	year := comparison(first, "yearAgo", "2027-01")
	check(year.Household, "change", "228", "100", "128")
	if len(year.Currencies) != 2 || year.Currencies[0].Currency != "CNY" || year.Currencies[1].Currency != "SGD" {
		t.Fatalf("unexpected native comparisons %+v", year.Currencies)
	}
	check(year.Currencies[0].Metrics, "change", "108", "50", "58")
	check(year.Currencies[1].Metrics, "change", "24", "10", "14")

	// July and December were the only active months in the six-month mean.
	h := first.MonthlyHistory
	if h == nil || len(h.Months) != 12 || h.Months[0].From != "2027-01-01" || h.Months[11].To != "2027-12-31" {
		t.Fatalf("expected the 12 months before January %+v", h)
	}
	if h.AverageChange == nil || h.AverageChange.Currency != "CNY" || h.AverageChange.Amount != "64" || h.AverageSavings == nil || h.AverageSavings.Amount != "58" ||
		h.AverageInvestmentReturn == nil || h.AverageInvestmentReturn.Amount != "6" {
		t.Fatalf("wrong six-month averages %+v", h)
	}
	list, err := s.ListWealthReports(ctx, "monday")
	if err != nil {
		t.Fatal(err)
	}
	for _, row := range list.Rows {
		if row.Version > 0 && row.Period.ID != id {
			t.Fatal("comparison implicitly published another report", row.Period.ID)
		}
	}

	// The two backfills cancel before the current period. Only the archived
	// historical comparisons need to change, even though January still ends at 2212.
	record("2027-01-20", cny, "50", domain.ReasonIncome)
	record("2027-02-20", cny, "50", domain.ReasonExpense)
	next := publishFreshnessReport(t, s, id, 2, "2212")
	check(comparison(next, "yearAgo", "2027-01").Household, "change", "228", "150", "78")
	frozen, err := s.ReadWealthReport(ctx, id, 1)
	if err != nil || !reflect.DeepEqual(frozen.PeriodComparisons, first.PeriodComparisons) || !reflect.DeepEqual(frozen.MonthlyHistory, first.MonthlyHistory) {
		t.Fatal("backfill rewrote the archived reference period", err)
	}
}
