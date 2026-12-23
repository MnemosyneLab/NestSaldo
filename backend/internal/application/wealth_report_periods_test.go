package application

import (
	"reflect"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestWealthReportReferenceCalendar(t *testing.T) {
	c := testReportCalendar(t, "America/New_York", "2022-06-15T16:00:00Z", "2024-03-31T17:00:00Z")
	for _, tc := range []struct {
		id                string
		days              int
		before, priorYear string
		short             bool
		months            int
	}{
		{"week/2024-03-24/2024-03-30/sunday", 7, "2024-03-23", "", false, 0},
		{"week/2024-03-25/2024-03-31/monday", 6, "2024-03-23", "", false, 0},
		{"month/2024-03-01/2024-03-31/", 30, "2024-02-29", "2023-03-30", true, 12},
		{"month/2024-02-01/2024-02-29/", 29, "2024-01-31", "2023-02-28", false, 12},
		{"month/2022-07-01/2022-07-31/", 31, "", "", false, 0},
		{"month/2022-08-01/2022-08-31/", 31, "2022-07-31", "", false, 1},
		{"quarter/2024-01-01/2024-03-31/", 90, "2023-12-29", "2023-03-31", false, 0},
		{"year/2024-01-01/2024-12-31/", 90, "2023-03-31", "", false, 0},
	} {
		p, err := c.resolve(tc.id)
		if err != nil {
			t.Fatal(err)
		}
		refs, months, err := c.references(p, tc.days)
		if err != nil || len(months) != tc.months {
			t.Fatalf("%s: %d months: %v", tc.id, len(months), err)
		}
		count := 0
		for i, want := range []string{tc.before, tc.priorYear} {
			if want == "" {
				continue
			}
			count++
			if len(refs) <= i || refs[i].period.To != want || refs[i].period.WeekStart != p.WeekStart || refs[i].comparable == (i == 0 && tc.short) {
				t.Fatalf("%s: %+v want reference ending %s", tc.id, refs, want)
			}
		}
		if len(refs) != count {
			t.Fatalf("%s extra comparison: %+v", tc.id, refs)
		}
	}
}

func TestWealthReportMetricComparisonGuards(t *testing.T) {
	a := reportMetrics{"netWorth": "0", "change": "123.4567", "income": "1", "savingsRate": "0.8", "returnRate": "-0.05"}
	b := reportMetrics{"netWorth": "-1", "change": "0", "savingsRate": "0.75", "returnRate": "0.1"}
	rows, err := comparePeriodMetrics(a, b, true)
	if err != nil || len(rows) != 5 {
		t.Fatal(rows, err)
	}
	for i, want := range []string{"1", "123.4567", "", "0.05", "-0.15"} {
		row := rows[i]
		if row.Rate != nil || (want == "" && (row.Delta != nil || row.Reference != nil)) || (want != "" && (row.Delta == nil || *row.Delta != want)) {
			t.Fatalf("unexpected %s: %+v", row.Key, row)
		}
	}
	rows, err = comparePeriodMetrics(a, b, false)
	if err != nil {
		t.Fatal(err)
	}
	for _, row := range rows {
		if row.Delta != nil || row.Rate != nil {
			t.Fatal("shorter preview produced a difference", row)
		}
	}
	h := WealthReportMonthlyHistory{}
	for i := 0; i < 6; i++ {
		h.Months = append(h.Months, WealthReportMonth{Change: &domain.MoneyView{Currency: "CNY", Amount: "0.0001"}, Savings: &domain.MoneyView{Currency: "CNY", Amount: "0"}})
	}
	h.Months[2].Savings = nil
	if err := h.averages(); err != nil || h.AverageSavings != nil || h.AverageInvestmentReturn != nil || h.AverageChange == nil || h.AverageChange.Amount != "0.0001" {
		t.Fatal(h, err)
	}
}

func TestWealthReportLightweightMonthlyHistoryMatchesFull(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, _, owner, now := overviewFixture(t)
	cny := overviewAccount(t, s, owner, "CNY Bank", "bank_account", "asset", "balance", "CNY", "1000").Account
	usd := overviewAccount(t, s, owner, "USD Bank", "bank_account", "asset", "balance", "USD", "100").Account
	if _, err := s.fixtureSetFXPreference(ctx, "USD", "CNY", "manual"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.AppendManualFXQuote(ctx, "USD", "CNY", "7", "2026-08-01T00:00:00Z"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 8, 5, 10, 0, 0, 0, time.UTC)
	if _, err := s.RecordChange(ctx, domain.MoneyAddedInput{
		HouseholdID: cny.HouseholdID, AccountID: cny.ID, Amount: mustMoney(t, "250", "CNY"),
		Reason: domain.ReasonIncome, EffectiveAt: *now,
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.RecordChange(ctx, domain.MoneyRemovedInput{
		HouseholdID: usd.HouseholdID, AccountID: usd.ID, Amount: mustMoney(t, "10", "USD"),
		Reason: domain.ReasonExpense, EffectiveAt: *now,
	}); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 9, 2, 0, 0, 0, 0, time.UTC)
	p := WealthReportPeriod{Kind: "month", From: "2026-08-01", To: "2026-08-31", OpeningDate: "2026-07-31"}
	input, err := s.analysisService().loadInputs(ctx, p.query())
	if err != nil {
		t.Fatal(err)
	}
	loc, err := time.LoadLocation("UTC")
	if err != nil {
		t.Fatal(err)
	}
	evidence := reportDisplayEvidence(input, loc)
	history, err := s.reportAccountHistory(ctx, input)
	if err != nil {
		t.Fatal(err)
	}
	scope := history.analysisScope(input, p, loc)
	full, err := referenceValues(ctx, input, p, true, scope, &evidence, loc)
	if err != nil {
		t.Fatal(err)
	}
	light, err := referenceValues(ctx, input, p, false, scope, &evidence, loc)
	if err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{"change", "savings", "investmentReturn"} {
		if light.household[key] != full.household[key] {
			t.Fatalf("metric %s mismatch: light=%q full=%q", key, light.household[key], full.household[key])
		}
	}
	if len(light.currencies) != 0 {
		t.Fatalf("lightweight mode should skip native currencies, got %+v", light.currencies)
	}
	// Verify householdOnly balances also skip Sources and Currencies while matching Household.
	bLight, err := projectWealthReportBalancesWithOptions(ctx, input, p.query(), wealthBalanceOptions{evidence: &evidence, householdOnly: true})
	if err != nil {
		t.Fatal(err)
	}
	bFull, err := projectWealthReportBalancesWithOptions(ctx, input, p.query(), wealthBalanceOptions{evidence: &evidence})
	if err != nil {
		t.Fatal(err)
	}
	if len(bLight.Sources) != 0 || len(bLight.Currencies) != 0 || !reflect.DeepEqual(bLight.Household, bFull.Household) {
		t.Fatalf("householdOnly balances diverged: sources=%d currencies=%d", len(bLight.Sources), len(bLight.Currencies))
	}
}
