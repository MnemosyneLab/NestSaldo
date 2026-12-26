package application

import (
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/google/uuid"
)

func TestCurrentProviderQuotesFollowBinding(t *testing.T) {
	at := time.Date(2026, 8, 3, 12, 0, 0, 0, time.UTC)
	for _, tc := range []struct {
		name, provider, price string
		quotedAt              time.Time
		revision              int
	}{
		{"earlier quote", YahooFinanceProviderKey, "55", at.Add(-time.Hour), 2},
		{"identical quote", YahooFinanceProviderKey, "110", at, 2},
		{"different provider same revision", CoinGeckoProviderKey, "55", at.Add(-time.Hour), 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			s, ctx, b, clock := newOnboardedService(t, "binding", nil)
			clock(at)
			account := createHoldingsAccount(t, s, ctx, b.Members[0].ID, "Synthetic")
			i, err := s.fixtureCreateInstrument(ctx, InstrumentInput{Name: "Synthetic asset", Type: "crypto", QuoteCurrency: "CNY", QuoteSource: "provider", ProviderKey: YahooFinanceProviderKey, ProviderSymbol: "OLD"})
			if err != nil {
				t.Fatal(err)
			}
			h, err := s.fixtureCreateHolding(ctx, HoldingInput{AccountID: account.Account.ID.String(), InstrumentID: i.ID.String(), Quantity: "1"})
			if err != nil {
				t.Fatal(err)
			}
			if _, err := s.CaptureSyntheticOriginWithCosts(ctx, "UTC", map[domain.HoldingID]string{h.ID: "100"}); err != nil {
				t.Fatal(err)
			}
			p := newRefreshFakeProvider()
			p.key = YahooFinanceProviderKey
			s.SetMarketDataRegistry(NewMarketDataRegistry(p, &refreshAliasProvider{key: CoinGeckoProviderKey, target: p}))
			setQuote := func(symbol, price string, when time.Time) {
				t.Helper()
				item := p.instruments[symbol]
				item.quote = LatestInstrumentQuote{Price: mustUnitPrice(t, price), Currency: "CNY", SourceKey: p.key, QuotedAt: when}
				p.instruments[symbol] = item
			}
			refresh := func(want RefreshStatus) {
				t.Helper()
				result, err := s.RefreshInstrument(ctx, i.ID)
				if err != nil {
					t.Fatal(err)
				}
				assertRefreshStatus(t, result, instrumentTargetKey(i.ID), want)
			}
			check := func(price string, revision int) {
				t.Helper()
				catalog, err := s.MarketCatalog(ctx)
				if err != nil || len(catalog.Instruments) != 1 {
					t.Fatalf("catalog: %+v %v", catalog, err)
				}
				current, err := s.CurrentInstrumentQuote(ctx, i.ID)
				if err != nil {
					t.Fatal(err)
				}
				batch, err := s.ReadMarketDataBatch(ctx, MarketReadRequest{Targets: []MarketReadTarget{{InstrumentID: i.ID.String()}}})
				if err != nil || len(batch.Targets) != 1 {
					t.Fatalf("market read: %+v %v", batch, err)
				}
				item := catalog.Instruments[0]
				for source, q := range map[string]*domain.InstrumentQuote{"catalog": item.CurrentQuote, "direct": current, "batch": batch.Targets[0].CurrentInstrument} {
					if price == "" {
						if q != nil {
							t.Errorf("%s selected old quote %s after rebind", source, q.UnitPrice.Canonical())
						}
						continue
					}
					if q == nil || q.UnitPrice.Canonical() != price || q.BindingRevision != revision || q.SourceKey != *item.Instrument.ProviderKey {
						t.Errorf("%s quote = %+v, want %s on revision %d", source, q, price, revision)
					}
				}
				value, err := s.AccountValuation(ctx, account.Account.ID)
				if err != nil {
					t.Fatal(err)
				}
				component := valuationComponentFor(t, value, i.ID)
				if price == "" {
					if component.Available || len(value.MissingInputs) != 1 || value.MissingInputs[0].Kind != domain.MissingInstrumentPrice {
						t.Errorf("missing price not reported: %+v", value)
					}
				} else if !component.Available || component.NativeAmount != price || component.PriceEvidence == nil || current == nil || component.PriceEvidence.ObservationID != current.ID.String() {
					t.Errorf("holding: %+v, want %s from current quote", component, price)
				}
			}
			setQuote("OLD", "110", at)
			refresh(RefreshFetched)
			check("110", 1)
			clock(at.Add(time.Hour))
			updated, err := s.UpdateInstrument(ctx, i.ID, InstrumentInput{ProviderKey: tc.provider, ProviderSymbol: "NEW"})
			if err != nil {
				t.Fatal(err)
			}
			check("", 0)
			setQuote(*updated.ProviderSymbol, tc.price, tc.quotedAt)
			refresh(RefreshFetched)
			check(tc.price, tc.revision)
			clock(at.Add(2 * time.Hour))
			refresh(RefreshCached)
			history, err := s.InstrumentQuoteHistory(ctx, i.ID)
			if err != nil || len(history) != 2 {
				t.Fatalf("history: %+v %v", history, err)
			}
			for _, q := range history {
				if q.SourceKey == tc.provider && q.BindingRevision == tc.revision {
					if !q.FetchedAt.Equal(s.clock()) {
						t.Errorf("current quote fetch time = %s", q.FetchedAt)
					}
				} else if q.SourceKey != YahooFinanceProviderKey || q.BindingRevision != 1 || !q.FetchedAt.Equal(at) || q.UnitPrice.Canonical() != "110" {
					t.Errorf("original quote changed: %+v", q)
				}
			}
		})
	}
}

