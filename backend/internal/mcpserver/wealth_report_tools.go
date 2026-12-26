package mcpserver

import (
	"context"
	"encoding/json"
	"errors"
	"strconv"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"
	"github.com/google/uuid"
)

const maxWealthReportBatchSize = 24

type WealthReportListInput struct {
	WeekStart string `json:"weekStart,omitempty" jsonschema:"Optional week boundary rule: monday (default) or sunday"`
	Kind      string `json:"kind,omitempty" jsonschema:"Optional period kind filter: week, month, quarter or year"`
	Year      string `json:"year,omitempty" jsonschema:"Optional 4-digit year filter (YYYY)"`
	Status    string `json:"status,omitempty" jsonschema:"Optional status filter: all (default), generated, missing, stale or preview"`
	Limit     int    `json:"limit,omitempty" jsonschema:"Initial rows per section, maximum 100; continuation default 25"`
}

type WealthReportReadInput struct {
	ID       string   `json:"id" jsonschema:"Required wealth report period ID from list_wealth_reports"`
	Version  int      `json:"version,omitempty" jsonschema:"Saved version to read (0 or omitted reads latest); must be 0 when preview is true"`
	Preview  bool     `json:"preview,omitempty" jsonschema:"Set true to compute an in-progress period preview without saving a version"`
	Currency string   `json:"currency,omitempty" jsonschema:"Optional original currency code (ISO 4217); omitted or household returns household base-currency totals"`
	Sections []string `json:"sections,omitempty" jsonschema:"Optional detail sections to include: currencies, trend, sources, drivers, exchanges, activityAccounts, activityTop, allocations, debt, events, milestones, highlights, periodComparisons, monthlyHistory"`
	Limit    int      `json:"limit,omitempty" jsonschema:"Initial rows per selected section, maximum 100; continuation default 25"`
}

type WealthReportCompareInput struct {
	ID          string `json:"id" jsonschema:"Required wealth report period ID from list_wealth_reports"`
	FromVersion int    `json:"fromVersion" jsonschema:"Older archived version number (>= 1)"`
	ToVersion   int    `json:"toVersion,omitempty" jsonschema:"Newer archived version number (0 or omitted selects latest)"`
	Currency    string `json:"currency,omitempty" jsonschema:"Optional original currency code filter"`
	Limit       int    `json:"limit,omitempty" jsonschema:"Initial currency rows, maximum 100; continuation default 25"`
}

type GenerateWealthReportInput struct {
	ID  string   `json:"id,omitempty" jsonschema:"Single closed period ID to generate or refresh (mutually exclusive with ids)"`
	IDs []string `json:"ids,omitempty" jsonschema:"Batch of up to 24 closed period IDs to generate or refresh (mutually exclusive with id)"`
}

var wealthReportSections = []string{
	"currencies", "trend", "sources", "drivers", "exchanges",
	"activityAccounts", "activityTop", "allocations", "debt",
	"events", "milestones", "highlights", "periodComparisons", "monthlyHistory",
}

type wealthReportListSummary struct {
	Timezone       string `json:"timezone"`
	Today          string `json:"today"`
	OriginDate     string `json:"originDate"`
	HouseholdName  string `json:"householdName"`
	BaseCurrency   string `json:"baseCurrency"`
	WeekStart      string `json:"weekStart"`
	TotalCount     int    `json:"totalCount"`
	GeneratedCount int    `json:"generatedCount"`
	MissingCount   int    `json:"missingCount"`
	StaleCount     int    `json:"staleCount"`
	PreviewCount   int    `json:"previewCount"`
	MatchedCount   int    `json:"matchedCount"`
}

type wealthReportBalanceHeadline struct {
	Currency   string                         `json:"currency"`
	Opening    application.WealthReportBalance `json:"opening"`
	Closing    application.WealthReportBalance `json:"closing"`
	Change     application.WealthReportBalance `json:"change"`
	GrowthRate *string                        `json:"growthRate,omitempty"`
	TrendCount int                            `json:"trendCount"`
}

