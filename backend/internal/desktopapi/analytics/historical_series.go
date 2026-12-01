package analytics

import (
	"context"
	"errors"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
)

func (s *Service) HistoricalOverviewSeries(ctx context.Context, from, to string) (application.HistoricalOverviewSeriesResult, error) {
	result, err := s.app.HistoricalOverviewSeries(ctx, from, to)
	if errors.Is(ctx.Err(), context.Canceled) {
		return application.HistoricalOverviewSeriesResult{}, ctx.Err()
	}
	return result, apierror.Wrap(err)
}
