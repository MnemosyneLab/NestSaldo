package application

import (
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

func TestWealthReportOlderPolicyAndBalanceComparison(t *testing.T) {
	for _, policy := range []string{"household-closed-days/2", "household-closed-days/3", "household-closed-days/4", "household-closed-days/5", "household-closed-days/6"} {
		t.Run(policy, func(t *testing.T) { checkWealthReportUpgrade(t, policy) })
	}
}

func checkWealthReportUpgrade(t *testing.T, prior string) {
	ctx := t.Context()
	s, _, owner, now := overviewFixture(t)
	overviewAccount(t, s, owner, "Synthetic", "bank_account", "asset", "balance", "CNY", "200")
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 10, 2, 0, 0, 0, 0, time.UTC)
	c, err := s.reportCalendar(ctx)
	if err != nil {
		t.Fatal(err)
	}
	p, err := c.resolve(freshnessSeptember)
	if err != nil {
		t.Fatal(err)
	}
	input, err := s.analysisService().loadInputs(ctx, p.query())
	if err != nil {
		t.Fatal(err)
	}
	b, err := buildWealthReportBalances(ctx, input, p.query())
	if err != nil {
		t.Fatal(err)
	}
	archive, err := s.reportArchive()
	if err != nil {
		t.Fatal(err)
	}
	source, err := archive.WealthReportSource(ctx)
	if err != nil {
		t.Fatal(err)
	}
	encode := func(v any) []byte {
		raw, err := jsoncodec.Marshal(v)
		if err != nil {
			t.Fatal(err)
		}
		return raw
	}
	old := WealthReportContent{Policy: prior, Period: p, HouseholdName: input.Portfolio.Household.Name, Timezone: c.Timezone, Balances: b}
	if prior == "household-closed-days/6" {
		old.Analysis.ReturnStatus = domain.CompletenessOK
		old.Analysis.InvestmentReturn = &domain.MoneyView{Amount: "0.0066", Currency: "CNY"}
	}
	_, err = archive.PublishWealthReport(ctx, domain.WealthReportCandidate{Source: source, Key: p.ID, GeneratedAt: *now,
		Summary: encode(wealthReportSummary{Policy: prior, Closing: b.Household.Closing.NetWorth, Change: b.Household.Change.NetWorth}),
		Content: encode(old)})
	if err != nil {
		t.Fatal(err)
	}
	requireReportFreshness(t, s, wantReportFreshness{p.ID, "", "policy"})
	r := publishFreshnessReport(t, s, p.ID, 2, "200")
	if r.Highlights == nil || len(r.Analysis.Summary) == 0 || len(r.NativeAnalysis) != 1 || len(r.Allocations) != 2 {
		t.Fatal("new facts missing")
	}
	if next := publishFreshnessReport(t, s, p.ID, 2, "200"); next.Changed {
		t.Fatal("unchanged upgrade added a version")
	}
	original, err := s.ReadWealthReport(ctx, p.ID, 1)
	if err != nil || original.Highlights != nil || original.Allocations != nil || original.Policy != prior || len(original.Analysis.Summary) > 0 || original.StaleReason != "history" {
		t.Fatal("prior report content changed", err)
	}
	if old.Analysis.InvestmentReturn != nil && (original.Analysis.InvestmentReturn == nil || *original.Analysis.InvestmentReturn != *old.Analysis.InvestmentReturn) {
		t.Fatal("prior return was rewritten")
	}
	diff, err := s.CompareWealthReports(ctx, p.ID, 1, 2)
	if err != nil {
		t.Fatal(err)
	}
	requireWealthDifference(t, diff.Household.Closing, "comparable", "0")
	requireWealthDifference(t, diff.Currencies[0].Change, "comparable", "0")
	if len(diff.Household.AnalysisChanges) != 0 {
		t.Fatalf("compared different analysis policies: %+v", diff.Household.AnalysisChanges)
	}
}

func TestWealthReportRetainsPriceChangeAcrossInternalTransfer(t *testing.T) {
	t.Parallel()
	f := newAccountingGainFixture(t, "1", "100")
	f.now = f.now.AddDate(0, 0, 1)
	f.transfer(t, 0, 1, "1", f.now)
	f.now = f.now.Add(time.Hour)
	if _, err := f.service.AppendManualInstrumentQuote(t.Context(), f.instrument.ID, "110", "", false); err != nil {
		t.Fatal(err)
	}
	f.now = time.Date(2026, 10, 1, 12, 0, 0, 0, time.UTC)
	report := publishFreshnessReport(t, f.service, freshnessSeptember, 1, "3000000110")
	saved, err := f.service.ReadWealthReport(t.Context(), report.Period.ID, report.Version)
	if err != nil {
		t.Fatal(err)
	}
	for _, a := range []WealthReportAnalysis{report.Analysis, saved.Analysis} {
		if a.InvestmentReturn == nil || a.InvestmentReturn.Amount != "10" || a.InvestmentReturn.Currency != "CNY" ||
			a.AttributedTotal == nil || a.AttributedTotal.Amount != "10" || a.AttributionGap == nil || a.AttributionGap.Amount != "0" {
			t.Fatalf("internal transfer lost the household gain: %+v", a)
		}
	}
}
