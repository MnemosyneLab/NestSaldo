package application

import (
	"context"
	"slices"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

// Highlights use the archived household balance sheet. Cash flows affect
// every change and drawdown here, independently of investment performance.
type WealthReportHighlights struct {
	TotalDays        int                        `json:"totalDays"`
	ValidCloses      int                        `json:"validCloses"`
	ComparableDays   int                        `json:"comparableDays"`
	ComparableMonths int                        `json:"comparableMonths"`
	TopDays          []WealthReportPoint        `json:"topDays"`
	Months           []WealthReportContribution `json:"months"`
	Quarters         []WealthReportContribution `json:"quarters"`
	HighestMonth     *WealthReportContribution  `json:"highestMonth,omitempty"`
	LowestMonth      *WealthReportContribution  `json:"lowestMonth,omitempty"`
	High             *WealthReportPoint         `json:"high,omitempty"`
	Low              *WealthReportPoint         `json:"low,omitempty"`
	Drawdown         *WealthReportDrawdown      `json:"drawdown,omitempty"`
}

type WealthReportPoint struct {
	Date  string           `json:"date"`
	Money domain.MoneyView `json:"money"`
}

// From and To are the observed interval. A verified change between its
// endpoints can still be excluded from rankings, e.g. a partial first month.
type WealthReportContribution struct {
	From       string            `json:"from"`
	To         string            `json:"to"`
	Comparable bool              `json:"comparable"`
	Change     *domain.MoneyView `json:"change,omitempty"`
}

type WealthReportDrawdown struct {
	Peak   WealthReportPoint `json:"peak"`
	Trough WealthReportPoint `json:"trough"`
	Change domain.MoneyView  `json:"change"`
	Rate   string            `json:"rate"`
}

type wealthHighlightDay struct {
	date     time.Time
	value    decimal.Decimal
	verified bool
}

func (day wealthHighlightDay) point(currency domain.CurrencyCode) WealthReportPoint {
	return WealthReportPoint{Date: day.date.Format(time.DateOnly), Money: domain.MoneyView{Amount: day.value.String(), Currency: currency}}
}

func highlightDay(date time.Time, net WealthReportAmount, currency domain.CurrencyCode) (wealthHighlightDay, error) {
	d := wealthHighlightDay{date: date}
	if net.Estimated || net.Status != string(domain.CompletenessOK) {
		return d, nil
	}
	money, err := domain.ParseSignedMoney(net.Amount, currency)
	if err != nil || net.Currency != currency.String() {
		return d, &domain.Error{Code: domain.ErrIntegrity, Message: "invalid report net worth"}
	}
	d.value, d.verified = money.Amount(), true
	return d, nil
}

// Read only the projected amounts that will be published. Differences of
// these exact decimals telescope across daily, monthly and quarterly cutoffs.
func buildWealthReportHighlights(ctx context.Context, input AnalysisInputs, period WealthReportPeriod, balances WealthReportBalances) (WealthReportHighlights, error) {
	return buildWealthReportHighlightsInLocation(ctx, input, period, balances, nil)
}

func buildWealthReportHighlightsInLocation(ctx context.Context, input AnalysisInputs, period WealthReportPeriod, balances WealthReportBalances, loc *time.Location) (WealthReportHighlights, error) {
	out := WealthReportHighlights{TopDays: []WealthReportPoint{}, Months: []WealthReportContribution{}, Quarters: []WealthReportContribution{}}
	if err := ctx.Err(); err != nil {
		return out, err
	}
	start, _, count, err := analysisDateRange(period.From, period.To)
	if err != nil {
		return out, err
	}
	if loc == nil {
		loc, err = displayLedgerLocation(&input.Origin)
		if err != nil {
			return out, err
		}
	}
	series := balances.Household
	if len(series.Trend) != count {
		return out, &domain.Error{Code: domain.ErrIntegrity, Message: "incomplete report trend"}
	}
	currency := domain.CurrencyCode(series.Currency)
	// Index zero is only a baseline. It never competes for a period extreme.
	days := make([]wealthHighlightDay, 1, count+1)
	days[0], err = highlightDay(time.Time{}, series.Opening.NetWorth, currency)
	if err != nil {
		return out, err
	}
	for i, row := range series.Trend {
		if err := ctx.Err(); err != nil {
			return out, err
		}
		date := start.AddDate(0, 0, i)
		if date.Format(time.DateOnly) != row.Date {
			return out, &domain.Error{Code: domain.ErrIntegrity, Message: "unexpected report trend date"}
		}
		if _, err := historicalOverviewDayCutoff(date, loc); nonexistentHistoricalCivilDate(err) {
			// A date-line change can remove a label. It creates no ledger day.
			continue
		} else if err != nil {
			return out, err
		}
		d, err := highlightDay(date, row.NetWorth, currency)
		if err != nil {
			return out, err
		}
		days = append(days, d)
	}
	out.dailyHighlights(days, period, currency)
	if period.Kind == "quarter" || period.Kind == "year" {
		out.Months, err = out.contributions(days, period, currency, loc, "month")
		if err != nil {
			return out, err
		}
	}
	if period.Kind == "year" {
		out.Quarters, err = out.contributions(days, period, currency, loc, "quarter")
	}
	return out, err
}

func (out *WealthReportHighlights) dailyHighlights(days []wealthHighlightDay, period WealthReportPeriod, currency domain.CurrencyCode) {
	out.TotalDays = len(days) - 1
	var high, low, peak, trough wealthHighlightDay
	var moves []wealthHighlightDay
	for i := 1; i < len(days); i++ {
		d := days[i]
		if !d.verified {
			continue
		}
		out.ValidCloses++
		if !low.verified || d.value.LessThan(low.value) {
			low = d
		}
		if !high.verified || d.value.GreaterThan(high.value) {
			high = d
		}
		// Compare trough/peak ratios by cross multiplication before rounding.
		// A new high can never be the trough of an earlier drawdown.
		if high.value.IsPositive() && d.value.LessThan(high.value) &&
			(!peak.verified || d.value.Mul(peak.value).LessThan(trough.value.Mul(high.value))) {
			peak, trough = high, d
		}
		if !days[i-1].verified || (i == 1 && period.OpeningBasis == "starting_point") {
			continue
		}
		out.ComparableDays++
		if period.Kind == "week" || period.Kind == "month" {
			d.value = d.value.Sub(days[i-1].value)
			if !d.value.IsZero() {
				moves = append(moves, d)
			}
		}
	}
	slices.SortStableFunc(moves, func(a, b wealthHighlightDay) int { return b.value.Abs().Cmp(a.value.Abs()) })
	for _, d := range moves[:min(3, len(moves))] {
		out.TopDays = append(out.TopDays, d.point(currency))
	}
	if period.Kind != "week" && high.verified {
		out.High, out.Low = new(high.point(currency)), new(low.point(currency))
	}
	if period.Kind == "quarter" && peak.verified && out.ValidCloses == out.TotalDays {
		delta := trough.value.Sub(peak.value)
		out.Drawdown = &WealthReportDrawdown{
			Peak: peak.point(currency), Trough: trough.point(currency),
			Change: domain.MoneyView{Amount: delta.String(), Currency: currency},
			Rate:   delta.Div(peak.value).String(),
		}
	}
}

func (out *WealthReportHighlights) contributions(days []wealthHighlightDay, period WealthReportPeriod, currency domain.CurrencyCode, loc *time.Location, kind string) ([]WealthReportContribution, error) {
	rows := []WealthReportContribution{}
	var highest, lowest decimal.Decimal
	for i := 1; i < len(days); {
		start, end, err := reportBounds(days[i].date, kind, "")
		if err != nil {
			return nil, err
		}
		start, err = validWealthHistoryDate(start, loc, 1)
		if err != nil {
			return nil, err
		}
		end, err = validWealthHistoryDate(end, loc, -1)
		if err != nil {
			return nil, err
		}
		opening := days[i-1]
		complete := opening.verified && days[i].date.Equal(start) && (i > 1 || period.OpeningBasis == "closed_day")
		row := WealthReportContribution{From: days[i].date.Format(time.DateOnly)}
		for i < len(days) && !days[i].date.After(end) {
			complete = complete && days[i].verified
			i++
		}
		closing := days[i-1]
		row.To, row.Comparable = closing.date.Format(time.DateOnly), complete && closing.date.Equal(end)
		if opening.verified && closing.verified {
			delta := closing.value.Sub(opening.value)
			row.Change = &domain.MoneyView{Amount: delta.String(), Currency: currency}
			if kind == "month" && row.Comparable {
				out.ComparableMonths++
				if period.Kind == "year" {
					if out.HighestMonth == nil || delta.GreaterThan(highest) {
						out.HighestMonth, highest = &row, delta
					}
					if out.LowestMonth == nil || delta.LessThan(lowest) {
						out.LowestMonth, lowest = &row, delta
					}
				}
			}
		}
		rows = append(rows, row)
	}
	if kind == "month" && out.ComparableMonths < 2 {
		out.HighestMonth, out.LowestMonth = nil, nil
	}
	return rows, nil
}
