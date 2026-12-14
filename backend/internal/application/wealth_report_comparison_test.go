package application

import (
	"errors"
	"reflect"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func requireWealthDifference(t *testing.T, diff WealthReportAmountComparison, status, amount string) {
	t.Helper()
	if diff.Status != status || (amount == "") != (diff.Delta == nil) || (diff.Delta != nil && *diff.Delta != amount) {
		t.Fatalf("got %+v, want %s difference %q", diff, status, amount)
	}
}

func TestWealthReportComparisonPinsBothVersions(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	s, _, owner, clock := overviewFixture(t)
	bank := overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "1000000")
	origin, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore")
	if err != nil {
		t.Fatal(err)
	}
	*clock = time.Date(2026, 10, 2, 6, 0, 0, 0, time.UTC)
	const id = "month/2026-09-01/2026-09-30/"
	generate := func(month time.Month, amount string) {
		t.Helper()
		_, err := s.RecordChange(ctx, domain.MoneyAddedInput{
			HouseholdID: origin.HouseholdID, AccountID: bank.Account.ID, Amount: mustMoney(t, amount, "CNY"),
			Reason: domain.ReasonIncome, EffectiveAt: time.Date(2026, month, 15, 7, 0, 0, 0, time.UTC),
		})
		if err != nil {
			t.Fatal(err)
		}
		if _, err := s.GenerateWealthReport(ctx, id, false); err != nil {
			t.Fatal(err)
		}
	}
	generate(time.September, "30000")
	generate(time.August, "10000")
	out, err := s.CompareWealthReports(ctx, id, 1, 0)
	if err != nil {
		t.Fatal(err)
	}
	if out.FromVersion != 1 || out.ToVersion != 2 || len(out.Currencies) != 1 || !reflect.DeepEqual(out.Household, out.Currencies[0]) {
		t.Fatalf("unexpected versions or native series %+v", out)
	}
	requireWealthDifference(t, out.Household.Opening, "comparable", "10000")
	requireWealthDifference(t, out.Household.Closing, "comparable", "10000")
	requireWealthDifference(t, out.Household.Change, "comparable", "0")
	if out.Household.FromGrowthRate == nil || *out.Household.FromGrowthRate != "0.03" ||
		out.Household.ToGrowthRate == nil || *out.Household.ToGrowthRate != "0.0297029702970297" {
		t.Fatal("a backfill can change growth while preserving the period change")
	}
	generate(time.September, "0.0001")
	pinned, err := s.CompareWealthReports(ctx, id, 1, 2)
	if err != nil || !reflect.DeepEqual(out, pinned) {
		t.Fatal("a later publication changed the pinned comparison", err)
	}
	latest, err := s.CompareWealthReports(ctx, id, 2, 0)
	if err != nil || latest.ToVersion != 3 {
		t.Fatal("expected the new latest version", err)
	}
	requireWealthDifference(t, latest.Household.Change, "comparable", "0.0001")
	for _, versions := range [][2]int{{0, 2}, {1, -1}, {1, 100}} {
		_, err := s.CompareWealthReports(ctx, id, versions[0], versions[1])
		var problem *domain.Error
		want := domain.ErrValidation
		if versions[1] == 100 {
			want = domain.ErrNotFound
		}
		if !errors.As(err, &problem) || problem.Code != want {
			t.Fatalf("versions %v: %v", versions, err)
		}
	}
}