type wealthReportAnalysisHeadline struct {
	Status             domain.Completeness               `json:"status"`
	Summary            []application.WealthReportSummaryFact `json:"summary,omitempty"`
	AttributedTotal    *domain.MoneyView                 `json:"attributedTotal,omitempty"`
	AttributionGap     *domain.MoneyView                 `json:"attributionGap,omitempty"`
	ResidualIssueCount int                               `json:"residualIssueCount"`
	Income             *domain.MoneyView                 `json:"income,omitempty"`
	Expenses           *domain.MoneyView                 `json:"expenses,omitempty"`
	Savings            *domain.MoneyView                 `json:"savings,omitempty"`
	SavingsRate        *string                           `json:"savingsRate,omitempty"`
	InvestmentReturn   *domain.MoneyView                 `json:"investmentReturn,omitempty"`
	ReturnStatus       domain.Completeness               `json:"returnStatus"`
	ReturnRate         *string                           `json:"returnRate,omitempty"`
	RatedDays          int                               `json:"ratedDays"`
	TotalDays          int                               `json:"totalDays"`
	DriversCount       int                               `json:"driversCount"`
	ExchangesCount     int                               `json:"exchangesCount"`
}

type wealthReportHighlightsHeadline struct {
	TotalDays        int                               `json:"totalDays"`
	ValidCloses      int                               `json:"validCloses"`
	ComparableDays   int                               `json:"comparableDays"`
	ComparableMonths int                               `json:"comparableMonths"`
	HighestMonth     *application.WealthReportContribution `json:"highestMonth,omitempty"`
	LowestMonth      *application.WealthReportContribution `json:"lowestMonth,omitempty"`
	High             *application.WealthReportPoint    `json:"high,omitempty"`
	Low              *application.WealthReportPoint    `json:"low,omitempty"`
	Drawdown         *application.WealthReportDrawdown `json:"drawdown,omitempty"`
}

type wealthReportMonthlyHistoryHeadline struct {
	MonthsCount             int               `json:"monthsCount"`
	AverageChange           *domain.MoneyView `json:"averageChange,omitempty"`
	AverageSavings          *domain.MoneyView `json:"averageSavings,omitempty"`
	AverageInvestmentReturn *domain.MoneyView `json:"averageInvestmentReturn,omitempty"`
}

type wealthReportReadSummary struct {
	Policy              string                              `json:"policy"`
	Period              application.WealthReportPeriod      `json:"period"`
	HouseholdName       string                              `json:"householdName"`
	Timezone            string                              `json:"timezone"`
	Scope               string                              `json:"scope"`
	Version             int                                 `json:"version"`
	Versions            []int                               `json:"versions"`
	GeneratedAt         string                              `json:"generatedAt"`
	VerifiedAt          string                              `json:"verifiedAt"`
	Changed             bool                                `json:"changed"`
	Stale               bool                                `json:"stale"`
	StaleFrom           string                              `json:"staleFrom,omitempty"`
	StaleReason         string                              `json:"staleReason,omitempty"`
	Balances            wealthReportBalanceHeadline         `json:"balances"`
	Analysis            wealthReportAnalysisHeadline        `json:"analysis"`
	AvailableCurrencies []string                            `json:"availableCurrencies"`
	SourcesCount        int                                 `json:"sourcesCount"`
	Highlights          *wealthReportHighlightsHeadline     `json:"highlights,omitempty"`
	MonthlyHistory      *wealthReportMonthlyHistoryHeadline `json:"monthlyHistory,omitempty"`
	DebtPages           *wealthReportDebtPages              `json:"debtPages,omitempty"`
}

type wealthReportDebtPages struct {
	AccountsSection string `json:"accountsSection"`
	AccountCount    int    `json:"accountCount"`
	EventsSection   string `json:"eventsSection"`
	EventCount      int    `json:"eventCount"`
}

type wealthReportCurrencyOverview struct {
	Currency   string                          `json:"currency"`
	Opening    application.WealthReportBalance `json:"opening"`
	Closing    application.WealthReportBalance `json:"closing"`
	Change     application.WealthReportBalance `json:"change"`
	GrowthRate *string                         `json:"growthRate,omitempty"`
	TrendCount int                             `json:"trendCount"`
}

