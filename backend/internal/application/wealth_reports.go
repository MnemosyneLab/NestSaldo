package application

import (
	"cmp"
	"context"
	"errors"
	"slices"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

// Bump for changes in the meaning of published facts. The list can then
// signal old reports without having to deserialize their daily series.
const wealthReportPolicy = "household-closed-days/6"

type wealthReportArchive interface {
	WealthReportSource(context.Context) (domain.WealthReportSource, error)
	WealthReportIndexes(context.Context, []string) (map[string]domain.WealthReportRecord, error)
	ListWealthReports(context.Context) ([]domain.WealthReportRecord, error)
	ReadWealthReport(context.Context, string, int) (domain.WealthReportRecord, error)
	PublishWealthReport(context.Context, domain.WealthReportCandidate) (domain.WealthReportRecord, error)
}

type WealthReportList struct {
	Timezone      string            `json:"timezone"`
	Today         string            `json:"today"`
	OriginDate    string            `json:"originDate"`
	HouseholdName string            `json:"householdName"`
	BaseCurrency  string            `json:"baseCurrency"`
	Rows          []WealthReportRow `json:"rows"`
}

type WealthReportRow struct {
	Period      WealthReportPeriod  `json:"period"`
	Version     int                 `json:"version"`
	Stale       bool                `json:"stale"`
	StaleFrom   string              `json:"staleFrom,omitempty"`
	StaleReason string              `json:"staleReason,omitempty"`
	GeneratedAt string              `json:"generatedAt"`
	Closing     *WealthReportAmount `json:"closing,omitempty"`
	Change      *WealthReportAmount `json:"change,omitempty"`
}

type wealthReportSummary struct {
	Policy  string             `json:"policy"`
	Closing WealthReportAmount `json:"closing"`
	Change  WealthReportAmount `json:"change"`
}

// Only the deterministic facts are archived and compared for versioning.
// Metadata such as verification time comes from the same repository read.
type WealthReportContent struct {
	Allocations       []WealthReportAllocation       `json:"allocations,omitempty"`
	Debt              []WealthReportDebt             `json:"debt,omitempty"`
	Events            *WealthReportEvents            `json:"events,omitempty"`
	PeriodComparisons []WealthReportPeriodComparison `json:"periodComparisons,omitempty"`
	MonthlyHistory    *WealthReportMonthlyHistory    `json:"monthlyHistory,omitempty"`
	NativeAnalysis    []WealthReportNativeAnalysis   `json:"nativeAnalysis,omitempty"`
	Highlights        *WealthReportHighlights        `json:"highlights,omitempty"`
	Policy            string                         `json:"policy"`
	Period            WealthReportPeriod             `json:"period"`
	HouseholdName     string                         `json:"householdName"`
	Timezone          string                         `json:"timezone"`
	Balances          WealthReportBalances           `json:"balances"`
	Analysis          WealthReportAnalysis           `json:"analysis"`
}

type WealthReportDetail struct {
	WealthReportContent
	Version     int    `json:"version"`
	Versions    []int  `json:"versions"`
	GeneratedAt string `json:"generatedAt"`
	VerifiedAt  string `json:"verifiedAt"`
	Changed     bool   `json:"changed"`
	Stale       bool   `json:"stale"`
	StaleFrom   string `json:"staleFrom,omitempty"`
	StaleReason string `json:"staleReason,omitempty"`
}

func (s *Service) reportArchive() (wealthReportArchive, error) {
	repo, ok := s.repository.(wealthReportArchive)
	if !ok {
		return nil, &domain.Error{Code: domain.ErrUnavailable, Field: "report", Message: "wealth reports are unavailable"}
	}
	return repo, nil
}

func (s *Service) reportCalendar(ctx context.Context) (reportCalendar, error) {
	origin, err := s.HistoryOrigin(ctx)
	if err != nil {
		return reportCalendar{}, err
	}
	if origin == nil {
		return reportCalendar{}, missingHistoryOrigin()
	}
	return newReportCalendar(*origin, s.clock())
}

// After a clock rollback or a restore, an archived period may be open again
// or entirely in the future. Keep its formal versions off the current
// calendar until it closes again. Malformed keys still go through resolve.
func (c reportCalendar) archivePending(id string) bool {
	parts := strings.Split(id, "/")
	if len(parts) != 4 || parts[2] < c.Today || (parts[0] != "week" && parts[3] != "") {
		return false
	}
	day, err := time.Parse(time.DateOnly, parts[1])
	if err != nil {
		return false
	}
	start, end, err := reportBounds(day, parts[0], parts[3])
	return err == nil && start.Equal(day) && end.Format(time.DateOnly) == parts[2]
}

func (s *Service) ListWealthReports(ctx context.Context, weekStart string) (result WealthReportList, err error) {
	repo, err := s.reportArchive()
	if err != nil {
		return result, err
	}
	err = s.WithRead(ctx, func(ctx context.Context) error {
		h, err := s.requireHousehold(ctx)
		if err != nil {
			return err
		}
		c, err := s.reportCalendar(ctx)
		if err != nil {
			return err
		}
		result = WealthReportList{Timezone: c.Timezone, Today: c.Today, OriginDate: c.OriginDate, HouseholdName: h.Name, BaseCurrency: h.BaseCurrency.String(), Rows: []WealthReportRow{}}
		if c.Today < c.OriginDate {
			return nil
		}
		periods, err := c.periods(weekStart)
		if err != nil {
			return err
		}
		records, err := repo.ListWealthReports(ctx)
		if err != nil {
			return err
		}
		index := make(map[string]int, len(periods))
		for _, p := range periods {
			index[p.ID] = len(result.Rows)
			result.Rows = append(result.Rows, WealthReportRow{Period: p})
		}
		for _, r := range records {
			if c.archivePending(r.Key) {
				continue
			}
			summary, err := decodeReportSummary(r)
			if err != nil {
				return err
			}
			i, ok := index[r.Key]
			if !ok {
				// A retained week can use the previous first-day preference.
				p, err := c.resolve(r.Key)
				if err != nil {
					return err
				}
				i = len(result.Rows)
				result.Rows = append(result.Rows, WealthReportRow{Period: p})
			}
			row := &result.Rows[i]
			row.Version, row.GeneratedAt = r.Version, r.GeneratedAt.Format(time.RFC3339Nano)
			row.Stale, row.StaleFrom, row.StaleReason = reportFreshness(r, summary.Policy, row.Period)
			row.Closing, row.Change = &summary.Closing, &summary.Change
		}
		slices.SortStableFunc(result.Rows, func(a, b WealthReportRow) int { return cmp.Compare(b.Period.Start, a.Period.Start) })
		return nil
	})
	return result, err
}

func (s *Service) ReadWealthReport(ctx context.Context, id string, version int) (result WealthReportDetail, err error) {
	if version < 0 {
		return result, &domain.Error{Code: domain.ErrValidation, Field: "version", Message: "invalid report version"}
	}
	repo, err := s.reportArchive()
	if err != nil {
		return result, err
	}
	err = s.WithRead(ctx, func(ctx context.Context) error {
		c, err := s.reportCalendar(ctx)
		if err != nil {
			return err
		}
		period, err := c.resolve(id)
		if err != nil {
			return err
		}
		// Match the list after a clock rollback. Even an explicitly pinned
		// archive can contain a closing day that has not yet ended locally.
		if period.Preview {
			return &domain.Error{Code: domain.ErrNotFound, Field: "report", Message: "no saved report is available until the period closes"}
		}
		record, err := repo.ReadWealthReport(ctx, id, version)
		if err != nil {
			return err
		}
		var body WealthReportContent
		if jsoncodec.Unmarshal(record.Content, &body) != nil || body.Period.ID != id || body.Period.Preview || body.Policy == "" {
			return &domain.Error{Code: domain.ErrIntegrity, Field: "report", Message: "invalid report content"}
		}
		result = reportDetail(body, record)
		return nil
	})
	return result, err
}

func decodeReportSummary(r domain.WealthReportRecord) (wealthReportSummary, error) {
	var summary wealthReportSummary
	if jsoncodec.Unmarshal(r.Summary, &summary) != nil || summary.Policy == "" {
		return summary, &domain.Error{Code: domain.ErrIntegrity, Field: "report", Message: "invalid report summary"}
	}
	return summary, nil
}

// A backfill can affect opening balances in every later period. Never use
// the period start as a cutoff or suppress verification of an older version.
func reportFreshness(r domain.WealthReportRecord, policy string, period WealthReportPeriod) (bool, string, string) {
	if len(r.Versions) > 0 && r.Version != r.Versions[0] {
		return true, "", "history"
	}
	if policy != wealthReportPolicy {
		return true, "", "policy"
	}
	if !r.Stale {
		return false, "", ""
	}
	if r.Impact == (domain.WealthReportImpact{}) {
		return true, "", "unverified"
	}
	var from, reason string
	for _, cause := range []struct{ day, kind string }{
		{r.Impact.Activity, "activity"}, {r.Impact.Valuation, "valuation"},
		{r.Impact.Price, "price"}, {r.Impact.FX, "fx"},
	} {
		if cause.day == "" || cause.day > period.End {
			continue
		}
		if from == "" {
			from, reason = cause.day, cause.kind
		} else {
			from, reason = min(from, cause.day), "multiple"
		}
	}
	return from != "", from, reason
}

func reportDetail(body WealthReportContent, r domain.WealthReportRecord) WealthReportDetail {
	stale, from, reason := reportFreshness(r, body.Policy, body.Period)
	return WealthReportDetail{WealthReportContent: body, Version: r.Version, Versions: r.Versions,
		GeneratedAt: r.GeneratedAt.Format(time.RFC3339Nano), VerifiedAt: r.VerifiedAt.Format(time.RFC3339Nano),
		Changed: r.Changed, Stale: stale, StaleFrom: from, StaleReason: reason}
}

// GenerateWealthReport is deliberately one period per commit. A batch can
// release the coordinator between periods and resume from the refreshed list.
func (s *Service) GenerateWealthReport(ctx context.Context, id string, preview bool) (result WealthReportDetail, err error) {
	repo, err := s.reportArchive()
	if err != nil {
		return result, err
	}
	err = s.WithPrivateConfiguration(ctx, func(ctx context.Context) error {
		result, err = s.generateReportWithRetry(ctx, repo, id, preview, nil)
		return err
	})
	return result, err
}

func (s *Service) generateReportWithRetry(ctx context.Context, repo wealthReportArchive, id string, preview bool, sweep *WealthReportSweep) (result WealthReportDetail, err error) {
	for range 3 {
		result, err = s.generateWealthReport(ctx, repo, id, preview, sweep)
		var problem *domain.Error
		if !errors.As(err, &problem) || problem.Code != domain.ErrConflict {
			break
		}
		if problem.Field != "reportSource" && (sweep == nil || problem.Field != "inputGeneration") {
			break
		}
	}
	return result, err
}

func (s *Service) generateWealthReport(ctx context.Context, repo wealthReportArchive, id string, preview bool, sweep *WealthReportSweep) (WealthReportDetail, error) {
	var empty WealthReportDetail
	// Manual requests retain their outer permit. For automation, bracket the
	// speculative reads with the full source token. Snapshot writes
	// still take ordinary permits and retain their generation guards.
	var before domain.WealthReportSource
	var c reportCalendar
	err := s.WithRead(ctx, func(ctx context.Context) error {
		var err error
		before, err = repo.WealthReportSource(ctx)
		if err != nil {
			return err
		}
		c, err = s.reportCalendar(ctx)
		return err
	})
	if err != nil {
		return empty, err
	}
	period, err := c.resolve(id)
	if err != nil {
		return empty, err
	}
	if preview != period.Preview {
		return empty, &domain.Error{Code: domain.ErrConflict, Field: "period", Message: "report period has changed, refresh the list"}
	}
	if !period.Available {
		return empty, &domain.Error{Code: domain.ErrUnavailable, Field: "period", Message: "no closed day in this period"}
	}
	loader := s.analysisService()
	if _, guarded := s.repository.(GenerationAwareSnapshotRepository); sweep != nil && guarded {
		// Use the same generation-checked planner as financial history. Each
		// daily save and dirty-range completion takes a write permit and
		// checks its generation in SQLite. Don't monopolize the gate while
		// reconstructing a year and its reference year. Keep this override
		// local to the report, away from interactive analysis and its memo.
		loader = s.newAnalysisService()
		loader.SetSnapshotEnsurer(func(ctx context.Context, from, to string) error {
			return s.ensureSnapshotCoverage(ctx, before.HouseholdID, from, to)
		})
	}
	body, originHouseholdID, err := s.computeWealthReportBody(ctx, loader, c, period)
	if err != nil {
		if sweep != nil && !errors.Is(err, context.Canceled) && !errors.Is(err, context.DeadlineExceeded) {
			var after domain.WealthReportSource
			checkErr := s.WithRead(ctx, func(ctx context.Context) error {
				var readErr error
				after, readErr = repo.WealthReportSource(ctx)
				return readErr
			})
			if checkErr == nil && after != before {
				return empty, &domain.Error{Code: domain.ErrConflict, Field: "reportSource", Message: "ledger changed during report calculation"}
			}
		}
		return empty, err
	}
	var candidate domain.WealthReportCandidate
	if !preview {
		content, err := jsoncodec.Marshal(body)
		if err != nil {
			return empty, err
		}
		summary, err := jsoncodec.Marshal(wealthReportSummary{Policy: body.Policy, Closing: body.Balances.Household.Closing.NetWorth, Change: body.Balances.Household.Change.NetWorth})
		if err != nil {
			return empty, err
		}
		candidate = domain.WealthReportCandidate{Source: before, Key: id, Content: content, Summary: summary}
	}
	var result WealthReportDetail
	err = s.WithPrivateConfiguration(ctx, func(ctx context.Context) error {
		if err := ctx.Err(); err != nil {
			return err
		}
		after, err := repo.WealthReportSource(ctx)
		if err != nil {
			return err
		}
		now := s.clock().UTC()
		if after != before || originHouseholdID != before.HouseholdID || now.In(c.location).Format(time.DateOnly) != c.Today {
			return &domain.Error{Code: domain.ErrConflict, Field: "reportSource", Message: "ledger changed during report calculation"}
		}
		if preview {
			result = reportDetail(body, domain.WealthReportRecord{GeneratedAt: now, VerifiedAt: now, Versions: []int{}})
			return nil
		}
		if sweep != nil {
			records, err := repo.WealthReportIndexes(ctx, []string{id})
			if err != nil {
				return err
			}
			if needed, err := sweep.needsReport(period, records); err != nil || !needed {
				return err
			}
		}
		candidate.GeneratedAt = now
		record, err := repo.PublishWealthReport(ctx, candidate)
		if err != nil {
			return err
		}
		result = reportDetail(body, record)
		return nil
	})
	return result, err
}

func (s *Service) computeWealthReportBody(ctx context.Context, loader *AnalysisService, c reportCalendar, period WealthReportPeriod) (WealthReportContent, domain.HouseholdID, error) {
	var empty WealthReportContent
	query := period.query()
	input, err := loader.loadInputs(ctx, query)
	if err != nil {
		return empty, "", err
	}
	evidence := reportDisplayEvidence(input, c.location)
	var book wealthAllocationBook
	balances, err := projectWealthReportBalancesWithOptions(ctx, input, query, wealthBalanceOptions{
		allocations: &book,
		evidence:    &evidence,
	})
	if err != nil {
		return empty, "", err
	}
	allocations, err := book.project(input, balances)
	if err != nil {
		return empty, "", err
	}
	history, err := s.reportAccountHistory(ctx, input)
	if err != nil {
		return empty, "", err
	}
	debt, err := buildWealthReportDebt(ctx, input, period, balances, history)
	if err != nil {
		return empty, "", err
	}
	events, err := buildWealthReportEvents(ctx, input, period, balances, history)
	if err != nil {
		return empty, "", err
	}
	scope := history.analysisScope(input, period, c.location)
	analysis, err := buildWealthReportAnalysisWithOptions(ctx, input, query, balances.Household.Change.NetWorth, scope, wealthAnalysisOptions{
		evidence: &evidence,
		location: c.location,
	})
	if err != nil {
		return empty, "", err
	}
	analysis.Summary = wealthReportSummaryFacts(balances.Household, analysis, len(scope.mismatch) > 0)
	highlights, err := buildWealthReportHighlightsInLocation(ctx, input, period, balances, c.location)
	if err != nil {
		return empty, "", err
	}
	var exchanges []WealthReportExchange
	if len(scope.mismatch) == 0 {
		exchanges = analysis.Exchanges
	}
	native, err := buildWealthReportNativeWithOptions(ctx, input, query, balances, scope, wealthNativeOptions{
		evidence:  &evidence,
		exchanges: exchanges,
		location:  c.location,
	})
	if err != nil {
		return empty, "", err
	}
	for i := range native {
		mismatch := scope.mismatch[domain.CurrencyCode(native[i].Currency)]
		native[i].Analysis.Summary = wealthReportSummaryFacts(balances.Currencies[i], native[i].Analysis, mismatch)
	}
	body := WealthReportContent{
		Policy: wealthReportPolicy, Period: period, HouseholdName: input.Portfolio.Household.Name, Timezone: c.Timezone,
		Balances: balances, Analysis: analysis, Highlights: &highlights, NativeAnalysis: native,
		Allocations: allocations, Debt: debt, Events: events,
	}
	if err := s.reportPeriodHistory(ctx, c, &body, history, loader); err != nil {
		return empty, "", err
	}
	return body, input.Origin.HouseholdID, nil
}
