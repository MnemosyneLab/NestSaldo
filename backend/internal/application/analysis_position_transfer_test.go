package application

import (
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

func TestAnalysisPositionTransferPreservesMarketReturn(t *testing.T) {
	for _, tc := range []struct {
		name, currency, opening string
		price, fx, capital      int64
	}{
		{"hold", "CNY", "1", 10, 0, 100},
		{"half", "CNY", "1", 10, 0, 100},
		{"full", "CNY", "1", 10, 0, 100},
		{"split", "CNY", "1", 10, 0, 100},
		{"forward", "CNY", "1", 10, 0, 100},
		{"undo", "CNY", "1", 10, 0, 100},
		{"buy then transfer", "CNY", "0", 20, 0, 90},
		{"transfer then sell", "CNY", "1", 10, 0, 45},
		{"half", "USD", "1", 60, 110, 600},
		{"full", "USD", "1", 60, 110, 600},
		{"forward", "USD", "1", 60, 110, 600},
		{"undo", "USD", "1", 60, 110, 600},
		{"buy then transfer", "USD", "0", 120, 110, 540},
		{"transfer then sell", "USD", "1", 60, 0, 270},
		{"sell half", "USD", "1", 90, 55, 420},
		{"transfer and sell half", "USD", "1", 90, 55, 420},
	} {
		t.Run(tc.currency+"/"+tc.name, func(t *testing.T) {
			t.Parallel()
			f := newAccountingGainFixtureCurrency(t, tc.opening, "100", tc.currency)
			f.now = f.now.Add(22 * time.Hour) // 11:00 UTC on the first full day.
			trade := func(account int, side domain.TradeSide, quantity, gross string) {
				t.Helper()
				_, err := f.service.RecordChange(t.Context(), domain.TradeInput{
					HouseholdID: f.boot.Household.ID, Side: side, EffectiveAt: f.now,
					SettlementAccountID: f.accounts[account].Account.ID, HoldingID: f.holdings[account].ID,
					InstrumentID: f.instrument.ID, Quantity: mustQuantity(t, quantity), Gross: mustMoney(t, gross, tc.currency),
				})
				if err != nil {
					t.Fatal(err)
				}
			}
			switch tc.name {
			case "hold":
			case "half":
				f.transfer(t, 0, 1, "0.5", f.now)
			case "split":
				f.transfer(t, 0, 1, "0.25", f.now)
				f.now = f.now.Add(time.Hour)
				f.transfer(t, 0, 2, "0.75", f.now)
			case "buy then transfer":
				trade(0, domain.TradeBuy, "1", "90")
				f.now = f.now.Add(time.Hour)
				f.transfer(t, 0, 1, "1", f.now)
			case "sell half", "transfer and sell half":
				account := 0
				if tc.name == "transfer and sell half" {
					f.transfer(t, 0, 1, "0.5", f.now)
					account = 1
				}
				f.now = f.now.Add(time.Hour)
				trade(account, domain.TradeSell, "0.5", "60")
			default:
				transfer := f.transfer(t, 0, 1, "1", f.now)
				f.now = f.now.Add(time.Hour)
				switch tc.name {
				case "forward":
					f.transfer(t, 1, 2, "1", f.now)
				case "undo":
					if _, err := f.service.UndoChange(t.Context(), transfer.Activity.ID); err != nil {
						t.Fatal(err)
					}
				case "transfer then sell":
					trade(1, domain.TradeSell, "1", "110")
				}
			}
			f.now = f.now.Add(time.Hour)
			if _, err := f.service.AppendManualInstrumentQuote(t.Context(), f.instrument.ID, "110", "", false); err != nil {
				t.Fatal(err)
			}
			if tc.currency == "USD" {
				if _, err := f.service.AppendManualFXQuote(t.Context(), "USD", "CNY", "7", ""); err != nil {
					t.Fatal(err)
				}
			}
			f.now = f.now.Add(24 * time.Hour)
			query := domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, From: "2026-09-26", To: "2026-09-26", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment}
			trend, err := f.service.ReturnTrend(t.Context(), query, "")
			if err != nil {
				t.Fatal(err)
			}
			want := decimal.NewFromInt(tc.price + tc.fx)
			rate := want.Div(decimal.NewFromInt(tc.capital))
			if trend.Amount == nil || !trend.Amount.Amount().Equal(want) || trend.Rate == nil || !trend.Rate.Equal(rate) ||
				trend.Status != domain.CompletenessOK || trend.Coverage != (domain.RateCoverage{RatedDays: 1, TotalDays: 1}) {
				t.Errorf("return amount=%v rate=%v status=%s coverage=%+v, want %s / %d = %s", trend.Amount, trend.Rate, trend.Status, trend.Coverage, want, tc.capital, rate)
			}
			groups, err := f.service.Contribution(t.Context(), query, ContributionTotalReturn, ContributionGroupInstrument, ContributionSortAmountDesc)
			if err != nil {
				t.Fatal(err)
			}
			if len(groups.Rows) != 1 || groups.Rows[0].Rate == nil || !groups.Rows[0].Rate.Equal(rate) {
				t.Errorf("instrument contribution = %+v, want rate %s", groups.Rows, rate)
			}
			// Exclude FX on the fixture's cash accounts from the waterfall.
			query.Scope = domain.AnalysisScope{Kind: domain.ScopeInstrument, ID: f.instrument.ID.String()}
			asset, err := f.service.NativeAssetChange(t.Context(), query)
			if err != nil {
				t.Fatal(err)
			}
			buckets := map[domain.AttributionBucket]decimal.Decimal{}
			for _, row := range asset.Waterfall {
				if row.Amount != nil {
					buckets[row.Bucket] = row.Amount.Amount()
				}
			}
			if !asset.WaterfallReconciles || asset.Status != domain.CompletenessOK || asset.ResidualIssueCount != 0 ||
				!buckets[domain.BucketPriceChange].Equal(decimal.NewFromInt(tc.price)) || !buckets[domain.BucketFXImpact].Equal(decimal.NewFromInt(tc.fx)) {
				t.Errorf("asset changes %v status=%s reconciles=%t, want price %d FX %d", buckets, asset.Status, asset.WaterfallReconciles, tc.price, tc.fx)
			}
			if tc.currency == "USD" {
				query.Valuation = domain.ValuationNative
				native, err := f.service.ReturnTrend(t.Context(), query, "")
				if err != nil {
					t.Fatal(err)
				}
				if native.Status != domain.CompletenessOK || native.Amount == nil || !native.Amount.Amount().Equal(decimal.NewFromInt(tc.price/6)) {
					t.Errorf("native amount=%v status=%s, want %d", native.Amount, native.Status, tc.price/6)
				}
			}
		})
	}
}