type wealthReportCompareSummary struct {
	ID              string                                   `json:"id"`
	FromVersion     int                                      `json:"fromVersion"`
	ToVersion       int                                      `json:"toVersion"`
	Household       application.WealthReportSeriesComparison `json:"household"`
	CurrenciesCount int                                      `json:"currenciesCount"`
}

type generatedWealthReportSummary struct {
	ID          string                         `json:"id"`
	Version     int                            `json:"version"`
	Versions    []int                          `json:"versions"`
	Changed     bool                           `json:"changed"`
	Created     bool                           `json:"created"`
	Stale       bool                           `json:"stale"`
	GeneratedAt string                         `json:"generatedAt"`
	VerifiedAt  string                         `json:"verifiedAt"`
	Closing     application.WealthReportAmount `json:"closing"`
	Change      application.WealthReportAmount `json:"change"`
}

type generatedWealthReportFailure struct {
	ID      string `json:"id"`
	Code    string `json:"code"`
	Message string `json:"message"`
}

type generateWealthReportReceipt struct {
	Reports        []generatedWealthReportSummary `json:"reports"`
	CreatedCount   int                            `json:"createdCount"`
	UpdatedCount   int                            `json:"updatedCount"`
	UnchangedCount int                            `json:"unchangedCount"`
	Failed         []generatedWealthReportFailure `json:"failed,omitempty"`
}

func (s *Service) wealthReportTools(server *toolSet, mode string) {
	generation := s.contextGeneration
	readTool(server, "list_wealth_reports", "List weekly, monthly, quarterly and annual wealth report periods with version, freshness, stale reason and closing/change amounts. Filter by weekStart, kind, year or status; page rows with get_read_page.", func(ctx context.Context, in WealthReportListInput) (any, error) {
		return s.pagedWealthReportList(ctx, generation, in)
	})
	analysisTool(server, "get_wealth_report", "Read a saved wealth report (latest or historical version) or compute an in-progress preview (preview=true). Omit currency for household totals or pass an ISO currency code for original-currency analysis. Request sections for trend, sources, drivers, exchanges, activityAccounts, activityTop, allocations, debt, events, milestones, highlights, periodComparisons or monthlyHistory; page with get_read_page. Previews may refresh derived snapshots.", func(ctx context.Context, in WealthReportReadInput) (any, error) {
		return s.pagedWealthReportDetail(ctx, generation, in)
	})
	readTool(server, "compare_wealth_report_versions", "Compare two archived versions of a wealth report across household totals and original currencies, highlighting changes to cash flows, attribution, returns and net worth. Page currencies with get_read_page.", func(ctx context.Context, in WealthReportCompareInput) (any, error) {
		return s.pagedWealthReportComparison(ctx, generation, in)
	})
	if mode != ReadWrite {
		return
	}
	ledgerWriteTool(s, server, "generate_wealth_report", "Generate or refresh one closed wealth report (id) or a batch of up to 24 closed period IDs (ids) from list_wealth_reports. Saves immutable versions (up to 3 retained per period) and returns compact summaries; unchanged recalculations keep their version number. Never modifies ledger activities. Read full contents with get_wealth_report.", func(ctx context.Context, in GenerateWealthReportInput) (any, error) {
		return s.generateWealthReportsMCP(ctx, in)
	})
}

