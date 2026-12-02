package application

import (
	"context"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/settings"
)

type ReturnCalendarBoundsRequest struct {
	Cursor    string `json:"cursor"`
	From      string `json:"from"`
	To        string `json:"to"`
	WeekStart string `json:"weekStart"`
}

type ReturnCalendarRange struct {
	From string `json:"from"`
	To   string `json:"to"`
}

type ReturnCalendarBounds struct {
	Cursor        string               `json:"cursor"`
	FirstMonth    string               `json:"firstMonth"`
	LastMonth     string               `json:"lastMonth"`
	Month         *ReturnCalendarRange `json:"month,omitempty"`
	Year          *ReturnCalendarRange `json:"year,omitempty"`
	Grid          *ReturnCalendarRange `json:"grid,omitempty"`
	PreviousMonth string               `json:"previousMonth,omitempty"`
	NextMonth     string               `json:"nextMonth,omitempty"`
	PreviousYear  string               `json:"previousYear,omitempty"`
	NextYear      string               `json:"nextYear,omitempty"`
}

func (s *Service) ReturnCalendarBounds(ctx context.Context, request ReturnCalendarBoundsRequest) (ReturnCalendarBounds, error) {
	calendar, err := s.WealthHistoryCalendar(ctx)
	if err != nil {
		return ReturnCalendarBounds{}, err
	}
	return returnCalendarBounds(calendar, request)
}

func returnCalendarBounds(calendar WealthHistoryCalendar, request ReturnCalendarBoundsRequest) (ReturnCalendarBounds, error) {
	weekStart := time.Monday
	switch request.WeekStart {
	case "", settings.WeekStartMonday:
	case settings.WeekStartSunday:
		weekStart = time.Sunday
	default:
		return ReturnCalendarBounds{}, &domain.Error{Code: domain.ErrValidation, Field: "weekStart", Message: "week start must be monday or sunday"}
	}
	from, to := calendar.OriginDate, calendar.LastClosedDate
	hasExplicitRange := request.From != "" || request.To != ""
	if hasExplicitRange {
		if err := validateReturnAnalysisRange(calendar, request.From, request.To); err != nil {
			return ReturnCalendarBounds{}, err
		}
		from, to = request.From, request.To
	}
	cursor := request.Cursor
	if cursor == "" {
		if hasExplicitRange {
			cursor = to[:len("2006-01")]
		} else {
			cursor = calendar.Today[:len("2006-01")]
		}
	}
	month, err := time.Parse("2006-01", cursor)
	if err != nil || month.Format("2006-01") != cursor {
		return ReturnCalendarBounds{}, &domain.Error{Code: domain.ErrValidation, Field: "cursor", Message: "return calendar cursor must use YYYY-MM"}
	}
	result := ReturnCalendarBounds{Cursor: cursor}
	if from > to {
		return result, nil
	}
	result.FirstMonth, result.LastMonth = from[:len("2006-01")], to[:len("2006-01")]
	monthEnd := month.AddDate(0, 1, -1)
	yearStart := time.Date(month.Year(), 1, 1, 0, 0, 0, 0, time.UTC)
	gridStart := month.AddDate(0, 0, -((int(month.Weekday()) - int(weekStart) + 7) % 7))
	gridEnd := monthEnd.AddDate(0, 0, (int(weekStart)+6-int(monthEnd.Weekday())+7)%7)
	result.Month = intersectReturnCalendar(from, to, month, monthEnd)
	result.Year = intersectReturnCalendar(from, to, yearStart, yearStart.AddDate(1, 0, -1))
	result.Grid = intersectReturnCalendar(from, to, gridStart, gridEnd)
	result.PreviousMonth = boundedReturnCalendarCursor(month.AddDate(0, -1, 0), result.FirstMonth, result.LastMonth)
	result.NextMonth = boundedReturnCalendarCursor(month.AddDate(0, 1, 0), result.FirstMonth, result.LastMonth)
	result.PreviousYear = boundedReturnCalendarYear(month.AddDate(-1, 0, 0), result.FirstMonth, result.LastMonth)
	result.NextYear = boundedReturnCalendarYear(month.AddDate(1, 0, 0), result.FirstMonth, result.LastMonth)
	return result, nil
}

func intersectReturnCalendar(lower, upper string, first, last time.Time) *ReturnCalendarRange {
	from, to := max(lower, first.Format(time.DateOnly)), min(upper, last.Format(time.DateOnly))
	if from > to {
		return nil
	}
	return &ReturnCalendarRange{From: from, To: to}
}

func boundedReturnCalendarCursor(month time.Time, first, last string) string {
	cursor := month.Format("2006-01")
	if cursor < first || cursor > last {
		return ""
	}
	return cursor
}

func boundedReturnCalendarYear(month time.Time, first, last string) string {
	year := month.Format("2006")
	if year < first[:len("2006")] || year > last[:len("2006")] {
		return ""
	}
	return min(max(month.Format("2006-01"), first), last)
}

func (s *Service) ValidateReturnAnalysisRange(ctx context.Context, from, to string) error {
	calendar, err := s.WealthHistoryCalendar(ctx)
	if err != nil {
		return err
	}
	return validateReturnAnalysisRange(calendar, from, to)
}

func validateReturnAnalysisRange(calendar WealthHistoryCalendar, from, to string) error {
	if _, _, _, err := analysisDateRange(from, to); err != nil {
		return err
	}
	if from < calendar.OriginDate {
		return &domain.Error{Code: domain.ErrInvalidChangeTime, Field: "from", Message: "analysis range precedes the Starting point"}
	}
	if to > calendar.LastClosedDate {
		return &domain.Error{Code: domain.ErrInvalidChangeTime, Field: "to", Message: "analysis range must end on a closed day"}
	}
	return nil
}

// ReturnAnalysisTrendPresets anchors the named Return Analysis windows to the
// latest real closed day in the ledger timezone. Rolling ranges are inclusive.
func ReturnAnalysisTrendPresets(calendar AssetChangesCalendar) ([]AssetChangesPreset, error) {
	result := []AssetChangesPreset{}
	if calendar.OriginDate > calendar.LastClosedDate {
		return result, nil
	}
	last, err := time.Parse(time.DateOnly, calendar.LastClosedDate)
	if err != nil {
		return nil, err
	}
	origin, err := time.Parse(time.DateOnly, calendar.OriginDate)
	if err != nil {
		return nil, err
	}
	location, err := time.LoadLocation(calendar.Timezone)
	if err != nil {
		return nil, err
	}
	for _, preset := range []struct {
		key  string
		from time.Time
	}{
		{"30d", last.AddDate(0, 0, -29)},
		{"ytd", time.Date(last.Year(), 1, 1, 0, 0, 0, 0, time.UTC)},
		{"1y", last.AddDate(0, 0, -364)},
		{"3y", last.AddDate(0, 0, -1094)},
		{"all", origin},
	} {
		from, err := assetChangesRangeStart(preset.from, origin, location)
		if err != nil {
			return nil, err
		}
		label := from.Format(time.DateOnly)
		if _, _, _, err := analysisDateRange(label, calendar.LastClosedDate); err == nil {
			result = append(result, AssetChangesPreset{Key: preset.key, From: label, To: calendar.LastClosedDate})
		}
	}
	return result, nil
}
