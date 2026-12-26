package application

import (
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
)

func TestRefreshSameTimeCorrections(t *testing.T) {
	for _, tc := range []struct {
		name  string
		hours []int
	}{
		{"hourly", []int{0, 1, 2, 3}},
		{"clock adjusted", []int{0, 2, 1, 3}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx := t.Context()
			_, s, p, _, i := newRefreshFixture(t)
			at := s.clock()
			var previousPrice, previousRate string
			for step, want := range []struct {
				price, rate string
				status      RefreshStatus
			}{
				{"100", "1.25", RefreshFetched},
				{"110", "1.3", RefreshFetched},
				{"100", "1.25", RefreshFetched},
				{"100", "1.25", RefreshCached},
			} {
				now := at.Add(time.Duration(tc.hours[step]) * time.Hour)
				s.setClock(func() time.Time { return now })
				asset, fx := p.instruments["QQQ"], p.fx["USD/CNY"]
				asset.quote.Price = mustUnitPrice(t, want.price)
				rate, err := domain.ParseFxRate(want.rate)
				if err != nil {
					t.Fatal(err)
				}
				fx.quote.Rate = rate
				p.instruments["QQQ"], p.fx["USD/CNY"] = asset, fx
				result, err := s.RefreshAll(ctx)
				if err != nil {
					t.Fatal(err)
				}
				assertRefreshStatus(t, result, instrumentTargetKey(i.ID), want.status)
				assertRefreshStatus(t, result, "fx:CNY/USD", want.status)
				q, err := s.CurrentInstrumentQuote(ctx, i.ID)
				if err != nil || q == nil || q.UnitPrice.Canonical() != want.price || !q.FetchedAt.Equal(now) {
					t.Fatalf("step %d current instrument = %+v, err = %v", step, q, err)
				}
				f, err := s.CurrentFXQuote(ctx, "USD", "CNY")
				if err != nil || f == nil || f.Rate.Canonical() != want.rate || !f.FetchedAt.Equal(now) {
					t.Fatalf("step %d current FX = %+v, err = %v", step, f, err)
				}
				if q.Revision != min(step+1, 3) || f.Revision != q.Revision {
					t.Fatalf("step %d revisions = %d, %d", step, q.Revision, f.Revision)
				}
				if want.status == RefreshCached {
					if previousPrice != q.ID.String() || previousRate != f.ID.String() {
						t.Fatal("repeated observation replaced current quotes")
					}
				} else if step > 0 && (q.SupersedesQuoteID == nil || *q.SupersedesQuoteID != previousPrice || f.SupersedesQuoteID == nil || *f.SupersedesQuoteID != previousRate) {
					t.Fatalf("step %d correction skipped its predecessor", step)
				}
				previousPrice, previousRate = q.ID.String(), f.ID.String()
				snapshot, err := s.repository.ReadPortfolioSnapshot(ctx, domain.AccountFilter{})
				if err != nil || len(snapshot.InstrumentQuotes) != 1 || len(snapshot.FXQuotes) != 1 ||
					snapshot.InstrumentQuotes[0].ID != q.ID || snapshot.FXQuotes[0].ID != f.ID {
					t.Fatalf("step %d SQL disagrees with direct reads: %+v %+v %v", step, snapshot.InstrumentQuotes, snapshot.FXQuotes, err)
				}
			}
			assets, err := s.InstrumentQuoteHistory(ctx, i.ID)
			if err != nil || len(assets) != 3 {
				t.Fatalf("instrument history = %+v, err = %v", assets, err)
			}
			rates, err := s.FXQuoteHistory(ctx)
			if err != nil || len(rates) != 3 {
				t.Fatalf("FX history = %+v, err = %v", rates, err)
			}
			for _, q := range assets {
				if q.Revision < 3 && !q.FetchedAt.Equal(q.CreatedAt) {
					t.Errorf("old price refreshed: %+v", q)
				}
			}
			for _, q := range rates {
				if q.Revision < 3 && !q.FetchedAt.Equal(q.CreatedAt) {
					t.Errorf("old FX refreshed: %+v", q)
				}
			}
			for _, observations := range [][]domain.QuoteSeriesPoint{instrumentSeriesObservations(assets), fxSeriesObservations(rates, "USD", "CNY")} {
				points := chartQuotePoints(observations, domain.Trend30Days, time.UTC)
				if len(points) != 1 || points[0].Revision != 3 {
					t.Errorf("chart should show the third revision: %+v", points)
				}
			}
		})
	}
}

