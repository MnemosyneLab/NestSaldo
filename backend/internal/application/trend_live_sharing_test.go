package application

import (
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
)

func TestNetWorthTrendSharesLiveOverviewValuationAndInvalidatesCorrectly(t *testing.T) {
	// Deliberately serial because enableReviewSQLMetrics installs a global SQL stats collector.
	s, db, owner, now := overviewFixture(t)
	ctx := t.Context()

	cash := overviewAccount(t, s, owner, "Cash", "bank_account", "asset", "balance", "CNY", "100")
	broker := overviewAccount(t, s, owner, "Broker", "brokerage", "asset", "holdings", "CNY", "")
	stock, err := s.fixtureCreateInstrument(ctx, InstrumentInput{Name: "Provider ETF", Type: "etf", QuoteCurrency: "CNY", QuoteSource: "provider", ProviderKey: "synthetic", ProviderSymbol: "SYN"})
	if err != nil {
		t.Fatal(err)
	}
	holding, err := s.fixtureCreateHolding(ctx, HoldingInput{AccountID: broker.Account.ID.String(), InstrumentID: stock.ID.String(), Quantity: "10"})
	if err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 8, 1, 12, 0, 0, 0, time.UTC)
	price10, err := domain.ParseUnitPrice("10")
	if err != nil {
		t.Fatal(err)
	}
	q1, err := domain.NewInstrumentQuote(stock, domain.InstrumentQuoteInput{
		UnitPrice:  price10,
		SourceKind: domain.QuoteSourceProvider,
		SourceKey:  "synthetic",
		QuotedAt:   *now,
	}, *now)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.repository.AppendInstrumentQuote(ctx, q1); err != nil {
		t.Fatal(err)
	}
	if _, err := s.CaptureSyntheticOriginWithCosts(ctx, "UTC", map[domain.HoldingID]string{holding.ID: "10"}); err != nil {
		t.Fatal(err)
	}

	*now = time.Date(2026, 8, 5, 10, 0, 0, 0, time.UTC)
	price12, err := domain.ParseUnitPrice("12")
	if err != nil {
		t.Fatal(err)
	}
	q2, err := domain.NewInstrumentQuote(stock, domain.InstrumentQuoteInput{
		UnitPrice:  price12,
		SourceKind: domain.QuoteSourceProvider,
		SourceKey:  "synthetic",
		QuotedAt:   time.Date(2026, 8, 5, 9, 0, 0, 0, time.UTC),
	}, *now)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.repository.AppendInstrumentQuote(ctx, q2); err != nil {
		t.Fatal(err)
	}
	if err := s.ensureClosedDaySnapshots(ctx, "2026-08-01", "2026-08-04"); err != nil {
		t.Fatal(err)
	}
	s.SetQuoteCacheTTL(4 * time.Hour)

	metrics := enableReviewSQLMetrics(t, reviewFullPipelineFixture{db: db, dbPath: db.Path})

	// 1. Filtered Overview must NOT populate the unfiltered live NetWorth cache.
	otherMember, err := s.CreateMember(ctx, "Empty Member")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.Overview(ctx, domain.AccountFilter{MemberID: &otherMember.ID}); err != nil {
		t.Fatal(err)
	}
	trendAfterFiltered, err := s.NetWorthTrend(WithReadOnlyTrend(ctx), domain.TrendRange("2026-08-03:2026-08-05"))
	if err != nil {
		t.Fatal(err)
	}
	lastPoint := trendAfterFiltered.Points[len(trendAfterFiltered.Points)-1]
	if !lastPoint.Current || lastPoint.NetWorth == nil || lastPoint.NetWorth.CanonicalAmount() != "220" {
		t.Fatalf("filtered Overview polluted NetWorthTrend: %+v", lastPoint)
	}

	// 2. Unfiltered Overview populates shared live valuation; subsequent NetWorthTrend
	// reuses it with ZERO latest-quote window scans and exact parity with a fresh service.
	overview, err := s.Overview(ctx, domain.AccountFilter{})
	if err != nil {
		t.Fatal(err)
	}
	metrics.reset()
	sharedTrend, err := s.NetWorthTrend(WithReadOnlyTrend(ctx), domain.TrendRange("2026-08-01:2026-08-05"))
	if err != nil {
		t.Fatal(err)
	}
	trendSQL := metrics.snapshot(20)
	for _, stmt := range trendSQL.statements {
		if strings.Contains(stmt.query, "WITH candidates AS") {
			t.Fatalf("NetWorthTrend after Overview re-ran latest-quote window query: %s", stmt.query)
		}
		if strings.Contains(stmt.query, "FROM activities") {
			t.Fatalf("NetWorthTrend after Overview queried activities: %s", stmt.query)
		}
	}

	freshSvc := NewService(sqlite.NewRepository(db))
	freshSvc.setClock(s.clock)
	freshSvc.SetQuoteCacheTTL(4 * time.Hour)
	freshTrend, err := freshSvc.NetWorthTrend(WithReadOnlyTrend(ctx), domain.TrendRange("2026-08-01:2026-08-05"))
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(sharedTrend, freshTrend) {
		t.Fatalf("shared NetWorthTrend differs from fresh:\ngot:  %+v\nwant: %+v", sharedTrend, freshTrend)
	}
	sharedCurrent := sharedTrend.Points[len(sharedTrend.Points)-1]
	if !sharedCurrent.Current || !sharedCurrent.CutoffAt.Equal(overview.ValuationReadAt) ||
		sharedCurrent.NetWorth == nil || sharedCurrent.NetWorth.CanonicalAmount() != overview.NetWorth.String() ||
		!reflect.DeepEqual(sharedCurrent.DisplayValuation, overview.DisplayValuation) {
		t.Fatalf("current trend point diverges from Overview: point=%+v overview=%+v", sharedCurrent, overview)
	}

	// 3. Range switching on freshSvc (where Overview was never called) also reuses
	// the cached current point on the 2nd call without re-running overviewAt.
	metrics.reset()
	if _, err := freshSvc.NetWorthTrend(WithReadOnlyTrend(ctx), domain.TrendRange("2026-08-03:2026-08-05")); err != nil {
		t.Fatal(err)
	}
	for _, stmt := range metrics.snapshot(20).statements {
		if strings.Contains(stmt.query, "WITH candidates AS") {
			t.Fatalf("repeated NetWorthTrend range switch re-ran latest-quote query: %s", stmt.query)
		}
	}

	// 4. Range excluding today never adds a current point or runs overviewAt.
	s.clearLiveNetWorthCache()
	metrics.reset()
	closedOnly, err := s.NetWorthTrend(WithReadOnlyTrend(ctx), domain.TrendRange("2026-08-01:2026-08-04"))
	if err != nil {
		t.Fatal(err)
	}
	if len(closedOnly.Points) != 4 || closedOnly.Points[len(closedOnly.Points)-1].Current {
		t.Fatalf("closed-only range unexpectedly included current point: %+v", closedOnly.Points)
	}
	for _, stmt := range metrics.snapshot(20).statements {
		if strings.Contains(stmt.query, "WITH candidates AS") {
			t.Fatalf("closed-only range ran live overview query: %s", stmt.query)
		}
	}

	// 5. Quote TTL expiry invalidates cached live valuation so staleCount updates.
	if _, err := s.Overview(ctx, domain.AccountFilter{}); err != nil {
		t.Fatal(err)
	}
	// Quote was at 09:00, TTL is 4h -> stale at 13:00.
	*now = time.Date(2026, 8, 5, 13, 0, 0, 0, time.UTC)
	staleTrend, err := s.NetWorthTrend(WithReadOnlyTrend(ctx), domain.TrendRange("2026-08-04:2026-08-05"))
	if err != nil {
		t.Fatal(err)
	}
	stalePoint := staleTrend.Points[len(staleTrend.Points)-1]
	if stalePoint.DisplayValuation.NetWorth.Quality.StaleCount == 0 {
		t.Fatalf("expected stale quote after TTL expiry, got quality=%+v", stalePoint.DisplayValuation.NetWorth.Quality)
	}

	// 6. Write invalidation reflects updated balance immediately.
	if _, err := s.Overview(ctx, domain.AccountFilter{}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.RecordChange(ctx, domain.MoneyAddedInput{
		HouseholdID: cash.Account.HouseholdID,
		AccountID:   cash.Account.ID,
		Amount:      mustMoney(t, "50", "CNY"),
		Reason:      domain.ReasonIncome,
		EffectiveAt: *now,
	}); err != nil {
		t.Fatal(err)
	}
	afterWrite, err := s.NetWorthTrend(WithReadOnlyTrend(ctx), domain.TrendRange("2026-08-04:2026-08-05"))
	if err != nil {
		t.Fatal(err)
	}
	if got := afterWrite.Points[len(afterWrite.Points)-1].NetWorth.CanonicalAmount(); got != "270" {
		t.Fatalf("NetWorthTrend after write = %s, want 270", got)
	}

	// 7. Midnight rollover invalidates cached live valuation for the new local date.
	if _, err := s.Overview(ctx, domain.AccountFilter{}); err != nil {
		t.Fatal(err)
	}
	*now = time.Date(2026, 8, 6, 0, 5, 0, 0, time.UTC)
	nextDayTrend, err := s.NetWorthTrend(WithReadOnlyTrend(ctx), domain.TrendRange("2026-08-05:2026-08-06"))
	if err != nil {
		t.Fatal(err)
	}
	nextDayPoint := nextDayTrend.Points[len(nextDayTrend.Points)-1]
	if !nextDayPoint.Current || nextDayPoint.LocalDate != "2026-08-06" || !nextDayPoint.CutoffAt.Equal(*now) {
		t.Fatalf("midnight rollover reused previous day live point: %+v", nextDayPoint)
	}
}
