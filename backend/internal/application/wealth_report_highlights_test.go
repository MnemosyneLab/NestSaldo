package application

import (
	"context"
	"errors"
	"slices"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

// Values persist until the next recorded close. A gap only affects that day.
func highlightSeries(t *testing.T, calendar reportCalendar, id, initial string, values map[string]string, gaps ...string) (WealthReportPeriod, WealthReportBalances) {
	t.Helper()
	period, err := calendar.resolve(id)
	if err != nil {
		t.Fatal(err)
	}
	start, _, count, err := analysisDateRange(period.From, period.To)
	if err != nil {
		t.Fatal(err)
	}
	balance := func(label, amount string) WealthReportBalance {
		return WealthReportBalance{Date: label, NetWorth: WealthReportAmount{Currency: "CNY", Amount: amount, Status: "ok"}}
	}
	series := WealthReportSeries{Currency: "CNY", Opening: balance(period.OpeningDate, initial)}
	current := initial
	for i := range count {
		label := start.AddDate(0, 0, i).Format(time.DateOnly)
		if value, ok := values[label]; ok {
			current = value
		}
		close := balance(label, current)
		if slices.Contains(gaps, label) {
			close.NetWorth.Status, close.NetWorth.Amount = "unavailable", ""
		}
		series.Trend = append(series.Trend, close)
	}
	series.Closing = series.Trend[len(series.Trend)-1]
	return period, WealthReportBalances{Household: series}
}

func reportHighlights(t *testing.T, calendar reportCalendar, p WealthReportPeriod, balances WealthReportBalances) WealthReportHighlights {
	t.Helper()
	input := AnalysisInputs{Origin: domain.HistoryOrigin{Timezone: calendar.Timezone}}
	out, err := buildWealthReportHighlights(t.Context(), input, p, balances, WealthReportAnalysis{})
	if err != nil {
		t.Fatal(err)
	}
	if out.TopDays == nil || out.Months == nil || out.Quarters == nil {
		t.Fatal("expected arrays even for inapplicable highlights")
	}
	return out
}

func TestWealthReportHighlightsRankVerifiedDailyChanges(t *testing.T) {
	calendar := testReportCalendar(t, "America/New_York", "2024-01-01T12:00:00Z", "2024-03-11T13:00:00Z")
	p, series := highlightSeries(t, calendar, "week/2024-03-04/2024-03-10/monday", "100.0001", map[string]string{
		"2024-03-04": "90", "2024-03-05": "100.0001", "2024-03-06": "100.0002",
		"2024-03-07": "80", "2024-03-09": "1000", "2024-03-10": "999",
	}, "2024-03-08")
	out := reportHighlights(t, calendar, p, series)
	if out.TotalDays != 7 || out.ValidCloses != 6 || out.ComparableDays != 5 || len(out.TopDays) != 3 {
		t.Fatal(out)
	}
	for i, want := range []struct{ day, change string }{
		{"2024-03-07", "-20.0002"}, {"2024-03-04", "-10.0001"}, {"2024-03-05", "10.0001"},
	} {
		got := out.TopDays[i]
		if got.Date != want.day || got.Money.Currency != "CNY" || got.Money.Amount != want.change {
			t.Fatalf("rank %d: %+v", i, got)
		}
	}
	series.Household.Trend[1].NetWorth.Estimated = true
	series.Household.Trend[3].NetWorth.Status = "partial"
	out = reportHighlights(t, calendar, p, series)
	if out.ComparableDays != 2 || out.ValidCloses != 4 || len(out.TopDays) != 2 || out.TopDays[1].Date != "2024-03-10" {
		t.Fatal(out)
	}
}

func TestWealthReportHighlightsPartialFirstMonthAndSkippedDate(t *testing.T) {
	calendar := testReportCalendar(t, "Pacific/Apia", "2011-12-28T22:00:00Z", "2012-01-01T12:00:00Z")
	p, series := highlightSeries(t, calendar, "month/2011-12-01/2011-12-31/", "5000", map[string]string{
		"2011-12-28": "100", "2011-12-31": "100.0001",
	}, "2011-12-30")
	out := reportHighlights(t, calendar, p, series)
	if out.TotalDays != 3 || out.ComparableDays != 2 || out.ValidCloses != 3 || len(out.TopDays) != 1 ||
		out.TopDays[0].Date != "2011-12-31" || out.TopDays[0].Money.Amount != "0.0001" ||
		out.High == nil || out.Low == nil || out.High.Date != "2011-12-31" || out.Low.Date != "2011-12-28" {
		t.Fatal(out)
	}
}

func TestWealthReportHighlightsQuarter(t *testing.T) {
	calendar := testReportCalendar(t, "Asia/Singapore", "2023-12-01T06:00:00Z", "2024-04-01T06:00:00Z")
	p, series := highlightSeries(t, calendar, "quarter/2024-01-01/2024-03-31/", "95", map[string]string{
		"2024-01-01": "100", "2024-01-02": "50", "2024-02-01": "300", "2024-03-31": "200",
	})
	out := reportHighlights(t, calendar, p, series)
	if out.TotalDays != 91 || out.ComparableDays != 91 || out.ComparableMonths != 3 || len(out.Months) != 3 ||
		len(out.Quarters) != 0 || out.Months[1].To != "2024-02-29" || out.HighestMonth != nil || out.LowestMonth != nil {
		t.Fatal(out)
	}
	for i, want := range []string{"-45", "250", "-100"} {
		row := out.Months[i]
		if !row.Comparable || row.Change == nil || row.Change.Amount != want {
			t.Fatal(row)
		}
	}
	// The larger absolute fall of 100 from 300 is a smaller relative fall.
	d := out.Drawdown
	if d == nil || d.Peak.Date != "2024-01-01" || d.Trough.Date != "2024-01-02" || d.Rate != "-0.5" || d.Change.Amount != "-50" {
		t.Fatal(d)
	}
	series.Household.Trend[10].NetWorth.Estimated = true
	out = reportHighlights(t, calendar, p, series)
	if out.Drawdown != nil || out.ComparableMonths != 2 || out.Months[0].Comparable || out.Months[0].Change == nil || out.Months[0].Change.Amount != "-45" {
		t.Fatal(out)
	}
	series.Household.Trend[30].NetWorth.Status = "partial"
	out = reportHighlights(t, calendar, p, series)
	if out.ComparableMonths != 1 || out.Months[0].Change != nil || out.Months[1].Change != nil || !out.Months[2].Comparable {
		t.Fatal(out)
	}
}

func TestWealthReportHighlightsYear(t *testing.T) {
	calendar := testReportCalendar(t, "UTC", "2023-08-01T00:00:00Z", "2025-01-01T00:00:00Z")
	p, series := highlightSeries(t, calendar, "year/2024-01-01/2024-12-31/", "100", map[string]string{
		"2024-01-31": "110", "2024-02-29": "90", "2024-03-31": "110", "2024-04-30": "100",
		"2024-09-30": "120", "2024-12-31": "85",
	})
	out := reportHighlights(t, calendar, p, series)
	if out.TotalDays != 366 || out.ComparableMonths != 12 || len(out.Months) != 12 || len(out.Quarters) != 4 ||
		out.HighestMonth == nil || out.HighestMonth.From != "2024-03-01" || out.LowestMonth == nil || out.LowestMonth.From != "2024-12-01" ||
		out.High == nil || out.High.Date != "2024-09-30" || out.Low == nil || out.Low.Date != "2024-12-31" {
		t.Fatal(out)
	}
	for i, amount := range []string{"10", "-10", "20", "-35"} {
		if row := out.Quarters[i]; !row.Comparable || row.Change == nil || row.Change.Amount != amount {
			t.Fatal(row)
		}
	}
}

func TestWealthReportHighlightsYearPreview(t *testing.T) {
	calendar := testReportCalendar(t, "UTC", "2024-02-15T12:00:00Z", "2024-05-16T12:00:00Z")
	p, series := highlightSeries(t, calendar, "year/2024-01-01/2024-12-31/", "0", map[string]string{
		"2024-02-29": "1000", "2024-03-31": "1010", "2024-04-30": "990", "2024-05-15": "0",
	})
	out := reportHighlights(t, calendar, p, series)
	if len(out.Months) != 4 || len(out.Quarters) != 2 || out.ComparableMonths != 2 ||
		out.Quarters[0].Comparable || out.Quarters[1].Comparable || out.Months[0].Comparable || out.Months[3].Comparable ||
		out.Months[0].From != "2024-02-15" || out.Months[3].To != "2024-05-15" ||
		out.HighestMonth == nil || out.HighestMonth.From != "2024-03-01" || out.LowestMonth == nil || out.LowestMonth.From != "2024-04-01" {
		t.Fatal(out)
	}
	series.Household.Trend[20].NetWorth.Estimated = true
	out = reportHighlights(t, calendar, p, series)
	if out.ComparableMonths != 1 || out.HighestMonth != nil || out.LowestMonth != nil {
		t.Fatal(out)
	}
}

func TestWealthReportHighlightsRejectInvalidInput(t *testing.T) {
	calendar := testReportCalendar(t, "UTC", "2023-08-01T00:00:00Z", "2025-01-01T00:00:00Z")
	p, series := highlightSeries(t, calendar, "quarter/2024-01-01/2024-03-31/", "-10", map[string]string{"2024-03-31": "-20"})
	if out := reportHighlights(t, calendar, p, series); out.Drawdown != nil {
		t.Fatal("drawdown rate from a non-positive peak")
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := buildWealthReportHighlights(ctx, AnalysisInputs{}, p, series, WealthReportAnalysis{}); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	series.Household.Trend[1].NetWorth.Currency = "USD"
	if _, err := buildWealthReportHighlights(t.Context(), AnalysisInputs{}, p, series, WealthReportAnalysis{}); err == nil {
		t.Fatal("mixed daily closing currencies")
	}
}
