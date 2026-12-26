package application

import (
	"context"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
)

func commitCryptoClose(t *testing.T, repo *sqlite.Repository, instrument domain.Instrument, at time.Time, price string) domain.InstrumentQuote {
	t.Helper()
	ctx := context.Background()
	key := pointerText(instrument.ProviderKey)
	adapter, policy, basis := "coingecko", domain.CoinGeckoDailyPriceBasis, TimestampBasisObservedPublication
	effective := at.Truncate(24 * time.Hour)
	if key == YahooFinanceProviderKey {
		adapter, policy, basis = "yahoo_chart", string(PriceBasisYahooClose), TimestampBasisPolicyDerived
		effective = effective.Add(24*time.Hour - time.Millisecond)
	}
	date := at.Format(time.DateOnly)
	wrote, err := repo.CommitInstrumentHistory(ctx, sqlite.InstrumentHistoryCommit{
		HouseholdID: instrument.HouseholdID, InstrumentID: instrument.ID, ProviderKey: key,
		ProviderSymbol: pointerText(instrument.ProviderSymbol), QuoteCurrency: "USD", Market: "CRYPTO",
		Status: "mapped", Adapter: adapter, SourcePolicy: policy, FetchedAt: at.Add(24 * time.Hour),
		Observations: []sqlite.InstrumentHistoryObservation{{
			MarketDate: date, Value: price, Currency: "USD", ValueEffectiveAt: effective,
			Kind: string(InstrumentObservationClose), PriceBasis: policy, TimestampBasis: string(basis),
		}},
		VerifiedRanges: []sqlite.DateSpan{{Start: date, End: date}},
	})
	if err != nil || wrote.PersistedObservations != 1 || wrote.NewRevisions != 1 {
		t.Fatalf("%s commit %+v, %v", date, wrote, err)
	}
	quotes, err := repo.ListInstrumentQuotes(ctx, instrument.ID)
	if err != nil || len(quotes) == 0 {
		t.Fatalf("expected stored close, got %+v %v", quotes, err)
	}
	quote := quotes[0]
	if quote.SourceKey != key || quote.BindingRevision != 1 || quote.EffectiveDate != date || quote.UnitPrice.Canonical() != price {
		t.Fatalf("%s: wrong quote %+v", date, quote)
	}
	return quote
}

func checkCryptoClose(t *testing.T, s *Service, phase string, quote domain.InstrumentQuote) {
	t.Helper()
	snap, _, err := s.BuildDailyValuationSnapshot(context.Background(), quote.EffectiveDate)
	if err != nil {
		t.Fatal(err)
	}
	for _, item := range snap.Items {
		if item.InstrumentID == nil || *item.InstrumentID != quote.InstrumentID {
			continue
		}
		if item.NativeAmount != quote.UnitPrice.Canonical() || item.NativeCurrency != "USD" || item.QuoteID == nil || *item.QuoteID != quote.ID.String() {
			t.Errorf("%s %s: want %s %s USD quote %s, got %s %s quote %s", phase, quote.EffectiveDate, quote.SourceKey, quote.UnitPrice.Canonical(), quote.ID, item.NativeAmount, item.NativeCurrency, pointerText(item.QuoteID))
		}
		return
	}
	t.Fatalf("%s: missing ETH holding", quote.EffectiveDate)
}