func TestAnalysisPositionTransferAtAccountBoundary(t *testing.T) {
	t.Parallel()
	f := newAccountingGainFixture(t, "1", "100")
	f.now = f.now.Add(23 * time.Hour)
	f.transfer(t, 0, 1, "1", f.now)
	f.now = f.now.Add(time.Hour)
	if _, err := f.service.AppendManualInstrumentQuote(t.Context(), f.instrument.ID, "110", "", false); err != nil {
		t.Fatal(err)
	}
	f.now = f.now.Add(24 * time.Hour)
	for i, flow := range []int64{-100, 110} {
		assertFlow := func(result domain.PeriodAnalysisResult) {
			t.Helper()
			day := analysisFindDay(t, result, domain.ComponentID{AccountID: f.accounts[i].Account.ID, HoldingID: &f.holdings[i].ID, InstrumentID: &f.instrument.ID, Currency: "CNY"})
			if day.Status != domain.CompletenessOK || day.Residual != nil ||
				!analysisBucket(day, domain.BucketExternalFlow).Equal(decimal.NewFromInt(flow)) || len(day.DietzCapitalFlows) != 1 ||
				!day.DietzCapitalFlows[0].Amount.Amount().Equal(decimal.NewFromInt(flow)) || day.ReturnAmount == nil || !day.ReturnAmount.Amount().IsZero() {
				t.Fatalf("account %d day = %+v, want external capital %d", i, day, flow)
			}
		}
		query := domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeAccount, ID: f.accounts[i].Account.ID.String()}, From: "2026-09-26", To: "2026-09-26", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment}
		result, err := f.service.Analyze(t.Context(), query)
		if err != nil {
			t.Fatal(err)
		}
		assertFlow(result)
		// A household query can also have only one eligible endpoint.
		query.Scope = domain.AnalysisScope{Kind: domain.ScopeHousehold}
		input, err := f.service.analysisService().loadInputs(t.Context(), query)
		if err != nil {
			t.Fatal(err)
		}
		for j := range input.Portfolio.Accounts {
			if input.Portfolio.Accounts[j].Account.ID == f.accounts[1-i].Account.ID {
				input.Portfolio.Accounts[j].Account.IncludeInNetWorth = false
			}
		}
		result, err = ComputeAnalysis(input, query)
		if err != nil {
			t.Fatal(err)
		}
		assertFlow(result)
	}
}

