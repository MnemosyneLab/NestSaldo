package application

import (
	"testing"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

func TestManualValuationReferenceDatesFollowLedgerCalendar(t *testing.T) {
	t.Parallel()
	service, ctx, bootstrap, setClock := newOnboardedService(t, "manual-reference-dates", nil)
	account := createHoldingsAccount(t, service, ctx, bootstrap.Members[0].ID, "Synthetic brokerage")
	instrument, err := service.fixtureCreateInstrument(ctx, InstrumentInput{Name: "Synthetic USD equity", Type: "stock", QuoteCurrency: "USD", QuoteSource: "manual"})
	if err != nil {
		t.Fatal(err)
	}
	holding, err := service.fixtureCreateHolding(ctx, HoldingInput{
		AccountID: account.Account.ID.String(), InstrumentID: instrument.ID.String(), Quantity: "2",
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := service.fixtureSetFXPreference(ctx, "USD", "CNY", "manual"); err != nil {
		t.Fatal(err)
	}
	if _, err := service.CaptureSyntheticOriginWithCosts(ctx, "Asia/Singapore", map[domain.HoldingID]string{holding.ID: "12.3456"}); err != nil {
		t.Fatal(err)
	}
	setClock(time.Date(2026, 8, 3, 12, 0, 0, 0, time.UTC))
	const priceDate, fxDate, total = "2026-08-02", "2026-08-01", "185.184"
	if _, err := service.AppendManualInstrumentQuote(ctx, instrument.ID, "12.3456", priceDate, false); err != nil {
		t.Fatal(err)
	}
	if _, err := service.AppendManualFXQuote(ctx, "USD", "CNY", "7.5", fxDate); err != nil {
		t.Fatal(err)
	}

	prices, err := service.repository.ListInstrumentQuotes(ctx, instrument.ID)
	if err != nil {
		t.Fatal(err)
	}
	fx, err := service.repository.ListFXQuotes(ctx, bootstrap.Household.ID)
	if err != nil {
		t.Fatal(err)
	}
	// Singapore midnight lies on the previous UTC date. The stored facts keep
	// those actual instants and have no separately assigned market date.
	if len(prices) != 1 || prices[0].EffectiveDate != "" || prices[0].QuotedAt.Format(time.RFC3339) != "2026-08-01T16:00:00Z" {
		t.Fatalf("saved instrument quote = %+v", prices)
	}
	if len(fx) != 1 || fx[0].EffectiveDate != "" || fx[0].QuotedAt.Format(time.RFC3339) != "2026-07-31T16:00:00Z" {
		t.Fatalf("saved FX quote = %+v", fx)
	}

	overview, err := service.Overview(ctx, domain.AccountFilter{})
	if err != nil {
		t.Fatal(err)
	}
	current := overview.DisplayValuation.NetWorth
	if !overview.Complete || overview.NetWorth.String() != total || current.Total == nil || current.Total.Amount != total {
		t.Fatalf("current Overview = %+v, want complete net worth %s", current, total)
	}
	expectedPrice := domain.ReferenceDates{Oldest: priceDate, Newest: priceDate}
	expectedFX := domain.ReferenceDates{Oldest: fxDate, Newest: fxDate}
	if current.Quality.PriceReferenceDates != expectedPrice || current.Quality.FXReferenceDates != expectedFX {
		t.Errorf("current reference dates = price %+v, FX %+v, want %+v and %+v", current.Quality.PriceReferenceDates, current.Quality.FXReferenceDates, expectedPrice, expectedFX)
	}
	assertManualReferenceRange(t, current.Quality, fxDate, priceDate)

	series, err := service.HistoricalOverviewSeries(ctx, priceDate, priceDate)
	if err != nil {
		t.Fatal(err)
	}
	if len(series.Points) != 1 || series.Points[0].Date != priceDate {
		t.Fatalf("wealth history series = %+v, want one closed point for %s", series.Points, priceDate)
	}
	point := series.Points[0]
	if !point.Available || point.NetWorth == nil || *point.NetWorth != total || point.DisplayValuation.NetWorth.Total == nil || point.DisplayValuation.NetWorth.Total.Amount != total {
		t.Fatalf("wealth history point = %+v, want complete net worth %s", point, total)
	}
	assertManualReferenceRange(t, point.DisplayValuation.NetWorth.Quality, fxDate, priceDate)

	trend, err := service.NetWorthTrend(ctx, domain.TrendRange(priceDate+":"+priceDate))
	if err != nil {
		t.Fatal(err)
	}
	if len(trend.Points) != 1 || trend.Points[0].Current || trend.Points[0].LocalDate != priceDate {
		t.Fatalf("trend points = %+v, want one closed point for %s", trend.Points, priceDate)
	}
	closed := trend.Points[0]
	if !closed.Complete || closed.NetWorth == nil || closed.NetWorth.CanonicalAmount() != total || closed.DisplayValuation.NetWorth.Total == nil || closed.DisplayValuation.NetWorth.Total.Amount != total {
		t.Fatalf("closed trend point = %+v, want complete net worth %s", closed, total)
	}
	assertManualReferenceRange(t, closed.DisplayValuation.NetWorth.Quality, fxDate, priceDate)
}

func assertManualReferenceRange(t *testing.T, quality domain.ValuationQuality, oldest, newest string) {
	t.Helper()
	if quality.OldestMarketDate == nil || *quality.OldestMarketDate != oldest || quality.NewestMarketDate == nil || *quality.NewestMarketDate != newest {
		t.Errorf("reference range = %+v, want %s through %s", quality, oldest, newest)
	}
	if quality.CarriedCount != 0 || quality.StaleCount != 0 || quality.Coverage != domain.CoverageVerified {
		t.Errorf("manual evidence quality = %+v, want verified with no carried or stale observations", quality)
	}
}

func TestValuationReferenceDateKeepsNewYorkMondayCloseInSingaporeTuesday(t *testing.T) {
	t.Parallel()
	const monday = "2026-08-03"
	schedule, ok := domain.EquitySessionScheduleForMarket("XNYS")
	if !ok {
		t.Fatal("missing New York schedule")
	}
	close, err := domain.ResolveEquitySessionClose(monday, "XNYS", domain.SessionEvidence{
		Kind: domain.SessionKindRegular, Timezone: schedule.Timezone, CloseClock: schedule.CloseClock, Policy: schedule.Policy,
	})
	if err != nil || close.Status != "mapped" || close.CloseInstant.Format(time.RFC3339) != "2026-08-03T20:00:00Z" {
		t.Fatalf("New York close = %+v, err = %v", close, err)
	}
	location, err := time.LoadLocation("Asia/Singapore")
	if err != nil {
		t.Fatal(err)
	}
	provider := domain.QuoteEvidenceView{
		Source: domain.QuoteSourceProvider, EffectiveDate: monday, ValueEffectiveAt: close.CloseInstant,
	}
	if got := valuationEvidenceDate(&provider, location); got != monday {
		t.Errorf("provider trading day = %s, want New York Monday %s", got, monday)
	}
	manual := domain.QuoteEvidenceView{Source: domain.QuoteSourceManual, QuotedAt: close.CloseInstant}
	if got := valuationEvidenceDate(&manual, location); got != "2026-08-04" {
		t.Errorf("manual reference day = %s, want Singapore Tuesday 2026-08-04", got)
	}
}

func TestValuationReferenceDateUsesLedgerDayForUndatedInstants(t *testing.T) {
	t.Parallel()
	location, err := time.LoadLocation("America/Los_Angeles")
	if err != nil {
		t.Fatal(err)
	}
	at := time.Date(2026, 8, 3, 3, 0, 0, 0, time.UTC)
	provider := domain.QuoteEvidenceView{
		Source: domain.QuoteSourceProvider, ValueEffectiveAt: at, QuotedAt: at.Add(24 * time.Hour),
	}
	if got := valuationEvidenceDate(&provider, location); got != "2026-08-02" {
		t.Errorf("undated provider reference = %s, want ledger day 2026-08-02 of value-effective instant", got)
	}
	manual := domain.QuoteEvidenceView{Source: domain.QuoteSourceManual, QuotedAt: at}
	if got := valuationEvidenceDate(&manual, location); got != "2026-08-02" {
		t.Errorf("manual reference = %s, want ledger day 2026-08-02 of quoted instant", got)
	}
}

func TestHistoricalOverviewCurrentUsesLedgerDateForCarriedEvidence(t *testing.T) {
	t.Parallel()
	service, ctx, bootstrap, setClock := newOnboardedService(t, "current-reference-date", nil)
	account := createHoldingsAccount(t, service, ctx, bootstrap.Members[0].ID, "Synthetic brokerage")
	instrument, err := service.fixtureCreateInstrument(ctx, InstrumentInput{Name: "Synthetic equity", Type: "stock", QuoteCurrency: "CNY", QuoteSource: "agent"})
	if err != nil {
		t.Fatal(err)
	}
	holding, err := service.fixtureCreateHolding(ctx, HoldingInput{
		AccountID: account.Account.ID.String(), InstrumentID: instrument.ID.String(), Quantity: "2",
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := service.CaptureSyntheticOriginWithCosts(ctx, "Asia/Singapore", map[domain.HoldingID]string{holding.ID: "5"}); err != nil {
		t.Fatal(err)
	}
	now := time.Date(2026, 8, 2, 18, 0, 0, 0, time.UTC)
	setClock(now)
	if err := service.repository.AppendInstrumentQuote(ctx, domain.InstrumentQuote{
		ID: domain.NewInstrumentQuoteID(), InstrumentID: instrument.ID, UnitPrice: mustUnitPrice(t, "5"),
		Currency: "CNY", SourceKind: domain.QuoteSourceAgent, SourceKey: "agent",
		ObservationKind: string(InstrumentObservationRealtime), QuotedAt: now.Add(-time.Hour), CreatedAt: now,
	}); err != nil {
		t.Fatal(err)
	}
	overview, err := service.ReadWealthHistory(ctx, "2026-08-02", "current")
	if err != nil {
		t.Fatal(err)
	}
	if overview.Right == nil || overview.Right.Date != "2026-08-03" || !overview.Right.Current {
		t.Fatalf("current side = %+v", overview.Right)
	}
	worth := overview.Right.DisplayValuation.NetWorth
	if worth.Total == nil || worth.Total.Amount != "10" {
		t.Fatalf("current net worth = %+v", worth)
	}
	if q := worth.Quality; q.CarriedCount != 0 || q.OldestCarriedMarketDate != nil ||
		q.PriceReferenceDates != (domain.ReferenceDates{Oldest: "2026-08-03", Newest: "2026-08-03"}) {
		t.Fatalf("same-day quote was not reported as current: %+v", q)
	}
}
