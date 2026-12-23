package application

import (
	"context"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

// These comparisons are frozen with the report. They compare calendar
// periods at the same ledger revision, independently of the version archive.
type WealthReportPeriodComparison struct {
	Kind       string                           `json:"kind"`
	From       string                           `json:"from"`
	To         string                           `json:"to"`
	Comparable bool                             `json:"comparable"`
	Household  []WealthReportComparisonMetric   `json:"household"`
	Currencies []WealthReportCurrencyComparison `json:"currencies"`
}

type WealthReportCurrencyComparison struct {
	Currency string                         `json:"currency"`
	Metrics  []WealthReportComparisonMetric `json:"metrics"`
}

type WealthReportComparisonMetric struct {
	Key       string  `json:"key"`
	Current   *string `json:"current,omitempty"`
	Reference *string `json:"reference,omitempty"`
	Delta     *string `json:"delta,omitempty"`
	Rate      *string `json:"rate,omitempty"`
}

type WealthReportMonthlyHistory struct {
	Months                  []WealthReportMonth `json:"months"`
	AverageChange           *domain.MoneyView   `json:"averageChange,omitempty"`
	AverageSavings          *domain.MoneyView   `json:"averageSavings,omitempty"`
	AverageInvestmentReturn *domain.MoneyView   `json:"averageInvestmentReturn,omitempty"`
}

type WealthReportMonth struct {
	From             string            `json:"from"`
	To               string            `json:"to"`
	Change           *domain.MoneyView `json:"change,omitempty"`
	Savings          *domain.MoneyView `json:"savings,omitempty"`
	InvestmentReturn *domain.MoneyView `json:"investmentReturn,omitempty"`
}

type reportReference struct {
	kind       string
	period     WealthReportPeriod
	comparable bool
}

// Match an in-progress report by elapsed ledger days, including DST changes
// and skipping nonexistent dates. A shorter reference is shown side by side
// without asserting an equal-length delta.
func previewReferenceEnd(p WealthReportPeriod, loc *time.Location, days int) (string, bool, error) {
	start, end, _, err := analysisDateRange(p.From, p.To)
	if err != nil {
		return "", false, err
	}
	for day := start; !day.After(end); day = day.AddDate(0, 0, 1) {
		if _, err := historicalOverviewDayCutoff(day, loc); nonexistentHistoricalCivilDate(err) {
			continue
		} else if err != nil {
			return "", false, err
		}
		days--
		if days == 0 {
			return day.Format(time.DateOnly), true, nil
		}
	}
	return p.To, false, nil
}

func (c reportCalendar) references(p WealthReportPeriod, days int) ([]reportReference, []WealthReportPeriod, error) {
	start, err := time.Parse(time.DateOnly, p.Start)
	if err != nil {
		return nil, nil, err
	}
	previous := start.AddDate(0, 0, -1)
	anchors := []time.Time{previous}
	switch p.Kind {
	case "month", "quarter":
		anchors = append(anchors, start.AddDate(-1, 0, 0))
	}
	var refs []reportReference
	for i, anchor := range anchors {
		begin, _, err := reportBounds(anchor, p.Kind, p.WeekStart)
		if err != nil {
			return nil, nil, err
		}
		if begin.Format(time.DateOnly) < c.OriginDate {
			continue
		}
		ref, err := c.period(anchor, p.Kind, p.WeekStart)
		if err != nil {
			return nil, nil, err
		}
		item := reportReference{kind: "previous", period: ref, comparable: true}
		if i == 1 {
			item.kind = "yearAgo"
		}
		if p.Preview {
			item.period.To, item.comparable, err = previewReferenceEnd(ref, c.location, days)
			if err != nil {
				return nil, nil, err
			}
		}
		refs = append(refs, item)
	}
	var months []WealthReportPeriod
	if p.Kind == "month" {
		for i := 12; i > 0; i-- {
			day := start.AddDate(0, -i, 0)
			if day.Format(time.DateOnly) < c.OriginDate {
				continue
			}
			month, err := c.period(day, "month", "")
			if err != nil {
				return nil, nil, err
			}
			months = append(months, month)
		}
	}
	return refs, months, nil
}

// Do not turn a partial balance, a missing currency or an unresolved
// attribution into a zero baseline for growth.
type reportMetrics map[string]string

func periodMetrics(series WealthReportSeries, a WealthReportAnalysis) reportMetrics {
	values := reportMetrics{}
	if verifiedReportAmount(series.Closing.NetWorth) {
		values["netWorth"] = series.Closing.NetWorth.Amount
	}
	if verifiedReportAmount(series.Opening.NetWorth) && verifiedReportAmount(series.Closing.NetWorth) && verifiedReportAmount(series.Change.NetWorth) {
		values["change"] = series.Change.NetWorth.Amount
	}
	if a.Status == domain.CompletenessOK && a.ResidualIssueCount == 0 && a.AttributionGap != nil && a.AttributionGap.Amount == "0" {
		if a.Income != nil {
			values["income"] = a.Income.Amount
		}
		if a.Expenses != nil {
			values["expenses"] = a.Expenses.Amount
		}
		if a.Savings != nil {
			values["savings"] = a.Savings.Amount
		}
		if a.SavingsRate != nil {
			values["savingsRate"] = *a.SavingsRate
		}
	}
	if a.ReturnStatus == domain.CompletenessOK {
		if a.InvestmentReturn != nil {
			values["investmentReturn"] = a.InvestmentReturn.Amount
		}
		if a.ReturnRate != nil {
			values["returnRate"] = *a.ReturnRate
		}
	}
	return values
}

func comparePeriodMetrics(current, reference reportMetrics, comparable bool) ([]WealthReportComparisonMetric, error) {
	return compareReportMetrics(current, reference, comparable, []string{
		"netWorth", "change", "income", "expenses", "savings", "savingsRate", "investmentReturn", "returnRate",
	})
}

func compareReportMetrics(current, reference reportMetrics, comparable bool, keys []string) ([]WealthReportComparisonMetric, error) {
	rows := []WealthReportComparisonMetric{}
	for _, key := range keys {
		a, b := current[key], reference[key]
		if a == "" && b == "" {
			continue
		}
		row := WealthReportComparisonMetric{Key: key}
		if a != "" {
			row.Current = &a
		}
		if b != "" {
			row.Reference = &b
		}
		if comparable && a != "" && b != "" {
			now, errA := decimal.NewFromString(a)
			prior, errB := decimal.NewFromString(b)
			if errA != nil || errB != nil {
				return nil, &domain.Error{Code: domain.ErrIntegrity, Message: "invalid period comparison amount"}
			}
			delta := now.Sub(prior)
			row.Delta = new(delta.String())
			// A difference between rates is already a percentage-point
			// change. Monetary growth requires a positive reference.
			if key != "savingsRate" && key != "returnRate" && prior.IsPositive() {
				row.Rate = new(delta.Div(prior).String())
			}
		}
		rows = append(rows, row)
	}
	return rows, nil
}

type reportPeriodValues struct {
	household  reportMetrics
	currencies map[string]reportMetrics
}

func reportValues(b WealthReportBalances, a WealthReportAnalysis, native []WealthReportNativeAnalysis) reportPeriodValues {
	out := reportPeriodValues{household: periodMetrics(b.Household, a), currencies: make(map[string]reportMetrics, len(native))}
	for i, row := range native {
		out.currencies[row.Currency] = periodMetrics(b.Currencies[i], row.Analysis)
	}
	return out
}

func compareReportPeriods(ref reportReference, current, prior reportPeriodValues, series []WealthReportSeries) (WealthReportPeriodComparison, error) {
	out := WealthReportPeriodComparison{Kind: ref.kind, From: ref.period.From, To: ref.period.To, Comparable: ref.comparable, Currencies: []WealthReportCurrencyComparison{}}
	var err error
	out.Household, err = comparePeriodMetrics(current.household, prior.household, ref.comparable)
	if err != nil {
		return out, err
	}
	for _, s := range series {
		rows, err := comparePeriodMetrics(current.currencies[s.Currency], prior.currencies[s.Currency], ref.comparable)
		if err != nil {
			return out, err
		}
		out.Currencies = append(out.Currencies, WealthReportCurrencyComparison{Currency: s.Currency, Metrics: rows})
	}
	return out, nil
}

func (m reportMetrics) money(key string, currency domain.CurrencyCode) *domain.MoneyView {
	if m[key] == "" {
		return nil
	}
	return &domain.MoneyView{Currency: currency, Amount: m[key]}
}

func (h *WealthReportMonthlyHistory) averages() error {
	if len(h.Months) < 6 {
		return nil
	}
	last := h.Months[len(h.Months)-6:]
	for _, metric := range []struct {
		result **domain.MoneyView
		get    func(WealthReportMonth) *domain.MoneyView
	}{
		{&h.AverageChange, func(m WealthReportMonth) *domain.MoneyView { return m.Change }},
		{&h.AverageSavings, func(m WealthReportMonth) *domain.MoneyView { return m.Savings }},
		{&h.AverageInvestmentReturn, func(m WealthReportMonth) *domain.MoneyView { return m.InvestmentReturn }},
	} {
		sum := decimal.Zero
		var currency domain.CurrencyCode
		complete := true
		for _, month := range last {
			v := metric.get(month)
			if v == nil {
				complete = false
				break
			}
			if currency != "" && v.Currency != currency {
				return &domain.Error{Code: domain.ErrIntegrity, Message: "inconsistent monthly history currency"}
			}
			currency = v.Currency
			m, err := domain.ParseSignedMoney(v.Amount, currency)
			if err != nil {
				return err
			}
			sum = sum.Add(m.Amount())
		}
		if complete {
			amount, err := domain.NewSignedMoney(sum.Div(decimal.NewFromInt(6)), currency)
			if err != nil {
				return err
			}
			*metric.result = reportMoney(&amount)
		}
	}
	return nil
}

// A single evidence read covers the month table. Restrict the inventory to
// the individual month and its opening so another month's positions cannot
// enter its analysis universe. Retain earlier activity for linked reversals.
func periodWindow(input AnalysisInputs, p WealthReportPeriod, loc *time.Location) AnalysisInputs {
	window := input
	window.Snapshots = nil
	for _, d := range input.Snapshots {
		if d.LocalDate >= p.OpeningDate && d.LocalDate <= p.To {
			window.Snapshots = append(window.Snapshots, d)
		}
	}
	window.Activities = nil
	for _, a := range input.Activities {
		if a.EffectiveAt.In(loc).Format(time.DateOnly) <= p.To {
			window.Activities = append(window.Activities, a)
		}
	}
	return window
}

func referenceValues(ctx context.Context, input AnalysisInputs, p WealthReportPeriod, native bool, scope reportAnalysisScope, evidence *snapshotDisplayEvidence, loc *time.Location) (reportPeriodValues, error) {
	q := p.query()
	b, err := projectWealthReportBalancesWithOptions(ctx, input, q, wealthBalanceOptions{
		evidence:      evidence,
		householdOnly: !native,
	})
	if err != nil {
		return reportPeriodValues{}, err
	}
	a, err := buildWealthReportAnalysisWithOptions(ctx, input, q, b.Household.Change.NetWorth, scope, wealthAnalysisOptions{
		evidence:    evidence,
		location:    loc,
		summaryOnly: !native,
	})
	if err != nil {
		return reportPeriodValues{}, err
	}
	var rows []WealthReportNativeAnalysis
	if native {
		var exchanges []WealthReportExchange
		if len(scope.mismatch) == 0 {
			exchanges = a.Exchanges
		}
		rows, err = buildWealthReportNativeWithOptions(ctx, input, q, b, scope, wealthNativeOptions{
			evidence:  evidence,
			exchanges: exchanges,
			location:  loc,
		})
		if err != nil {
			return reportPeriodValues{}, err
		}
	}
	return reportValues(b, a, rows), nil
}

// Generation keeps the same source guard around all reference calculations.
// It neither opens saved comparison reports nor publishes implicit versions.
func (s *Service) reportPeriodHistory(ctx context.Context, c reportCalendar, body *WealthReportContent, accounts reportAccountHistory, analysis *AnalysisService) error {
	refs, months, err := c.references(body.Period, body.Highlights.TotalDays)
	if err != nil || len(refs) == 0 {
		return err
	}
	current := reportValues(body.Balances, body.Analysis, body.NativeAnalysis)
	// An inactive current period may not have loaded account history.
	// Share the observations but check only the effects in each window.
	reference := func(input AnalysisInputs, p WealthReportPeriod, native bool, evidence *snapshotDisplayEvidence) (reportPeriodValues, error) {
		if accounts == nil && len(input.Activities) > 0 {
			history, err := s.reportAccountHistory(ctx, input)
			if err != nil {
				return reportPeriodValues{}, err
			}
			accounts = history
		}
		return referenceValues(ctx, input, p, native, accounts.analysisScope(input, p, c.location), evidence, c.location)
	}
	var history AnalysisInputs
	var historyEvidence *snapshotDisplayEvidence
	cache := map[string]reportPeriodValues{}
	if len(months) > 0 {
		q := months[0].query()
		q.To = months[len(months)-1].To
		history, err = analysis.loadInputs(ctx, q)
		if err != nil {
			return err
		}
		shared := reportDisplayEvidence(history, c.location)
		historyEvidence = &shared
		h := &WealthReportMonthlyHistory{}
		base := domain.CurrencyCode(body.Balances.Household.Currency)
		for i, month := range months {
			fullRef := !body.Period.Preview && (i == len(months)-1 || len(months) == 12 && i == 0)
			values, err := reference(periodWindow(history, month, c.location), month, fullRef, historyEvidence)
			if err != nil {
				return err
			}
			if fullRef {
				cache[month.ID] = values
			}
			row := WealthReportMonth{From: month.From, To: month.To, Change: values.household.money("change", base),
				Savings: values.household.money("savings", base), InvestmentReturn: values.household.money("investmentReturn", base)}
			h.Months = append(h.Months, row)
		}
		if err := h.averages(); err != nil {
			return err
		}
		body.MonthlyHistory = h
	}
	for _, ref := range refs {
		prior, ok := cache[ref.period.ID]
		if !ok {
			var input AnalysisInputs
			var evidence *snapshotDisplayEvidence
			if len(months) > 0 {
				input = periodWindow(history, ref.period, c.location)
				evidence = historyEvidence
			} else {
				input, err = analysis.loadInputs(ctx, ref.period.query())
				if err != nil {
					return err
				}
				shared := reportDisplayEvidence(input, c.location)
				evidence = &shared
			}
			prior, err = reference(input, ref.period, true, evidence)
			if err != nil {
				return err
			}
		}
		comparison, err := compareReportPeriods(ref, current, prior, body.Balances.Currencies)
		if err != nil {
			return err
		}
		body.PeriodComparisons = append(body.PeriodComparisons, comparison)
	}
	return nil
}