func (s *Service) pagedWealthReportList(ctx context.Context, g uint64, in WealthReportListInput) (ReadEnvelope, error) {
	weekStart := strings.TrimSpace(in.WeekStart)
	if weekStart == "" {
		weekStart = settings.WeekStartMonday
	}
	if weekStart != settings.WeekStartMonday && weekStart != settings.WeekStartSunday {
		return ReadEnvelope{}, fail("validation", "weekStart must be monday or sunday")
	}
	kind := strings.TrimSpace(in.Kind)
	if kind != "" && kind != "week" && kind != "month" && kind != "quarter" && kind != "year" {
		return ReadEnvelope{}, fail("validation", "kind must be week, month, quarter or year")
	}
	year := strings.TrimSpace(in.Year)
	if year != "" && (len(year) != 4 || strings.Trim(year, "0123456789") != "") {
		return ReadEnvelope{}, fail("validation", "year must be YYYY")
	}
	status := strings.TrimSpace(in.Status)
	if status == "" {
		status = "all"
	}
	if status != "all" && status != "generated" && status != "missing" && status != "stale" && status != "preview" {
		return ReadEnvelope{}, fail("validation", "status must be all, generated, missing, stale or preview")
	}
	return s.buildRead(ctx, g, autoInlineWhenUnset(in.Limit), func(ctx context.Context) (readCapture, error) {
		list, err := s.app.ListWealthReports(ctx, weekStart)
		if err != nil {
			return readCapture{}, err
		}
		summary := wealthReportListSummary{
			Timezone: list.Timezone, Today: list.Today, OriginDate: list.OriginDate,
			HouseholdName: list.HouseholdName, BaseCurrency: list.BaseCurrency, WeekStart: weekStart,
			TotalCount: len(list.Rows),
		}
		filtered := make([]application.WealthReportRow, 0, len(list.Rows))
		for _, row := range list.Rows {
			switch {
			case row.Period.Preview:
				summary.PreviewCount++
			case row.Version == 0:
				summary.MissingCount++
			default:
				summary.GeneratedCount++
				if row.Stale {
					summary.StaleCount++
				}
			}
			if kind != "" && row.Period.Kind != kind {
				continue
			}
			if year != "" && !strings.HasPrefix(row.Period.End, year) {
				continue
			}
			switch status {
			case "generated":
				if row.Period.Preview || row.Version == 0 {
					continue
				}
			case "missing":
				if row.Period.Preview || row.Version != 0 || !row.Period.Available {
					continue
				}
			case "stale":
				if row.Version == 0 || !row.Stale {
					continue
				}
			case "preview":
				if !row.Period.Preview {
					continue
				}
			}
			filtered = append(filtered, row)
		}
		summary.MatchedCount = len(filtered)
		rows, err := readRows(filtered)
		if err != nil {
			return readCapture{}, err
		}
		return readCapture{
			Kind: "wealth_report_list", Query: in, AvailableSections: []string{"rows"},
			Summary:  summary,
			Sections: map[string][]json.RawMessage{"rows": rows},
		}, nil
	})
}

func (s *Service) pagedWealthReportDetail(ctx context.Context, g uint64, in WealthReportReadInput) (ReadEnvelope, error) {
	id := strings.TrimSpace(in.ID)
	if id == "" {
		return ReadEnvelope{}, fail("validation", "id is required")
	}
	if in.Version < 0 {
		return ReadEnvelope{}, fail("validation", "version must be >= 0")
	}
	if in.Preview && in.Version != 0 {
		return ReadEnvelope{}, fail("validation", "version must be 0 when preview is true")
	}
	if err := validateReadValues(in.Sections, wealthReportSections, false); err != nil {
		return ReadEnvelope{}, err
	}
	currency := strings.ToUpper(strings.TrimSpace(in.Currency))
	if currency == "HOUSEHOLD" {
		currency = ""
	}
	return s.buildRead(ctx, g, autoInlineWhenUnset(in.Limit), func(ctx context.Context) (readCapture, error) {
		var detail application.WealthReportDetail
		var err error
		if in.Preview {
			detail, err = s.app.GenerateWealthReport(ctx, id, true)
		} else {
			detail, err = s.app.ReadWealthReport(ctx, id, in.Version)
		}
		if err != nil {
			return readCapture{}, err
		}
		return wealthReportDetailCapture(in, detail, currency)
	})
}

