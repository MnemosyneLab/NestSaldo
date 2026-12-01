package analytics_test

import (
	"context"
	"errors"
	"reflect"
	"testing"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/analytics"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apitest"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

func TestHistoricalCaptureCancellationAndRealErrors(t *testing.T) {
	t.Parallel()
	app := apitest.NewService(t)
	s := analytics.NewService(app)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	out, err := s.HistoricalOverview(ctx, "2026-08-01", "current")
	if !errors.Is(err, context.Canceled) || !reflect.DeepEqual(out, application.HistoricalOverviewResult{}) {
		t.Fatalf("overview cancellation became an internal failure/partial result: %+v %v", out, err)
	}
	series, err := s.HistoricalOverviewSeries(ctx, "2026-08-01", "2026-08-31")
	if !errors.Is(err, context.Canceled) || !reflect.DeepEqual(series, application.HistoricalOverviewSeriesResult{}) {
		t.Fatalf("series cancellation became an internal failure/partial result: %+v %v", series, err)
	}
	// Cancelled reads expose context cancellation; live requests preserve domain codes.
	_, err = s.HistoricalOverviewSeries(t.Context(), "not-date", "2026-08-31")
	wire, ok := apierror.Parse(err.Error())
	if !ok || wire.Code != string(domain.ErrInvalidChangeTime) || wire.Field != "range" {
		t.Fatalf("real date error lost its wire contract: %v", err)
	}
	_, err = s.HistoricalOverview(t.Context(), "2026-08-01", "")
	wire, ok = apierror.Parse(err.Error())
	if !ok || wire.Code != string(domain.ErrMissingHistoryOrigin) {
		t.Fatalf("live missing-history failure lost its wire contract: %v", err)
	}
}