func TestHistoricalProviderReselectionPreservesDailyQuotes(t *testing.T) {
	t.Parallel()
	gecko := InstrumentInput{ProviderKey: CoinGeckoProviderKey, ProviderSymbol: "ethereum"}
	yahoo := InstrumentInput{ProviderKey: YahooFinanceProviderKey, ProviderSymbol: "ETH-USD"}
	for _, routes := range [][]InstrumentInput{{gecko, yahoo, gecko}, {yahoo, gecko, yahoo}} {
		t.Run(routes[0].ProviderKey, func(t *testing.T) {
			ctx := context.Background()
			s, repo, _, eth := newSyncFixture(t)
			now := time.Date(2026, 9, 7, 1, 0, 0, 0, time.UTC)
			clock := func() time.Time { return now }
			s.setClock(clock)
			var quotes []domain.InstrumentQuote
			for i, price := range []string{"101", "202", "122", "123"} {
				if i < len(routes) {
					saved, err := s.UpdateInstrument(ctx, eth.ID, routes[i])
					if err != nil || saved.ProviderBindingRevision != 1 || pointerText(saved.ProviderKey) != routes[i].ProviderKey {
						t.Fatalf("switch to %s: %+v %v", routes[i].ProviderKey, saved, err)
					}
					eth = saved
				}
				quotes = append(quotes, commitCryptoClose(t, repo, eth, now, price))
				now = now.AddDate(0, 0, 1)
			}
			check := func(phase string) {
				t.Helper()
				for _, quote := range quotes {
					checkCryptoClose(t, s, phase, quote)
				}
			}
			check("fresh")
			path := repo.Path()
			if err := s.CloseDatabase(); err != nil {
				t.Fatal(err)
			}
			db, err := sqlite.OpenExisting(path)
			if err != nil {
				t.Fatal(err)
			}
			defer db.Close()
			s = NewService(sqlite.NewRepository(db))
			s.setClock(clock)
			check("reopened")
			if n, err := s.RebuildHistoricalSnapshots(ctx, "2026-09-07", "2026-09-10"); err != nil || n != 0 {
				t.Fatalf("rebuild changed stored evidence: %d %v", n, err)
			}
			check("rebuilt")
		})
	}
}

func TestHistoricalProviderSelectionOrderAndSource(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	s, repo, _, eth := newSyncFixture(t)
	origin, err := s.HistoryOrigin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	at := time.Date(2026, 9, 7, 1, 0, 0, 0, time.UTC)
	now := at
	s.setClock(func() time.Time { return now })
	yahoo := InstrumentInput{ProviderKey: YahooFinanceProviderKey, ProviderSymbol: "ETH-USD"}
	gecko := InstrumentInput{ProviderKey: CoinGeckoProviderKey, ProviderSymbol: "ethereum"}
	change := func(input InstrumentInput) {
		t.Helper()
		if _, err := s.UpdateInstrument(ctx, eth.ID, input); err != nil {
			t.Fatal(err)
		}
	}
	change(yahoo)
	change(gecko)
	now = at.Add(30 * time.Minute)
	change(InstrumentInput{QuoteSource: "manual"})
	if _, err := s.PatchInstrument(ctx, eth.ID, InstrumentPatch{
		QuoteSource:    StringField{Op: FieldSet, Value: "provider"},
		ProviderKey:    StringField{Op: FieldSet, Value: gecko.ProviderKey},
		ProviderSymbol: StringField{Op: FieldSet, Value: gecko.ProviderSymbol},
	}); err != nil {
		t.Fatal(err)
	}
	now = at.Add(time.Hour)
	change(yahoo)
	now = at.Add(2 * time.Hour)
	change(InstrumentInput{QuoteSource: "manual"})
	now = at.Add(3 * time.Hour)
	change(InstrumentInput{QuoteSource: "agent", ProviderKey: gecko.ProviderKey, ProviderSymbol: gecko.ProviderSymbol})
	now = at.Add(4 * time.Hour)
	if err := s.SetInstrumentQuoteSource(ctx, eth.ID, "provider"); err != nil {
		t.Fatal(err)
	}
	now = at.Add(5 * time.Hour)
	change(InstrumentInput{Name: "Updated display name"})
	for _, tc := range []struct {
		offset time.Duration
		source domain.QuoteSourceKind
		key    string
	}{
		{-time.Millisecond, domain.QuoteSourceProvider, CoinGeckoProviderKey},
		{0, domain.QuoteSourceProvider, CoinGeckoProviderKey},
		{30 * time.Minute, domain.QuoteSourceProvider, CoinGeckoProviderKey},
		{time.Hour, domain.QuoteSourceProvider, YahooFinanceProviderKey},
		{2 * time.Hour, domain.QuoteSourceManual, ""},
		{3 * time.Hour, domain.QuoteSourceAgent, ""},
		{4 * time.Hour, domain.QuoteSourceProvider, CoinGeckoProviderKey},
		{5 * time.Hour, domain.QuoteSourceProvider, CoinGeckoProviderKey},
	} {
		cutoff := at.Add(tc.offset)
		snap, err := (HistoricalReplay{repository: repo}).Snapshot(ctx, origin, cutoff)
		if err != nil {
			t.Fatal(err)
		}
		got, ok := instrumentFromSnapshot(snap, eth.ID)
		if !ok || got.QuoteSource != tc.source || (tc.key != "" && pointerText(got.ProviderKey) != tc.key) {
			t.Errorf("%s got %s %s, want %s %s", cutoff, got.QuoteSource, pointerText(got.ProviderKey), tc.source, tc.key)
		}
	}
	// No Yahoo observation exists. The final reference must come from the
	// selected CoinGecko definition, including on the day of the switches.
	quote := commitCryptoClose(t, repo, eth, at, "123")
	now = at.AddDate(0, 0, 2)
	checkCryptoClose(t, s, "same day", quote)
}