func wealthReportDetailCapture(in WealthReportReadInput, detail application.WealthReportDetail, currency string) (readCapture, error) {
	availableCurrencies := make([]string, 0, len(detail.Balances.Currencies))
	for _, c := range detail.Balances.Currencies {
		availableCurrencies = append(availableCurrencies, c.Currency)
	}
	scope := "household"
	selectedSeries := detail.Balances.Household
	selectedAnalysis := detail.Analysis
	if currency != "" {
		foundSeries := false
		for _, c := range detail.Balances.Currencies {
			if strings.EqualFold(c.Currency, currency) {
				selectedSeries = c
				scope = c.Currency
				foundSeries = true
				break
			}
		}
		if !foundSeries {
			return readCapture{}, fail("not_found", "currency not present in this wealth report")
		}
		selectedAnalysis = application.WealthReportAnalysis{}
		for _, n := range detail.NativeAnalysis {
			if strings.EqualFold(n.Currency, scope) {
				selectedAnalysis = n.Analysis
				break
			}
		}
	}

	summary := wealthReportReadSummary{
		Policy: detail.Policy, Period: detail.Period, HouseholdName: detail.HouseholdName, Timezone: detail.Timezone,
		Scope: scope, Version: detail.Version, Versions: detail.Versions,
		GeneratedAt: detail.GeneratedAt, VerifiedAt: detail.VerifiedAt, Changed: detail.Changed,
		Stale: detail.Stale, StaleFrom: detail.StaleFrom, StaleReason: detail.StaleReason,
		Balances: wealthReportBalanceHeadline{
			Currency: selectedSeries.Currency, Opening: selectedSeries.Opening, Closing: selectedSeries.Closing,
			Change: selectedSeries.Change, GrowthRate: selectedSeries.GrowthRate, TrendCount: len(selectedSeries.Trend),
		},
		Analysis: wealthReportAnalysisHeadline{
			Status: selectedAnalysis.Status, Summary: selectedAnalysis.Summary,
			AttributedTotal: selectedAnalysis.AttributedTotal, AttributionGap: selectedAnalysis.AttributionGap,
			ResidualIssueCount: selectedAnalysis.ResidualIssueCount,
			Income: selectedAnalysis.Income, Expenses: selectedAnalysis.Expenses, Savings: selectedAnalysis.Savings,
			SavingsRate: selectedAnalysis.SavingsRate, InvestmentReturn: selectedAnalysis.InvestmentReturn,
			ReturnStatus: selectedAnalysis.ReturnStatus, ReturnRate: selectedAnalysis.ReturnRate,
			RatedDays: selectedAnalysis.RatedDays, TotalDays: selectedAnalysis.TotalDays,
			DriversCount: len(selectedAnalysis.Drivers), ExchangesCount: len(selectedAnalysis.Exchanges),
		},
		AvailableCurrencies: availableCurrencies,
		SourcesCount:        len(detail.Balances.Sources),
	}
	if scope == "household" && detail.Highlights != nil {
		summary.Highlights = &wealthReportHighlightsHeadline{
			TotalDays: detail.Highlights.TotalDays, ValidCloses: detail.Highlights.ValidCloses,
			ComparableDays: detail.Highlights.ComparableDays, ComparableMonths: detail.Highlights.ComparableMonths,
			HighestMonth: detail.Highlights.HighestMonth, LowestMonth: detail.Highlights.LowestMonth,
			High: detail.Highlights.High, Low: detail.Highlights.Low, Drawdown: detail.Highlights.Drawdown,
		}
	}
	if scope == "household" && detail.MonthlyHistory != nil {
		summary.MonthlyHistory = &wealthReportMonthlyHistoryHeadline{
			MonthsCount: len(detail.MonthlyHistory.Months),
			AverageChange: detail.MonthlyHistory.AverageChange, AverageSavings: detail.MonthlyHistory.AverageSavings,
			AverageInvestmentReturn: detail.MonthlyHistory.AverageInvestmentReturn,
		}
	}

	capture := readCapture{
		Kind: "wealth_report", Query: in, AvailableSections: wealthReportSections,
		Sections: map[string][]json.RawMessage{},
	}
	for _, section := range in.Sections {
		if _, exists := capture.Sections[section]; exists {
			continue
		}
		var rows []json.RawMessage
		var err error
		switch section {
		case "currencies":
			items := make([]wealthReportCurrencyOverview, 0, len(detail.Balances.Currencies))
			for _, c := range detail.Balances.Currencies {
				items = append(items, wealthReportCurrencyOverview{
					Currency: c.Currency, Opening: c.Opening, Closing: c.Closing, Change: c.Change,
					GrowthRate: c.GrowthRate, TrendCount: len(c.Trend),
				})
			}
			rows, err = readRows(items)
		case "trend":
			rows, err = readRows(selectedSeries.Trend)
		case "sources":
			if scope == "household" {
				rows, err = readRows(detail.Balances.Sources)
			} else {
				filtered := make([]application.WealthReportBalanceSource, 0)
				for _, src := range detail.Balances.Sources {
					if strings.EqualFold(src.Currency, scope) {
						filtered = append(filtered, src)
					}
				}
				rows, err = readRows(filtered)
			}
		case "drivers":
			rows, err = readRows(selectedAnalysis.Drivers)
		case "exchanges":
			rows, err = readRows(selectedAnalysis.Exchanges)
		case "activityAccounts":
			if selectedAnalysis.Activity != nil {
				rows, err = readRows(selectedAnalysis.Activity.Accounts)
			} else {
				rows = []json.RawMessage{}
			}
		case "activityTop":
			if selectedAnalysis.Activity != nil {
				rows, err = readRows(selectedAnalysis.Activity.Top)
			} else {
				rows = []json.RawMessage{}
			}
		case "allocations":
			filtered := make([]application.WealthReportAllocation, 0, len(detail.Allocations))
			for _, item := range detail.Allocations {
				if (scope == "household" && item.Household) || (scope != "household" && !item.Household && strings.EqualFold(item.Currency, scope)) {
					filtered = append(filtered, item)
				}
			}
			rows, err = readRows(filtered)
		case "debt":
			filtered := make([]application.WealthReportDebt, 0, len(detail.Debt))
			for _, item := range detail.Debt {
				if (scope == "household" && item.Household) || (scope != "household" && !item.Household && strings.EqualFold(item.Currency, scope)) {
					filtered = append(filtered, item)
				}
			}
			summary.DebtPages, err = addWealthDebtSections(capture.Sections, filtered)
			if err != nil {
				return readCapture{}, err
			}
			continue
		case "events":
			if detail.Events == nil {
				rows = []json.RawMessage{}
			} else if scope == "household" {
				combined := make([]application.WealthReportEvent, 0, len(detail.Events.Household)+len(detail.Events.Unpriced))
				combined = append(combined, detail.Events.Household...)
				combined = append(combined, detail.Events.Unpriced...)
				rows, err = readRows(combined)
			} else {
				var scoped []application.WealthReportEvent
				for _, c := range detail.Events.Currencies {
					if strings.EqualFold(c.Currency, scope) {
						scoped = c.Top
						break
					}
				}
				rows, err = readRows(scoped)
			}
		case "milestones":
			if scope == "household" && detail.Events != nil {
				rows, err = readRows(detail.Events.Milestones)
			} else {
				rows = []json.RawMessage{}
			}
		case "highlights":
			if scope == "household" && detail.Highlights != nil {
				type highlightItem struct {
					Group string `json:"group"`
					Value any    `json:"value"`
				}
				items := make([]highlightItem, 0, len(detail.Highlights.TopDays)+len(detail.Highlights.Months)+len(detail.Highlights.Quarters))
				for _, d := range detail.Highlights.TopDays {
					items = append(items, highlightItem{Group: "topDay", Value: d})
				}
				for _, m := range detail.Highlights.Months {
					items = append(items, highlightItem{Group: "month", Value: m})
				}
				for _, q := range detail.Highlights.Quarters {
					items = append(items, highlightItem{Group: "quarter", Value: q})
				}
				rows, err = readRows(items)
			} else {
				rows = []json.RawMessage{}
			}
		case "periodComparisons":
			if scope == "household" {
				type householdComparison struct {
					Kind       string                                     `json:"kind"`
					From       string                                     `json:"from"`
					To         string                                     `json:"to"`
					Comparable bool                                       `json:"comparable"`
					Metrics    []application.WealthReportComparisonMetric `json:"metrics"`
				}
				items := make([]householdComparison, 0, len(detail.PeriodComparisons))
				for _, c := range detail.PeriodComparisons {
					items = append(items, householdComparison{Kind: c.Kind, From: c.From, To: c.To, Comparable: c.Comparable, Metrics: c.Household})
				}
				rows, err = readRows(items)
			} else {
				type nativeComparison struct {
					Kind       string                                     `json:"kind"`
					From       string                                     `json:"from"`
					To         string                                     `json:"to"`
					Comparable bool                                       `json:"comparable"`
					Currency   string                                     `json:"currency"`
					Metrics    []application.WealthReportComparisonMetric `json:"metrics"`
				}
				items := make([]nativeComparison, 0, len(detail.PeriodComparisons))
				for _, c := range detail.PeriodComparisons {
					for _, cur := range c.Currencies {
						if strings.EqualFold(cur.Currency, scope) {
							items = append(items, nativeComparison{Kind: c.Kind, From: c.From, To: c.To, Comparable: c.Comparable, Currency: cur.Currency, Metrics: cur.Metrics})
							break
						}
					}
				}
				rows, err = readRows(items)
			}
		case "monthlyHistory":
			if scope == "household" && detail.MonthlyHistory != nil {
				rows, err = readRows(detail.MonthlyHistory.Months)
			} else {
				rows = []json.RawMessage{}
			}
		}
		if err != nil {
			return readCapture{}, err
		}
		capture.Sections[section] = rows
	}
	capture.Summary = summary
	return capture, nil
}

