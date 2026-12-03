package maintenance_test

import (
	"context"
	"errors"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apitest"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/maintenance"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
)

func onboardMaintenance(t *testing.T, app *application.Service) *maintenance.Service {
	t.Helper()
	app.SetClock(func() time.Time { return time.Date(2026, 10, 4, 4, 0, 0, 0, time.UTC) })
	if err := app.CompleteOnboarding(t.Context(), application.OnboardingInput{
		HouseholdName: "Synthetic maintenance", BaseCurrency: "USD", MemberNames: []string{"Owner"},
		Timezone: "Asia/Singapore", HistoryStartDate: "2026-09-01",
	}); err != nil {
		t.Fatal(err)
	}
	return maintenance.NewService(app)
}

func TestMaintenanceCatalogAndHistoryReadManualQuotes(t *testing.T) {
	ctx := t.Context()
	app := apitest.NewService(t)
	service := onboardMaintenance(t, app)
	item, err := app.CreateInstrument(ctx, application.InstrumentInput{Name: "Synthetic ETF", Type: "etf", QuoteCurrency: "EUR"})
	if err != nil {
		t.Fatal(err)
	}
	target := maintenance.MarketTargetRequest{Kind: "instrument", InstrumentID: item.ID.String()}
	price, err := service.SaveManual(ctx, maintenance.ManualQuoteRequest{MarketTargetRequest: target, UnitPrice: "12.345678", QuotedAt: "2026-10-03"})
	if err != nil || price.InstrumentQuote == nil || price.InstrumentQuote.UnitPrice != "12.345678" || price.InstrumentQuote.Currency != "EUR" {
		t.Fatalf("manual instrument quote failed: %+v %v", price, err)
	}
	fx := maintenance.MarketTargetRequest{Kind: "fx", CurrencyA: "USD", CurrencyB: "EUR"}
	raw, err := service.SaveManual(ctx, maintenance.ManualQuoteRequest{MarketTargetRequest: fx, Rate: "0.812345678901", QuotedAt: "2026-10-03"})
	if err != nil || raw.FXQuote == nil || raw.FXQuote.BaseCurrency != "USD" || raw.FXQuote.QuoteCurrency != "EUR" {
		t.Fatalf("manual FX orientation was lost: %+v %v", raw, err)
	}
	before, err := service.Catalog(ctx)
	if err != nil || len(before.FXPairs) != 1 || before.FXPairs[0].CurrentQuote != nil || before.FXPairs[0].SourceKind != "" {
		t.Fatalf("adding a manual quote silently changed FX routing: %+v %v", before, err)
	}
	if _, err := service.SetSource(ctx, maintenance.MarketSourceRequest{MarketTargetRequest: fx, SourceKind: "manual"}); err != nil {
		t.Fatal(err)
	}
	after, err := service.Catalog(ctx)
	if err != nil || len(after.Instruments) != 1 || after.Instruments[0].CurrentQuote == nil || after.Instruments[0].CurrentQuote.ID != price.InstrumentQuote.ID ||
		len(after.FXPairs) != 1 || after.FXPairs[0].CurrentQuote == nil || after.FXPairs[0].CurrentQuote.Rate != "0.812345678901" ||
		after.Today != "2026-10-04" || after.Timezone != "Asia/Singapore" || !slices.Contains(after.QuoteSources, "agent") {
		t.Fatalf("bulk catalog lost exact currency/source data: %+v %v", after, err)
	}
	detail, err := service.Detail(ctx, maintenance.MarketDetailRequest{MarketTargetRequest: target,
		Range: "2026-10-03:2026-10-03", SourceFilter: "manual"})
	if err != nil || detail.InstrumentQuote == nil || len(detail.Series.Points) != 1 || detail.Series.Points[0].Value != "12.345678" {
		t.Fatalf("history did not preserve stored price within the exact range: %+v %v", detail, err)
	}
	source, err := service.SetSource(ctx, maintenance.MarketSourceRequest{MarketTargetRequest: target, SourceKind: "agent"})
	if err != nil || source.Instrument == nil || source.Instrument.QuoteSource != "agent" ||
		source.Instrument.Name != "Synthetic ETF" || source.Instrument.QuoteCurrency != "EUR" {
		t.Fatalf("source change rewrote instrument metadata: %+v %v", source, err)
	}
	detail, err = service.Detail(ctx, maintenance.MarketDetailRequest{MarketTargetRequest: target, Range: "all", SourceFilter: "manual"})
	if err != nil || detail.InstrumentQuote != nil || len(detail.Series.Points) != 1 || detail.Series.Points[0].Value != "12.345678" {
		t.Fatalf("agent routing changed historical manual evidence: %+v %v", detail, err)
	}
	if _, err := service.Health(ctx); err != nil {
		t.Fatal(err)
	}
	_, err = service.SaveManual(ctx, maintenance.ManualQuoteRequest{MarketTargetRequest: fx, Rate: "1"})
	assertMaintenanceError(t, err, "validation", "quotedAt")
}