func TestHistoricalProviderLegacyConfirmationIsProspective(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	s, repo, _, eth := newSyncFixture(t)
	origin, err := s.HistoryOrigin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	at := time.Date(2026, 9, 7, 1, 0, 0, 0, time.UTC)
	now := at
	s.setClock(func() time.Time { return now })
	checkHealth := func(want bool) {
		t.Helper()
		report, err := s.ScanMarketDataHealth(ctx)
		if err != nil {
			t.Fatal(err)
		}
		found := false
		for _, issue := range report.Issues {
			if issue.Kind != "unknown_provider_selection" {
				continue
			}
			if issue.InstrumentID != eth.ID.String() || issue.Action != HealthActionInstrumentEditor || issue.Severity != HealthSeverityWarning || issue.Executable || issue.Collapsed {
				t.Fatalf("unexpected warning: %+v", issue)
			}
			found = true
		}
		if found != want {
			t.Errorf("provider selection warning=%t, want %t", found, want)
		}
	}
	checkHealth(false)
	// Reproduce the older write path, which changed the mapping without
	// recording a provider preference observation.
	legacy := eth
	legacy.UpdatedAt = now
	legacy.ProviderKey, legacy.ProviderSymbol = strPtr(YahooFinanceProviderKey), strPtr("ETH-USD")
	if _, err := repo.UpdateInstrument(ctx, legacy); err != nil {
		t.Fatal(err)
	}
	now = at.AddDate(0, 0, 1)
	legacy = eth
	legacy.UpdatedAt = now
	if _, err := repo.UpdateInstrument(ctx, legacy); err != nil {
		t.Fatal(err)
	}
	now = at.AddDate(0, 0, 2)
	if _, err := s.UpdateInstrument(ctx, eth.ID, InstrumentInput{Name: "Legacy test"}); err != nil {
		t.Fatal(err)
	}
	checkHealth(true)
	now = at.AddDate(0, 0, 3)
	current, err := repo.Instrument(ctx, eth.HouseholdID, eth.ID)
	if err != nil {
		t.Fatal(err)
	}
	confirm := instrumentInputFromCurrent(current)
	if _, err := s.UpdateInstrument(ctx, eth.ID, confirm); err != nil {
		t.Fatal(err)
	}
	checkHealth(false)
	now = at.AddDate(0, 0, 4)
	if _, err := s.UpdateInstrument(ctx, eth.ID, confirm); err != nil {
		t.Fatal(err)
	}
	preferences, err := repo.ListInstrumentPreferenceObservations(ctx, eth.HouseholdID)
	if err != nil || len(preferences) != 1 {
		t.Fatalf("expected only the explicit confirmation, got %+v %v", preferences, err)
	}
	for day, want := range []string{YahooFinanceProviderKey, YahooFinanceProviderKey, YahooFinanceProviderKey, CoinGeckoProviderKey, CoinGeckoProviderKey} {
		snap, err := (HistoricalReplay{repository: repo}).Snapshot(ctx, origin, at.AddDate(0, 0, day))
		if err != nil {
			t.Fatal(err)
		}
		got, ok := instrumentFromSnapshot(snap, eth.ID)
		if !ok || pointerText(got.ProviderKey) != want {
			t.Errorf("day %d got %s, want %s", day, pointerText(got.ProviderKey), want)
		}
	}
}

