package analytics

import (
	"context"
	"errors"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
)

// HistoricalOverview returns the immutable presentation projection. It does
// not materialize daily snapshots or refresh market data.
func (s *Service) HistoricalOverview(ctx context.Context, date, compareTo string) (application.HistoricalOverviewResult, error) {
	result, err := s.app.HistoricalOverview(ctx, date, compareTo)
	if errors.Is(ctx.Err(), context.Canceled) {
		return application.HistoricalOverviewResult{}, ctx.Err()
	}
	return result, apierror.Wrap(err)
}
