package marketdata

import (
	"bytes"
	"slices"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/appports"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture"
	yfinancemodels "github.com/wnjoon/go-yfinance/pkg/models"
)

func TestYahooQuoteUnitsAndSymbols(t *testing.T) {
	at := time.Date(2026, 9, 8, 12, 0, 0, 0, time.UTC)
	for _, tc := range []struct {
		name, expected, unit, symbol, reason string
	}{
		{"pence", "GBP", "GBp", "SYN.L", "quote_currency_mismatch"},
		{"padded pence", "GBP", " GBp ", "SYN.L", "quote_currency_mismatch"},
		{"pence alias", "GBP", "GBX", "SYN.L", "quote_currency_mismatch"},
		{"cents", "GBP", "ZAc", "SYN.L", "quote_currency_mismatch"},
		{"agorot", "GBP", "ILa", "SYN.L", "quote_currency_mismatch"},
		{"agorot uppercase", "GBP", "ILA", "SYN.L", "quote_currency_mismatch"},
		{"missing unit", "GBP", "", "SYN.L", "quote_currency_mismatch"},
		{"wrong symbol", "GBP", "GBP", "OTHER.L", "provider_symbol_mismatch"},
		{"pounds", "GBP", "GBP", "SYN.L", ""},
		{"dollars", "USD", "USD", "SYN.L", ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			identity := application.InstrumentMarketIdentity{
				ProviderSymbol: "SYN.L", Market: "LSE", InstrumentType: "stock", QuoteCurrency: domain.CurrencyCode(tc.expected),
			}
			provider := NewYahooChartProviderWithOptions(YahooChartProviderOptions{
				Now: func() time.Time { return at.Add(24 * time.Hour) },
				TickerFactory: func(string) (YahooTicker, error) {
					return &fakeYahooTicker{
						quote:    &yfinancemodels.Quote{Symbol: tc.symbol, Currency: tc.unit, RegularMarketPrice: 2500, RegularMarketTime: at},
						metadata: &yfinancemodels.ChartMeta{Symbol: tc.symbol, Currency: tc.unit, ExchangeTimezoneName: "Europe/London"},
						bars:     []yfinancemodels.Bar{{Date: at, Close: 2500}},
					}, nil
				},
			})
			latest, latestErr := provider.LatestInstrument(t.Context(), identity)
			history, err := provider.InstrumentDailyHistory(t.Context(), identity, application.DateRange{Start: "2026-09-08", End: "2026-09-08"})
			if err != nil {
				t.Fatal(err)
			}
			if tc.reason != "" {
				assertProviderCode(t, latestErr, domain.ErrMalformedProviderResponse)
				if latest.SourceKey != "" || !latest.QuotedAt.IsZero() ||
					history.Status != application.MappingInvalid || history.Reason != tc.reason ||
					len(history.Batch.Observations) != 0 || len(history.Batch.VerifiedRanges) != 0 {
					t.Fatalf("invalid quote produced price or coverage: %+v, %+v", latest, history)
				}
				return
			}
			if latestErr != nil || latest.Currency != identity.QuoteCurrency || latest.Price.Canonical() != "2500" || !latest.QuotedAt.Equal(at) {
				t.Fatalf("latest = %+v, err = %v", latest, latestErr)
			}
			if history.Status != application.MappingMapped || len(history.Batch.Observations) != 1 {
				t.Fatalf("history = %+v", history)
			}
			if got := history.Batch.Observations[0]; got.Currency != tc.expected || got.Value != "2500" || !got.ProviderTimestamp.Equal(at) {
				t.Fatalf("close = %+v", got)
			}
		})
	}
}

func TestYahooOfflineHistoryRejectsAmbiguousUnits(t *testing.T) {
	for _, fixture := range []string{"aapl-verified-complete.json", "btc-usd-history.json"} {
		meta, body := mustLoadVNext(t, "providers/yahoo/"+fixture)
		meta.QuoteCurrency = "GBP"
		for _, unit := range []string{"GBp", ""} {
			out, err := QualifyYahooHistory(meta, bytes.ReplaceAll(body, []byte(`"USD"`), []byte(`"`+unit+`"`)))
			if err != nil || out.Status != application.MappingInvalid || out.Reason != "quote_currency_mismatch" || len(out.Batch.VerifiedRanges) != 0 {
				t.Fatalf("%s with %q = %+v, err = %v", fixture, unit, out, err)
			}
		}
	}
}

func TestYahooValidatesNewAndStoredSymbolsBeforeNetwork(t *testing.T) {
	key := domain.YahooFinanceProviderKey
	for _, symbol := range []string{"", ".", "..", "A/B", "A\\B", "A?B", "A#B", "A%", "A%2FB", "A\nB", "A\x00B", "A B", "A,B"} {
		_, err := domain.NewInstrument(domain.InstrumentInput{
			HouseholdID: domain.NewHouseholdID(), Name: "Synthetic", Type: domain.InstrumentStock, QuoteCurrency: "USD",
			QuoteSource: domain.QuoteSourceProvider, ProviderKey: &key, ProviderSymbol: &symbol,
		}, time.Now())
		assertProviderCode(t, err, domain.ErrValidation)
		provider := NewYahooChartProviderWithOptions(YahooChartProviderOptions{TickerFactory: func(string) (YahooTicker, error) {
			t.Fatalf("invalid symbol %q reached the ticker factory", symbol)
			return nil, nil
		}})
		identity := application.InstrumentMarketIdentity{ProviderSymbol: symbol, QuoteCurrency: "USD", Market: "US"}
		_, err = provider.LatestInstrument(t.Context(), identity)
		assertProviderCode(t, err, domain.ErrValidation)
		_, err = provider.InstrumentDailyHistory(t.Context(), identity, application.DateRange{Start: "2026-09-08", End: "2026-09-08"})
		assertProviderCode(t, err, domain.ErrValidation)
	}
	for _, symbol := range []string{"SYN.L", "BRK-B", "^GSPC", "GC=F", "BTC-USD", "0700.HK"} {
		if err := domain.ValidateYahooProviderSymbol(symbol); err != nil {
			t.Errorf("%s: %v", symbol, err)
		}
	}
}

