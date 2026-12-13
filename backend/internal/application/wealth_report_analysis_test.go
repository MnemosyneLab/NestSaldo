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
	scope := reportAccountHistory(nil).analysisScope(input, WealthReportPeriod{}, time.UTC)
	result, err := buildWealthReportAnalysis(context.Background(), input, analysisBaseQuery(domain.ValuationBase), WealthReportAmount{}, scope)
	if err != nil || !scope.mismatch["CNY"] || result.Status != domain.CompletenessUnavailable || result.Income != nil || result.InvestmentReturn != nil {
		t.Fatal(result, err)
	}
}

func TestWealthReportCashFlowsAcrossIntradayScopeChanges(t *testing.T) {
	for _, scenario := range []string{"archive", "include", "unchanged"} {
		t.Run(scenario, func(t *testing.T) {
			t.Parallel()
			ctx := t.Context()
			s, _, owner, now := overviewFixture(t)
			bank := overviewAccount(t, s, owner, "Bank", "bank_account", "asset", "balance", "CNY", "1000").Account
			foreign := overviewAccount(t, s, owner, "Foreign", "bank_account", "asset", "balance", "SGD", "200").Account
			if _, err := s.fixtureSetFXPreference(ctx, "SGD", "CNY", "manual"); err != nil {
				t.Fatal(err)
			}
			origin, err := s.CaptureSyntheticOrigin(ctx, "Asia/Singapore")
			if err != nil {
				t.Fatal(err)
			}
			if _, err := s.AppendManualFXQuote(ctx, "SGD", "CNY", "5", now.Format(time.RFC3339)); err != nil {
				t.Fatal(err)
			}
			*now = now.AddDate(0, 0, 1)
			wallet, err := s.CreateAccount(ctx, AccountInput{Name: "Wallet", AccountType: "bank_account",
				BalanceSheetRole: "asset", TrackingMode: "balance", DefaultCurrency: "CNY", InitialAmount: "0",
				IncludeInNetWorth: scenario != "include", IncludeInNetWorthSet: true, OwnerIDs: []domain.MemberID{owner}})
			if err != nil {
				t.Fatal(err)
			}
			for _, account := range []domain.Account{bank, wallet.Account, foreign} {
				*now = now.Add(time.Minute)
				if _, err := s.RecordChange(ctx, domain.MoneyAddedInput{HouseholdID: origin.HouseholdID, AccountID: account.ID,
					Amount: mustMoney(t, "100", account.DefaultCurrency.String()), Reason: domain.ReasonIncome, EffectiveAt: *now}); err != nil {
					t.Fatal(err)
				}
			}
			// The wallet's activity cancels exactly. A net-worth check alone
			// cannot tell whether its income and expense were in scope.
			*now = now.Add(time.Minute)
			if _, err := s.RecordChange(ctx, domain.MoneyRemovedInput{HouseholdID: origin.HouseholdID, AccountID: wallet.Account.ID,
				Amount: mustMoney(t, "100", "CNY"), Reason: domain.ReasonExpense, EffectiveAt: *now}); err != nil {
				t.Fatal(err)
			}
			*now = now.Add(time.Minute)
			switch scenario {
			case "archive":
				err = s.ArchiveAccount(ctx, wallet.Account.ID, true)
			case "include":
				_, err = s.UpdateAccount(ctx, wallet.Account.ID, AccountInput{IncludeInNetWorth: true, IncludeInNetWorthSet: true})
			}
			if err != nil {
				t.Fatal(err)
			}
			*now = now.AddDate(0, 0, 1)
			preview, err := s.GenerateWealthReport(ctx, "month/2026-08-01/2026-08-31/", true)
			if err != nil || len(preview.NativeAnalysis) != 2 || preview.Balances.Household.Change.NetWorth.Amount != "600" {
				t.Fatal("lost verified balance", preview.Balances.Household.Change, err)
			}
			cny, sgd := preview.NativeAnalysis[0].Analysis, preview.NativeAnalysis[1].Analysis
			if sgd.Status != domain.CompletenessOK || sgd.Income == nil || sgd.Income.Amount != "100" ||
				sgd.SavingsRate == nil || *sgd.SavingsRate != "1" {
				t.Fatal("unaffected currency lost its cash flows", sgd)
			}
			if scenario == "unchanged" {
				if cny.Income == nil || cny.Income.Amount != "200" || cny.Expenses == nil || cny.Expenses.Amount != "100" ||
					cny.SavingsRate == nil || *cny.SavingsRate != "0.5" {
					t.Fatal("zero closing balance hid recorded activity", cny)
				}
				return
			}
			for _, a := range []WealthReportAnalysis{preview.Analysis, cny} {
				if a.Status != domain.CompletenessUnavailable || a.ReturnStatus != domain.CompletenessUnavailable ||
					a.Income != nil || a.Expenses != nil || a.Savings != nil || a.SavingsRate != nil || a.InvestmentReturn != nil ||
					len(a.Summary) != 2 || a.Summary[0].Key != "change" || a.Summary[1].Key != "scope" {
					t.Fatal("unsupported scope published verified figures", a)
				}
			}
			// An inactive month still needs the account history for its
			// earlier reference. The reference must not taint the new period.
			*now = time.Date(2026, 10, 2, 12, 0, 0, 0, time.UTC)
			next, err := s.GenerateWealthReport(ctx, "month/2026-09-01/2026-09-30/", false)
			if err != nil || next.Analysis.Status != domain.CompletenessOK || len(next.PeriodComparisons) != 1 ||
				next.MonthlyHistory == nil || len(next.MonthlyHistory.Months) != 1 || next.MonthlyHistory.Months[0].Savings != nil {
				t.Fatal("wrong monthly scope", next.Analysis, next.MonthlyHistory, err)
			}
			comparison := next.PeriodComparisons[0]
			if len(comparison.Currencies) != 2 {
				t.Fatal("missing currency comparison", comparison)
			}
			for _, rows := range [][]WealthReportComparisonMetric{comparison.Household, comparison.Currencies[0].Metrics} {
				for _, metric := range rows {
					if metric.Key != "netWorth" && metric.Key != "change" && (metric.Reference != nil || metric.Delta != nil || metric.Rate != nil) {
						t.Fatal("unreliable reference produced a comparison", metric)
					}
				}
			}
		})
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