// A scope can contain a year of events in a single row. Keep the nested
// representation whenever that row can be delivered on its own continuation.
func wealthDebtSectionFits(section string, rows []json.RawMessage) (bool, error) {
	if len(rows) == 0 {
		return true, nil
	}
	// Size the largest row with the full page header and a maximum-length
	// timestamp. This local projection never issues a cursor to the caller.
	var sizing boundedReadCache
	e := readCapture{Kind: "wealth_report", CapturedAt: time.Unix(0, 1)}
	page := sizing.base(uuid.Nil.String(), e)
	page.Section = section
	info := sizing.pageInfoSize(page.CaptureID, section, e, len(rows), 0, 1)
	page.Page = &info
	largest := 0
	for i := range rows {
		if len(rows[i]) > len(rows[largest]) {
			largest = i
		}
	}
	page.Items = rows[largest : largest+1]
	return readFits(page)
}

func addWealthDebtSections(sections map[string][]json.RawMessage, books []application.WealthReportDebt) (*wealthReportDebtPages, error) {
	rows, err := readRows(books)
	if err != nil {
		return nil, err
	}
	if fits, err := wealthDebtSectionFits("debt", rows); err != nil {
		return nil, err
	} else if fits {
		sections["debt"] = rows
		return nil, nil
	}
	// Only the MCP copies are detached. Keep archived totals, order and values
	// intact, including separate principal, overpayment and fee legs of one activity.
	type accountRow struct {
		application.WealthReportDebtAccount
		EventCount int `json:"eventCount"`
	}
	type eventRow struct {
		AccountID string `json:"accountId"`
		EventID   string `json:"eventId"`
		application.WealthReportDebtEvent
	}
	var accounts []accountRow
	var events []eventRow
	for i, book := range books {
		for _, account := range book.Accounts {
			for j, event := range account.Events {
				events = append(events, eventRow{account.AccountID, account.AccountID + "/" + strconv.Itoa(j+1), event})
			}
			count := len(account.Events)
			account.Events = nil
			accounts = append(accounts, accountRow{account, count})
		}
		books[i].Accounts = nil
	}
	pages := &wealthReportDebtPages{
		AccountsSection: "debtAccounts", AccountCount: len(accounts),
		EventsSection: "debtEvents", EventCount: len(events),
	}
	if sections["debt"], err = readRows(books); err != nil {
		return nil, err
	}
	if sections[pages.AccountsSection], err = readRows(accounts); err != nil {
		return nil, err
	}
	if sections[pages.EventsSection], err = readRows(events); err != nil {
		return nil, err
	}
	for _, section := range []string{"debt", pages.AccountsSection, pages.EventsSection} {
		if fits, err := wealthDebtSectionFits(section, sections[section]); err != nil {
			return nil, err
		} else if !fits {
			return nil, fail("too_large", "single_item exceeds read wire budget in "+section)
		}
	}
	return pages, nil
}

