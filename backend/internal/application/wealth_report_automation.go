package application

import (
	"cmp"
	"context"
	"slices"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

// A sweep belongs to one open service and one saved policy. Its single
// caller discards it on close, restore or a policy change. The archive is
// the only record of completed work.
type WealthReportSweep struct {
	app            *Service
	weekStart      string
	create, update bool

	today   string
	source  domain.WealthReportSource
	through string
	window  []WealthReportPeriod
	retry   bool
}

func (s *Service) NewWealthReportSweep(p settings.Settings) *WealthReportSweep {
	return &WealthReportSweep{app: s, weekStart: p.WeekStart, create: p.AutoGenerateReports, update: p.AutoUpdateReports}
}

// Step checks at most one window and publishes at most one closed report.
// Hold the gate for selection and publication, never across background
// calculation. Recheck eligibility at commit in case a manual request won.
func (w *WealthReportSweep) Step(ctx context.Context) (published, more bool, err error) {
	if !w.create && !w.update {
		return false, false, nil
	}
	repo, err := w.app.reportArchive()
	if err != nil {
		return false, false, err
	}
	var id string
	err = w.app.WithRead(ctx, func(ctx context.Context) error {
		if err := ctx.Err(); err != nil {
			return err
		}
		c, err := w.app.reportCalendar(ctx)
		if err != nil {
			return err
		}
		source, err := repo.WealthReportSource(ctx)
		if err != nil {
			return err
		}
		// While walking older dates, use live indexes but retain the original
		// token. A later write then starts another pass when this one drains
		// instead of repeatedly sending a busy ledger back to the newest week.
		idle := len(w.window) == 0 && w.through == ""
		if c.Today != w.today || (idle && w.update && source != w.source) {
			w.today, w.source = c.Today, source
			w.window, w.through, w.retry = nil, "", false
			if c.Today > c.OriginDate {
				today, _ := time.Parse(time.DateOnly, c.Today)
				w.through = today.AddDate(0, 0, -1).Format(time.DateOnly)
			}
		}
		if len(w.window) == 0 && w.through != "" {
			window, next, err := c.closedWindow(w.through, w.weekStart, w.update)
			if err != nil {
				return err
			}
			w.window, w.through = window, next
		}
		if len(w.window) == 0 {
			return nil
		}
		id, err = w.selectNext(ctx, repo)
		return err
	})
	if err == nil && id != "" {
		result, generateErr := w.app.generateReportWithRetry(ctx, repo, id, false, w)
		published, err = result.Version != 0, generateErr
	}
	// Move past a failed period so it cannot starve other reports. Revisit
	// failures on a later pass, even if the source token is unchanged.
	w.retry = w.retry || err != nil
	more = len(w.window) != 0 || w.through != ""
	if !more && w.retry {
		w.today = ""
	}
	return published, more, err
}

func (w *WealthReportSweep) selectNext(ctx context.Context, repo wealthReportArchive) (string, error) {
	keys := make([]string, len(w.window))
	for i, p := range w.window {
		keys[i] = p.ID
	}
	records, err := repo.WealthReportIndexes(ctx, keys)
	if err != nil {
		// Revisit an unreadable window next pass without blocking older ones.
		w.window = nil
		return "", err
	}
	for len(w.window) > 0 {
		p := w.window[0]
		w.window = w.window[1:]
		needed, err := w.needsReport(p, records)
		if err != nil {
			return "", err
		}
		if needed {
			return p.ID, nil
		}
	}
	return "", nil
}

func (w *WealthReportSweep) needsReport(p WealthReportPeriod, records map[string]domain.WealthReportRecord) (bool, error) {
	r, exists := records[p.ID]
	if !exists {
		return w.create && (p.Kind != "week" || p.WeekStart == w.weekStart), nil
	}
	if !w.update {
		return false, nil
	}
	summary, err := decodeReportSummary(r)
	if err != nil {
		return false, err
	}
	stale, _, _ := reportFreshness(r, summary.Policy, p)
	return stale, nil
}

// Page by nominal end date, including weeks straddling the window edge.
// Thirteen weeks bound a read to 26 weekly keys (both saved rules), at
// most four months, two quarters and one year, regardless of ledger age.
func (c reportCalendar) closedWindow(through, weekStart string, update bool) ([]WealthReportPeriod, string, error) {
	end, err := time.Parse(time.DateOnly, through)
	if err != nil {
		return nil, "", err
	}
	start := end.AddDate(0, 0, 1-13*7)
	first := max(c.OriginDate, start.Format(time.DateOnly))
	next := ""
	if first > c.OriginDate {
		next = start.AddDate(0, 0, -1).Format(time.DateOnly)
	}
	var periods []WealthReportPeriod
	for _, series := range []struct{ kind, rule string }{
		{"year", ""}, {"quarter", ""}, {"month", ""},
		{"week", settings.WeekStartMonday}, {"week", settings.WeekStartSunday},
	} {
		if series.kind == "week" && !update && series.rule != weekStart {
			continue
		}
		for day := end; ; {
			p, err := c.period(day, series.kind, series.rule)
			if err != nil {
				return nil, "", err
			}
			if p.End <= through && p.Available && !p.Preview {
				periods = append(periods, p)
			}
			if p.Start <= first {
				break
			}
			label, _ := time.Parse(time.DateOnly, p.Start)
			day = label.AddDate(0, 0, -1)
		}
	}
	slices.SortStableFunc(periods, func(a, b WealthReportPeriod) int { return cmp.Compare(b.End, a.End) })
	return periods, next, nil
}