func TestLegacyRealtimeQuoteOnlyAppliesToFirstProviderSymbol(t *testing.T) {
	ctx := t.Context()
	_, s, p, _, i := newRefreshFixture(t)
	at := s.clock()
	legacy := domain.InstrumentQuote{
		ID: domain.NewInstrumentQuoteID(), InstrumentID: i.ID, UnitPrice: mustUnitPrice(t, "110"), Currency: i.QuoteCurrency,
		SourceKind: domain.QuoteSourceProvider, SourceKey: p.key, QuotedAt: at, CreatedAt: at,
	}
	if err := s.repository.AppendInstrumentQuote(ctx, legacy); err != nil {
		t.Fatal(err)
	}
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	check := func(want string) {
		t.Helper()
		current, err := s.CurrentInstrumentQuote(ctx, i.ID)
		if err != nil {
			t.Fatal(err)
		}
		catalog, err := s.MarketCatalog(ctx)
		if err != nil || len(catalog.Instruments) != 1 {
			t.Fatalf("catalog: %+v %v", catalog, err)
		}
		for _, q := range []*domain.InstrumentQuote{current, catalog.Instruments[0].CurrentQuote} {
			if want == "" && q != nil || want != "" && (q == nil || q.UnitPrice.Canonical() != want) {
				t.Fatalf("quote = %+v, want %q", q, want)
			}
		}
	}
	check("110")
	if _, err := s.UpdateInstrument(ctx, i.ID, InstrumentInput{ProviderSymbol: "NEW"}); err != nil {
		t.Fatal(err)
	}
	// A delayed response may be written after the new binding became active.
	// Neither a late arrival nor a recent provider timestamp proves the symbol.
	now := at.Add(time.Minute)
	s.setClock(func() time.Time { return now })
	legacy.ID = domain.NewInstrumentQuoteID()
	legacy.QuotedAt, legacy.CreatedAt = now, now
	if err := s.repository.AppendInstrumentQuote(ctx, legacy); err != nil {
		t.Fatal(err)
	}
	check("")
	input := EntryQuoteRequest{Kind: "trade", InstrumentID: i.ID.String(), CurrencyB: i.QuoteCurrency.String(), AmountA: "2", EffectiveAt: now.Format(time.RFC3339)}
	if result, err := s.EntryQuote(ctx, input); err != nil || result.Status != "reference_mismatch" || result.Value != "" {
		t.Fatalf("ambiguous provider quote filled draft: %+v %v", result, err)
	}
	s.SetQuoteCacheTTL(time.Hour)
	p.instruments["NEW"] = p.instruments["QQQ"]
	refreshed, err := s.RefreshMissingOrStale(ctx)
	if err != nil {
		t.Fatal(err)
	}
	assertRefreshStatus(t, refreshed, instrumentTargetKey(i.ID), RefreshFetched)
	check("700")
	if result, err := s.EntryQuote(ctx, input); err != nil || result.Status != "ready" || result.Value != "1400" {
		t.Fatalf("current reference: %+v %v", result, err)
	}
	history, err := s.InstrumentQuoteHistory(ctx, i.ID)
	if err != nil || len(history) != 3 || history[0].ID != legacy.ID || history[0].BindingRevision != 0 {
		t.Fatalf("legacy history lost or retagged: %+v %v", history, err)
	}
}

