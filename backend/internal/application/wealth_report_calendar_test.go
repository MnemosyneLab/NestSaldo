package application

import (
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func testReportCalendar(t *testing.T, zone, origin, now string) reportCalendar {
	t.Helper()
	startedAt, err := time.Parse(time.RFC3339, origin)
	if err != nil {
		t.Fatal(err)
	}
	instant, err := time.Parse(time.RFC3339, now)
	if err != nil {
		t.Fatal(err)
	}
	c, err := newReportCalendar(domain.HistoryOrigin{StartedAt: startedAt, Timezone: zone}, instant)
	if err != nil {
		t.Fatal(err)
	}
	return c
}

func TestWealthReportCivilPeriods(t *testing.T) {
	c := testReportCalendar(t, "America/New_York", "2023-12-15T10:00:00Z", "2025-01-01T04:30:00Z")
	if c.Today != "2024-12-31" {
		t.Fatal(c.Today)
	}
	for _, tc := range []struct {
		id, from, to, opening string
		preview               bool
	}{
		{"month/2023-12-01/2023-12-31/", "2023-12-15", "2023-12-31", "", false},
		{"month/2024-02-01/2024-02-29/", "2024-02-01", "2024-02-29", "2024-01-31", false},
		{"quarter/2024-01-01/2024-03-31/", "2024-01-01", "2024-03-31", "2023-12-31", false},
		{"week/2024-03-10/2024-03-16/sunday", "2024-03-10", "2024-03-16", "2024-03-09", false},
		{"week/2024-10-28/2024-11-03/monday", "2024-10-28", "2024-11-03", "2024-10-27", false},
		{"week/2024-12-30/2025-01-05/monday", "2024-12-30", "2024-12-30", "2024-12-29", true},
		{"year/2024-01-01/2024-12-31/", "2024-01-01", "2024-12-30", "2023-12-31", true},
	} {
		p, err := c.resolve(tc.id)
		if err != nil || !p.Available || p.From != tc.from || p.To != tc.to || p.OpeningDate != tc.opening || p.Preview != tc.preview || (p.OpeningBasis == "starting_point") != (tc.opening == "") {
			t.Errorf("%s: %+v %v", tc.id, p, err)
		}
	}
	for _, id := range []string{"", "year/2025-01-01/2025-12-31/", "year/2022-01-01/2022-12-31/", "month/2024-02-01/2024-02-28/", "quarter/2024-02-01/2024-04-30/", "month/2024-02-01/2024-02-29/sunday", "week/2024-12-30/2025-01-05/sunday", "week/2024-12-30/2025-01-05/friday"} {
		if _, err := c.resolve(id); err == nil {
			t.Errorf("allowed %q", id)
		}
	}
}

func TestWealthReportClosedDaysAndSeries(t *testing.T) {
	c := testReportCalendar(t, "Asia/Singapore", "2023-12-31T16:00:00Z", "2024-01-01T03:00:00Z")
	periods, err := c.periods("")
	if err != nil || len(periods) != 4 {
		t.Fatal(periods, err)
	}
	for _, p := range periods {
		if !p.Preview || p.Available || p.To != "" {
			t.Fatal(p)
		}
	}
	c = testReportCalendar(t, "Asia/Singapore", "2023-12-31T16:00:00Z", "2024-12-31T16:00:00Z")
	for _, rule := range []string{"monday", "sunday"} {
		all, err := c.periods(rule)
		if err != nil {
			t.Fatal(err)
		}
		seen := map[string]bool{}
		previous := map[string]WealthReportPeriod{}
		for _, p := range all {
			if seen[p.ID] || p.Kind == "week" && p.WeekStart != rule {
				t.Fatal(p)
			}
			seen[p.ID] = true
			if next, ok := previous[p.Kind]; ok && next.OpeningDate != p.To {
				t.Fatalf("discontinuity %+v -> %+v", p, next)
			}
			previous[p.Kind] = p
			if resolved, err := c.resolve(p.ID); err != nil || resolved != p {
				t.Fatal(p, err)
			}
		}
		annual := previous["year"]
		if _, _, days, err := analysisDateRange(annual.From, annual.To); err != nil || days != 366 || annual.Preview {
			t.Fatal(annual, days, err)
		}
	}
}

func TestWealthReportSkippedCivilDate(t *testing.T) {
	c := testReportCalendar(t, "Pacific/Apia", "2011-12-01T12:00:00Z", "2012-01-01T00:00:00Z")
	if c.LastClosedDate != "2011-12-31" {
		t.Fatal(c)
	}
	p, err := c.resolve("month/2011-12-01/2011-12-31/")
	if err != nil || p.To != "2011-12-31" {
		t.Fatal(p, err)
	}
	c = testReportCalendar(t, "Pacific/Apia", "2011-12-01T12:00:00Z", "2011-12-30T12:00:00Z")
	p, err = c.resolve(p.ID)
	if err != nil || p.To != "2011-12-29" || !p.Preview {
		t.Fatal(p, err)
	}
}