func TestRefreshCorrectsLegacyRowsThenStartsNewProviderRevisions(t *testing.T) {
	ctx := t.Context()
	db, s, p, _, i := newRefreshFixture(t)
	at := s.clock()
	refresh := func(hour int, delayed bool, want RefreshStatus) {
		t.Helper()
		s.setClock(func() time.Time { return at.Add(time.Duration(hour) * time.Hour) })
		asset, fx := p.instruments["QQQ"], p.fx["USD/CNY"]
		asset.quote.Delayed, fx.quote.Delayed = delayed, delayed
		p.instruments["QQQ"], p.fx["USD/CNY"] = asset, fx
		result, err := s.RefreshAll(ctx)
		if err != nil {
			t.Fatal(err)
		}
		assertRefreshStatus(t, result, instrumentTargetKey(i.ID), want)
		assertRefreshStatus(t, result, "fx:CNY/USD", want)
	}
	refresh(0, false, RefreshFetched)
	refresh(1, true, RefreshFetched)
	// Old builds stored all same-time versions as revision one.
	for _, table := range []string{"instrument_quotes", "fx_quotes"} {
		if _, err := db.SQL.ExecContext(ctx, "UPDATE "+table+" SET revision = 1, supersedes_quote_id = NULL"); err != nil {
			t.Fatal(err)
		}
	}
	refresh(2, false, RefreshFetched)
	refresh(3, false, RefreshCached)
	// Identical observations from a new symbol and a new FX provider
	// each start a new chain, even with a corrected quote at the same instant.
	if _, err := s.UpdateInstrument(ctx, i.ID, InstrumentInput{ProviderSymbol: "NEW"}); err != nil {
		t.Fatal(err)
	}
	p.instruments["NEW"] = p.instruments["QQQ"]
	s.SetMarketDataRegistry(NewMarketDataRegistry(p, &refreshAliasProvider{key: "alternate", target: p}))
	if err := s.SetFXProvider("alternate"); err != nil {
		t.Fatal(err)
	}
	refresh(4, false, RefreshFetched)
	price, err := s.CurrentInstrumentQuote(ctx, i.ID)
	if err != nil || price == nil || price.BindingRevision != 2 || price.Revision != 1 || price.SupersedesQuoteID != nil {
		t.Fatalf("new binding: %+v %v", price, err)
	}
	fx, err := s.CurrentFXQuote(ctx, "USD", "CNY")
	if err != nil || fx == nil || fx.SourceKey != "alternate" || fx.Revision != 1 || fx.SupersedesQuoteID != nil {
		t.Fatalf("new provider: %+v %v", fx, err)
	}
	assets, err := s.InstrumentQuoteHistory(ctx, i.ID)
	if err != nil || len(assets) != 4 || assets[1].Revision != 2 || assets[1].Delayed {
		t.Fatalf("instrument history: %+v %v", assets, err)
	}
	rates, err := s.FXQuoteHistory(ctx)
	if err != nil || len(rates) != 4 || rates[1].Revision != 2 || rates[1].Delayed {
		t.Fatalf("FX history: %+v %v", rates, err)
	}
	for _, observations := range [][]domain.QuoteSeriesPoint{instrumentSeriesObservations(assets), fxSeriesObservations(rates, "USD", "CNY")} {
		points := chartQuotePoints(observations, domain.Trend30Days, time.UTC)
		if len(points) != 1 || points[0].ID != observations[0].ID {
			t.Errorf("correction from earlier binding/provider won: %+v", points)
		}
	}
}

func TestRefreshSameTimeFXDirectionChange(t *testing.T) {
	ctx := t.Context()
	_, s, p, _, _ := newRefreshFixture(t)
	reverse := p.fx["USD/CNY"]
	reverse.quote.BaseCurrency, reverse.quote.QuoteCurrency = "CNY", "USD"
	reverse.quote.Rate, _ = domain.ParseFxRate("0.145")
	p.fx["CNY/USD"] = reverse
	for step, pair := range [][2]string{{"USD", "CNY"}, {"CNY", "USD"}, {"USD", "CNY"}} {
		result, err := s.RefreshFX(ctx, pair[0], pair[1])
		if err != nil {
			t.Fatal(err)
		}
		assertRefreshStatus(t, result, "fx:CNY/USD", RefreshFetched)
		quote, err := s.CurrentFXQuote(ctx, "USD", "CNY")
		if err != nil || quote == nil || quote.Revision != step+1 || quote.BaseCurrency.String() != pair[0] {
			t.Fatalf("step %d current FX: %+v %v", step, quote, err)
		}
	}
}

func TestRefreshDoesNotDeduplicateAgainstDailyFXReference(t *testing.T) {
	ctx := t.Context()
	_, s, p, _, i := newRefreshFixture(t)
	at := s.clock()
	if _, err := s.repository.(*sqlite.Repository).CommitFXHistory(ctx, sqlite.FXHistoryCommit{
		HouseholdID: i.HouseholdID, ProviderKey: p.key, BaseCurrency: "USD", QuoteCurrency: "CNY", Status: "mapped", FetchedAt: at,
		Observations: []sqlite.FXHistoryObservation{{MarketDate: at.Format(time.DateOnly), Rate: "6.9", Kind: "daily_reference", ValueEffectiveAt: at}},
	}); err != nil {
		t.Fatal(err)
	}
	s.setClock(func() time.Time { return at.Add(time.Minute) })
	result, err := s.RefreshAll(ctx)
	if err != nil {
		t.Fatal(err)
	}
	assertRefreshStatus(t, result, "fx:CNY/USD", RefreshFetched)
	history, err := s.FXQuoteHistory(ctx)
	if err != nil || len(history) != 2 || history[0].ObservationKind != "latest" || history[1].ObservationKind != "daily_reference" || !history[1].FetchedAt.Equal(at) {
		t.Fatalf("latest/reference history: %+v %v", history, err)
	}
}