func TestFXDetailProjectsCurrentObservationInRequestedDirection(t *testing.T) {
	ctx := t.Context()
	app := apitest.NewService(t)
	service := onboardMaintenance(t, app)
	forward := maintenance.MarketTargetRequest{Kind: "fx", CurrencyA: "USD", CurrencyB: "CNY"}
	reverse := maintenance.MarketTargetRequest{Kind: "fx", CurrencyA: "CNY", CurrencyB: "USD"}
	if _, err := service.SaveManual(ctx, maintenance.ManualQuoteRequest{MarketTargetRequest: forward, Rate: "7.25", QuotedAt: "2026-10-03"}); err != nil {
		t.Fatal(err)
	}
	if _, err := service.SetSource(ctx, maintenance.MarketSourceRequest{MarketTargetRequest: forward, SourceKind: "manual"}); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		target       maintenance.MarketTargetRequest
		rate, filter string
	}{
		{forward, "7.25", "manual"}, {reverse, "0.137931034483", "manual"}, {reverse, "0.137931034483", "provider"}, {forward, "7.25", "manual"},
	} {
		detail, err := service.Detail(ctx, maintenance.MarketDetailRequest{MarketTargetRequest: tc.target, Range: "2026-10-03:2026-10-03", SourceFilter: tc.filter})
		if err != nil || detail.FXQuote == nil || detail.FXDisplayRate != tc.rate || detail.FXQuote.Rate != "7.25" || detail.FXQuote.BaseCurrency != "USD" || detail.FXQuote.QuoteCurrency != "CNY" {
			t.Fatalf("detail: %+v, %v", detail, err)
		}
		if tc.filter == "manual" && (len(detail.Series.Observations) != 1 || detail.Series.Observations[0].Value != tc.rate) {
			t.Fatalf("history: %+v", detail.Series)
		}
	}
	quotes, err := app.FXQuoteHistory(ctx)
	if err != nil || len(quotes) != 1 || quotes[0].Rate.Canonical() != "7.25" || quotes[0].BaseCurrency != "USD" {
		t.Fatalf("raw observation changed: %+v %v", quotes, err)
	}
}