func (s *Service) pagedWealthReportComparison(ctx context.Context, g uint64, in WealthReportCompareInput) (ReadEnvelope, error) {
	id := strings.TrimSpace(in.ID)
	if id == "" {
		return ReadEnvelope{}, fail("validation", "id is required")
	}
	if in.FromVersion <= 0 || in.ToVersion < 0 {
		return ReadEnvelope{}, fail("validation", "fromVersion must be >= 1 and toVersion must be >= 0")
	}
	currency := strings.ToUpper(strings.TrimSpace(in.Currency))
	if currency == "HOUSEHOLD" {
		currency = ""
	}
	return s.buildRead(ctx, g, autoInlineWhenUnset(in.Limit), func(ctx context.Context) (readCapture, error) {
		cmp, err := s.app.CompareWealthReports(ctx, id, in.FromVersion, in.ToVersion)
		if err != nil {
			return readCapture{}, err
		}
		currencies := cmp.Currencies
		if currency != "" {
			filtered := make([]application.WealthReportSeriesComparison, 0, 1)
			for _, c := range cmp.Currencies {
				if strings.EqualFold(c.Currency, currency) {
					filtered = append(filtered, c)
					break
				}
			}
			currencies = filtered
		}
		rows, err := readRows(currencies)
		if err != nil {
			return readCapture{}, err
		}
		return readCapture{
			Kind: "wealth_report_comparison", Query: in, AvailableSections: []string{"currencies"},
			Summary: wealthReportCompareSummary{
				ID: id, FromVersion: cmp.FromVersion, ToVersion: cmp.ToVersion,
				Household: cmp.Household, CurrenciesCount: len(currencies),
			},
			Sections: map[string][]json.RawMessage{"currencies": rows},
		}, nil
	})
}

