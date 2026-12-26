package application

import (
	"errors"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

func recordAnalysisTrade(t *testing.T, f *accountingGainFixture, index int, side domain.TradeSide, quantity, gross string) domain.ActivityID {
	t.Helper()
	result, err := f.service.RecordChange(t.Context(), domain.TradeInput{
		HouseholdID: f.boot.Household.ID, Side: side, EffectiveAt: f.now,
		SettlementAccountID: f.accounts[index].Account.ID, HoldingID: f.holdings[index].ID,
		InstrumentID: f.instrument.ID, Quantity: mustQuantity(t, quantity),
		Gross: mustMoney(t, gross, f.instrument.QuoteCurrency.String()),
	})
	if err != nil {
		t.Fatal(err)
	}
	return result.Activity.ID
}

func holdingValueQuery(f *accountingGainFixture, date string) domain.AnalysisQuery {
	return domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeInstrument, ID: f.instrument.ID.String()},
		From: date, To: date, Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment}
}

func checkAnalysisHoldingValue(t *testing.T, f *accountingGainFixture, date, price, fx string) domain.PeriodAnalysisResult {
	t.Helper()
	query := holdingValueQuery(f, date)
	result, err := f.service.Analyze(t.Context(), query)
	if err != nil {
		t.Fatal(err)
	}
	want := decimal.RequireFromString(price).Add(decimal.RequireFromString(fx))
	if result.Status != domain.CompletenessOK || result.ReturnAmount == nil || !result.ReturnAmount.Amount().Equal(want) {
		got := "nil"
		if result.ReturnAmount != nil {
			got = result.ReturnAmount.CanonicalAmount()
		}
		t.Errorf("%s status=%s amount=%s, want complete %s", date, result.Status, got, want)
	}
	buckets := map[domain.AttributionBucket]decimal.Decimal{}
	for _, day := range result.Days {
		for k, v := range day.AssetBucketExact {
			buckets[k] = buckets[k].Add(v)
		}
	}
	if !buckets[domain.BucketPriceChange].Equal(decimal.RequireFromString(price)) ||
		!buckets[domain.BucketFXImpact].Equal(decimal.RequireFromString(fx)) || !buckets[domain.BucketResidual].IsZero() {
		t.Errorf("%s asset changes %v, want price %s and FX %s without residual", date, buckets, price, fx)
	}
	asset, err := f.service.NativeAssetChange(t.Context(), query)
	if err != nil {
		t.Fatal(err)
	}
	if !asset.WaterfallReconciles || asset.ResidualIssueCount != 0 || asset.Status != domain.CompletenessOK {
		t.Errorf("%s waterfall reconciles=%t residuals=%d status=%s", date, asset.WaterfallReconciles, asset.ResidualIssueCount, asset.Status)
	}
	return result
}

func TestAnalysisHoldingUsesTradeGross(t *testing.T) {
	// The recorded gross differs from quantity × the eight-place unit price.
	for _, tc := range []struct {
		name, currency, opening, price, fx string
	}{
		{"sell", "CNY", "100000000", "0.49", "0"},
		{"partial", "CNY", "100000000", "0.24", "0"},
		{"successive sales", "CNY", "100000000", "0.48", "0"},
		{"buy", "CNY", "0", "-0.49", "0"},
		{"undo sale next day", "CNY", "100000000", "-0.49", "0"},
		{"sell", "USD", "100000000", "2.94", "100000000.49"},
		{"transfer and sell", "USD", "100000000", "2.94", "100000000.49"},
		{"split, merge and sell", "USD", "300000000", "2.94", "300000000.49"},
	} {
		t.Run(tc.currency+"/"+tc.name, func(t *testing.T) {
			t.Parallel()
			f := newAccountingGainFixtureCurrency(t, tc.opening, "1", tc.currency)
			f.now = f.now.AddDate(0, 0, 1)
			if tc.currency == "USD" {
				if _, err := f.service.AppendManualFXQuote(t.Context(), "USD", "CNY", "7", ""); err != nil {
					t.Fatal(err)
				}
				f.now = f.now.Add(time.Minute)
			}
			switch tc.name {
			case "buy":
				recordAnalysisTrade(t, f, 0, domain.TradeBuy, "100000000", "100000000.49")
			case "partial", "successive sales":
				recordAnalysisTrade(t, f, 0, domain.TradeSell, "50000000", "50000000.24")
				if tc.name == "successive sales" {
					f.now = f.now.Add(time.Minute)
					recordAnalysisTrade(t, f, 0, domain.TradeSell, "50000000", "50000000.24")
				}
			case "split, merge and sell":
				// Each internal leg uses one or two thirds of the final gross.
				f.transfer(t, 0, 1, "100000000", f.now)
				f.now = f.now.Add(time.Minute)
				f.transfer(t, 0, 2, "200000000", f.now)
				f.now = f.now.Add(time.Minute)
				f.transfer(t, 1, 2, "100000000", f.now)
				f.now = f.now.Add(time.Minute)
				recordAnalysisTrade(t, f, 2, domain.TradeSell, "300000000", "300000000.49")
			default:
				account := 0
				if tc.name == "transfer and sell" {
					f.transfer(t, 0, 1, "100000000", f.now)
					f.now = f.now.Add(time.Minute)
					account = 1
				}
				id := recordAnalysisTrade(t, f, account, domain.TradeSell, "100000000", "100000000.49")
				if tc.name == "undo sale next day" {
					f.now = f.now.AddDate(0, 0, 1)
					if _, err := f.service.UndoChange(t.Context(), id); err != nil {
						t.Fatal(err)
					}
				}
			}
			date := f.now.Format(time.DateOnly)
			f.now = f.now.AddDate(0, 0, 1)
			result := checkAnalysisHoldingValue(t, f, date, tc.price, tc.fx)
			if result.ReturnRate == nil || result.Coverage.RatedDays != 1 {
				t.Errorf("missing return rate with positive capital: %+v", result.DailyReturns)
			}
		})
	}
}

