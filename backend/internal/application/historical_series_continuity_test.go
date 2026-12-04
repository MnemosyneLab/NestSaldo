package application

import (
	"reflect"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
)

func TestNovemberHistoricalSeriesConnectsAcrossRecordedClosures(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		anchor, from, closed, to, kind, observation string
	}{
		{"2026-11-06", "2026-11-08", "2026-11-09", "2026-11-10", "etf", "close"},
		{"2026-11-25", "2026-11-25", "2026-11-26", "2026-11-27", "mutual_fund", "nav"},
	} {
		t.Run(tc.closed, func(t *testing.T) {
			ctx := t.Context()
			s, _, owner, now := overviewFixture(t)
			opening, err := time.Parse(time.DateOnly, tc.anchor)
			if err != nil {
				t.Fatal(err)
			}
			*now = opening.Add(12 * time.Hour)
			account := overviewAccount(t, s, owner, "Synthetic holiday holding", "brokerage", "asset", "holdings", "CNY", "")
			instrument, err := s.fixtureCreateInstrument(ctx, InstrumentInput{
				Name: "Synthetic holiday instrument", Type: tc.kind, QuoteCurrency: "CNY", QuoteSource: "agent",
			})
			if err != nil {
				t.Fatal(err)
			}
			holding, err := s.fixtureCreateHolding(ctx, HoldingInput{
				AccountID: account.Account.ID.String(), InstrumentID: instrument.ID.String(), Quantity: "10",
			})
			if err != nil {
				t.Fatal(err)
			}
			quote := AgentMarketDataItem{
				InstrumentID: instrument.ID.String(), Currency: "CNY", Kind: tc.observation,
				Date: tc.anchor, Timezone: "UTC", Value: "2", SourceTitle: "Synthetic closing valuation",
			}
			anchor, err := s.ImportAgentMarketData(ctx, domain.NewActivityID().String(), AgentMarketDataInput{Items: []AgentMarketDataItem{quote}})
			if err != nil {
				t.Fatal(err)
			}
			if _, err := s.CaptureSyntheticOriginWithCosts(ctx, "UTC", map[domain.HoldingID]string{holding.ID: "2"}); err != nil {
				t.Fatal(err)
			}
			*now = time.Date(2026, 12, 4, 12, 0, 0, 0, time.UTC)
			quote.Date = tc.to
			if _, err := s.ImportAgentMarketData(ctx, domain.NewActivityID().String(), AgentMarketDataInput{Items: []AgentMarketDataItem{quote}}); err != nil {
				t.Fatal(err)
			}
			before, err := s.HistoricalOverviewSeries(ctx, tc.from, tc.to)
			if err != nil {
				t.Fatal(err)
			}
			if len(before.Points) != 3 || before.Points[1].DisplayValuation.NetWorth.Quality.CarriedCount != 1 {
				t.Fatalf("an unconfirmed closure must remain carried: %+v", before.Points)
			}

			closure := AgentMarketDataItem{
				InstrumentID: instrument.ID.String(), Kind: "closed", Date: tc.closed,
				Timezone: "UTC", SourceTitle: "Synthetic market closure",
			}
			imported, err := s.ImportAgentMarketData(ctx, domain.NewActivityID().String(), AgentMarketDataInput{Items: []AgentMarketDataItem{closure}})
			if err != nil {
				t.Fatal(err)
			}
			after, err := s.HistoricalOverviewSeries(ctx, tc.from, tc.to)
			if err != nil {
				t.Fatal(err)
			}
			if len(after.Points) != 3 {
				t.Fatalf("expected three daily points: %+v", after.Points)
			}
			for i, point := range after.Points {
				v := point.DisplayValuation.NetWorth
				if v.Total == nil || v.Total.Amount != "20" || v.Quality.Coverage != domain.CoverageVerified ||
					v.Quality.CarriedCount != 0 || point.ConnectNetWorth != (i > 0) {
					t.Fatalf("expected verified continuity around the closure: %+v", point)
				}
			}

			retraction := AgentMarketDataItem{
				Operation: "retract", TargetQuoteID: imported.QuoteIDs[0], SourceTitle: "Synthetic closure withdrawn",
			}
			if _, err := s.ImportAgentMarketData(ctx, domain.NewActivityID().String(), AgentMarketDataInput{Items: []AgentMarketDataItem{retraction}}); err != nil {
				t.Fatal(err)
			}
			withdrawn, err := s.HistoricalOverviewSeries(ctx, tc.from, tc.to)
			if err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(withdrawn.Points, before.Points) || withdrawn.Points[1].NetWorth != nil {
				t.Fatalf("withdrawing the closure must restore unverified price coverage: %+v", withdrawn.Points)
			}

			retraction.TargetQuoteID = anchor.QuoteIDs[0]
			retraction.SourceTitle = "Synthetic anchor price withdrawn"
			if _, err := s.ImportAgentMarketData(ctx, domain.NewActivityID().String(), AgentMarketDataInput{Items: []AgentMarketDataItem{retraction}}); err != nil {
				t.Fatal(err)
			}
			gap, err := s.HistoricalOverviewSeries(ctx, tc.from, tc.to)
			if err != nil {
				t.Fatal(err)
			}
			if len(gap.Points) != 3 || gap.Points[1].DisplayValuation.NetWorth.Total != nil || gap.Points[1].ConnectNetWorth ||
				gap.Points[2].DisplayValuation.NetWorth.Total == nil || gap.Points[2].ConnectNetWorth {
				t.Fatalf("a missing price must break the line until the next close: %+v", gap.Points)
			}
		})
	}
}

