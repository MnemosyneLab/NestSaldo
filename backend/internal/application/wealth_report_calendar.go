package application

import (
	"slices"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

// Start and End identify the civil period. From and To are the closed ledger
// days actually covered. An empty To means there is no closed day yet.
type WealthReportPeriod struct {
	ID           string `json:"id"`
	Kind         string `json:"kind"`
	WeekStart    string `json:"weekStart"`
	Start        string `json:"start"`
	End          string `json:"end"`
	From         string `json:"from"`
	To           string `json:"to"`
	Preview      bool   `json:"preview"`
	Available    bool   `json:"available"`
	OpeningDate  string `json:"openingDate"`
	OpeningBasis string `json:"openingBasis"`
}

type reportCalendar struct {
	WealthHistoryCalendar
	location *time.Location
}

func newReportCalendar(origin domain.HistoryOrigin, now time.Time) (reportCalendar, error) {
	location, err := time.LoadLocation(origin.Timezone)
	if err != nil {
		return reportCalendar{}, &domain.Error{Code: domain.ErrHistoryTimezoneRequired, Message: "invalid history timezone"}
	}
	calendar, err := wealthHistoryCalendarInLocation(origin, now, location)
	if err != nil {
		return reportCalendar{}, err
	}
	return reportCalendar{calendar, location}, nil
}

func invalidReportPeriod() error {
	return &domain.Error{Code: domain.ErrValidation, Field: "period", Message: "invalid wealth report period"}
}

// All arithmetic is on civil labels. Only cutoffs consult the ledger zone.
func reportBounds(day time.Time, kind, weekStart string) (time.Time, time.Time, error) {
	year, month, _ := day.Date()
	switch kind {
	case "week":
		first := time.Monday
		switch weekStart {
		case settings.WeekStartSunday:
			first = time.Sunday
		case settings.WeekStartMonday:
		default:
			return time.Time{}, time.Time{}, invalidReportPeriod()
		}
		start := day.AddDate(0, 0, -((int(day.Weekday()-first) + 7) % 7))
		return start, start.AddDate(0, 0, 6), nil
	case "month", "quarter", "year":
		months := 1
		if kind == "quarter" {
			months = 3
		}
		if kind == "year" {
			months = 12
		}
		first := time.Month(1 + (int(month)-1)/months*months)
		start := time.Date(year, first, 1, 0, 0, 0, 0, time.UTC)
		return start, start.AddDate(0, months, -1), nil
	default:
		return time.Time{}, time.Time{}, invalidReportPeriod()
	}
}

func (c reportCalendar) period(day time.Time, kind, weekStart string) (WealthReportPeriod, error) {
	start, end, err := reportBounds(day, kind, weekStart)
	if err != nil {
		return WealthReportPeriod{}, err
	}
	p := WealthReportPeriod{Kind: kind, Start: start.Format(time.DateOnly), End: end.Format(time.DateOnly)}
	if p.End < c.OriginDate || p.Start > c.Today {
		return WealthReportPeriod{}, invalidReportPeriod()
	}
	if kind == "week" {
		p.WeekStart = weekStart
	}
	p.ID = strings.Join([]string{kind, p.Start, p.End, p.WeekStart}, "/")
	p.Preview = p.End >= c.Today
	first, err := validWealthHistoryDate(start, c.location, 1)
	if err != nil {
		return WealthReportPeriod{}, err
	}
	p.From = max(first.Format(time.DateOnly), c.OriginDate)
	p.OpeningBasis = "starting_point"
	if p.From > c.OriginDate {
		previous, err := analysisPreviousExistingCivilDateLabel(first, c.location)
		if err != nil {
			return WealthReportPeriod{}, err
		}
		p.OpeningBasis, p.OpeningDate = "closed_day", previous.Format(time.DateOnly)
	}
	last, err := validWealthHistoryDate(end, c.location, -1)
	if err != nil {
		return WealthReportPeriod{}, err
	}
	if to := min(last.Format(time.DateOnly), c.LastClosedDate); to >= p.From {
		p.Available, p.To = true, to
	}
	return p, nil
}

// The client can select a period but cannot override its actual boundaries,
// use a future cutoff, or impose today's week preference on an old report.
func (c reportCalendar) resolve(id string) (WealthReportPeriod, error) {
	parts := strings.Split(id, "/")
	if len(parts) != 4 {
		return WealthReportPeriod{}, invalidReportPeriod()
	}
	start, err := time.Parse(time.DateOnly, parts[1])
	if err != nil {
		return WealthReportPeriod{}, invalidReportPeriod()
	}
	p, err := c.period(start, parts[0], parts[3])
	if err != nil {
		return WealthReportPeriod{}, err
	}
	if p.ID != id {
		return WealthReportPeriod{}, invalidReportPeriod()
	}
	return p, nil
}

func (c reportCalendar) periods(weekStart string) ([]WealthReportPeriod, error) {
	if weekStart == "" {
		weekStart = settings.WeekStartMonday
	}
	first, today, _, err := analysisDateRange(c.OriginDate, c.Today)
	if err != nil {
		return nil, err
	}
	var periods []WealthReportPeriod
	for _, kind := range []string{"week", "month", "quarter", "year"} {
		for day := today; ; {
			p, err := c.period(day, kind, weekStart)
			if err != nil {
				return nil, err
			}
			periods = append(periods, p)
			start, _ := time.Parse(time.DateOnly, p.Start)
			if !start.After(first) {
				break
			}
			day = start.AddDate(0, 0, -1)
		}
	}
	slices.SortStableFunc(periods, func(a, b WealthReportPeriod) int { return strings.Compare(b.Start, a.Start) })
	return periods, nil
}