func TestAnalysisPositionTransferNeedsAdoptedClose(t *testing.T) {
	t.Parallel()
	f := newAccountingGainFixtureCurrency(t, "1", "100", "USD")
	f.now = f.now.Add(24 * time.Hour)
	f.transfer(t, 0, 1, "1", f.now)
	f.now = f.now.Add(time.Hour)
	f.transfer(t, 1, 2, "1", f.now)
	f.now = f.now.Add(24 * time.Hour)
	query := domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, From: "2026-09-26", To: "2026-09-26", Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment}
	for _, missing := range []string{"", "price", "FX"} {
		input, err := f.service.analysisService().loadInputs(t.Context(), query)
		if err != nil {
			t.Fatal(err)
		}
		// Keep a valid unstamped alternative and all amounts. Only the
		// reference on the final recipient's close becomes unresolvable.
		for _, snapshot := range input.Snapshots {
			if snapshot.LocalDate != query.To {
				continue
			}
			for j := range snapshot.Items {
				item := &snapshot.Items[j]
				if item.HoldingID == nil || *item.HoldingID != f.holdings[2].ID {
					continue
				}
				switch missing {
				case "price":
					item.QuoteID = stringPointer(domain.NewInstrumentQuoteID().String())
				case "FX":
					item.FXQuoteID = stringPointer(domain.NewFXQuoteID().String())
				}
			}
		}
		result, err := ComputeAnalysis(input, query)
		if err != nil {
			t.Fatal(err)
		}
		middle := analysisFindDay(t, result, domain.ComponentID{AccountID: f.accounts[1].Account.ID, HoldingID: &f.holdings[1].ID, InstrumentID: &f.instrument.ID, Currency: "USD"})
		if middle.ReturnAmount == nil || !middle.ReturnAmount.Amount().IsZero() || len(middle.DietzCapitalFlows) != 0 || middle.Residual != nil {
			t.Fatalf("pass-through account gained exposure: %+v", middle)
		}
		if missing == "" {
			if result.ReturnRate == nil || !result.ReturnRate.IsZero() || result.Status != domain.CompletenessOK {
				t.Fatalf("flat multihop rate=%v status=%s", result.ReturnRate, result.Status)
			}
		} else if result.ReturnRate != nil || result.Coverage.RatedDays != 0 || result.Status != domain.CompletenessPartial || middle.Status != domain.CompletenessPartial {
			t.Fatalf("missing %s rate=%v status=%s middle=%s", missing, result.ReturnRate, result.Status, middle.Status)
		}
	}
}