func TestWealthReportComparisonCurrencyUnionAndFX(t *testing.T) {
	t.Parallel()
	id := domain.NewHouseholdID()
	cny := analysisAccount(id, "CNY", domain.TrackingBalance, domain.RoleAsset)
	sgd := analysisAccount(id, "SGD", domain.TrackingBalance, domain.RoleAsset)
	aud := analysisAccount(id, "AUD", domain.TrackingBalance, domain.RoleAsset)
	usd := analysisAccount(id, "USD", domain.TrackingBalance, domain.RoleAsset)
	input := wealthBalanceFixture(t, cny, sgd, aud, usd)
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-08-01", wealthItem(cny, "CNY", "100000", "100000"), wealthItem(sgd, "SGD", "50000", "270000")),
		wealthClose("2026-08-02", wealthItem(cny, "CNY", "105000", "105000"), wealthItem(sgd, "SGD", "51000", "265200"), wealthItem(aud, "AUD", "0", "0")),
	}
	before := WealthReportDetail{Version: 1, WealthReportContent: WealthReportContent{Policy: wealthReportPolicy, Balances: wealthBalances(t, input, "2026-08-02")}}
	input.Snapshots[1].Items[1].BaseAmountExact = "267750"
	input.Snapshots[1].Items[2] = wealthItem(usd, "USD", "0", "0")
	after := WealthReportDetail{Version: 2, WealthReportContent: WealthReportContent{Policy: wealthReportPolicy, Balances: wealthBalances(t, input, "2026-08-02")}}
	out, err := compareWealthReportVersions(before, after)
	if err != nil {
		t.Fatal(err)
	}
	requireWealthDifference(t, out.Household.Closing, "comparable", "2550")
	requireWealthDifference(t, out.Household.Change, "comparable", "2550")
	if len(out.Currencies) != 4 || out.Currencies[0].Currency != "CNY" || out.Currencies[1].Currency != "AUD" ||
		out.Currencies[2].Currency != "SGD" || out.Currencies[3].Currency != "USD" {
		t.Fatalf("wrong ordering %+v", out.Currencies)
	}
	requireWealthDifference(t, out.Currencies[1].Closing, "removed", "")
	requireWealthDifference(t, out.Currencies[2].Change, "comparable", "0")
	requireWealthDifference(t, out.Currencies[3].Closing, "added", "")
	if out.Currencies[1].Closing.After != nil || out.Currencies[3].Closing.Before != nil || out.Currencies[3].Closing.After.Amount != "0" {
		t.Fatal("a real zero must remain distinct from a missing series")
	}
}

func TestWealthReportComparisonQualityAndCompatibility(t *testing.T) {
	t.Parallel()
	cash := analysisAccount(domain.NewHouseholdID(), "SGD", domain.TrackingBalance, domain.RoleAsset)
	input := wealthBalanceFixture(t, cash)
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-08-01", wealthItem(cash, "SGD", "2", "")),
		wealthClose("2026-08-02", wealthItem(cash, "SGD", "3", "15")),
	}
	before := WealthReportDetail{Version: 1, WealthReportContent: WealthReportContent{Policy: wealthReportPolicy, Balances: wealthBalances(t, input, "2026-08-02")}}
	input.Snapshots[0] = wealthClose("2026-08-01", wealthItem(cash, "SGD", "2", "10"))
	after := WealthReportDetail{Version: 2, WealthReportContent: WealthReportContent{Policy: wealthReportPolicy, Balances: wealthBalances(t, input, "2026-08-02")}}
	compare := func(from, to WealthReportDetail) WealthReportComparison {
		t.Helper()
		out, err := compareWealthReportVersions(from, to)
		if err != nil {
			t.Fatal(err)
		}
		return out
	}
	out := compare(before, after)
	requireWealthDifference(t, out.Household.Opening, "resolved", "")
	requireWealthDifference(t, out.Household.Change, "resolved", "")
	requireWealthDifference(t, out.Currencies[0].Change, "comparable", "0")
	if out.Household.Opening.Before == nil || out.Household.Opening.Before.Amount != "" || out.Household.Opening.After.Amount != "10" {
		t.Fatal("unknown opening value converted to a synthetic zero")
	}
	requireWealthDifference(t, compare(after, before).Household.Change, "incomplete", "")
	after.Balances.Household.Closing.NetWorth.Estimated = true
	requireWealthDifference(t, compare(before, after).Household.Closing, "estimated", "")
	for _, revise := range []func(*WealthReportDetail){
		func(r *WealthReportDetail) { r.Timezone = "UTC" },
		func(r *WealthReportDetail) { r.Policy = "another-policy" },
		func(r *WealthReportDetail) { r.Period.From = "2026-08-02" },
	} {
		other := after
		revise(&other)
		changed := compare(before, other)
		requireWealthDifference(t, changed.Household.Opening, "incompatible", "")
		requireWealthDifference(t, changed.Currencies[0].Change, "incompatible", "")
	}
}

