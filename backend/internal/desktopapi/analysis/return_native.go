package analysis

import (
	"context"
	"strings"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/wire"
)

type NativeReturnContextDTO struct {
	AssetChangesContextDTO
	DefaultMonth string                           `json:"defaultMonth"`
	TrendPresets []application.AssetChangesPreset `json:"trendPresets"`
}

func (s *Service) NativeReturnContext(ctx context.Context) (NativeReturnContextDTO, error) {
	catalog, err := s.AssetChangesContext(ctx)
	if err != nil {
		return NativeReturnContextDTO{}, err
	}
	presets, err := application.ReturnAnalysisTrendPresets(catalog.AssetChangesCalendar)
	if err != nil {
		return NativeReturnContextDTO{}, apierror.Wrap(err)
	}
	calendarDate := catalog.DefaultTo
	if calendarDate == "" {
		calendarDate = catalog.Today
	}
	return NativeReturnContextDTO{AssetChangesContextDTO: catalog, DefaultMonth: calendarDate[:len("2006-01")], TrendPresets: presets}, nil
}

func (s *Service) NativeReturnCalendarBounds(ctx context.Context, request application.ReturnCalendarBoundsRequest) (application.ReturnCalendarBounds, error) {
	result, err := s.app.ReturnCalendarBounds(ctx, request)
	return result, apierror.Wrap(err)
}

type NativeReturnCalendarRequest struct {
	Query       AnalysisQueryRequest `json:"query"`
	Cursor      string               `json:"cursor"`
	Granularity string               `json:"granularity"`
}

type NativeReturnCalendarDTO struct {
	ReturnCalendarDTO
	Summary NativeReturnCalendarSummaryDTO `json:"summary"`
	Cells   []NativeReturnDayDTO           `json:"cells"`
}

type NativeReturnCalendarSummaryDTO struct {
	wire.ReturnCalendarSummaryDTO
	RateMissingReason string `json:"rateMissingReason,omitempty"`
}

func (s *Service) NativeReturnCalendar(ctx context.Context, request NativeReturnCalendarRequest) (NativeReturnCalendarDTO, error) {
	query, err := request.Query.ToDomain()
	if err != nil {
		return NativeReturnCalendarDTO{}, apierror.Wrap(err)
	}
	result, err := s.app.ReturnCalendar(ctx, query, strings.TrimSpace(request.Cursor), strings.TrimSpace(request.Granularity))
	if err != nil {
		return NativeReturnCalendarDTO{}, apierror.Wrap(err)
	}
	cells := make([]NativeReturnDayDTO, 0, len(result.Days))
	for _, day := range result.Days {
		cells = append(cells, fromNativeReturnDay(day))
	}
	result.Days = nil
	calendar := fromReturnCalendar(result)
	reason := periodRateMissingReason(calendar.Summary.ReturnRate, calendar.Summary.RatedDays, calendar.Summary.ReturnDayCoverageDTO)
	return NativeReturnCalendarDTO{ReturnCalendarDTO: calendar,
		Summary: NativeReturnCalendarSummaryDTO{ReturnCalendarSummaryDTO: calendar.Summary, RateMissingReason: reason}, Cells: cells}, nil
}

type NativeReturnDayRequest struct {
	Query AnalysisQueryRequest `json:"query"`
	Date  string               `json:"date"`
}

type NativeReturnDayDTO struct {
	ReturnDayDTO
	ValuationMissing  bool   `json:"valuationMissing,omitempty"`
	RateMissingReason string `json:"rateMissingReason,omitempty"`
}

func (s *Service) NativeReturnDay(ctx context.Context, request NativeReturnDayRequest) (NativeReturnDayDTO, error) {
	query, err := request.Query.ToDomain()
	if err != nil {
		return NativeReturnDayDTO{}, apierror.Wrap(err)
	}
	result, err := s.app.ReturnDay(ctx, query, strings.TrimSpace(request.Date))
	if err != nil {
		return NativeReturnDayDTO{}, apierror.Wrap(err)
	}
	return fromNativeReturnDay(result), nil
}

func fromNativeReturnDay(result application.ReturnDayResult) NativeReturnDayDTO {
	return NativeReturnDayDTO{ReturnDayDTO: fromReturnDay(result), RateMissingReason: result.RateMissingReason, ValuationMissing: result.ValuationMissing}
}

type NativeReturnTrendRequest struct {
	Query   AnalysisQueryRequest `json:"query"`
	Display string               `json:"display"`
}

type NativeReturnTrendDTO struct {
	ReturnTrendDTO
	Points            []NativeReturnTrendPointDTO `json:"points"`
	RateMissingReason string                      `json:"rateMissingReason,omitempty"`
}

type NativeReturnTrendPointDTO struct {
	wire.ReturnTrendPointDTO
	RateMissingReason string `json:"rateMissingReason,omitempty"`
}

func (s *Service) NativeReturnTrend(ctx context.Context, request NativeReturnTrendRequest) (NativeReturnTrendDTO, error) {
	query, err := request.Query.ToDomain()
	if err != nil {
		return NativeReturnTrendDTO{}, apierror.Wrap(err)
	}
	result, err := s.app.ReturnTrend(ctx, query, application.ReturnTrendDisplay(strings.TrimSpace(request.Display)))
	if err != nil {
		return NativeReturnTrendDTO{}, apierror.Wrap(err)
	}
	trend := fromReturnTrend(result)
	points := make([]NativeReturnTrendPointDTO, 0, len(trend.Points))
	for index, point := range trend.Points {
		points = append(points, NativeReturnTrendPointDTO{ReturnTrendPointDTO: point, RateMissingReason: result.Points[index].RateMissingReason})
	}
	return NativeReturnTrendDTO{ReturnTrendDTO: trend, Points: points,
		RateMissingReason: periodRateMissingReason(trend.Rate, trend.RatedDays, trend.ReturnDayCoverageDTO)}, nil
}

func periodRateMissingReason(rate *string, ratedDays int, coverage wire.ReturnDayCoverageDTO) string {
	switch {
	case rate != nil:
		return ""
	case ratedDays > 0:
		return "insufficient_rate_coverage"
	case coverage.MissingValuationDays > 0:
		return "valuation_missing"
	case coverage.AmountWithoutRateDays > 0:
		return "unrated_amount"
	default:
		return "no_return_data"
	}
}

type NativeContributionRequest struct {
	Query      AnalysisQueryRequest `json:"query"`
	ReturnType string               `json:"returnType"`
	GroupBy    string               `json:"groupBy"`
	Ordering   string               `json:"ordering"`
}

func (s *Service) NativeContribution(ctx context.Context, request NativeContributionRequest) (ContributionDTO, error) {
	if err := s.app.ValidateReturnAnalysisRange(ctx, request.Query.From, request.Query.To); err != nil {
		return ContributionDTO{}, apierror.Wrap(err)
	}
	return s.Contribution(ctx, request.Query, request.ReturnType, request.GroupBy, request.Ordering)
}

type NativeContributionItemRequest struct {
	Query      AnalysisQueryRequest `json:"query"`
	ReturnType string               `json:"returnType"`
	GroupBy    string               `json:"groupBy"`
	GroupKey   string               `json:"groupKey"`
}

func (s *Service) NativeContributionItem(ctx context.Context, request NativeContributionItemRequest) (ContributionItemDTO, error) {
	if err := s.app.ValidateReturnAnalysisRange(ctx, request.Query.From, request.Query.To); err != nil {
		return ContributionItemDTO{}, apierror.Wrap(err)
	}
	return s.ContributionItem(ctx, request.Query, request.ReturnType, request.GroupBy, request.GroupKey)
}
