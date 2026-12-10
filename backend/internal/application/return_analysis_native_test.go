package application

import (
	"reflect"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

func TestNativeReturnCalendarBoundsPreserveAppliedRange(t *testing.T) {
	t.Parallel()
	origin := domain.HistoryOrigin{Timezone: "Pacific/Kiritimati", StartedAt: time.Date(2024, 7, 1, 12, 0, 0, 0, time.UTC)}
	now := time.Date(2026, 9, 1, 10, 0, 0, 0, time.UTC)
	calendar, err := wealthHistoryCalendar(origin, now)
	if err != nil {
		t.Fatal(err)
	}
	bounds, err := returnCalendarBounds(calendar, ReturnCalendarBoundsRequest{Cursor: "2026-08", From: "2026-07-30", To: "2026-09-01", WeekStart: "monday"})
	if err != nil {
		t.Fatal(err)
	}
	if bounds.Cursor != "2026-08" || bounds.FirstMonth != "2026-07" || bounds.LastMonth != "2026-09" ||
		bounds.PreviousMonth != "2026-07" || bounds.NextMonth != "2026-09" || bounds.PreviousYear != "" || bounds.NextYear != "" {
		t.Fatalf("applied navigation: %+v", bounds)
	}
	for name, test := range map[string]struct{ got, want *ReturnCalendarRange }{
		"month": {bounds.Month, &ReturnCalendarRange{From: "2026-08-01", To: "2026-08-31"}},
		"year":  {bounds.Year, &ReturnCalendarRange{From: "2026-07-30", To: "2026-09-01"}},
		"grid":  {bounds.Grid, &ReturnCalendarRange{From: "2026-07-30", To: "2026-09-01"}},
	} {
		if !reflect.DeepEqual(test.got, test.want) {
			t.Errorf("%s range = %+v, want %+v", name, test.got, test.want)
		}
	}
	sunday, err := returnCalendarBounds(calendar, ReturnCalendarBoundsRequest{Cursor: "2026-08", WeekStart: "sunday"})
	if err != nil || sunday.Grid == nil || sunday.Grid.From != "2026-07-26" || sunday.Grid.To != "2026-09-01" ||
		sunday.PreviousYear != "2025-08" || sunday.NextYear != "" {
		t.Fatalf("ledger navigation and Sunday grid: %+v, %v", sunday, err)
	}
	defaultBounds, err := returnCalendarBounds(calendar, ReturnCalendarBoundsRequest{From: "2025-02-01", To: "2025-02-20"})
	if err != nil || defaultBounds.Cursor != "2025-02" || defaultBounds.NextMonth != "" {
		t.Fatalf("an applied range provides default display month: %+v, %v", defaultBounds, err)
	}
	for _, request := range []ReturnCalendarBoundsRequest{
		{Cursor: "2026-8"}, {From: "2026-08-01"}, {From: "2026-08-31", To: "2026-09-02"}, {WeekStart: "friday"},
	} {
		if _, err := returnCalendarBounds(calendar, request); err == nil {
			t.Fatalf("invalid request was accepted: %+v", request)
		}
	}
}

func TestNativeReturnTrendPresetsUseClosedYearAndClampToOrigin(t *testing.T) {
	t.Parallel()
	origin := domain.HistoryOrigin{Timezone: "Asia/Singapore", StartedAt: time.Date(2026, 11, 9, 20, 0, 0, 0, time.UTC)}
	now := time.Date(2026, 12, 31, 16, 0, 0, 0, time.UTC)
	calendar, err := assetChangesCalendar(origin, now)
	if err != nil {
		t.Fatal(err)
	}
	presets, err := ReturnAnalysisTrendPresets(calendar)
	expected := []AssetChangesPreset{
		{Key: "30d", From: "2026-12-02", To: "2026-12-31"},
		{Key: "ytd", From: "2026-11-10", To: "2026-12-31"},
		{Key: "1y", From: "2026-11-10", To: "2026-12-31"},
		{Key: "3y", From: "2026-11-10", To: "2026-12-31"},
		{Key: "all", From: "2026-11-10", To: "2026-12-31"},
	}
	if err != nil || !reflect.DeepEqual(presets, expected) {
		t.Fatalf("presets across book-local New Year's Day: %+v, %v", presets, err)
	}
	firstDay, err := wealthHistoryCalendar(origin, origin.StartedAt)
	if err != nil {
		t.Fatal(err)
	}
	empty, err := returnCalendarBounds(firstDay, ReturnCalendarBoundsRequest{})
	if err != nil || empty.Cursor != "2026-11" || empty.Month != nil || empty.Year != nil || empty.Grid != nil ||
		empty.FirstMonth != "" || empty.LastMonth != "" || empty.NextMonth != "" {
		t.Fatalf("first-day bounds: %+v, %v", empty, err)
	}
}

func TestNativeReturnRateReasonKeepsZeroUnratedAndMissingDistinct(t *testing.T) {
	t.Parallel()
	zero := testReturnMoney(t, "0")
	three := testReturnMoney(t, "3")
	ratedZero := decimal.Zero
	daily := []domain.DailyReturn{
		{Date: "2026-08-01", Amount: &zero, Rate: &ratedZero, Status: domain.CompletenessOK},
		{Date: "2026-08-02", Amount: &zero, InvestedCapital: &zero, Status: domain.CompletenessOK},
		{Date: "2026-08-03", Amount: &three, ValuationMissing: true, Status: domain.CompletenessPartial},
		{Date: "2026-08-04", ValuationMissing: true, Status: domain.CompletenessUnavailable},
	}
	period := domain.PeriodAnalysisResult{DailyReturns: daily, ReturnAmount: &three, Status: domain.CompletenessPartial,
		Query: testReturnQuery("2026-08-01", "2026-08-04")}
	calendar, err := projectReturnCalendar(period, "", "2026-08")
	if err != nil {
		t.Fatal(err)
	}
	trend, err := projectReturnTrend(period, "", ReturnTrendLinkedRate)
	if err != nil {
		t.Fatal(err)
	}
	for index, expected := range []string{"", "nonpositive_capital", "valuation_missing", "valuation_missing"} {
		cell, point := calendar.Days[index], trend.Points[index]
		if cell.RateMissingReason != expected || point.RateMissingReason != expected || cell.ValuationMissing != daily[index].ValuationMissing ||
			!reflect.DeepEqual(cell.ReturnAmount, daily[index].Amount) || !reflect.DeepEqual(point.Rate, daily[index].Rate) {
			t.Fatalf("day %d lost evidence: %+v %+v", index, cell, point)
		}
	}
}

func TestReturnCalendarWholeLedgerWindowClipsAtBookBounds(t *testing.T) {
	t.Parallel()
	calendar := WealthHistoryCalendar{OriginDate: "2026-11-09", LastClosedDate: "2026-12-15", Today: "2026-12-16"}
	for _, test := range []struct {
		cursor         string
		month, year    *ReturnCalendarRange
		previous, next string
	}{
		{"2026-11", &ReturnCalendarRange{From: "2026-11-09", To: "2026-11-30"}, &ReturnCalendarRange{From: "2026-11-09", To: "2026-12-15"}, "", "2026-12"},
		{"2026-12", &ReturnCalendarRange{From: "2026-12-01", To: "2026-12-15"}, &ReturnCalendarRange{From: "2026-11-09", To: "2026-12-15"}, "2026-11", ""},
	} {
		bounds, err := returnCalendarBounds(calendar, ReturnCalendarBoundsRequest{Cursor: test.cursor})
		if err != nil || !reflect.DeepEqual(bounds.Month, test.month) || !reflect.DeepEqual(bounds.Year, test.year) || bounds.PreviousMonth != test.previous || bounds.NextMonth != test.next {
			t.Fatalf("%s: %+v, %v", test.cursor, bounds, err)
		}
	}
}
