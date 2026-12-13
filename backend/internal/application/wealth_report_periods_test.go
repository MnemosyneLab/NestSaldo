package application

import (
	"testing"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestWealthReportReferenceCalendar(t *testing.T) {
	c := testReportCalendar(t, "America/New_York", "2022-06-15T16:00:00Z", "2024-03-31T17:00:00Z")
	for _, tc := range []struct {
		id                string
		days              int
		before, priorYear string
		short             bool
		months            int
	}{
		{"week/2024-03-24/2024-03-30/sunday", 7, "2024-03-23", "", false, 0},
		{"week/2024-03-25/2024-03-31/monday", 6, "2024-03-23", "", false, 0},
		{"month/2024-03-01/2024-03-31/", 30, "2024-02-29", "2023-03-30", true, 12},
		{"month/2024-02-01/2024-02-29/", 29, "2024-01-31", "2023-02-28", false, 12},
		{"month/2022-07-01/2022-07-31/", 31, "", "", false, 0},
		{"month/2022-08-01/2022-08-31/", 31, "2022-07-31", "", false, 1},
		{"quarter/2024-01-01/2024-03-31/", 90, "2023-12-29", "2023-03-31", false, 0},
		{"year/2024-01-01/2024-12-31/", 90, "2023-03-31", "", false, 0},
	} {
		p, err := c.resolve(tc.id)
		if err != nil {
			t.Fatal(err)
		}
		refs, months, err := c.references(p, tc.days)
		if err != nil || len(months) != tc.months {
			t.Fatalf("%s: %d months: %v", tc.id, len(months), err)
		}
		count := 0
		for i, want := range []string{tc.before, tc.priorYear} {
			if want == "" {
				continue
			}
			count++
			if len(refs) <= i || refs[i].period.To != want || refs[i].period.WeekStart != p.WeekStart || refs[i].comparable == (i == 0 && tc.short) {
				t.Fatalf("%s: %+v want reference ending %s", tc.id, refs, want)
			}
		}
		if len(refs) != count {
			t.Fatalf("%s extra comparison: %+v", tc.id, refs)
		}
	}
}

func TestWealthReportMetricComparisonGuards(t *testing.T) {
	a := reportMetrics{"netWorth": "0", "change": "123.4567", "income": "1", "savingsRate": "0.8", "returnRate": "-0.05"}
	b := reportMetrics{"netWorth": "-1", "change": "0", "savingsRate": "0.75", "returnRate": "0.1"}
	rows, err := comparePeriodMetrics(a, b, true)
	if err != nil || len(rows) != 5 {
		t.Fatal(rows, err)
	}
	for i, want := range []string{"1", "123.4567", "", "0.05", "-0.15"} {
		row := rows[i]
		if row.Rate != nil || (want == "" && (row.Delta != nil || row.Reference != nil)) || (want != "" && (row.Delta == nil || *row.Delta != want)) {
			t.Fatalf("unexpected %s: %+v", row.Key, row)
		}
	}
	rows, err = comparePeriodMetrics(a, b, false)
	if err != nil {
		t.Fatal(err)
	}
	for _, row := range rows {
		if row.Delta != nil || row.Rate != nil {
			t.Fatal("shorter preview produced a difference", row)
		}
	}
	h := WealthReportMonthlyHistory{}
	for i := 0; i < 6; i++ {
		h.Months = append(h.Months, WealthReportMonth{Change: &domain.MoneyView{Currency: "CNY", Amount: "0.0001"}, Savings: &domain.MoneyView{Currency: "CNY", Amount: "0"}})
	}
	h.Months[2].Savings = nil
	if err := h.averages(); err != nil || h.AverageSavings != nil || h.AverageInvestmentReturn != nil || h.AverageChange == nil || h.AverageChange.Amount != "0.0001" {
		t.Fatal(h, err)
	}
}