func TestWealthReportComparisonNeverSubtractsAcrossCurrencies(t *testing.T) {
	t.Parallel()
	cash := analysisAccount(domain.NewHouseholdID(), "SGD", domain.TrackingBalance, domain.RoleAsset)
	input := wealthBalanceFixture(t, cash)
	input.Snapshots = []domain.DailyValuationSnapshot{
		wealthClose("2026-08-01", wealthItem(cash, "SGD", "2", "10")),
		wealthClose("2026-08-02", wealthItem(cash, "SGD", "3", "15")),
	}
	before := WealthReportDetail{Version: 1, WealthReportContent: WealthReportContent{Policy: wealthReportPolicy, Balances: wealthBalances(t, input, "2026-08-02")}}
	after := before
	after.Version = 2
	after.Balances.Household = before.Balances.Currencies[0]
	out, err := compareWealthReportVersions(before, after)
	if err != nil {
		t.Fatal(err)
	}
	requireWealthDifference(t, out.Household.Closing, "incompatible", "")
	requireWealthDifference(t, out.Currencies[0].Closing, "comparable", "0")
	if out.Household.Closing.Before.Currency != "CNY" || out.Household.Closing.After.Currency != "SGD" {
		t.Fatal("the archived currency on each side must be preserved")
	}
	after.Balances.Household = before.Balances.Household
	after.Balances.Household.Opening.NetWorth.Amount = ""
	if _, err := compareWealthReportVersions(before, after); err == nil {
		t.Fatal("a malformed complete amount cannot be compared as zero")
	}
	after.Balances.Household = before.Balances.Household
	after.Balances.Currencies = append(after.Balances.Currencies, before.Balances.Currencies[0])
	if _, err := compareWealthReportVersions(before, after); err == nil {
		t.Fatal("duplicate currency series must not be silently overwritten")
	}
}

func TestWealthReportComparisonShowsReclassificationWithoutChangingBalance(t *testing.T) {
	t.Parallel()
	money := func(value string) *domain.MoneyView { return &domain.MoneyView{Currency: "CNY", Amount: value} }
	before := WealthReportAnalysis{Status: domain.CompletenessOK, AttributionGap: money("0"), Income: money("0"), Savings: money("0"),
		Expenses: money("0"), Drivers: []WealthReportDriver{{Key: "external_flow", Money: money("8000")}}}
	after := before
	after.Income, after.Savings = money("8000"), money("8000")
	after.Drivers = []WealthReportDriver{{Key: "income", Money: money("8000")}}
	rows, err := compareArchivedAnalysis(before, after, "CNY")
	if err != nil || len(rows) != 3 {
		t.Fatalf("changes: %+v, %v", rows, err)
	}
	for i, k := range []string{"income", "savings", "driver.external_flow"} {
		expected := "8000"
		if i == 2 {
			expected = "-8000"
		}
		if rows[i].Key != k || rows[i].Delta == nil || *rows[i].Delta != expected {
			t.Fatalf("%s: %+v", k, rows[i])
		}
	}
	after.Status = domain.CompletenessPartial
	rows, err = compareArchivedAnalysis(before, after, "CNY")
	if err != nil || len(rows) != 3 {
		t.Fatalf("partial changes: %+v, %v", rows, err)
	}
	for _, row := range rows {
		if row.Current != nil || row.Delta != nil {
			t.Fatalf("unverified value treated as zero: %+v", row)
		}
	}
}