func TestAnalysisHoldingConfirmedZeroPrice(t *testing.T) {
	for _, tc := range []struct {
		name, currency, opening, price string
	}{
		{"hold", "CNY", "1", "-100"},
		{"buy", "CNY", "0", "-90"},
		{"sell", "CNY", "1", "10"},
		{"sell half", "CNY", "1", "-45"},
		{"transfer", "CNY", "1", "-100"},
		{"hold", "USD", "1", "-600"},
		{"transfer", "USD", "1", "-600"},
	} {
		t.Run(tc.currency+"/"+tc.name, func(t *testing.T) {
			t.Parallel()
			f := newAccountingGainFixtureCurrency(t, tc.opening, "100", tc.currency)
			f.now = f.now.AddDate(0, 0, 1)
			switch tc.name {
			case "buy":
				recordAnalysisTrade(t, f, 0, domain.TradeBuy, "1", "90")
			case "sell":
				recordAnalysisTrade(t, f, 0, domain.TradeSell, "1", "110")
			case "sell half":
				recordAnalysisTrade(t, f, 0, domain.TradeSell, "0.5", "55")
			case "transfer":
				f.transfer(t, 0, 1, "1", f.now)
			}
			f.now = f.now.Add(time.Hour)
			if _, err := f.service.AppendManualInstrumentQuote(t.Context(), f.instrument.ID, "0", "", false); err != nil {
				t.Fatal(err)
			}
			f.now = f.now.AddDate(0, 0, 1)
			result := checkAnalysisHoldingValue(t, f, "2026-09-26", tc.price, "0")
			if tc.name != "sell" && tc.name != "sell half" && (result.ReturnRate == nil || result.ReturnRate.String() != "-1") {
				t.Errorf("price fell to zero, want -100%%, got %v", result.ReturnRate)
			}
		})
	}
}

func TestAnalysisHoldingZeroPriceAndRebound(t *testing.T) {
	for _, tc := range []struct{ currency, price, fx string }{{"CNY", "160", "0"}, {"USD", "960", "160"}} {
		t.Run(tc.currency, func(t *testing.T) {
			t.Parallel()
			f := newAccountingGainFixtureCurrency(t, "2", "100", tc.currency)
			f.now = f.now.AddDate(0, 0, 1)
			if _, err := f.service.AppendManualInstrumentQuote(t.Context(), f.instrument.ID, "0", "", false); err != nil {
				t.Fatal(err)
			}
			f.now = f.now.AddDate(0, 0, 2)
			if tc.currency == "USD" {
				if _, err := f.service.AppendManualFXQuote(t.Context(), "USD", "CNY", "7", ""); err != nil {
					t.Fatal(err)
				}
			}
			if _, err := f.service.AppendManualInstrumentQuote(t.Context(), f.instrument.ID, "80", "", false); err != nil {
				t.Fatal(err)
			}
			f.now = f.now.AddDate(0, 0, 1)
			// Today's holding is empty. Historical quantities must come from
			// the dated valuations and only the movements within that day.
			recordAnalysisTrade(t, f, 0, domain.TradeSell, "2", "160")
			flat := checkAnalysisHoldingValue(t, f, "2026-09-27", "0", "0")
			rebound := checkAnalysisHoldingValue(t, f, "2026-09-28", tc.price, tc.fx)
			for _, result := range []domain.PeriodAnalysisResult{flat, rebound} {
				if result.ReturnRate != nil || result.Coverage.RatedDays != 0 {
					t.Errorf("zero opening capital should have no rate: %+v", result.DailyReturns)
				}
			}
		})
	}
}

func TestAnalysisHoldingTransferAtZeroNeedsNoFX(t *testing.T) {
	t.Parallel()
	f := newAccountingGainFixtureCurrency(t, "1", "0", "USD")
	f.now = f.now.AddDate(0, 0, 1)
	f.transfer(t, 0, 1, "1", f.now)
	f.now = f.now.AddDate(0, 0, 1)
	query := holdingValueQuery(f, "2026-09-26")
	input, err := f.service.analysisService().loadInputs(t.Context(), query)
	if err != nil {
		t.Fatal(err)
	}
	input.FXQuotes = nil
	result, err := ComputeAnalysis(input, query)
	if err != nil {
		t.Fatal(err)
	}
	if result.Status != domain.CompletenessOK || result.ReturnAmount == nil || !result.ReturnAmount.Amount().IsZero() || result.ReturnRate != nil {
		t.Errorf("zero-priced transfer requires no conversion or rate: status=%s amount=%v rate=%v", result.Status, result.ReturnAmount, result.ReturnRate)
	}
}