func TestHistoricalSeriesConnectsYahooAndAgentCloses(t *testing.T) {
	t.Parallel()
	s, db, owner, now := overviewFixture(t)
	ctx := t.Context()
	broker := overviewAccount(t, s, owner, "Synthetic broker", "brokerage", "asset", "holdings", "CNY", "")
	i, err := s.fixtureCreateInstrument(ctx, InstrumentInput{Name: "Synthetic stock", Type: "stock", QuoteCurrency: "CNY", QuoteSource: "provider", ProviderKey: "yahoo_finance", ProviderSymbol: "SYNTHETIC"})
	if err != nil {
		t.Fatal(err)
	}
	h, err := s.fixtureCreateHolding(ctx, HoldingInput{AccountID: broker.Account.ID.String(), InstrumentID: i.ID.String(), Quantity: "1"})
	if err != nil {
		t.Fatal(err)
	}
	_, err = s.repository.(*sqlite.Repository).CommitInstrumentHistory(ctx, sqlite.InstrumentHistoryCommit{
		HouseholdID: i.HouseholdID, InstrumentID: i.ID, ProviderKey: "yahoo_finance", ProviderSymbol: "SYNTHETIC", QuoteCurrency: "CNY", Status: "mapped", SourcePolicy: domain.YahooRawClosePriceBasis, FetchedAt: *now,
		Observations:   []sqlite.InstrumentHistoryObservation{{MarketDate: "2026-08-01", Value: "100", Currency: "CNY", Kind: "close", ValueEffectiveAt: *now, PriceBasis: domain.YahooRawClosePriceBasis, TimestampBasis: "session_close"}},
		VerifiedRanges: []sqlite.DateSpan{{Start: "2026-08-01", End: "2026-08-01"}},
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.CaptureSyntheticOriginWithCosts(ctx, "UTC", map[domain.HoldingID]string{h.ID: "100"}); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 8, 4, 12, 0, 0, 0, time.UTC)
	if _, err := s.ImportAgentMarketData(ctx, domain.NewActivityID().String(), AgentMarketDataInput{Items: []AgentMarketDataItem{{InstrumentID: i.ID.String(), Currency: "CNY", Date: "2026-08-02", Timezone: "UTC", Kind: "close", Value: "101", SourceTitle: "Synthetic Agent close"}}}); err != nil {
		t.Fatal(err)
	}
	if _, err := db.SQL.Exec(`PRAGMA query_only=ON`); err != nil {
		t.Fatal(err)
	}
	out, err := s.HistoricalOverviewSeries(ctx, "2026-08-01", "2026-08-02")
	if err != nil {
		t.Fatal(err)
	}
	wantOverviewAmount(t, out.Points[0].Assets, "100")
	wantOverviewAmount(t, out.Points[1].Assets, "101")
	last := out.Points[1]
	if last.BasisChanged || last.ScopeChanged || !last.ConnectAssets || !last.ConnectLiabilities || !last.ConnectNetWorth {
		t.Fatalf("cross-source close disconnected: %+v", last)
	}
	original, err := s.HistoricalOverview(ctx, "2026-08-01", "2026-08-02")
	if err != nil || !reflect.DeepEqual(original, out.Overview) {
		t.Fatalf("endpoint facts changed: %v", err)
	}
}

func TestHistoricalSeriesPriceUnitsRetainRealDiscontinuities(t *testing.T) {
	t.Parallel()
	i := domain.Instrument{Type: domain.InstrumentStock}
	base := domain.InstrumentQuote{Currency: "USD", ObservationKind: "close", PriceBasis: domain.YahooRawClosePriceBasis, TimestampBasis: "session_close", SourceKind: domain.QuoteSourceProvider, SourceKey: "yahoo_finance", SourcePolicyVersion: "yahoo_policy", BindingRevision: 1}
	first := seriesEvidenceBasis(seriesPriceBasis(i, base))
	for _, tc := range []struct {
		name   string
		change func(*domain.InstrumentQuote)
		same   bool
	}{
		{"Agent date label", func(q *domain.InstrumentQuote) {
			q.SourceKind = domain.QuoteSourceAgent
			q.SourceKey = "agent"
			q.PriceBasis = "agent_raw_close_v1"
			q.TimestampBasis = "date_label"
			q.SourcePolicyVersion = "agent_policy"
		}, true},
		{"manual dated close", func(q *domain.InstrumentQuote) {
			q.SourceKind = domain.QuoteSourceManual
			q.SourceKey = ""
			q.TimestampBasis = "source_timestamp"
		}, true},
		{"currency", func(q *domain.InstrumentQuote) { q.Currency = "SGD" }, false},
		{"adjusted close", func(q *domain.InstrumentQuote) { q.PriceBasis = "adjusted_close" }, false},
		{"unknown basis", func(q *domain.InstrumentQuote) { q.PriceBasis = "unknown" }, false},
		{"unknown raw_close alias", func(q *domain.InstrumentQuote) { q.PriceBasis = "raw_close" }, false},
		{"binding", func(q *domain.InstrumentQuote) { q.BindingRevision++ }, false},
		{"split", func(q *domain.InstrumentQuote) { q.SplitFactor = "2" }, false},
		{"no split", func(q *domain.InstrumentQuote) { q.SplitFactor = "1.00" }, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			q := base
			tc.change(&q)
			if same := first == seriesEvidenceBasis(seriesPriceBasis(i, q)); same != tc.same {
				t.Fatalf("same unit=%v, want %v", same, tc.same)
			}
		})
	}
}
