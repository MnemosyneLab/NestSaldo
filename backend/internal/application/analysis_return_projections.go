package application

import (
	"context"
	"slices"
	"sort"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

// ReturnCalendarResult, ReturnDayResult, and ReturnTrendResult are application
// read models. They intentionally contain domain money and decimal values; the
// Desktop layer owns serialization, just as it does for the Asset Changes models.
type ReturnComponentAmount struct {
	Component domain.ReturnComponent
	Amount    *domain.SignedMoney
}

type ReturnIssue struct {
	Date                 domain.LocalDate
	Status               domain.Completeness
	MissingReason        string
	MissingPaymentFXPair string
}

type ReturnDayResult struct {
	AnalysisAvailability
	Valuation              domain.Valuation
	Currency               domain.CurrencyCode
	Date                   domain.LocalDate
	BeginningInvestedValue *domain.SignedMoney
	EndingInvestedValue    *domain.SignedMoney
	ReturnAmount           *domain.SignedMoney
	// AmountStatus distinguishes a complete known amount from a partial
	// component sum. A partial day can still have a useful amount even when
	// its Dietz rate is unavailable.
	AmountStatus      string
	ReturnRate        *decimal.Decimal
	RateMissingReason string
	ValuationMissing  bool
	Composition       []ReturnComponentAmount
	Contributors      []ReturnContributor
	Coverage          domain.RateCoverage
	Issues            []ReturnIssue
}

const (
	ReturnAmountComplete    = "complete"
	ReturnAmountPartial     = "partial"
	ReturnAmountUnavailable = "unavailable"
)

type ReturnCalendarSummary struct {
	ReturnDayCoverage
	BeginningInvestedValue       *domain.SignedMoney
	EndingInvestedValue          *domain.SignedMoney
	EstimatedEndingInvestedValue *domain.SignedMoney
	ReturnAmount                 *domain.SignedMoney
	AmountStatus                 string
	ReturnRate                   *decimal.Decimal
	Coverage                     domain.RateCoverage
}

// ReturnCalendarMonthResult is the backend's monthly fold of its authoritative
// daily return series. The calendar's year and month views use the same
// summary, so the UI never recomputes linked returns or rounded amount totals.
type ReturnCalendarMonthResult struct {
	Month        string
	ReturnAmount *domain.SignedMoney
	AmountStatus string
	ReturnRate   *decimal.Decimal
	Coverage     domain.RateCoverage
}

type ReturnCalendarResult struct {
	AnalysisAvailability
	Valuation         domain.Valuation
	Currency          domain.CurrencyCode
	Summary           ReturnCalendarSummary
	Months            []ReturnCalendarMonthResult
	Days              []ReturnDayResult
	PartialDailyRates map[domain.LocalDate]decimal.Decimal
	TopContributors   []ReturnContributor
	Issues            []ReturnIssue
}

type ReturnContributor struct {
	Key      string
	Label    string
	Amount   *domain.SignedMoney
	Rate     *decimal.Decimal
	Coverage domain.RateCoverage
}

// ReturnSource is the component-level breakdown shown by Return Trend. It is
// deliberately separate from ReturnContributor: the calendar's contributors
// answer "which holding/account?", while trend sources answer "which return
// component?".
type ReturnSource struct {
	Key    string
	Label  string
	Amount *domain.SignedMoney
	Share  *decimal.Decimal
}

type ReturnTrendDisplay string

const (
	ReturnTrendCumulativeAmount   ReturnTrendDisplay = "cumulative_amount"
	ReturnTrendLinkedRate         ReturnTrendDisplay = "linked_rate"
	ReturnTrendPeriodReturnAmount ReturnTrendDisplay = "period_return_amount"
)

type ReturnTrendPoint struct {
	ValuationMissing  bool
	RateMissingReason string
	Date              domain.LocalDate
	Amount            *domain.SignedMoney
	// Rate is the daily return rate. Value is intentionally empty for
	// linked_rate; the period-linked rate lives on ReturnTrendResult.Rate.
	Rate     *decimal.Decimal
	Value    *domain.SignedMoney
	Coverage domain.RateCoverage
	AnalysisAvailability
}

type ReturnTrendResult struct {
	AnalysisAvailability
	ReturnDayCoverage
	Display ReturnTrendDisplay
	Points  []ReturnTrendPoint
	// Sources is the return-component breakdown, not the calendar's holding
	// contributor list. It is folded from ReturnComponents in the same result.
	Sources  []ReturnSource
	Amount   *domain.SignedMoney
	Rate     *decimal.Decimal
	Coverage domain.RateCoverage
}

type ContributionReturnType string

const (
	ContributionTotalReturn      ContributionReturnType = "total_return"
	ContributionRealized         ContributionReturnType = "realized"
	ContributionUnrealized       ContributionReturnType = "unrealized"
	ContributionDividendInterest ContributionReturnType = "dividend_interest"
)

type ContributionGroupBy string

const (
	ContributionGroupInstrument ContributionGroupBy = "instrument"
	ContributionGroupAccount    ContributionGroupBy = "account"
	ContributionGroupCurrency   ContributionGroupBy = "currency"
	ContributionGroupAssetClass ContributionGroupBy = "asset_class"
)

type ContributionSort string

const (
	ContributionSortAmountDesc ContributionSort = "amount_desc"
	ContributionSortAmountAsc  ContributionSort = "amount_asc"
	ContributionSortRateDesc   ContributionSort = "rate_desc"
	ContributionSortRateAsc    ContributionSort = "rate_asc"
	ContributionSortNameAsc    ContributionSort = "name_asc"
)

type ContributionItemResult struct {
	Key         string
	Label       string
	Amount      *domain.SignedMoney
	Rate        *decimal.Decimal
	Coverage    domain.RateCoverage
	Components  []ContributionComponent
	ByAccount   []ContributionComponent
	HistoryHint ContributionHistoryHint
	AnalysisAvailability
}

type ContributionComponent struct {
	Key          string
	AccountID    string
	InstrumentID string
	Currency     string
	Amount       *domain.SignedMoney
}

type ContributionHistoryHint struct {
	Kinds        []string
	AccountID    string
	InstrumentID string
	From         domain.LocalDate
	To           domain.LocalDate
}

type ContributionRow struct {
	Key      string
	Label    string
	Amount   *domain.SignedMoney
	Rate     *decimal.Decimal
	Coverage domain.RateCoverage
	AnalysisAvailability
}

type ContributionResult struct {
	AnalysisAvailability
	ReturnType ContributionReturnType
	GroupBy    ContributionGroupBy
	Rows       []ContributionRow
	Coverage   domain.RateCoverage
	Summary    ContributionSummary
}

func (s *Service) ReturnCalendar(ctx context.Context, query domain.AnalysisQuery, cursor, granularity string) (ReturnCalendarResult, error) {
	granularity = strings.TrimSpace(granularity)
	if granularity != "" && granularity != "day" && granularity != "month" {
		return ReturnCalendarResult{}, &domain.Error{Code: domain.ErrValidation, Field: "granularity", Message: "return calendar granularity is invalid"}
	}
	if granularity == "month" && strings.TrimSpace(cursor) != "" {
		return ReturnCalendarResult{}, &domain.Error{Code: domain.ErrValidation, Field: "cursor", Message: "a visible month cursor requires daily granularity"}
	}
	if _, err := returnCalendarMonth(cursor); err != nil {
		return ReturnCalendarResult{}, err
	}
	result, forced, err := s.analyzeReturnProjection(ctx, query)
	if err != nil {
		return ReturnCalendarResult{}, err
	}
	if granularity == "month" {
		return projectReturnCalendarMonthOnly(result, forced)
	}
	return projectReturnCalendar(result, forced, cursor)
}

func (s *Service) ReturnDay(ctx context.Context, query domain.AnalysisQuery, date domain.LocalDate) (ReturnDayResult, error) {
	if parsed, err := time.Parse(time.DateOnly, date); err != nil || parsed.Format(time.DateOnly) != date {
		return ReturnDayResult{}, &domain.Error{Code: domain.ErrValidation, Field: "date", Message: "return day must use YYYY-MM-DD"}
	}
	if date < query.From || date > query.To {
		return ReturnDayResult{}, &domain.Error{Code: domain.ErrNotFound, Field: "date", Message: "return day was not found"}
	}
	result, forced, err := s.analyzeReturnProjection(ctx, query)
	if err != nil {
		return ReturnDayResult{}, err
	}
	for _, day := range projectReturnDays(result, forced) {
		if day.Date == date {
			return day, nil
		}
	}
	return ReturnDayResult{}, &domain.Error{Code: domain.ErrNotFound, Field: "date", Message: "return day was not found"}
}

func (s *Service) ReturnTrend(ctx context.Context, query domain.AnalysisQuery, display ReturnTrendDisplay) (ReturnTrendResult, error) {
	if display == "" {
		display = ReturnTrendPeriodReturnAmount
	}
	if display != ReturnTrendCumulativeAmount && display != ReturnTrendLinkedRate && display != ReturnTrendPeriodReturnAmount {
		return ReturnTrendResult{}, &domain.Error{Code: domain.ErrValidation, Field: "display", Message: "return trend display is invalid"}
	}
	result, forced, err := s.analyzeReturnProjection(ctx, query)
	if err != nil {
		return ReturnTrendResult{}, err
	}
	return projectReturnTrend(result, forced, display)
}

// ContributionSummary folds the selected metric's known rows exactly. Partial
// summaries are known subtotals; unknown rows are never treated as zero.
type ContributionSummary struct {
	Total, Positive, Negative *domain.SignedMoney
	AmountStatus              string
}

func (s *Service) Contribution(ctx context.Context, query domain.AnalysisQuery, returnType ContributionReturnType, groupBy ContributionGroupBy, ordering ContributionSort) (ContributionResult, error) {
	result, err := s.contribution(ctx, query, returnType, groupBy, ordering)
	if err != nil {
		return ContributionResult{}, err
	}
	return withContributionSummary(result), nil
}

// ContributionCapture projects rows and drilldown from one source result. The
// caller must hold the application operation fence across this capture.
func (s *Service) ContributionCapture(ctx context.Context, query domain.AnalysisQuery, returnType ContributionReturnType, groupBy ContributionGroupBy, ordering ContributionSort) (ContributionResult, []ContributionItemResult, error) {
	if err := validateContribution(returnType, groupBy, ordering); err != nil {
		return ContributionResult{}, nil, err
	}
	if err := query.Validate(); err != nil {
		return ContributionResult{}, nil, err
	}
	var rows ContributionResult
	var items []ContributionItemResult
	if returnType == ContributionRealized || returnType == ContributionUnrealized {
		var err error
		rows, err = s.contribution(ctx, query, returnType, groupBy, ordering)
		if err != nil {
			return ContributionResult{}, nil, err
		}
		items = make([]ContributionItemResult, 0, len(rows.Rows))
		for _, row := range rows.Rows {
			if err := ctx.Err(); err != nil {
				return ContributionResult{}, nil, err
			}
			items = append(items, realizedContributionRow(rows.AnalysisAvailability, query, groupBy, row))
		}
	} else {
		result, forced, err := s.captureContributionReturns(ctx, query)
		if err != nil {
			return ContributionResult{}, nil, err
		}
		rows, err = projectContribution(result, forced, query, returnType, groupBy, ordering)
		if err != nil {
			return ContributionResult{}, nil, err
		}
		groupDays := make(map[string][]int, len(rows.Rows))
		for i := range result.Days {
			if err := ctx.Err(); err != nil {
				return ContributionResult{}, nil, err
			}
			day := &result.Days[i]
			if returnEligibleComponent(day.Component, query.IncludeCash) {
				key := returnGroupKey(day.Component, analysisGroupBy(groupBy))
				groupDays[key] = append(groupDays[key], i)
			}
		}
		currency := resultCurrency(result)
		items = make([]ContributionItemResult, 0, len(rows.Rows))
		for _, row := range rows.Rows {
			if err := ctx.Err(); err != nil {
				return ContributionResult{}, nil, err
			}
			items = append(items, contributionItemFromDays(result, groupDays[row.Key], query, returnType, currency, rows.AnalysisAvailability, row))
		}
	}
	return withContributionSummary(rows), items, nil
}

func (s *Service) captureContributionReturns(ctx context.Context, query domain.AnalysisQuery) (domain.PeriodAnalysisResult, string, error) {
	if s != nil {
		if _, ok := s.repository.(DatabaseVersionReader); ok {
			period, err := s.capturePeriodInputs(ctx, query, false)
			if err != nil {
				return domain.PeriodAnalysisResult{}, "", err
			}
			return period.returns, period.returnsForced, nil
		}
	}
	return s.analyzeReturnProjection(ctx, query)
}

func withContributionSummary(result ContributionResult) ContributionResult {
	summary, err := summarizeContribution(result.Rows, result.AnalysisAvailability)
	// A display-only aggregate must not discard otherwise valid contribution rows.
	if err != nil {
		summary = ContributionSummary{AmountStatus: ReturnAmountUnavailable}
	}
	result.Summary = summary
	return result
}

func summarizeContribution(rows []ContributionRow, availability AnalysisAvailability) (ContributionSummary, error) {
	summary := ContributionSummary{AmountStatus: ReturnAmountUnavailable}
	if !availability.Available {
		return summary, nil
	}
	total, positive, negative := decimal.Zero, decimal.Zero, decimal.Zero
	currency := domain.CurrencyCode("")
	partial := availability.Status != domain.CompletenessOK
	for _, row := range rows {
		if row.Amount == nil {
			partial = true
			continue
		}
		if currency == "" {
			currency = row.Amount.Currency()
		} else if currency != row.Amount.Currency() {
			return ContributionSummary{}, &domain.Error{Code: domain.ErrValidation, Field: "currency", Message: "contribution summary amounts must use one valuation currency"}
		}
		amount := row.Amount.Amount()
		total = total.Add(amount)
		if amount.IsPositive() {
			positive = positive.Add(amount)
		} else if amount.IsNegative() {
			negative = negative.Add(amount)
		}
		if row.Status != domain.CompletenessOK {
			partial = true
		}
	}
	if currency == "" {
		return summary, nil
	}
	values := []decimal.Decimal{total, positive, negative}
	targets := []**domain.SignedMoney{&summary.Total, &summary.Positive, &summary.Negative}
	for i, value := range values {
		money, moneyErr := domain.NewSignedMoney(value, currency)
		if moneyErr != nil {
			return ContributionSummary{}, moneyErr
		}
		*targets[i] = &money
	}
	summary.AmountStatus = ReturnAmountComplete
	if partial {
		summary.AmountStatus = ReturnAmountPartial
	}
	return summary, nil
}

func (s *Service) contribution(ctx context.Context, query domain.AnalysisQuery, returnType ContributionReturnType, groupBy ContributionGroupBy, ordering ContributionSort) (ContributionResult, error) {
	if err := validateContribution(returnType, groupBy, ordering); err != nil {
		return ContributionResult{}, err
	}
	if err := query.Validate(); err != nil {
		return ContributionResult{}, err
	}
	if returnType == ContributionUnrealized {
		return ContributionResult{AnalysisAvailability: unavailableReturn("unrealized range-end cost basis is not available from the analysis result"), ReturnType: returnType, GroupBy: groupBy}, nil
	}
	if returnType == ContributionRealized {
		return s.projectRealizedContribution(ctx, query, "", groupBy, ordering)
	}
	result, forced, err := s.analyzeReturnProjection(ctx, query)
	if err != nil {
		return ContributionResult{}, err
	}
	return projectContribution(result, forced, query, returnType, groupBy, ordering)
}

func projectContribution(result domain.PeriodAnalysisResult, forced string, query domain.AnalysisQuery, returnType ContributionReturnType, groupBy ContributionGroupBy, ordering ContributionSort) (ContributionResult, error) {
	if returnType == ContributionDividendInterest {
		return projectDividendContribution(result, forced, groupBy, ordering)
	}
	groups, err := FoldReturnGroups(result, analysisGroupBy(groupBy))
	if err != nil {
		return ContributionResult{}, err
	}
	rows := make([]ContributionRow, 0, len(groups))
	currency := resultCurrency(result)
	groupsWithFundingGap := make(map[string]bool)
	for _, day := range result.Days {
		if day.MissingReason == fundingCashAfterProductStart {
			groupsWithFundingGap[returnGroupKey(day.Component, analysisGroupBy(groupBy))] = true
		}
	}
	for _, group := range groups {
		availability := groupAvailability(group.Status, group.Coverage, forced)
		if availability.Status != domain.CompletenessOK && groupsWithFundingGap[group.Key] {
			availability.MissingReason = fundingCashAfterProductStart
		}
		rows = append(rows, ContributionRow{Key: group.Key, Label: group.Key, Amount: knownGroupAmount(group, currency), Rate: group.ReturnRate, Coverage: group.Coverage, AnalysisAvailability: availability})
	}
	sortContributionRows(rows, ordering, true)
	return ContributionResult{AnalysisAvailability: returnAvailability(result, forced), ReturnType: returnType, GroupBy: groupBy, Rows: rows, Coverage: result.Coverage}, nil
}

func (s *Service) ContributionItem(ctx context.Context, query domain.AnalysisQuery, returnType ContributionReturnType, groupBy ContributionGroupBy, groupKey string) (ContributionItemResult, error) {
	if err := validateContribution(returnType, groupBy, ContributionSortAmountDesc); err != nil {
		return ContributionItemResult{}, err
	}
	if err := query.Validate(); err != nil {
		return ContributionItemResult{}, err
	}
	if returnType == ContributionUnrealized {
		return ContributionItemResult{Key: groupKey, Label: groupKey, AnalysisAvailability: unavailableReturn("unrealized range-end cost basis is not available from the analysis result")}, nil
	}
	if returnType == ContributionRealized {
		contribution, err := s.projectRealizedContribution(ctx, query, "", groupBy, ContributionSortAmountDesc)
		if err != nil {
			return ContributionItemResult{}, err
		}
		return realizedContributionItem(contribution, query, groupBy, groupKey)
	}

	result, forced, err := s.analyzeReturnProjection(ctx, query)
	if err != nil {
		return ContributionItemResult{}, err
	}
	return projectContributionItem(result, forced, query, returnType, groupBy, groupKey)
}

func realizedContributionItem(contribution ContributionResult, query domain.AnalysisQuery, groupBy ContributionGroupBy, groupKey string) (ContributionItemResult, error) {
	item := ContributionItemResult{Key: groupKey, Label: groupKey, AnalysisAvailability: contribution.AnalysisAvailability, HistoryHint: realizedContributionHistoryHint(query, groupBy, groupKey)}
	// Member filters remain unsupported. A supported selector may still
	// contain rows with missing FX evidence; retain those rows and their
	// unavailable amounts for inspection.
	if _, supported := realizedSelector(query); !supported {
		return item, nil
	}
	for _, row := range contribution.Rows {
		if row.Key == groupKey {
			return realizedContributionRow(contribution.AnalysisAvailability, query, groupBy, row), nil
		}
	}
	return ContributionItemResult{}, contributionGroupNotFound(groupKey)
}

func realizedContributionRow(availability AnalysisAvailability, query domain.AnalysisQuery, groupBy ContributionGroupBy, row ContributionRow) ContributionItemResult {
	groupKey := row.Key
	item := ContributionItemResult{Key: groupKey, Label: row.Label, Amount: row.Amount, Rate: row.Rate, Coverage: row.Coverage, AnalysisAvailability: availability, HistoryHint: realizedContributionHistoryHint(query, groupBy, groupKey)}
	component := ContributionComponent{Key: groupKey, Amount: row.Amount}
	if row.Amount != nil {
		component.Currency = row.Amount.Currency().String()
	}
	if groupBy == ContributionGroupInstrument {
		component.InstrumentID = groupKey
		item.Components = []ContributionComponent{component}
	} else if groupBy == ContributionGroupAccount {
		component.AccountID = groupKey
		item.ByAccount = []ContributionComponent{component}
	}
	return item
}

func projectContributionItem(result domain.PeriodAnalysisResult, forced string, query domain.AnalysisQuery, returnType ContributionReturnType, groupBy ContributionGroupBy, groupKey string) (ContributionItemResult, error) {
	rows, err := projectContribution(result, forced, query, returnType, groupBy, ContributionSortNameAsc)
	if err != nil {
		return ContributionItemResult{}, err
	}
	for _, row := range rows.Rows {
		if row.Key != groupKey {
			continue
		}
		var indices []int
		for i := range result.Days {
			day := &result.Days[i]
			if returnEligibleComponent(day.Component, query.IncludeCash) && returnGroupKey(day.Component, analysisGroupBy(groupBy)) == groupKey {
				indices = append(indices, i)
			}
		}
		return contributionItemFromDays(result, indices, query, returnType, resultCurrency(result), rows.AnalysisAvailability, row), nil
	}
	return ContributionItemResult{}, contributionGroupNotFound(groupKey)
}

func contributionItemFromDays(result domain.PeriodAnalysisResult, indices []int, query domain.AnalysisQuery, returnType ContributionReturnType, currency domain.CurrencyCode, availability AnalysisAvailability, row ContributionRow) ContributionItemResult {
	item := ContributionItemResult{Key: row.Key, Label: row.Label, Amount: row.Amount, AnalysisAvailability: availability, HistoryHint: ContributionHistoryHint{From: query.From, To: query.To}}
	componentAmounts := make(map[domain.ReturnComponent]decimal.Decimal)
	accountAmounts := make(map[string]decimal.Decimal)
	accountCurrency := make(map[string]string)
	hintAccounts := make(map[string]struct{})
	hintInstruments := make(map[string]struct{})
	allHaveInstrument := true
	for _, i := range indices {
		day := &result.Days[i]
		amount := decimal.Zero
		if returnType == ContributionTotalReturn {
			for component, value := range day.ReturnComponents {
				if value.Currency() == "" {
					continue
				}
				amount = amount.Add(value.Amount())
				componentAmounts[component] = componentAmounts[component].Add(value.Amount())
			}
		} else {
			value, ok := day.ReturnComponents[domain.ReturnDividendInterest]
			if !ok || value.Currency() == "" {
				continue
			}
			amount = value.Amount()
			componentAmounts[domain.ReturnDividendInterest] = componentAmounts[domain.ReturnDividendInterest].Add(amount)
		}
		accountKey := day.Component.AccountID.String()
		if !amount.IsZero() {
			accountAmounts[accountKey] = accountAmounts[accountKey].Add(amount)
			accountCurrency[accountKey] = day.Component.Currency.String()
		}
		hintAccounts[accountKey] = struct{}{}
		if day.Component.InstrumentID != nil && day.Component.InstrumentID.String() != "" {
			hintInstruments[day.Component.InstrumentID.String()] = struct{}{}
		} else {
			// Cash and other non-instrument legs are part of the group. A later
			// unique InstrumentID must not silently exclude them from History.
			allHaveInstrument = false
		}
	}
	if len(hintAccounts) == 1 {
		for accountID := range hintAccounts {
			item.HistoryHint.AccountID = accountID
		}
	}
	if allHaveInstrument && len(hintInstruments) == 1 {
		for instrumentID := range hintInstruments {
			item.HistoryHint.InstrumentID = instrumentID
		}
	}
	// ComponentDay intentionally retains attribution, not the parent
	// ActivityKind. Leave Kinds empty rather than passing return-component keys
	// (price_change, fx_impact, ...) to History as if they were activity kinds.
	// The date/account/instrument filters still take the user to the relevant
	// history slice without silently filtering every record out.
	item.Components = contributionComposition(componentAmounts, currency)
	item.ByAccount = contributionByAccount(accountAmounts, accountCurrency, currency)
	if returnType == ContributionTotalReturn {
		item.Rate, item.Coverage = row.Rate, row.Coverage
		if row.Status == domain.CompletenessUnavailable {
			item.AnalysisAvailability = row.AnalysisAvailability
		}
	}
	return item
}

func projectReturnCalendar(result domain.PeriodAnalysisResult, forced, cursor string) (ReturnCalendarResult, error) {
	month, err := returnCalendarMonth(cursor)
	if err != nil {
		return ReturnCalendarResult{}, err
	}
	allDays := projectReturnDays(result, forced)
	days := allDays
	if month != "" {
		days = make([]ReturnDayResult, 0, len(allDays))
		for _, day := range allDays {
			if strings.HasPrefix(string(day.Date), month) {
				days = append(days, day)
			}
		}
	}
	topContributors, err := topReturnContributors(result, forced)
	if err != nil {
		return ReturnCalendarResult{}, err
	}
	months, err := projectReturnCalendarMonths(result.DailyReturns)
	if err != nil {
		return ReturnCalendarResult{}, err
	}
	calendar := ReturnCalendarResult{Valuation: result.Query.Valuation, Currency: resultCurrency(result), AnalysisAvailability: returnAvailability(result, forced), Months: months, Days: days, Issues: make([]ReturnIssue, 0), TopContributors: topContributors}
	for _, day := range result.DailyReturns {
		if day.PartialRate != nil && (month == "" || strings.HasPrefix(string(day.Date), month)) {
			if calendar.PartialDailyRates == nil {
				calendar.PartialDailyRates = make(map[domain.LocalDate]decimal.Decimal)
			}
			calendar.PartialDailyRates[day.Date] = *day.PartialRate
		}
	}
	for _, day := range allDays {
		calendar.Issues = append(calendar.Issues, day.Issues...)
	}
	calendar.Summary = projectReturnCalendarSummary(result)
	return calendar, nil
}

func projectReturnCalendarMonthOnly(result domain.PeriodAnalysisResult, forced string) (ReturnCalendarResult, error) {
	months, err := projectReturnCalendarMonths(result.DailyReturns)
	if err != nil {
		return ReturnCalendarResult{}, err
	}
	return ReturnCalendarResult{Valuation: result.Query.Valuation, Currency: resultCurrency(result),
		AnalysisAvailability: returnAvailability(result, forced), Months: months, Summary: projectReturnCalendarSummary(result)}, nil
}

func projectReturnCalendarSummary(result domain.PeriodAnalysisResult) ReturnCalendarSummary {
	summary := ReturnCalendarSummary{BeginningInvestedValue: result.InvestedCapital, ReturnAmount: result.ReturnAmount, AmountStatus: returnAmountStatus(result), ReturnRate: result.ReturnRate, Coverage: result.Coverage, ReturnDayCoverage: returnDayCoverage(result.DailyReturns)}
	if len(result.DailyReturns) > 0 {
		var opening, closing returnInvestmentValue
		lastDate := result.DailyReturns[len(result.DailyReturns)-1].Date
		for _, day := range result.Days {
			if !returnEligibleComponent(day.Component, result.Query.IncludeCash) {
				continue
			}
			if day.Date == result.Query.From {
				opening.add(day.DisplayBeginning, day.DisplayBeginningExact, day.BeginningValue)
			}
			if day.Date == lastDate {
				closing.add(day.DisplayEnding, day.DisplayEndingExact, day.EndingValue)
			}
		}
		if !opening.incomplete && opening.currency != "" {
			summary.BeginningInvestedValue = opening.money()
		}
		if closing.incomplete {
			summary.EstimatedEndingInvestedValue = closing.money()
		} else {
			summary.EndingInvestedValue = closing.money()
		}
	}
	return summary
}

// A nil Amount remains a gap even if a caller supplied an intermediate.
func dailyReturnAmount(day domain.DailyReturn) (decimal.Decimal, bool) {
	if day.Amount == nil {
		return decimal.Zero, false
	}
	if day.AmountExact != nil {
		return *day.AmountExact, true
	}
	return day.Amount.Amount(), true
}

func projectReturnCalendarMonths(dailyReturns []domain.DailyReturn) ([]ReturnCalendarMonthResult, error) {
	byMonth := make(map[string][]domain.DailyReturn)
	for _, daily := range dailyReturns {
		date := string(daily.Date)
		if len(date) < len("2006-01") {
			return nil, &domain.Error{Code: domain.ErrValidation, Field: "date", Message: "daily return date must use YYYY-MM-DD"}
		}
		month := date[:len("2006-01")]
		byMonth[month] = append(byMonth[month], daily)
	}
	months := make([]string, 0, len(byMonth))
	for month := range byMonth {
		months = append(months, month)
	}
	sort.Strings(months)
	result := make([]ReturnCalendarMonthResult, 0, len(months))
	for _, month := range months {
		daily := byMonth[month]
		amount := decimal.Zero
		currency := domain.CurrencyCode("")
		hasAmount := false
		partialAmount := false
		for _, day := range daily {
			value, known := dailyReturnAmount(day)
			if !known {
				partialAmount = true
				continue
			}
			if currency == "" {
				currency = day.Amount.Currency()
			} else if currency != day.Amount.Currency() {
				return nil, &domain.Error{Code: domain.ErrValidation, Field: "currency", Message: "monthly return amounts must use one valuation currency"}
			}
			amount = amount.Add(value)
			hasAmount = true
			if day.Status != domain.CompletenessOK {
				partialAmount = true
			}
		}
		var monthlyAmount *domain.SignedMoney
		amountStatus := ReturnAmountUnavailable
		if hasAmount {
			value, err := newSigned(amount, currency)
			if err != nil {
				return nil, err
			}
			monthlyAmount = &value
			amountStatus = ReturnAmountComplete
			if partialAmount {
				amountStatus = ReturnAmountPartial
			}
		}
		monthlyRate, coverage := aggregateDailyReturnRate(daily)
		result = append(result, ReturnCalendarMonthResult{Month: month, ReturnAmount: monthlyAmount, AmountStatus: amountStatus, ReturnRate: monthlyRate, Coverage: coverage})
	}
	return result, nil
}

func returnAmountStatus(result domain.PeriodAnalysisResult) string {
	if result.ReturnAmount == nil {
		return ReturnAmountUnavailable
	}
	if len(result.DailyReturns) == 0 {
		if result.Status == domain.CompletenessPartial {
			return ReturnAmountPartial
		}
		return ReturnAmountComplete
	}

	knownDays := 0
	partial := false
	for _, day := range result.DailyReturns {
		if day.Amount == nil {
			partial = true
			continue
		}
		knownDays++
		if day.Status != domain.CompletenessOK {
			partial = true
		}
	}
	if knownDays == 0 {
		return ReturnAmountUnavailable
	}
	if partial {
		return ReturnAmountPartial
	}
	return ReturnAmountComplete
}

// ReturnCalendar's cursor is a visible-month selector. It filters cells
// while keeping summary, period issues, and top contributors for the full
// query window. The UI can therefore request a visible month without
// changing the period summary contract.
func returnCalendarMonth(cursor string) (string, error) {
	cursor = strings.TrimSpace(cursor)
	if cursor == "" {
		return "", nil
	}
	if len(cursor) != len("2006-01") {
		return "", &domain.Error{Code: domain.ErrValidation, Field: "cursor", Message: "return calendar cursor must use YYYY-MM"}
	}
	parsed, err := time.Parse("2006-01", cursor)
	if err != nil || parsed.Format("2006-01") != cursor {
		return "", &domain.Error{Code: domain.ErrValidation, Field: "cursor", Message: "return calendar cursor must use YYYY-MM"}
	}
	return cursor, nil
}

func projectReturnDays(result domain.PeriodAnalysisResult, forced string) []ReturnDayResult {
	byDate := make(map[domain.LocalDate][]domain.ComponentDay)
	contributorsByDate := make(map[domain.LocalDate]map[string]decimal.Decimal)
	for _, day := range result.Days {
		if returnEligibleComponent(day.Component, result.Query.IncludeCash) {
			byDate[day.Date] = append(byDate[day.Date], day)
			if len(day.ReturnComponents) > 0 {
				byInstrument := contributorsByDate[day.Date]
				if byInstrument == nil {
					byInstrument = make(map[string]decimal.Decimal)
					contributorsByDate[day.Date] = byInstrument
				}
				key := returnGroupKey(day.Component, GroupByInstrument)
				for _, value := range day.ReturnComponents {
					byInstrument[key] = byInstrument[key].Add(value.Amount())
				}
			}
		}
	}
	days := make([]ReturnDayResult, 0, len(result.DailyReturns))
	for _, daily := range result.DailyReturns {
		var beginning, ending returnInvestmentValue
		var missingPairs []string
		components := map[domain.ReturnComponent]decimal.Decimal{}
		for _, day := range byDate[daily.Date] {
			missingPairs = append(missingPairs, day.MissingPaymentFXPairs...)
			beginning.add(day.DisplayBeginning, day.DisplayBeginningExact, day.BeginningValue)
			ending.add(day.DisplayEnding, day.DisplayEndingExact, day.EndingValue)
			for component, value := range day.ReturnComponents {
				if value.Currency() == "" {
					continue
				}
				components[component] = components[component].Add(value.Amount())
			}
		}
		currency := resultCurrency(result)
		coverage := dailyCoverage(daily)
		var beginningValue, endingValue *domain.SignedMoney
		if daily.Status != domain.CompletenessUnavailable || !beginning.incomplete && !ending.incomplete {
			beginningValue, endingValue = beginning.money(), ending.money()
		}
		amountStatus := ReturnAmountUnavailable
		if daily.Amount != nil {
			amountStatus = ReturnAmountComplete
			if daily.Status != domain.CompletenessOK {
				amountStatus = ReturnAmountPartial
			}
		}
		cell := ReturnDayResult{Valuation: result.Query.Valuation, Currency: currency, AnalysisAvailability: dailyAvailability(daily, forced), Date: daily.Date, ReturnAmount: daily.Amount, AmountStatus: amountStatus, ReturnRate: daily.Rate, Coverage: coverage, BeginningInvestedValue: beginningValue, EndingInvestedValue: endingValue, Contributors: returnContributorsFromAmounts(contributorsByDate[daily.Date], currency, coverage)}
		cell.RateMissingReason, cell.ValuationMissing = returnDayRateMissingReason(daily), daily.ValuationMissing
		keys := make([]string, 0, len(components))
		for component := range components {
			keys = append(keys, string(component))
		}
		sort.Strings(keys)
		for _, key := range keys {
			cell.Composition = append(cell.Composition, ReturnComponentAmount{Component: domain.ReturnComponent(key), Amount: signedPointer(components[domain.ReturnComponent(key)], currency)})
		}
		if daily.Status != domain.CompletenessOK {
			if specific := fundingGapReasonOnDate(result.Days, daily.Date); specific != "" {
				cell.MissingReason = specific
				cell.Issues = append(cell.Issues, ReturnIssue{Date: daily.Date, Status: daily.Status, MissingReason: specific})
			}
			slices.Sort(missingPairs)
			for _, pair := range slices.Compact(missingPairs) {
				cell.Issues = append(cell.Issues, ReturnIssue{
					Date: daily.Date, Status: daily.Status, MissingReason: "exchange rate missing at payment time", MissingPaymentFXPair: pair,
				})
			}
			if len(cell.Issues) == 0 {
				cell.Issues = []ReturnIssue{{Date: daily.Date, Status: daily.Status, MissingReason: "daily return is incomplete"}}
			}
		}
		days = append(days, cell)
	}
	return days
}

func projectReturnTrend(result domain.PeriodAnalysisResult, forced string, display ReturnTrendDisplay) (ReturnTrendResult, error) {
	points := make([]ReturnTrendPoint, 0, len(result.DailyReturns))
	cumulative := decimal.Zero
	currency := resultCurrency(result)
	for _, daily := range result.DailyReturns {
		var value *domain.SignedMoney
		switch display {
		case ReturnTrendCumulativeAmount:
			if amount, known := dailyReturnAmount(daily); known {
				cumulative = cumulative.Add(amount)
				value = signedPointer(cumulative, currency)
			}
		case ReturnTrendPeriodReturnAmount:
			value = daily.Amount
		}
		points = append(points, ReturnTrendPoint{Date: daily.Date, Amount: daily.Amount, Rate: daily.Rate, Value: value, Coverage: dailyCoverage(daily),
			AnalysisAvailability: dailyAvailability(daily, forced), ValuationMissing: daily.ValuationMissing, RateMissingReason: returnDayRateMissingReason(daily)})
	}
	return ReturnTrendResult{AnalysisAvailability: returnAvailability(result, forced), Display: display, Points: points, Sources: returnSources(result), Amount: result.ReturnAmount, Rate: result.ReturnRate, Coverage: result.Coverage, ReturnDayCoverage: returnDayCoverage(result.DailyReturns)}, nil
}

func returnDayRateMissingReason(daily domain.DailyReturn) string {
	switch {
	case daily.Rate != nil:
		return ""
	case daily.ValuationAwaitingConfirmation:
		return "valuation_awaiting_confirmation"
	case daily.ValuationMissing:
		return "valuation_missing"
	case daily.Amount == nil:
		return "no_return_data"
	case daily.Status != domain.CompletenessOK:
		return "incomplete_day"
	case daily.InvestedCapital != nil && !daily.InvestedCapital.Amount().IsPositive():
		return "nonpositive_capital"
	default:
		return "capital_unavailable"
	}
}

func topReturnContributors(result domain.PeriodAnalysisResult, forced string) ([]ReturnContributor, error) {
	if !hasNonZeroReturnAmount(result) {
		return []ReturnContributor{}, nil
	}
	groups, err := FoldReturnGroups(result, GroupByInstrument)
	if err != nil {
		return nil, err
	}
	currency := resultCurrency(result)
	contributors := make([]ReturnContributor, 0, len(groups))
	for _, group := range groups {
		amount := knownGroupAmount(group, currency)
		if amount == nil {
			continue
		}
		contributors = append(contributors, ReturnContributor{Key: group.Key, Label: group.Key, Amount: amount, Rate: group.ReturnRate, Coverage: group.Coverage})
	}
	sortReturnContributorsByMagnitude(contributors)
	return contributors, nil
}

func contributionComposition(amounts map[domain.ReturnComponent]decimal.Decimal, currency domain.CurrencyCode) []ContributionComponent {
	keys := make([]string, 0, len(amounts))
	for component, amount := range amounts {
		if amount.IsZero() {
			continue
		}
		keys = append(keys, string(component))
	}
	sort.Strings(keys)
	components := make([]ContributionComponent, 0, len(keys))
	for _, key := range keys {
		components = append(components, ContributionComponent{Key: key, Currency: currency.String(), Amount: signedPointer(amounts[domain.ReturnComponent(key)], currency)})
	}
	return components
}

func contributionByAccount(amounts map[string]decimal.Decimal, currencies map[string]string, currency domain.CurrencyCode) []ContributionComponent {
	accounts := make([]ContributionComponent, 0, len(amounts))
	for key, amount := range amounts {
		if amount.IsZero() {
			continue
		}
		accountCurrency := currencies[key]
		if accountCurrency == "" {
			accountCurrency = currency.String()
		}
		accounts = append(accounts, ContributionComponent{Key: key, AccountID: key, Currency: accountCurrency, Amount: signedPointer(amount, currency)})
	}
	sort.SliceStable(accounts, func(i, j int) bool {
		return signedAmountGreater(accounts[i].Amount, accounts[j].Amount)
	})
	return accounts
}

func returnSources(result domain.PeriodAnalysisResult) []ReturnSource {
	amounts := make(map[domain.ReturnComponent]decimal.Decimal)
	for _, day := range result.Days {
		if !returnEligibleComponent(day.Component, result.Query.IncludeCash) {
			continue
		}
		for component, amount := range day.ReturnComponents {
			amounts[component] = amounts[component].Add(amount.Amount())
		}
	}
	keys := make([]string, 0, len(amounts))
	for component, amount := range amounts {
		if amount.IsZero() {
			continue
		}
		keys = append(keys, string(component))
	}
	sort.Strings(keys)
	currency := resultCurrency(result)
	var total decimal.Decimal
	if result.ReturnAmount != nil {
		total = result.ReturnAmount.Amount()
	}
	sources := make([]ReturnSource, 0, len(keys))
	for _, key := range keys {
		amount := amounts[domain.ReturnComponent(key)]
		var share *decimal.Decimal
		if !total.IsZero() {
			value := amount.Div(total)
			share = &value
		}
		sources = append(sources, ReturnSource{Key: key, Label: key, Amount: signedPointer(amount, currency), Share: share})
	}
	return sources
}

func hasNonZeroReturnAmount(result domain.PeriodAnalysisResult) bool {
	for _, day := range result.Days {
		if day.ReturnAmount != nil && !day.ReturnAmount.Amount().IsZero() {
			return true
		}
	}
	return false
}

func returnContributorsFromAmounts(amounts map[string]decimal.Decimal, currency domain.CurrencyCode, coverage domain.RateCoverage) []ReturnContributor {
	contributors := make([]ReturnContributor, 0, len(amounts))
	for key, amount := range amounts {
		contributors = append(contributors, ReturnContributor{Key: key, Label: key, Amount: signedPointer(amount, currency), Coverage: coverage})
	}
	sortReturnContributorsByMagnitude(contributors)
	return contributors
}

func sortReturnContributorsByMagnitude(contributors []ReturnContributor) {
	sort.Slice(contributors, func(i, j int) bool {
		left, right := contributors[i].Amount, contributors[j].Amount
		if left == nil || right == nil {
			if left == nil && right == nil {
				return contributors[i].Key < contributors[j].Key
			}
			return left != nil
		}
		if comparison := left.Amount().Abs().Cmp(right.Amount().Abs()); comparison != 0 {
			return comparison > 0
		}
		return contributors[i].Key < contributors[j].Key
	})
}

func projectDividendContribution(result domain.PeriodAnalysisResult, forced string, groupBy ContributionGroupBy, ordering ContributionSort) (ContributionResult, error) {
	amounts := map[string]decimal.Decimal{}
	for _, day := range result.Days {
		if !returnEligibleComponent(day.Component, result.Query.IncludeCash) {
			continue
		}
		key := returnGroupKey(day.Component, analysisGroupBy(groupBy))
		value := day.ReturnComponents[domain.ReturnDividendInterest]
		if value.Currency() != "" {
			amounts[key] = amounts[key].Add(value.Amount())
		}
	}
	rows := make([]ContributionRow, 0, len(amounts))
	currency := resultCurrency(result)
	availability := returnAvailability(result, forced)
	for key, amount := range amounts {
		rows = append(rows, ContributionRow{Key: key, Label: key, Amount: signedPointer(amount, currency), AnalysisAvailability: availability})
	}
	sortContributionRows(rows, ordering, false)
	return ContributionResult{AnalysisAvailability: availability, ReturnType: ContributionDividendInterest, GroupBy: groupBy, Rows: rows, Coverage: result.Coverage}, nil
}

func (s *Service) projectRealizedContribution(ctx context.Context, query domain.AnalysisQuery, forced string, groupBy ContributionGroupBy, ordering ContributionSort) (ContributionResult, error) {
	if s.gain == nil {
		return ContributionResult{AnalysisAvailability: unavailableReturn("realized gain service is unavailable"), ReturnType: ContributionRealized, GroupBy: groupBy}, nil
	}
	selector, ok := realizedSelector(query)
	if !ok {
		return ContributionResult{AnalysisAvailability: unavailableReturn("realized gain does not support member filtering"), ReturnType: ContributionRealized, GroupBy: groupBy}, nil
	}
	view, err := s.gain.RealizedGainSelectedInRange(ctx, selector, query.From, query.To)
	if err != nil {
		return ContributionResult{}, err
	}
	groups := view.ByInstrument
	if groupBy == ContributionGroupAccount {
		groups = view.ByAccount
	}
	if groupBy != ContributionGroupInstrument && groupBy != ContributionGroupAccount {
		return ContributionResult{AnalysisAvailability: unavailableReturn("realized gain grouping is available by account or instrument only"), ReturnType: ContributionRealized, GroupBy: groupBy}, nil
	}
	rows := make([]ContributionRow, 0, len(groups))
	currency := view.Currency
	for _, group := range groups {
		var amount *domain.SignedMoney
		if group.Available {
			parsed, parseErr := decimal.NewFromString(group.Gain.Amount)
			if parseErr != nil {
				return ContributionResult{}, parseErr
			}
			amount = signedPointer(parsed, currency)
		}
		rows = append(rows, ContributionRow{Key: group.Key, Label: group.Label, Amount: amount, AnalysisAvailability: gainAvailability(view.Available && group.Available, view.MissingReason+group.MissingReason, forced)})
	}
	sortContributionRows(rows, ordering, false)
	return ContributionResult{AnalysisAvailability: gainAvailability(view.Available, view.MissingReason, forced), ReturnType: ContributionRealized, GroupBy: groupBy, Rows: rows}, nil
}

func validateContribution(returnType ContributionReturnType, groupBy ContributionGroupBy, ordering ContributionSort) error {
	if returnType != ContributionTotalReturn && returnType != ContributionRealized && returnType != ContributionUnrealized && returnType != ContributionDividendInterest {
		return &domain.Error{Code: domain.ErrValidation, Field: "returnType", Message: "contribution return type is invalid"}
	}
	if groupBy != ContributionGroupInstrument && groupBy != ContributionGroupAccount && groupBy != ContributionGroupCurrency && groupBy != ContributionGroupAssetClass {
		return &domain.Error{Code: domain.ErrValidation, Field: "groupBy", Message: "contribution group is invalid"}
	}
	if ordering != ContributionSortAmountDesc && ordering != ContributionSortAmountAsc && ordering != ContributionSortRateDesc && ordering != ContributionSortRateAsc && ordering != ContributionSortNameAsc {
		return &domain.Error{Code: domain.ErrValidation, Field: "sort", Message: "contribution sort is invalid"}
	}
	return nil
}

func contributionGroupNotFound(groupKey string) error {
	return &domain.Error{Code: domain.ErrNotFound, Field: "groupKey", Message: "contribution group was not found"}
}

func analysisGroupBy(groupBy ContributionGroupBy) AnalysisGroupBy { return AnalysisGroupBy(groupBy) }

func sortContributionRows(rows []ContributionRow, ordering ContributionSort, hasRate bool) {
	if !hasRate && (ordering == ContributionSortRateAsc || ordering == ContributionSortRateDesc) {
		ordering = ContributionSortAmountDesc
	}
	sort.Slice(rows, func(i, j int) bool { return rows[i].Key < rows[j].Key })

	sort.SliceStable(rows, func(i, j int) bool {
		switch ordering {
		case ContributionSortNameAsc:
			return strings.ToLower(rows[i].Label) < strings.ToLower(rows[j].Label)
		case ContributionSortAmountAsc:
			return signedAmountLess(rows[i].Amount, rows[j].Amount)
		case ContributionSortRateAsc:
			return rateValue(rows[i].Rate).LessThan(rateValue(rows[j].Rate))
		case ContributionSortRateDesc:
			return rateValue(rows[i].Rate).GreaterThan(rateValue(rows[j].Rate))
		case ContributionSortAmountDesc:
			return signedAmountGreater(rows[i].Amount, rows[j].Amount)
		default:
			return signedAmountGreater(rows[i].Amount, rows[j].Amount)
		}
	})
}

func signedAmountGreater(left, right *domain.SignedMoney) bool {
	if left == nil {
		return false
	}
	if right == nil {
		return true
	}
	return left.Amount().GreaterThan(right.Amount())
}

func signedAmountLess(left, right *domain.SignedMoney) bool {
	if left == nil {
		return right != nil
	}
	if right == nil {
		return false
	}
	return left.Amount().LessThan(right.Amount())
}

// knownGroupAmount keeps an unknown return null. A known zero stays zero and
// an unavailable group is left out of additive totals.
func knownGroupAmount(group ReturnGroup, currency domain.CurrencyCode) *domain.SignedMoney {
	if !group.AmountKnown || group.Status == domain.CompletenessUnavailable {
		return nil
	}
	return signedPointer(group.ReturnAmount, currency)
}

func rateValue(rate *decimal.Decimal) decimal.Decimal {
	if rate == nil {
		return decimal.Zero
	}
	return *rate
}

func returnAvailability(result domain.PeriodAnalysisResult, forced string) AnalysisAvailability {
	if len(result.DailyReturns) == 0 {
		return unavailableReturn("return days are unavailable")
	}
	usable, partial := false, false
	for _, day := range result.DailyReturns {
		if day.Status == domain.CompletenessOK {
			usable = true
		}
		if day.Status == domain.CompletenessPartial {
			usable, partial = true, true
		}
		if day.Status == domain.CompletenessUnavailable {
			partial = true
		}
	}
	status := domain.CompletenessUnavailable
	reason := "return days are unavailable"
	if usable {
		status, reason = domain.CompletenessOK, ""
		if partial {
			status, reason = domain.CompletenessPartial, "one or more return days are incomplete"
			if specific := fundingGapReasonFromDays(result.Days); specific != "" {
				reason = specific
			}
		}
	}
	return AnalysisAvailability{Available: usable, Status: status, MissingReason: reason, ValuationForced: forcedPointer(forced)}
}

func dailyAvailability(daily domain.DailyReturn, forced string) AnalysisAvailability {
	reason := ""
	if daily.Status != domain.CompletenessOK {
		reason = "daily return is incomplete"
	}
	return AnalysisAvailability{Available: daily.Amount != nil, Status: daily.Status, MissingReason: reason, ValuationForced: forcedPointer(forced)}
}
func unavailableReturn(reason string) AnalysisAvailability {
	return AnalysisAvailability{Available: false, Status: domain.CompletenessUnavailable, MissingReason: reason}
}
func groupAvailability(status domain.Completeness, coverage domain.RateCoverage, forced string) AnalysisAvailability {
	return AnalysisAvailability{Available: status != domain.CompletenessUnavailable, Status: status, MissingReason: func() string {
		if status == domain.CompletenessOK {
			return ""
		}
		return "one or more return days are incomplete"
	}(), ValuationForced: forcedPointer(forced)}
}
func gainAvailability(available bool, reason, forced string) AnalysisAvailability {
	if !available && reason == "" {
		reason = "gain is unavailable"
	}
	status := domain.CompletenessOK
	if !available {
		status = domain.CompletenessUnavailable
	}
	return AnalysisAvailability{Available: available, Status: status, MissingReason: reason, ValuationForced: forcedPointer(forced)}
}

func dailyCoverage(daily domain.DailyReturn) domain.RateCoverage {
	coverage := domain.RateCoverage{TotalDays: 1}
	if daily.Rate != nil && daily.Status == domain.CompletenessOK {
		coverage.RatedDays = 1
	}
	return coverage
}

func resultCurrency(result domain.PeriodAnalysisResult) domain.CurrencyCode {
	for _, daily := range result.DailyReturns {
		if daily.Amount != nil {
			return daily.Amount.Currency()
		}
	}
	if result.InvestedCapital != nil {
		return result.InvestedCapital.Currency()
	}
	for _, day := range result.Days {
		if !returnEligibleComponent(day.Component, result.Query.IncludeCash) {
			continue
		}
		if day.ReturnAmount != nil {
			return day.ReturnAmount.Currency()
		}
		if day.BeginningValue.Currency() != "" {
			return day.BeginningValue.Currency()
		}
		if day.EndingValue.Currency() != "" {
			return day.EndingValue.Currency()
		}
	}
	return ""
}

// A carried valuation can price an entire position without confirming its
// performance. Keep these totals separate from the Dietz and return inputs.
type returnInvestmentValue struct {
	amount     decimal.Decimal
	currency   domain.CurrencyCode
	incomplete bool
}

func (v *returnInvestmentValue) add(display *domain.ValuationAmount, exact *decimal.Decimal, strict domain.SignedMoney) {
	if display != nil && display.KnownSubtotal != nil {
		amount := exact
		if amount == nil {
			parsed, err := decimal.NewFromString(display.KnownSubtotal.Amount)
			if err != nil {
				v.incomplete = true
				return
			}
			amount = &parsed
		}
		v.amount = v.amount.Add(*amount)
		v.currency = display.KnownSubtotal.Currency
		v.incomplete = v.incomplete || display.Total == nil
		return
	}
	if strict.Currency() == "" {
		v.incomplete = true
		return
	}
	v.amount = v.amount.Add(strict.Amount())
	v.currency = strict.Currency()
}

func (v returnInvestmentValue) money() *domain.SignedMoney {
	return signedPointerIf(v.amount, v.currency)
}
func realizedSelector(query domain.AnalysisQuery) (domain.RealizedGainSelector, bool) {
	selector := domain.RealizedGainSelector{}
	if query.Scope.Kind != domain.ScopeHousehold && query.Scope.Kind != domain.ScopeAccount && query.Scope.Kind != domain.ScopeInstrument {
		if query.Scope.Kind != domain.ScopeCurrency && query.Scope.Kind != domain.ScopeAssetClass {
			return selector, false
		}
	}
	if query.Filters.MemberID != nil {
		return selector, false
	}
	if query.Scope.Kind == domain.ScopeAccount {
		id, err := domain.ParseAccountID(query.Scope.ID)
		if err != nil {
			return selector, false
		}
		selector.AccountID = &id
	}
	if query.Scope.Kind == domain.ScopeInstrument {
		id, err := domain.ParseInstrumentID(query.Scope.ID)
		if err != nil {
			return selector, false
		}
		selector.InstrumentID = &id
	}
	if query.Scope.Kind == domain.ScopeCurrency {
		currency, err := domain.ParseCurrency(query.Scope.ID)
		if err != nil {
			return selector, false
		}
		selector.Currency = &currency
	}
	if query.Scope.Kind == domain.ScopeAssetClass {
		selector.AssetClass = strings.ToLower(strings.TrimSpace(query.Scope.ID))
	}
	if query.Filters.AccountID != nil {
		if selector.AccountID != nil && *selector.AccountID != *query.Filters.AccountID {
			selector.NoMatch = true
		} else {
			selector.AccountID = query.Filters.AccountID
		}
	}
	if query.Filters.InstrumentID != nil {
		if selector.InstrumentID != nil && *selector.InstrumentID != *query.Filters.InstrumentID {
			selector.NoMatch = true
		} else {
			selector.InstrumentID = query.Filters.InstrumentID
		}
	}
	if query.Filters.Currency != nil {
		if selector.Currency != nil && *selector.Currency != *query.Filters.Currency {
			selector.NoMatch = true
		} else {
			selector.Currency = query.Filters.Currency
		}
	}
	if filterClass := strings.ToLower(strings.TrimSpace(query.Filters.AssetClass)); filterClass != "" {
		if selector.AssetClass != "" && !strings.EqualFold(selector.AssetClass, filterClass) {
			selector.NoMatch = true
		} else {
			selector.AssetClass = filterClass
		}
	}
	return selector, true
}

// realizedContributionHistoryHint carries the account/instrument dimensions
// that can be represented by the existing History filters. It cannot encode
// currency or asset-class selection, so it is a related-history hint and is
// not an exact activity breakdown for those realized queries. The selected
// group is safe to retain; the other dimension is retained only when the query
// explicitly constrained it. Inferring it from a label would hide cash
// interest when a group contains both cash and securities.
func realizedContributionHistoryHint(query domain.AnalysisQuery, groupBy ContributionGroupBy, groupKey string) ContributionHistoryHint {
	hint := ContributionHistoryHint{From: query.From, To: query.To}
	if query.Scope.Kind == domain.ScopeAccount {
		hint.AccountID = query.Scope.ID
	}
	if query.Scope.Kind == domain.ScopeInstrument {
		hint.InstrumentID = query.Scope.ID
	}
	if query.Filters.AccountID != nil {
		hint.AccountID = query.Filters.AccountID.String()
	}
	if query.Filters.InstrumentID != nil {
		hint.InstrumentID = query.Filters.InstrumentID.String()
	}
	switch groupBy {
	case ContributionGroupAccount:
		hint.AccountID = groupKey
	case ContributionGroupInstrument:
		hint.InstrumentID = groupKey
	}
	return hint
}