func TestAnalysisHoldingMissingQuoteCannotEstablishZeroPrice(t *testing.T) {
	t.Parallel()
	f := newAccountingGainFixture(t, "1", "100")
	f.now = f.now.AddDate(0, 0, 1)
	if _, err := f.service.AppendManualInstrumentQuote(t.Context(), f.instrument.ID, "0", "", false); err != nil {
		t.Fatal(err)
	}
	f.now = f.now.AddDate(0, 0, 1)
	query := holdingValueQuery(f, "2026-09-26")
	input, err := f.service.analysisService().loadInputs(t.Context(), query)
	if err != nil {
		t.Fatal(err)
	}
	for _, stamp := range []*string{nil, stringPointer(domain.NewInstrumentQuoteID().String())} {
		for _, snapshot := range input.Snapshots {
			if snapshot.LocalDate == query.To {
				for j := range snapshot.Items {
					if id := snapshot.Items[j].HoldingID; id != nil && *id == f.holdings[0].ID {
						snapshot.Items[j].QuoteID = stamp
					}
				}
			}
		}
		result, err := ComputeAnalysis(input, query)
		if err != nil {
			t.Fatal(err)
		}
		if result.Status != domain.CompletenessPartial || result.ReturnRate != nil || result.Coverage.RatedDays != 0 {
			t.Errorf("missing quote treated as a known zero: %+v", result.DailyReturns)
		}
	}
}

func TestAnalysisHoldingAppliesHistoricalFXOnlyToTransferredShare(t *testing.T) {
	t.Parallel()
	f := newAccountingGainFixtureCurrency(t, "1", "1", "USD")
	f.now = f.now.AddDate(0, 0, 1)
	if _, err := f.service.AppendManualFXQuote(t.Context(), "USD", "CNY", "1", ""); err != nil {
		t.Fatal(err)
	}
	f.now = f.now.Add(time.Minute)
	f.transfer(t, 0, 1, "1", f.now)
	f.now = f.now.Add(time.Minute)
	recordAnalysisTrade(t, f, 1, domain.TradeBuy, "2", "2")
	f.now = f.now.Add(time.Minute)
	recordAnalysisTrade(t, f, 1, domain.TradeSell, "3", "210000000000")
	f.now = f.now.AddDate(0, 0, 1)
	// Only the opening unit uses FX 6. Its share of the closing gross is
	// 70bn USD, or 420bn CNY at entry FX. Applying 6 to all three units
	// would overflow even though both the sale and every segment fit.
	checkAnalysisHoldingValue(t, f, "2026-09-26", "559999999992", "-350000000000")
}

func TestHoldingMarkConvertsExactSignedShare(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name, gross, quantity, rate, want string
		inverse, overflow                 bool
	}{
		{name: "negative third", gross: "210000000000", quantity: "-1", rate: "6", want: "-420000000000"},
		{name: "inverse repeating", gross: "1", quantity: "1", rate: "7", inverse: true, want: "1/21"},
		{name: "smallest inverse rate", gross: "0.0003", quantity: "1", rate: "0.000000000001", inverse: true, want: "100000000"},
		{name: "zero quantity", gross: "1", quantity: "0", want: "0"},
		{name: "missing FX", gross: "1", quantity: "-1"},
		{name: "converted share overflows", gross: "600000000000", quantity: "-1", rate: "6", overflow: true},
		{name: "native share overflows", gross: "600000000000", quantity: "6", rate: "0.1", overflow: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			mark := holdingMark{trade: &domain.TradeDetail{Quantity: mustQuantity(t, "3"), Gross: mustMoney(t, tc.gross, "USD")}}
			var fx *domain.FXQuote
			if tc.rate != "" {
				rate, err := domain.ParseFxRate(tc.rate)
				if err != nil {
					t.Fatal(err)
				}
				fx = &domain.FXQuote{BaseCurrency: "USD", QuoteCurrency: "CNY", Rate: rate}
				if tc.inverse {
					fx.BaseCurrency, fx.QuoteCurrency = fx.QuoteCurrency, fx.BaseCurrency
				}
			}
			got, ok, err := mark.value(decimal.RequireFromString(tc.quantity), fx, "USD", "CNY", domain.ValuationBase)
			if tc.overflow {
				var problem *domain.Error
				if !errors.As(err, &problem) || problem.Code != domain.ErrDecimalOverflow || ok || got != nil {
					t.Fatalf("want overflow, got %v, %t, %v", got, ok, err)
				}
			} else if err != nil || ok != (tc.want != "") || (got != nil) != ok || ok && got.RatString() != tc.want {
				t.Fatalf("want %q, got %v, %t, %v", tc.want, got, ok, err)
			}
		})
	}
}