func TestYahooSyncRejectsPenceWithoutRefreshingPounds(t *testing.T) {
	ctx := t.Context()
	origin := time.Date(2026, 9, 6, 4, 0, 0, 0, time.UTC)
	svc, db, repo, _, _, owner := seedRepairWorkspace(t, origin)
	stock, err := testfixture.CreateInstrument(svc, ctx, application.InstrumentInput{
		Name: "Synthetic UK stock", Type: "stock", QuoteCurrency: "GBP", MarketCode: "LSE",
		QuoteSource: "provider", ProviderKey: domain.YahooFinanceProviderKey, ProviderSymbol: "SYN.L",
	})
	if err != nil {
		t.Fatal(err)
	}
	seedRepairPortfolio(t, svc, repo, origin, stock, owner)
	svc.SetLiveDatabasePath(db.Path)
	appports.AttachSQLiteHistory(svc, repo)
	at := time.Date(2026, 9, 8, 14, 0, 0, 0, time.UTC)
	now := at.Add(time.Hour)
	testfixture.SetClock(svc, func() time.Time { return now })
	unit, price := "GBP", 25.0
	provider := NewYahooChartProviderWithOptions(YahooChartProviderOptions{
		Now: func() time.Time { return now },
		TickerFactory: func(symbol string) (YahooTicker, error) {
			return &fakeYahooTicker{
				quote:    &yfinancemodels.Quote{Symbol: symbol, Currency: unit, RegularMarketPrice: price, RegularMarketTime: at},
				metadata: &yfinancemodels.ChartMeta{Symbol: symbol, Currency: unit, ExchangeTimezoneName: "Europe/London"},
				bars:     []yfinancemodels.Bar{{Date: at, Close: price}},
			}, nil
		},
	})
	svc.SetMarketDataRegistry(application.NewMarketDataRegistry(provider))
	if result, err := svc.RefreshInstrument(ctx, stock.ID); err != nil || len(result.Items) != 1 || result.Items[0].Status != application.RefreshFetched {
		t.Fatalf("seed quote: %+v, err = %v", result, err)
	}
	before, err := svc.CurrentInstrumentQuote(ctx, stock.ID)
	if err != nil || before == nil || before.UnitPrice.Canonical() != "25" {
		t.Fatalf("seed = %+v, err = %v", before, err)
	}

	now = at.Add(24 * time.Hour)
	initialPlan, err := svc.PlanMarketDataRepair(ctx)
	if err != nil || len(initialPlan.Instruments) != 1 || len(initialPlan.Instruments[0].MissingRanges) == 0 {
		t.Fatalf("expected historical gap before sync: %+v, err = %v", initialPlan, err)
	}
	unit, price = "GBp", 2500
	done := make(chan application.SyncJobSnapshot, 1)
	svc.SetMarketDataSyncListener(func(event string, snap application.SyncJobSnapshot) {
		if event == application.SyncEventCompleted {
			done <- snap
		}
	})
	t.Cleanup(svc.CancelMarketDataSyncAndWait)
	request := application.SyncRequest{Scope: application.SyncScopeInstrument, InstrumentID: stock.ID.String(), ForceRecheck: true}
	if _, err := svc.StartMarketDataSync(ctx, request); err != nil {
		t.Fatal(err)
	}
	select {
	case snap := <-done:
		if snap.Outcome == application.SyncOutcomeSucceeded || snap.CommittedBatches != 0 ||
			!slices.ContainsFunc(snap.Blockers, func(b application.SyncBlocker) bool { return b.Reason == "quote_currency_mismatch" }) ||
			!slices.ContainsFunc(snap.Blockers, func(b application.SyncBlocker) bool {
				return b.Code == string(domain.ErrMalformedProviderResponse) && b.Reason == "latest_failed"
			}) {
			t.Fatalf("sync = %+v", snap)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("sync did not finish")
	}
	after, err := svc.CurrentInstrumentQuote(ctx, stock.ID)
	if err != nil || after == nil || after.ID != before.ID || !after.FetchedAt.Equal(before.FetchedAt) || after.UnitPrice.Canonical() != "25" {
		t.Fatalf("pence changed verified quote: %+v, err = %v", after, err)
	}
	plan, err := svc.PlanMarketDataRepair(ctx)
	if err != nil || len(plan.Instruments) != 1 || !slices.Equal(initialPlan.Instruments[0].MissingRanges, plan.Instruments[0].MissingRanges) {
		t.Fatalf("rejected batch changed coverage: %+v, err = %v", plan, err)
	}

	// A later valid correction at the same provider time supersedes only
	// the original pounds quote, with no intermediate pence revision.
	unit, price = "GBP", 26
	if result, err := svc.RefreshInstrument(ctx, stock.ID); err != nil || len(result.Items) != 1 || result.Items[0].Status != application.RefreshFetched {
		t.Fatalf("corrected quote: %+v, err = %v", result, err)
	}
	corrected, err := svc.CurrentInstrumentQuote(ctx, stock.ID)
	if err != nil || corrected == nil || corrected.UnitPrice.Canonical() != "26" || !corrected.QuotedAt.Equal(at) ||
		corrected.Revision != before.Revision+1 || corrected.SupersedesQuoteID == nil || *corrected.SupersedesQuoteID != before.ID.String() {
		t.Fatalf("correction lost provenance: %+v, err = %v", corrected, err)
	}
}