func TestRefreshValidatesProviderAndInFlightBinding(t *testing.T) {
	ctx := t.Context()
	_, s, p, _, i := newRefreshFixture(t)
	entry := p.instruments["QQQ"]
	entry.quote.SourceKey = "different"
	p.instruments["QQQ"] = entry
	result, err := s.RefreshInstrument(ctx, i.ID)
	if err != nil || len(result.Items) != 1 || result.Items[0].ErrorCode != domain.ErrMalformedProviderResponse {
		t.Fatalf("different provider was accepted: %+v %v", result, err)
	}
	entry.quote.SourceKey = p.key
	p.instruments["QQQ"] = entry
	old := instrumentRefreshTarget(i)
	for _, edit := range []InstrumentInput{{ProviderKey: "other"}, {ProviderKey: p.key, ProviderSymbol: "NEW"}} {
		if _, err := s.fixtureUpdateInstrument(ctx, i.ID, edit); err != nil {
			t.Fatal(err)
		}
		if err := s.requireReviewedInstrumentSource(ctx, i); refreshErrorCode(err) != domain.ErrStalePreview {
			t.Fatalf("earlier provider approval survived rebind: %v", err)
		}
		if item, _ := s.refreshTarget(ctx, old, s.marketDataSnapshot(ctx, old)); item.Status != RefreshFailed || item.ErrorCode != domain.ErrConflict {
			t.Fatalf("in-flight response was accepted: %+v", item)
		}
	}
	if history, err := s.InstrumentQuoteHistory(ctx, i.ID); err != nil || len(history) != 0 {
		t.Fatalf("unexpected history after rejected response: %+v %v", history, err)
	}
}

func TestRefreshCacheTracksSameInstantSymbolRoundTrip(t *testing.T) {
	ctx := t.Context()
	_, s, _, _, i := newRefreshFixture(t)
	s.SetQuoteCacheTTL(time.Hour)
	result, err := s.RefreshInstrument(ctx, i.ID)
	if err != nil {
		t.Fatal(err)
	}
	assertRefreshStatus(t, result, instrumentTargetKey(i.ID), RefreshFetched)
	for _, symbol := range []string{"NEW", "QQQ"} {
		if _, err := s.fixtureUpdateInstrument(ctx, i.ID, InstrumentInput{ProviderSymbol: symbol}); err != nil {
			t.Fatal(err)
		}
	}
	result, err = s.RefreshMissingOrStale(ctx)
	if err != nil {
		t.Fatal(err)
	}
	assertRefreshStatus(t, result, instrumentTargetKey(i.ID), RefreshFetched)
	if q, err := s.CurrentInstrumentQuote(ctx, i.ID); err != nil || q == nil || q.BindingRevision != 3 {
		t.Fatalf("restored symbol reused earlier revision: %+v %v", q, err)
	}
}

