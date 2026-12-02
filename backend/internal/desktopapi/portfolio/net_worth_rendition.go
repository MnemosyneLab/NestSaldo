package portfolio

import (
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

type NetWorthTrendCoverageDTO struct {
	TotalDays   int `json:"totalDays"`
	ValuedDays  int `json:"valuedDays"`
	MissingDays int `json:"missingDays"`
}

// Daily points remain the history and gap source. These selectors only choose
// real displayed observations for a coarser chart. The live marker is separate.
func netWorthTrendRendition(points []domain.NetWorthTrendPoint) (NetWorthTrendCoverageDTO, []string, []string) {
	var coverage NetWorthTrendCoverageDTO
	weekly, monthly := []string{}, []string{}
	type period struct{ year, ordinal int }
	var latestWeek, latestMonth period
	for _, point := range points {
		if point.Current {
			continue
		}
		coverage.TotalDays++
		if point.DisplayValuation.NetWorth.Total == nil && (!point.Complete || point.NetWorth == nil) {
			coverage.MissingDays++
			continue
		}
		coverage.ValuedDays++
		date, err := time.Parse(time.DateOnly, point.LocalDate)
		if err != nil {
			continue
		}
		year, week := date.ISOWeek()
		weekKey := period{year, week}
		if latestWeek != weekKey {
			weekly = append(weekly, point.LocalDate)
			latestWeek = weekKey
		} else {
			weekly[len(weekly)-1] = point.LocalDate
		}
		monthKey := period{date.Year(), int(date.Month())}
		if latestMonth != monthKey {
			monthly = append(monthly, point.LocalDate)
			latestMonth = monthKey
		} else {
			monthly[len(monthly)-1] = point.LocalDate
		}
	}
	return coverage, weekly, monthly
}
