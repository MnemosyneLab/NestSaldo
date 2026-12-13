package application

import (
	"context"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

func TestWealthReportAttributionSeparatesInvestmentReturn(t *testing.T) {
	day := analysisTestDay(t, "2026-08-02", domain.NewAccountID(), "200", map[domain.AttributionBucket]string{
		domain.BucketExternalFlow: "20", domain.BucketPriceChange: "20", domain.BucketFXImpact: "34",
		domain.BucketFXConversionSpread: "-3", domain.BucketFee: "-1",
	})
	amount := analysisSignedTestMoney(t, "51")
	a, b := decimal.RequireFromString("0.1"), decimal.RequireFromString("-0.1")
	returns := domain.PeriodAnalysisResult{ReturnAmount: &amount, DailyReturns: []domain.DailyReturn{
		{Status: domain.CompletenessOK, Rate: &a}, {Status: domain.CompletenessOK, Rate: &b},
		{Status: domain.CompletenessUnavailable}, {Status: domain.CompletenessUnavailable},
	}}
	returns.ReturnRate, returns.Coverage = aggregateDailyReturnRate(returns.DailyReturns)
	assets := domain.PeriodAnalysisResult{Query: analysisBaseQuery(domain.ValuationBase), Days: []domain.ComponentDay{day}}
	var out WealthReportAnalysis
	projectWealthReportAnalysis(&out, assets, returns, "USD")
	sum := decimal.Zero
	for _, driver := range out.Drivers {
		sum = sum.Add(decimal.RequireFromString(driver.Money.Amount))
	}
	if sum.String() != "70" || out.InvestmentReturn.Amount != "51" || out.Savings.Amount != "0" || out.ReturnRate == nil || *out.ReturnRate != "-0.01" || out.RatedDays != 2 || out.TotalDays != 4 {
		t.Fatalf("%+v", out)
	}

	returns.DailyReturns = append(returns.DailyReturns, domain.DailyReturn{Status: domain.CompletenessUnavailable})
	returns.ReturnRate, returns.Coverage = aggregateDailyReturnRate(returns.DailyReturns)
	assets.Days[0] = analysisTestDay(t, day.Date, day.Component.AccountID, "270", map[domain.AttributionBucket]string{domain.BucketIncome: "100", domain.BucketSpending: "-39.9", domain.BucketDividendInterest: "5"})
	out = WealthReportAnalysis{}
	projectWealthReportAnalysis(&out, assets, returns, "USD")
	if out.Income.Amount != "100" || out.Expenses.Amount != "39.9" || out.Savings.Amount != "60.1" || out.ReturnRate != nil || out.InvestmentReturn.Amount != "51" {
		t.Fatalf("%+v", out)
	}
}

func TestWealthReportExchangeEvidence(t *testing.T) {
	h := domain.NewHouseholdID()
	account := analysisAccount(h, "CNY", domain.TrackingHoldings, domain.RoleAsset)
	state := reviewChangeState(t, h, reviewAccountState(t, account, "0"))
	state.Cash[account.ID] = map[domain.CurrencyCode]domain.Money{"CNY": mustMoney(t, "54000", "CNY"), "SGD": mustMoney(t, "0", "SGD")}
	fee := mustMoney(t, "1", "CNY")
	a := reviewApplyChange(t, &state, domain.FXConversionInput{HouseholdID: h, AccountID: account.ID, Sold: mustMoney(t, "53000", "CNY"), Bought: mustMoney(t, "10000", "SGD"), Fee: &fee, EffectiveAt: time.Date(2026, 8, 1, 18, 0, 0, 0, time.UTC)})
	outside := a
	outside.EffectiveAt = a.EffectiveAt.AddDate(0, 0, -1)
	transfer := a
	transfer.Kind = domain.ActivityCashTransfer
	input := AnalysisInputs{Origin: analysisOrigin(t, h, "Asia/Singapore"), Activities: []domain.Activity{a, outside, transfer}}
	query := analysisBaseQuery(domain.ValuationBase)
	pairs, err := wealthReportExchanges(input, query, map[domain.AccountID]bool{account.ID: true})
	if err != nil || len(pairs) != 1 {
		t.Fatal(pairs, err)
	}
	pair := pairs[0]
	if pair.Date != "2026-08-02" || pair.ActivityID != a.ID.String() || pair.Sold.Amount != "53000" || pair.Bought.Currency != "SGD" || pair.Bought.Amount != "10000" || pair.Fee == nil || pair.Fee.Amount != "1" {
		t.Fatal(pair)
	}
	if pairs, err = wealthReportExchanges(input, query, nil); err != nil || len(pairs) > 0 {
		t.Fatal(pairs, err)
	}
}

func TestWealthReportHistoricalScopeMismatch(t *testing.T) {
	input := AnalysisInputs{Snapshots: []domain.DailyValuationSnapshot{analysisSnapshot("2026-08-02", analysisItem(t, domain.NewAccountID(), "CNY", "10", "10", nil, nil, "", ""))}}
	result, err := buildWealthReportAnalysis(context.Background(), input, analysisBaseQuery(domain.ValuationBase), WealthReportAmount{})
	if err != nil || result.Status != domain.CompletenessUnavailable || result.Income != nil || result.InvestmentReturn != nil {
		t.Fatal(result, err)
	}
}

func TestWealthReportSeparatesHouseholdGapFromComponentResiduals(t *testing.T) {
	day := analysisTestDay(t, "2026-08-02", domain.NewAccountID(), "200", map[domain.AttributionBucket]string{
		domain.BucketExternalFlow: "20", domain.BucketPriceChange: "20", domain.BucketFXImpact: "34", domain.BucketFee: "-1",
	})
	assets := domain.PeriodAnalysisResult{Query: analysisBaseQuery(domain.ValuationBase), Days: []domain.ComponentDay{day}}
	for _, tc := range []struct {
		delta WealthReportAmount
		gap   string
	}{
		{WealthReportAmount{Currency: "USD", Amount: "70", Status: "ok"}, "-3"},
		{WealthReportAmount{Currency: "USD", Amount: "73", Status: "ok"}, "0"},
		{WealthReportAmount{Currency: "USD", Amount: "70", Status: "partial"}, ""},
		{WealthReportAmount{Currency: "USD", Amount: "70", Status: "ok", Estimated: true}, ""},
	} {
		var out WealthReportAnalysis
		change := projectWealthReportAnalysis(&out, assets, domain.PeriodAnalysisResult{}, "USD")
		if err := out.reconcile(change, tc.delta); err != nil {
			t.Fatal(err)
		}
		if out.ResidualIssueCount != 0 || out.AttributedTotal == nil || out.AttributedTotal.Amount != "73" ||
			(tc.gap == "") != (out.AttributionGap == nil) || out.AttributionGap != nil && out.AttributionGap.Amount != tc.gap {
			t.Fatal(tc, out)
		}
	}
}
