package analytics

import (
	"context"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
)

type WealthHistoryOverviewRequest struct {
	Date      string `json:"date"`
	CompareTo string `json:"compareTo"`
}

type WealthHistorySeriesRequest struct {
	From string `json:"from"`
	To   string `json:"to"`
}

func (s *Service) WealthHistoryContext(ctx context.Context) (application.WealthHistoryCalendar, error) {
	calendar, err := s.app.WealthHistoryCalendar(ctx)
	return calendar, apierror.Wrap(err)
}

func (s *Service) WealthHistoryCurrent(ctx context.Context) (application.HistoricalOverviewResult, error) {
	current, err := s.app.CurrentWealthHistory(ctx)
	return current, apierror.Wrap(err)
}

func (s *Service) WealthHistoryOverview(ctx context.Context, request WealthHistoryOverviewRequest) (application.WealthHistoryOverview, error) {
	overview, err := s.app.ReadWealthHistory(ctx, request.Date, request.CompareTo)
	return overview, apierror.Wrap(err)
}

func (s *Service) WealthHistorySeries(ctx context.Context, request WealthHistorySeriesRequest) (application.HistoricalOverviewSeriesResult, error) {
	return s.HistoricalOverviewSeries(ctx, request.From, request.To)
}