func TestHistoricalProviderDisabledReselectionRollsBack(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	s, repo, _, eth := newSyncFixture(t)
	at := time.Date(2026, 9, 7, 1, 0, 0, 0, time.UTC)
	s.setClock(func() time.Time { return at })
	if _, err := s.UpdateInstrument(ctx, eth.ID, InstrumentInput{ProviderKey: YahooFinanceProviderKey, ProviderSymbol: "ETH-USD"}); err != nil {
		t.Fatal(err)
	}
	path := repo.Path()
	if err := s.CloseDatabase(); err != nil {
		t.Fatal(err)
	}
	db, err := sqlite.OpenExisting(path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.SQL.Exec("UPDATE instrument_provider_bindings SET enabled=0 WHERE instrument_id=? AND provider_key=?", eth.ID, CoinGeckoProviderKey); err != nil {
		t.Fatal(err)
	}
	repo = sqlite.NewRepository(db)
	s = NewService(repo)
	s.setClock(func() time.Time { return at.Add(time.Hour) })
	if _, err := s.UpdateInstrument(ctx, eth.ID, InstrumentInput{ProviderKey: CoinGeckoProviderKey, ProviderSymbol: "ethereum"}); err == nil {
		t.Fatal("selected disabled provider")
	}
	saved, err := repo.Instrument(ctx, eth.HouseholdID, eth.ID)
	if err != nil || pointerText(saved.ProviderKey) != YahooFinanceProviderKey || saved.ProviderBindingRevision != 1 {
		t.Fatalf("partially updated instrument %+v %v", saved, err)
	}
	preferences, err := repo.ListInstrumentPreferenceObservations(ctx, eth.HouseholdID)
	if err != nil || len(preferences) != 1 {
		t.Fatalf("partial preference write: %+v %v", preferences, err)
	}
}

func TestHistoricalProviderEditAcrossMidnightUsesOneInstant(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	s, repo, _, eth := newSyncFixture(t)
	// Singapore's 23:59:59.999, with validation completing on the next day.
	at := time.Date(2026, 9, 7, 15, 59, 59, 999000000, time.UTC)
	now := at
	s.setClock(func() time.Time {
		instant := now
		now = at.Add(time.Millisecond)
		return instant
	})
	saved, err := s.UpdateInstrument(ctx, eth.ID, InstrumentInput{ProviderKey: YahooFinanceProviderKey, ProviderSymbol: "ETH-USD"})
	if err != nil {
		t.Fatal(err)
	}
	observations, err := repo.ListInstrumentPreferenceObservations(ctx, eth.HouseholdID)
	if err != nil || len(observations) != 1 {
		t.Fatalf("observations: %+v %v", observations, err)
	}
	if !saved.UpdatedAt.Equal(at) || !saved.ProviderBindingEffectiveFrom.Equal(at) || !observations[0].EffectiveAt.Equal(at) {
		t.Fatalf("expected %s for edit, binding and observation, got %s %s %s", at, saved.UpdatedAt, saved.ProviderBindingEffectiveFrom, observations[0].EffectiveAt)
	}
}
