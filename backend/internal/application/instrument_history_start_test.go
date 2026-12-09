package application

import (
	"context"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"slices"
	"testing"
	"time"
)

func TestInstrumentHistoryTracksOnlyExposedCloses(t *testing.T) {
	t.Parallel()
	origin := domain.HistoryOrigin{Timezone: "Asia/Singapore", StartedAt: time.Date(2026, 9, 1, 0, 0, 0, 0, time.UTC)}
	initial, roundTrip := domain.NewInstrumentID(), domain.NewInstrumentID()
	qty, _ := domain.ParseQuantity("1")
	at := func(day int, instrument domain.InstrumentID, direction domain.EffectDirection) domain.Activity {
		return domain.Activity{EffectiveAt: time.Date(2026, 9, day, 2, 0, 0, 0, time.UTC),
			Effects: []domain.ActivityEffect{{Target: domain.EffectTargetHoldingQuantity, Direction: direction, InstrumentID: &instrument, Quantity: &qty}}}
	}
	exposure, err := instrumentExposureOnCloses(origin, []domain.HistoryOriginComponent{
		{Kind: domain.HistoryOriginHoldingQuantity, InstrumentID: &initial, Quantity: &qty},
	}, []domain.Activity{
		at(3, initial, domain.EffectRemoved),
		at(4, roundTrip, domain.EffectAdded),
		at(4, roundTrip, domain.EffectRemoved),
		at(7, initial, domain.EffectAdded),
	}, nil, "2026-09-09")
	if err != nil {
		t.Fatal(err)
	}
	want := []DateRange{{Start: "2026-09-01", End: "2026-09-02"}, {Start: "2026-09-07", End: "2026-09-09"}}
	if !exposure[initial].opening || !slices.Equal(exposure[initial].ranges, want) || len(exposure) != 1 {
		t.Fatalf("exposure = %+v", exposure)
	}
}

func TestUnusedInstrumentHasNoRepairNeed(t *testing.T) {
	t.Parallel()
	service, _, _, _ := newSyncFixture(t, &syncFakeProvider{key: YahooFinanceProviderKey}, &syncFakeProvider{key: CoinGeckoProviderKey})
	instrument, err := service.fixtureCreateInstrument(context.Background(), InstrumentInput{Name: "Unheld", Type: "stock", QuoteCurrency: "USD", QuoteSource: "provider", ProviderKey: YahooFinanceProviderKey, ProviderSymbol: "UNHELD", MarketCode: "US"})
	if err != nil {
		t.Fatal(err)
	}
	plan, err := service.PlanHistorySync(context.Background(), HistorySyncOptions{})
	if err != nil {
		t.Fatal(err)
	}
	for _, need := range plan.Instruments {
		if need.InstrumentID == instrument.ID {
			t.Fatalf("unused instrument needs repair: %+v", need)
		}
	}
}

func TestCoinGeckoHistoryPlanClipsOnlyUnavailableDates(t *testing.T) {
	t.Parallel()
	coverage := domain.InstrumentHistoryCoverage{InstrumentType: "crypto", ProviderKey: CoinGeckoProviderKey, ProviderSymbol: "bitcoin", Market: "CRYPTO"}
	need, err := planInstrumentRepairNeed(coverage, "2024-09-14", "2026-09-17")
	if err != nil {
		t.Fatal(err)
	}
	need, err = applyHistorySyncPolicy(need, coverage, "2026-09-17", time.Date(2026, 9, 18, 12, 0, 0, 0, time.UTC), false)
	if err != nil {
		t.Fatal(err)
	}
	if len(need.UnavailableRanges) != 1 || len(need.FetchRanges) != 1 || need.FetchRanges[0].Start != "2025-09-19" || need.FetchRanges[0].End != "2026-09-17" {
		t.Fatalf("need = %+v", need)
	}
}

