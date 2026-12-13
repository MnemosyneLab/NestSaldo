package application

import (
	"reflect"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestWealthReportRecordedSavingsSummary(t *testing.T) {
	ctx := t.Context()
	s, _, owner, clock := overviewFixture(t)
	bank := overviewAccount(t, s, owner, "Cash", "bank_account", "asset", "balance", "CNY", "500")
	origin, err := s.CaptureSyntheticOrigin(ctx, "UTC")
	if err != nil {
		t.Fatal(err)
	}
	*clock = time.Date(2026, 10, 3, 12, 0, 0, 0, time.UTC)
	day := time.Date(2026, 9, 11, 12, 0, 0, 0, time.UTC)
	for _, command := range []any{
		domain.MoneyAddedInput{HouseholdID: origin.HouseholdID, AccountID: bank.Account.ID, Amount: mustMoney(t, "123.456", "CNY"), Reason: domain.ReasonIncome, EffectiveAt: day},
		domain.MoneyRemovedInput{HouseholdID: origin.HouseholdID, AccountID: bank.Account.ID, Amount: mustMoney(t, "30.864", "CNY"), Reason: domain.ReasonExpense, EffectiveAt: day.AddDate(0, 0, 1)},
	} {
		if _, err := s.RecordChange(ctx, command); err != nil {
			t.Fatal(err)
		}
	}
	r := publishFreshnessReport(t, s, freshnessSeptember, 1, "592.592")
	a := r.Analysis
	if a.SavingsRate == nil || *a.SavingsRate != "0.75" || a.Savings.Amount != "92.592" ||
		len(a.Summary) != 3 || a.Summary[0].Money.Amount != "92.592" || a.Summary[1].Key != "savings" ||
		a.Summary[2].Driver != "income" || a.Summary[2].Money.Amount != "123.456" {
		t.Fatalf("incorrect summary: %+v", a)
	}
	for _, view := range []WealthReportAnalysis{a, r.NativeAnalysis[0].Analysis} {
		if view.Activity == nil || len(view.Activity.Top) != 2 || len(view.Activity.Accounts) != 1 ||
			view.Activity.Accounts[0].Income.Amount != "123.456" || view.Activity.Accounts[0].Expenses.Amount != "30.864" ||
			view.Activity.Top[1].Money.Amount != "-30.864" || view.Activity.Top[0].AccountID != bank.Account.ID.String() {
			t.Fatalf("missing recorded cash flow evidence: %+v", view.Activity)
		}
	}
	older, err := s.ReadWealthReport(ctx, r.Period.ID, 1)
	if err != nil || !reflect.DeepEqual(older.Analysis, a) {
		t.Fatalf("read summary: %+v %v", older.Analysis, err)
	}
	if _, err := s.RecordChange(ctx, domain.ValueUpdateInput{HouseholdID: origin.HouseholdID, AccountID: bank.Account.ID, NewValue: mustMoney(t, "600", "CNY"), Reason: domain.ReasonReconciliation, EffectiveAt: day.AddDate(0, 0, 2)}); err != nil {
		t.Fatal(err)
	}
	changed := publishFreshnessReport(t, s, freshnessSeptember, 2, "600")
	if changed.Analysis.SavingsRate != nil || changed.Analysis.Savings.Amount != "92.592" {
		t.Fatal("a balance correction must suppress the ratio without losing recorded savings")
	}
}

func TestWealthReportSummaryLimits(t *testing.T) {
	amount := WealthReportAmount{Amount: "0", Currency: "CNY", Status: "ok"}
	point := WealthReportBalance{NetWorth: amount}
	series := WealthReportSeries{Opening: point, Closing: point, Change: point, Currency: "CNY"}
	a := WealthReportAnalysis{Status: domain.CompletenessOK, AttributionGap: &domain.MoneyView{Amount: "0", Currency: "CNY"},
		Drivers: []WealthReportDriver{{Key: "spending", Money: &domain.MoneyView{Amount: "-125.3456", Currency: "CNY"}}, {Key: "income", Money: &domain.MoneyView{Amount: "125.3456", Currency: "CNY"}}}}
	facts := wealthReportSummaryFacts(series, a, false)
	if len(facts) != 2 || facts[1].Driver != "spending" || facts[1].Money.Amount != "-125.3456" {
		t.Fatal(facts)
	}
	a.ResidualIssueCount = 2
	if facts = wealthReportSummaryFacts(series, a, false); len(facts) != 2 || facts[1].Key != "gap" {
		t.Fatal(facts)
	}
	series.Opening.NetWorth.Estimated = true
	if facts = wealthReportSummaryFacts(series, a, false); len(facts) != 1 || facts[0].Key != "incomplete" || facts[0].Money != nil {
		t.Fatal(facts)
	}
	if facts = wealthReportSummaryFacts(series, a, true); len(facts) != 2 || facts[0].Key != "incomplete" || facts[1].Key != "scope" {
		t.Fatal(facts)
	}
}