func (s *Service) generateWealthReportsMCP(ctx context.Context, in GenerateWealthReportInput) (any, error) {
	singleID := strings.TrimSpace(in.ID)
	hasSingle := singleID != ""
	hasBatch := len(in.IDs) > 0
	if hasSingle == hasBatch {
		return nil, fail("validation", "supply exactly one of id or ids")
	}
	var ids []string
	if hasSingle {
		ids = []string{singleID}
	} else {
		if len(in.IDs) > maxWealthReportBatchSize {
			return nil, fail("validation", "ids exceeds maximum batch size of 24")
		}
		seen := make(map[string]struct{}, len(in.IDs))
		for _, raw := range in.IDs {
			trimmed := strings.TrimSpace(raw)
			if trimmed == "" {
				return nil, fail("validation", "ids must not contain empty period IDs")
			}
			if _, dup := seen[trimmed]; !dup {
				seen[trimmed] = struct{}{}
				ids = append(ids, trimmed)
			}
		}
	}
	receipt := generateWealthReportReceipt{Reports: make([]generatedWealthReportSummary, 0, len(ids))}
	for _, id := range ids {
		detail, err := s.app.GenerateWealthReport(ctx, id, false)
		if err != nil {
			if hasSingle {
				return nil, err
			}
			code := "internal"
			msg := "wealth report generation failed"
			var domainErr *domain.Error
			if errors.As(err, &domainErr) {
				code = string(domainErr.Code)
				msg = domainErr.Message
			} else if wireErr, ok := apierror.Parse(err.Error()); ok {
				code = wireErr.Code
				msg = wireErr.Message
			}
			receipt.Failed = append(receipt.Failed, generatedWealthReportFailure{ID: id, Code: code, Message: msg})
			continue
		}
		created := detail.Version == 1 && detail.Changed
		switch {
		case created:
			receipt.CreatedCount++
		case detail.Changed:
			receipt.UpdatedCount++
		default:
			receipt.UnchangedCount++
		}
		receipt.Reports = append(receipt.Reports, generatedWealthReportSummary{
			ID: detail.Period.ID, Version: detail.Version, Versions: detail.Versions,
			Changed: detail.Changed, Created: created, Stale: detail.Stale,
			GeneratedAt: detail.GeneratedAt, VerifiedAt: detail.VerifiedAt,
			Closing: detail.Balances.Household.Closing.NetWorth,
			Change:  detail.Balances.Household.Change.NetWorth,
		})
	}
	return receipt, nil
}
