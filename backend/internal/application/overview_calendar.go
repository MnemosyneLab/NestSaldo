package application

import (
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

// Overview ranges include the separately identified current observation. A
// rolling month's first label is one day after the clamped calendar month.
func overviewTrendPresets(calendar WealthHistoryCalendar) ([]domain.OverviewTrendPreset, error) {
	today, err := time.Parse(time.DateOnly, calendar.Today)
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
	ranges := []struct {
		key  string
		from time.Time
	}{
		{"1d", today},
		{"1w", today.AddDate(0, 0, -6)},
		{"1m", shiftCivilMonthsClamped(today, -1).AddDate(0, 0, 1)},
		{"3m", shiftCivilMonthsClamped(today, -3).AddDate(0, 0, 1)},
		{"6m", shiftCivilMonthsClamped(today, -6).AddDate(0, 0, 1)},
		{"1y", shiftCivilMonthsClamped(today, -12).AddDate(0, 0, 1)},
		{"all", origin},
	}
	result := make([]domain.OverviewTrendPreset, 0, len(ranges))
	for _, r := range ranges {
		from := r.from
		if from.Before(origin) {
			from = origin
		}
		from, err := validWealthHistoryDate(from, location, 1)
		if err != nil {
			return nil, err
		}
		result = append(result, domain.OverviewTrendPreset{Key: r.key, From: from.Format(time.DateOnly), To: calendar.Today})
	}
	return result, nil
}