func TestCoinGeckoHistoryPersistsWithValuationPolicy(t *testing.T) {
	t.Parallel()
	cg := &syncFakeProvider{key: CoinGeckoProviderKey, history: func(_ context.Context, identity InstrumentMarketIdentity, rng DateRange, _ int) (MappingOutcome[InstrumentDailyObservation], error) {
		stamp := time.Date(2026, 9, 10, 0, 0, 0, 0, time.UTC)
		return MappingOutcome[InstrumentDailyObservation]{Status: MappingMapped, Batch: HistoryBatch[InstrumentDailyObservation]{
			Observations:   []InstrumentDailyObservation{{MarketDate: "2026-09-10", Value: "60000", Currency: "USD", ValueEffectiveAt: stamp, ProviderTimestamp: stamp, Kind: InstrumentObservationClose, PriceBasis: PriceBasis(domain.CoinGeckoDailyPriceBasis), TimestampBasis: TimestampBasisObservedPublication}},
			VerifiedRanges: []DateRange{rng}, Evidence: ResponseEvidence{Adapter: CoinGeckoProviderKey, SourcePolicy: domain.CoinGeckoDailyPriceBasis},
		}}, nil
	}}
	service, repo, _, _ := newSyncFixture(t, &syncFakeProvider{key: YahooFinanceProviderKey}, cg)
	ctx := context.Background()
	instrument, err := service.fixtureCreateInstrument(ctx, InstrumentInput{Name: "Bitcoin", Type: "crypto", QuoteCurrency: "USD", QuoteSource: "provider", ProviderKey: CoinGeckoProviderKey, ProviderSymbol: "BITCOIN"})
	if err != nil {
		t.Fatal(err)
	}
	if *instrument.ProviderSymbol != "bitcoin" || *instrument.MarketCode != "CRYPTO" {
		t.Fatalf("identity=%+v", instrument)
	}
	addSyncHoldings(t, service, instrument)
	now := service.clock().AddDate(0, 0, 2)
	service.setClock(func() time.Time { return now })
	plan, err := service.PlanHistorySync(ctx, HistorySyncOptions{})
	if err != nil {
		t.Fatal(err)
	}
	for _, need := range plan.Instruments {
		if need.InstrumentID == instrument.ID && need.HistoryStartDate != "2026-09-10" {
			t.Fatalf("start=%+v", need)
		}
	}
	if _, err := service.StartMarketDataSync(ctx, SyncRequest{Scope: SyncScopeInstrument, InstrumentID: instrument.ID.String()}); err != nil {
		t.Fatal(err)
	}
	service.syncWG.Wait()
	quotes, err := repo.ListInstrumentQuotes(ctx, instrument.ID)
	if err != nil {
		t.Fatal(err)
	}
	for _, quote := range quotes {
		if quote.ObservationKind == "close" {
			if quote.SourcePolicyVersion != domain.CoinGeckoDailyPriceBasis || !historicalInstrumentQualityMatches(quote) {
				t.Fatalf("unusable daily quote=%+v", quote)
			}
			return
		}
	}
	t.Fatal("CoinGecko history did not persist")
}

type fencedCoinGeckoBatch struct {
	*syncFakeProvider
	duringFetch func()
	quote       LatestInstrumentQuote
}

func (p *fencedCoinGeckoBatch) LatestInstruments(_ context.Context, identities []InstrumentMarketIdentity) map[string]LatestInstrumentResult {
	p.duringFetch()
	results := map[string]LatestInstrumentResult{}
	for _, identity := range identities {
		results[LatestInstrumentIdentityKey(identity)] = LatestInstrumentResult{Quote: p.quote}
	}
	return results
}
func TestCoinGeckoBatchCannotPersistAcrossWorkspaceFence(t *testing.T) {
	t.Parallel()
	p := &fencedCoinGeckoBatch{syncFakeProvider: &syncFakeProvider{key: CoinGeckoProviderKey}}
	service, repo, _, _ := newSyncFixture(t, p)
	ctx := context.Background()
	instrument, err := service.fixtureCreateInstrument(ctx, InstrumentInput{Name: "Bitcoin", Type: "crypto", QuoteCurrency: "USD", QuoteSource: "provider", ProviderKey: CoinGeckoProviderKey, ProviderSymbol: "bitcoin"})
	if err != nil {
		t.Fatal(err)
	}
	price, _ := domain.ParseUnitPrice("60000")
	p.quote = LatestInstrumentQuote{Price: price, Currency: "USD", SourceKey: CoinGeckoProviderKey, QuotedAt: service.clock()}
	p.duringFetch = func() { service.refreshEpoch.Add(1) }
	result, err := service.RefreshInstrument(ctx, instrument.ID)
	if err != nil {
		t.Fatal(err)
	}
	if len(result.Items) != 1 || result.Items[0].Status != RefreshFailed {
		t.Fatalf("result=%+v", result)
	}
	quotes, err := repo.ListInstrumentQuotes(ctx, instrument.ID)
	if err != nil || len(quotes) != 0 {
		t.Fatalf("quotes persisted across workspace fence: %v %v", quotes, err)
	}
}