func TestCurrentProviderRebindKeepsAgentAndManualQuotes(t *testing.T) {
	ctx := t.Context()
	_, s, _, _, i := newRefreshFixture(t)
	at := s.clock()
	if _, err := s.RefreshInstrument(ctx, i.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := s.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	agent, err := s.ImportAgentMarketData(ctx, uuid.NewString(), AgentMarketDataInput{Items: []AgentMarketDataItem{{
		InstrumentID: i.ID.String(), Currency: "USD", Value: "65", Kind: "latest",
		QuotedAt: at.Add(-2 * time.Minute).Format(time.RFC3339), SourceTitle: "Synthetic source",
	}}})
	if err != nil {
		t.Fatal(err)
	}
	manual, err := s.AppendManualInstrumentQuote(ctx, i.ID, "70", at.Add(-time.Minute).Format(time.RFC3339), false)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.UpdateInstrument(ctx, i.ID, InstrumentInput{ProviderSymbol: "NEW"}); err != nil {
		t.Fatal(err)
	}
	check := func(id string) {
		t.Helper()
		catalog, err := s.MarketCatalog(ctx)
		if err != nil || len(catalog.Instruments) != 1 || catalog.Instruments[0].CurrentQuote == nil || catalog.Instruments[0].CurrentQuote.ID.String() != id {
			t.Fatalf("current quote after rebind: %+v %v, want %s", catalog.Instruments, err, id)
		}
	}
	check(agent.QuoteIDs[0])
	if err := s.SetInstrumentQuoteSource(ctx, i.ID, "manual"); err != nil {
		t.Fatal(err)
	}
	check(manual.ID.String())
}

func TestRefreshDoesNotDeduplicateAgainstDailyClose(t *testing.T) {
	ctx := t.Context()
	_, s, p, _, i := newRefreshFixture(t)
	at := s.clock()
	repo := s.repository.(*sqlite.Repository)
	if _, err := repo.CommitInstrumentHistory(ctx, sqlite.InstrumentHistoryCommit{
		HouseholdID: i.HouseholdID, InstrumentID: i.ID, ProviderKey: p.key, ProviderSymbol: "QQQ", QuoteCurrency: i.QuoteCurrency, Status: "mapped", FetchedAt: at,
		Observations: []sqlite.InstrumentHistoryObservation{{MarketDate: at.Format(time.DateOnly), Value: "700", Currency: "USD", Kind: "close", ValueEffectiveAt: at}},
	}); err != nil {
		t.Fatal(err)
	}
	s.setClock(func() time.Time { return at.Add(time.Minute) })
	result, err := s.RefreshInstrument(ctx, i.ID)
	if err != nil {
		t.Fatal(err)
	}
	assertRefreshStatus(t, result, instrumentTargetKey(i.ID), RefreshFetched)
	history, err := s.InstrumentQuoteHistory(ctx, i.ID)
	if err != nil || len(history) != 2 || history[0].ObservationKind != "realtime" || history[1].ObservationKind != "close" || !history[1].FetchedAt.Equal(at) {
		t.Fatalf("realtime/close history: %+v %v", history, err)
	}
}

func TestRefreshKeepsConvertedRevisionOrderAcrossLegacyUpgrade(t *testing.T) {
	ctx := t.Context()
	db, s, p, _, _ := newRefreshFixture(t)
	p.instruments["GC=F"] = p.instruments["QQQ"]
	s.SetMarketDataRegistry(NewMarketDataRegistry(p, &refreshAliasProvider{key: YahooFinanceProviderKey, target: p}))
	i, err := s.fixtureCreateInstrument(ctx, InstrumentInput{Name: "Gold", Type: "precious_metal", QuoteCurrency: "CNY",
		QuoteSource: "provider", ProviderKey: YahooFinanceProviderKey, ProviderSymbol: "GC=F",
		MarketCode: domain.MetalFuturesMarket, MetalTemplate: "gold", QuantityUnit: "g"})
	if err != nil {
		t.Fatal(err)
	}
	refresh := func(status RefreshStatus) {
		t.Helper()
		result, err := s.RefreshInstrument(ctx, i.ID)
		if err != nil {
			t.Fatal(err)
		}
		assertRefreshStatus(t, result, instrumentTargetKey(i.ID), status)
	}
	refresh(RefreshFetched)
	// The previous app could reprice the same raw observation several times
	// as exchange rates changed, all before binding revisions were recorded.
	if _, err := db.SQL.ExecContext(ctx, "UPDATE instrument_quotes SET binding_revision=NULL, revision=4 WHERE instrument_id=?", i.ID.String()); err != nil {
		t.Fatal(err)
	}
	refresh(RefreshFetched)
	refresh(RefreshCached)
	q, err := s.CurrentInstrumentQuote(ctx, i.ID)
	if err != nil || q == nil || q.BindingRevision != 1 || q.Revision != 5 {
		t.Fatalf("new conversion hidden by a legacy revision: %+v %v", q, err)
	}
	snapshot, err := s.repository.ReadPortfolioSnapshot(ctx, domain.AccountFilter{})
	if err != nil || len(snapshot.InstrumentQuotes) != 1 || snapshot.InstrumentQuotes[0].ID != q.ID {
		t.Fatalf("SQL current conversion: %+v %v", snapshot.InstrumentQuotes, err)
	}
}
