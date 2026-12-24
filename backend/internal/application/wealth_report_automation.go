package application

import (
	"cmp"
	"context"
	"errors"
	"slices"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
)

// A sweep belongs to one open service and one saved policy. Its single
// caller discards it on close, restore or a policy change. The archive is
// the only record of completed work.
type WealthReportSweep struct {
	app            *Service
	weekStart      string
	create, update bool

	today       string
	originDate  string
	source      domain.WealthReportSource
	through     string
	window      []WealthReportPeriod
	windowIndex map[string]domain.WealthReportRecord
	indexSource domain.WealthReportSource
	retry       bool
	permanent   bool
	deferred    bool
	lastPeriod  string
}

func (s *Service) NewWealthReportSweep(p settings.Settings) *WealthReportSweep {
	weekStart := p.WeekStart
	if weekStart == "" {
		weekStart = settings.WeekStartMonday
	}
	return &WealthReportSweep{app: s, weekStart: weekStart, create: p.AutoGenerateReports, update: p.AutoUpdateReports}
}

// LastPeriod returns the calendar period key attempted by the most recent Step.
func (w *WealthReportSweep) LastPeriod() string { return w.lastPeriod }

// DeferredRetry reports that the pass just completed with earlier transient
// failures queued for retry, so the caller should back off before restarting.
func (w *WealthReportSweep) DeferredRetry() bool { return w.deferred }

func isPermanentReportError(err error) bool {
	var problem *domain.Error
	if !errors.As(err, &problem) {
		return false
	}
	switch problem.Code {
	case domain.ErrIntegrity, domain.ErrDecimalOverflow:
		return true
	case domain.ErrValidation:
		return problem.Field != ""
	default:
		return false
	}
}

// Step checks at most one window and publishes at most one closed report.
// Hold the gate for selection and publication, never across background
// calculation. Recheck eligibility at commit in case a manual request won.
func (w *WealthReportSweep) Step(ctx context.Context) (published, more bool, err error) {
	w.lastPeriod = ""
	w.deferred = false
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
		if c.Today != w.today || c.OriginDate != w.originDate || (idle && (w.update || w.permanent) && source != w.source) {
			w.today, w.originDate, w.source = c.Today, c.OriginDate, source
			w.window, w.windowIndex, w.through, w.retry, w.permanent = nil, nil, "", false, false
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
			w.window, w.through, w.windowIndex = window, next, nil
		}
		if len(w.window) == 0 {
			return nil
		}
		id, err = w.selectNext(ctx, repo, source)
		return err
	})
	if err == nil && id != "" {
		w.lastPeriod = id
		result, generateErr := w.app.generateReportWithRetry(ctx, repo, id, false, w)
		published, err = result.Version != 0, generateErr
		if published && w.windowIndex != nil {
			if summary, marshalErr := jsoncodec.Marshal(wealthReportSummary{
				Policy:  result.Policy,
				Closing: result.Balances.Household.Closing.NetWorth,
				Change:  result.Balances.Household.Change.NetWorth,
			}); marshalErr == nil {
				w.windowIndex[id] = domain.WealthReportRecord{
					Key: id, Version: result.Version, Versions: result.Versions,
					Summary: summary, Stale: result.Stale,
				}
			}
		}
	}
	// Move past a failed period so it cannot starve other reports. Revisit
	// transient failures on a later pass; permanent data errors wait until the
	// ledger source or calendar day changes so the worker does not spin.
	if err != nil {
		if isPermanentReportError(err) {
			w.permanent = true
		} else {
			w.retry = true
		}
	}
	more = len(w.window) != 0 || w.through != ""
	if !more && w.retry {
		w.today = ""
		w.deferred = true
	}
	return published, more, err
}

func (w *WealthReportSweep) selectNext(ctx context.Context, repo wealthReportArchive, source domain.WealthReportSource) (string, error) {
	if w.windowIndex == nil || w.indexSource != source {
		keys := make([]string, len(w.window))
		for i, p := range w.window {
			keys[i] = p.ID
		}
		records, err := repo.WealthReportIndexes(ctx, keys)
		if err != nil {
			// Revisit an unreadable window next pass without blocking older ones.
			w.window, w.windowIndex = nil, nil
			return "", err
		}
		w.windowIndex, w.indexSource = records, source
	}
	for len(w.window) > 0 {
		p := w.window[0]
		w.window = w.window[1:]
		needed, err := w.needsReport(p, w.windowIndex)
		if err != nil {
			return "", err
		}
		if needed {
			return p.ID, nil
		}
	}
	w.windowIndex = nil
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