func TestSnapshotRepairPlanBindsLongRangeAndReplaysCompletedChunks(t *testing.T) {
	ctx := t.Context()
	app := apitest.NewService(t)
	service := onboardMaintenance(t, app)
	request := maintenance.SnapshotReviewRequest{StartDate: "2026-09-01", EndDate: "2026-10-03"}
	before, err := service.SnapshotState(ctx)
	if err != nil {
		t.Fatal(err)
	}
	plan, err := service.ReviewSnapshots(ctx, request)
	if err != nil || plan.DayCount != 33 || len(plan.Chunks) != 2 || plan.Chunks[0].EndDate != "2026-10-01" ||
		plan.Chunks[1].StartDate != "2026-10-02" || plan.Chunks[1].DayCount != 2 {
		t.Fatalf("Go did not plan the full closed range: %+v %v", plan, err)
	}
	after, err := service.SnapshotState(ctx)
	if err != nil || before.LastCompletedClosedOn != after.LastCompletedClosedOn {
		t.Fatalf("plan review wrote derived state: %+v %+v %v", before, after, err)
	}
	firstRequest := maintenance.SnapshotConfirmRequest{PlanID: plan.PlanID, ChunkIndex: 0}
	_, err = maintenance.NewService(app).ConfirmSnapshot(ctx, firstRequest)
	assertMaintenanceError(t, err, "stale_preview", "planId")
	_, err = service.ConfirmSnapshot(ctx, maintenance.SnapshotConfirmRequest{PlanID: plan.PlanID, ChunkIndex: 1})
	assertMaintenanceError(t, err, "stale_preview", "planId")
	first, err := service.ConfirmSnapshot(ctx, firstRequest)
	if err != nil || first.CompletedDays != 31 || first.Done {
		t.Fatalf("first snapshot chunk failed: %+v %v", first, err)
	}
	again, err := service.ConfirmSnapshot(ctx, firstRequest)
	if err != nil || first != again {
		t.Fatalf("chunk retry did not replay identical receipt: %+v %+v %v", first, again, err)
	}
	last, err := service.ConfirmSnapshot(ctx, maintenance.SnapshotConfirmRequest{PlanID: plan.PlanID, ChunkIndex: 1})
	if err != nil || !last.Done || last.CompletedDays != 33 || last.RebuiltCount != 2 {
		t.Fatalf("last snapshot chunk failed: %+v %v", last, err)
	}
	stale, err := service.ReviewSnapshots(ctx, request)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := app.CreateInstrument(ctx, application.InstrumentInput{Name: "After review", Type: "stock", QuoteCurrency: "USD"}); err != nil {
		t.Fatal(err)
	}
	_, err = service.ConfirmSnapshot(ctx, maintenance.SnapshotConfirmRequest{PlanID: stale.PlanID})
	assertMaintenanceError(t, err, "stale_preview", "planId")
	_, err = service.ReviewSnapshots(ctx, maintenance.SnapshotReviewRequest{StartDate: "2026-10-03", EndDate: "2026-10-04"})
	assertMaintenanceError(t, err, "invalid_change_time", "dateRange")
}

type failingMetalRepository struct{ application.Repository }

func (r failingMetalRepository) ListInstruments(context.Context, domain.HouseholdID, bool) ([]domain.Instrument, error) {
	return nil, errors.New("synthetic repricing prerequisite failed")
}

func TestMaintenanceFXReportsCommittedFactsDespiteRepricingFailure(t *testing.T) {
	db, err := sqlite.Open(filepath.Join(t.TempDir(), "maintenance.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	app := application.NewService(failingMetalRepository{Repository: sqlite.NewRepository(db)})
	service := onboardMaintenance(t, app)
	ctx := t.Context()
	target := maintenance.MarketTargetRequest{Kind: "fx", CurrencyA: "USD", CurrencyB: "EUR"}
	quote, err := service.SaveManual(ctx, maintenance.ManualQuoteRequest{MarketTargetRequest: target, Rate: "0.82", QuotedAt: "2026-10-03"})
	if err != nil || quote.FXQuote == nil || quote.RepricingError == "" {
		t.Fatalf("committed quote did not return an explicit receipt and warning: %+v %v", quote, err)
	}
	source, err := service.SetSource(ctx, maintenance.MarketSourceRequest{MarketTargetRequest: target, SourceKind: "manual"})
	if err != nil || source.FXPreference == nil || source.RepricingError == "" {
		t.Fatalf("committed preference did not return an explicit receipt and warning: %+v %v", source, err)
	}
	facts, err := app.FXQuoteHistory(ctx)
	if err != nil || len(facts) != 1 || facts[0].ID.String() != quote.FXQuote.ID {
		t.Fatalf("reported quote receipt differs from committed facts: %+v %v", facts, err)
	}
}

func assertMaintenanceError(t *testing.T, err error, code, field string) {
	t.Helper()
	var problem *apierror.WireError
	if !errors.As(err, &problem) || problem.Code != code || problem.Field != field {
		t.Fatalf("got %v, want %s for field %s", err, code, field)
	}
}
