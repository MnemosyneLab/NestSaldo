package application

import (
	"cmp"
	"context"
	"slices"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

// WealthReportBalances is calculated from the same immutable capture as the
// period analysis. Currency series contain native values, never converted sums.
type WealthReportBalances struct {
	Household  WealthReportSeries          `json:"household"`
	Currencies []WealthReportSeries        `json:"currencies"`
	Sources    []WealthReportBalanceSource `json:"sources"`
}

type WealthReportSeries struct {
	Currency   string                `json:"currency"`
	Opening    WealthReportBalance   `json:"opening"`
	Closing    WealthReportBalance   `json:"closing"`
	Change     WealthReportBalance   `json:"change"`
	GrowthRate *string               `json:"growthRate,omitempty"`
	Trend      []WealthReportBalance `json:"trend"`
}

type WealthReportBalance struct {
	Date        string             `json:"date"`
	Assets      WealthReportAmount `json:"assets"`
	Liabilities WealthReportAmount `json:"liabilities"`
	NetWorth    WealthReportAmount `json:"netWorth"`
}

// Status describes completeness independently of price/FX confirmation.
// An unavailable amount is empty. A confirmed zero is "0".
type WealthReportAmount struct {
	Currency  string `json:"currency"`
	Amount    string `json:"amount"`
	Status    string `json:"status"`
	Estimated bool   `json:"estimated"`
}

// Retain both boundaries plus missing and provisional intermediate evidence.
// Snapshot row IDs are regenerated during replay. Only stable source references
// belong in a saved report. The amounts use the projected balance sheet role.
type WealthReportBalanceSource struct {
	Date           string `json:"date"`
	Opening        bool   `json:"opening"`
	AccountID      string `json:"accountId"`
	AccountName    string `json:"accountName"`
	HoldingID      string `json:"holdingId"`
	InstrumentID   string `json:"instrumentId"`
	InstrumentName string `json:"instrumentName"`
	Currency       string `json:"currency"`
	NativeAmount   string `json:"nativeAmount"`
	BaseAmount     string `json:"baseAmount"`
	Role           string `json:"role"`
	Reason         string `json:"reason"`
	PriceID        string `json:"priceId"`
	PriceDate      string `json:"priceDate"`
	FXID           string `json:"fxId"`
	FXDate         string `json:"fxDate"`
	Estimated      bool   `json:"estimated"`
}

type wealthBalanceKey struct {
	account  domain.AccountID
	holding  string
	currency domain.CurrencyCode
}

type wealthValue struct {
	amount    decimal.Decimal
	known     bool
	estimated bool
}

type wealthPosition struct {
	liability bool
	native    wealthValue
	base      wealthValue
}

type wealthSum struct {
	value                     decimal.Decimal
	known, missing, estimated bool
}

func (s *wealthSum) add(v wealthValue) {
	if !v.known {
		s.missing = true
		return
	}
	s.known = true
	s.estimated = s.estimated || v.estimated
	s.value = s.value.Add(v.amount)
}

func (s wealthSum) project(currency domain.CurrencyCode) (WealthReportAmount, error) {
	result := WealthReportAmount{Currency: currency.String(), Estimated: s.estimated, Status: string(domain.CompletenessOK)}
	if s.missing {
		result.Status = string(domain.CompletenessUnavailable)
		if !s.known {
			return result, nil
		}
		result.Status = string(domain.CompletenessPartial)
	}
	amount, err := domain.NewSignedMoney(s.value, currency)
	if err != nil {
		return WealthReportAmount{}, err
	}
	result.Amount = amount.CanonicalAmount()
	return result, nil
}

type wealthTotals struct {
	assets, liabilities, net wealthSum
}

func (t *wealthTotals) add(v wealthValue, liability bool) {
	if liability {
		t.liabilities.add(v)
		v.amount = v.amount.Neg()
	} else {
		t.assets.add(v)
	}
	t.net.add(v)
}

type wealthDay struct {
	date       string
	missing    bool
	household  wealthTotals
	currencies map[domain.CurrencyCode]*wealthTotals
	positions  map[wealthBalanceKey]wealthPosition
}

func (d *wealthDay) add(currency domain.CurrencyCode, p wealthPosition) {
	d.household.add(p.base, p.liability)
	if d.currencies != nil && currency != "" {
		if d.currencies[currency] == nil {
			d.currencies[currency] = &wealthTotals{}
		}
		d.currencies[currency].add(p.native, p.liability)
	}
}

func (d *wealthDay) totals(currency domain.CurrencyCode, household bool) wealthTotals {
	var totals wealthTotals
	if d.missing {
		totals.assets.missing, totals.liabilities.missing, totals.net.missing = true, true, true
	} else if household {
		totals = d.household
	} else if values := d.currencies[currency]; values != nil {
		totals = *values
	}
	return totals
}

func (totals wealthTotals) balance(date string, currency domain.CurrencyCode) (WealthReportBalance, error) {
	result := WealthReportBalance{Date: date}
	var err error
	if result.Assets, err = totals.assets.project(currency); err != nil {
		return WealthReportBalance{}, err
	}
	if result.Liabilities, err = totals.liabilities.project(currency); err != nil {
		return WealthReportBalance{}, err
	}
	result.NetWorth, err = totals.net.project(currency)
	return result, err
}

// For a complete pair, the comparable leaves must reconcile before any
// rounding. Publish the difference of the two aggregate Money values so that
// separate half-even projections cannot introduce a spurious 0.0001 move.
// A partial pair instead retains the exact change of just the matched leaves.
func (s *wealthSum) reconcile(opening, closing wealthSum, currency domain.CurrencyCode) (decimal.Decimal, error) {
	if s.missing || opening.missing || closing.missing {
		return decimal.Zero, nil
	}
	if !s.value.Equal(closing.value.Sub(opening.value)) {
		return decimal.Zero, &domain.Error{Code: domain.ErrIntegrity, Message: "report change disagrees with complete endpoints"}
	}
	from, err := domain.NewSignedMoney(opening.value, currency)
	if err != nil {
		return decimal.Zero, err
	}
	to, err := domain.NewSignedMoney(closing.value, currency)
	if err != nil {
		return decimal.Zero, err
	}
	s.value = to.Amount().Sub(from.Amount())
	return from.Amount(), nil
}

// Snapshot admission already reflects inclusion and archive state as of each
// close. An absent leaf in a captured inventory has no exposure at that close.
// An admitted but unpriced leaf must be excluded from BOTH ends of a delta.
func wealthBalanceChange(opening, closing wealthDay) wealthDay {
	change := wealthDay{date: closing.date, missing: opening.missing || closing.missing}
	if opening.currencies != nil || closing.currencies != nil {
		change.currencies = make(map[domain.CurrencyCode]*wealthTotals)
	}
	if change.missing {
		return change
	}
	for key, previous := range opening.positions {
		current, present := closing.positions[key]
		previous.base.amount = previous.base.amount.Neg()
		previous.native.amount = previous.native.amount.Neg()
		if present {
			// A credit card may move between assets and liabilities.
			current.native.known = current.native.known && previous.native.known
			current.base.known = current.base.known && previous.base.known
			previous.native.known, previous.base.known = current.native.known, current.base.known
			change.add(key.currency, current)
		}
		change.add(key.currency, previous)
	}
	for key, current := range closing.positions {
		if _, existed := opening.positions[key]; !existed {
			change.add(key.currency, current)
		}
	}
	return change
}

func wealthBalanceSeries(currency domain.CurrencyCode, household bool, opening, change wealthDay, days []wealthDay) (WealthReportSeries, error) {
	series := WealthReportSeries{Currency: currency.String(), Trend: make([]WealthReportBalance, len(days))}
	from := opening.totals(currency, household)
	to := days[len(days)-1].totals(currency, household)
	delta := change.totals(currency, household)
	var err error
	if series.Opening, err = from.balance(opening.date, currency); err != nil {
		return WealthReportSeries{}, err
	}
	for i := range days {
		if series.Trend[i], err = days[i].totals(currency, household).balance(days[i].date, currency); err != nil {
			return WealthReportSeries{}, err
		}
	}
	series.Closing = series.Trend[len(days)-1]
	if _, err := delta.assets.reconcile(from.assets, to.assets, currency); err != nil {
		return WealthReportSeries{}, err
	}
	if _, err := delta.liabilities.reconcile(from.liabilities, to.liabilities, currency); err != nil {
		return WealthReportSeries{}, err
	}
	beginning, err := delta.net.reconcile(from.net, to.net, currency)
	if err != nil {
		return WealthReportSeries{}, err
	}
	if beginning.IsPositive() && !from.net.estimated && !to.net.estimated && !delta.net.estimated {
		rate := delta.net.value.Div(beginning).String()
		series.GrowthRate = &rate
	}
	series.Change, err = delta.balance(change.date, currency)
	return series, err
}

func wealthPositionValue(account domain.Account, raw string) (wealthValue, error) {
	if raw == "" {
		return wealthValue{}, nil
	}
	value, err := decimal.NewFromString(raw)
	if err != nil {
		return wealthValue{}, &domain.Error{Code: domain.ErrIntegrity, Message: "invalid report snapshot amount"}
	}
	return wealthValue{amount: account.ProjectBalance(value).Magnitude, known: true}, nil
}

func wealthBalanceLeaf(item domain.DailyValuationSnapshotItem, evidence snapshotDisplayEvidence) (wealthPosition, WealthReportBalanceSource, error) {
	account, ok := evidence.accounts[item.AccountID]
	if !ok {
		return wealthPosition{}, WealthReportBalanceSource{}, &domain.Error{Code: domain.ErrIntegrity, Message: "missing report snapshot account"}
	}
	component, missing, uncertain := snapshotDisplayItem(item, evidence)
	role := valuationBalanceRole(account, item.NativeAmount, component.BaseAmountExact)
	source := WealthReportBalanceSource{
		AccountID: item.AccountID.String(), AccountName: account.Name, HoldingID: snapshotItemHoldingIDString(item), InstrumentID: snapshotItemInstrumentIDString(item),
		Currency: item.NativeCurrency.String(), Role: string(role), PriceID: snapshotItemQuoteIDString(item), FXID: snapshotItemFXQuoteIDString(item),
	}
	if item.InstrumentID != nil {
		source.InstrumentName = evidence.instruments[*item.InstrumentID].Name
	}
	if component.PriceEvidence != nil {
		source.PriceDate = valuationEvidenceDate(component.PriceEvidence, evidence.ledgerLocation)
	}
	if component.FXEvidence != nil {
		source.FXDate = valuationEvidenceDate(component.FXEvidence, evidence.ledgerLocation)
	}
	p := wealthPosition{liability: role.IsLiability()}
	var err error
	if p.native, err = wealthPositionValue(account, item.NativeAmount); err != nil {
		return p, source, err
	}
	if p.base, err = wealthPositionValue(account, component.BaseAmountExact); err != nil {
		return p, source, err
	}
	if p.native.known {
		source.NativeAmount = p.native.amount.String()
	}
	if p.base.known {
		source.BaseAmount = p.base.amount.String()
	}
	// A cash balance has no price to verify. Its unconfirmed historical
	// exchange rate affects only its translated value. For a holding, retain
	// uncertain coverage unless the only missing input is the conversion.
	priceMissing := item.QuoteID != nil && component.PriceEvidence == nil
	fxMissing := item.FXQuoteID != nil && component.FXEvidence == nil
	p.native.estimated = p.native.known && (priceMissing || (uncertain && item.InstrumentID != nil))
	p.base.estimated = p.base.known && (priceMissing || fxMissing || uncertain)
	for _, issue := range missing {
		if source.Reason == "" {
			source.Reason = string(issue.Kind)
		}
		if issue.Kind == domain.MissingHistoryCoverage {
			p.base.estimated = p.base.known
			// A selected manual instrument price needs no market-day
			// coverage. With both stamps present, a coverage-only gap in
			// this case belongs to the translation, not the holding.
			fxOnly := coverageOnlySnapshotItem(item) && component.FXEvidence != nil &&
				component.PriceEvidence != nil && component.PriceEvidence.Source == domain.QuoteSourceManual
			p.native.estimated = p.native.estimated || (p.native.known && item.InstrumentID != nil && !fxOnly)
		}
	}
	source.Estimated = p.base.estimated || p.native.estimated
	switch {
	case item.NativeCurrency == "":
		source.Reason = "unknown_currency"
	case fundingGapItemReason(item) != "":
		source.Reason = historicalFundingGapReason
	case source.Reason == "" && (source.Estimated || !p.native.known || !p.base.known):
		source.Reason = "evidence_unavailable"
	}
	return p, source, nil
}

type wealthBalanceOptions struct {
	allocations   *wealthAllocationBook
	evidence      *snapshotDisplayEvidence
	householdOnly bool
}

func reportDisplayEvidence(input AnalysisInputs, location *time.Location) snapshotDisplayEvidence {
	evidence := newSnapshotDisplayEvidence(domain.HistoricalSnapshotBatch{
		Portfolio: input.Portfolio, InstrumentQuoteFacts: input.InstrumentQuotes, FXQuoteFacts: input.FXQuotes,
	}, time.Time{}, 12*time.Hour)
	evidence.ledgerLocation = location
	return evidence
}

func (e snapshotDisplayEvidence) forMarketDate(date string) snapshotDisplayEvidence {
	e.marketDate = date
	return e
}

func buildWealthReportBalances(ctx context.Context, input AnalysisInputs, query domain.AnalysisQuery) (WealthReportBalances, error) {
	return projectWealthReportBalancesWithOptions(ctx, input, query, wealthBalanceOptions{})
}

// Reference periods only need totals. Collect allocation facts for the
// reported period from the same leaf values, without reloading evidence.
func projectWealthReportBalances(ctx context.Context, input AnalysisInputs, query domain.AnalysisQuery, allocations *wealthAllocationBook) (WealthReportBalances, error) {
	return projectWealthReportBalancesWithOptions(ctx, input, query, wealthBalanceOptions{allocations: allocations})
}

func projectWealthReportBalancesWithOptions(ctx context.Context, input AnalysisInputs, query domain.AnalysisQuery, opts wealthBalanceOptions) (WealthReportBalances, error) {
	var result WealthReportBalances
	if err := ctx.Err(); err != nil {
		return result, err
	}
	if input.Portfolio.Household == nil {
		return result, &domain.Error{Code: domain.ErrNotFound, Message: "household was not found"}
	}
	base := input.Portfolio.Household.BaseCurrency
	start, _, count, err := analysisDateRange(query.From, query.To)
	if err != nil {
		return result, err
	}
	var location *time.Location
	if opts.evidence != nil && opts.evidence.ledgerLocation != nil {
		location = opts.evidence.ledgerLocation
	} else {
		location, err = displayLedgerLocation(&input.Origin)
		if err != nil {
			return result, err
		}
	}
	basis, err := assetChangesOpening(input.Origin, query)
	if err != nil {
		return result, err
	}
	// The analysis loader labels the in-memory origin with the preceding
	// date. Present the actual starting point date, never a fictitious close.
	openingLabel := basis.OpeningDate
	if basis.OpeningBasis == "starting_point" {
		previous, err := analysisPreviousExistingCivilDateLabel(start, location)
		if err != nil {
			return result, err
		}
		openingLabel = previous.Format(time.DateOnly)
	}
	byDate := make(map[string]domain.DailyValuationSnapshot, len(input.Snapshots))
	for _, snapshot := range input.Snapshots {
		if _, duplicate := byDate[snapshot.LocalDate]; duplicate {
			return result, &domain.Error{Code: domain.ErrIntegrity, Message: "duplicate report snapshot date"}
		}
		byDate[snapshot.LocalDate] = snapshot
	}
	var evidence snapshotDisplayEvidence
	if opts.evidence != nil {
		evidence = *opts.evidence
		evidence.ledgerLocation = location
	} else {
		evidence = reportDisplayEvidence(input, location)
	}
	var currencies map[domain.CurrencyCode]bool
	var included map[domain.AccountID]bool
	if !opts.householdOnly {
		currencies = make(map[domain.CurrencyCode]bool)
		included = make(map[domain.AccountID]bool)
		result.Sources = []WealthReportBalanceSource{}
	}
	seen := make(map[wealthBalanceKey]struct{})
	days := make([]wealthDay, count+1)
	for i := range days {
		if err := ctx.Err(); err != nil {
			return WealthReportBalances{}, err
		}
		opening := i == 0
		boundary := opening || i == count
		end := 0
		if !opening {
			end = 1
		}
		calendarDay := start.AddDate(0, 0, i-1)
		label := calendarDay.Format(time.DateOnly)
		if opening {
			label = openingLabel
		}
		day := &days[i]
		day.date = label
		if opening && basis.OpeningBasis == "starting_point" {
			day.date = query.From
		}
		if !opening {
			if _, err := historicalOverviewDayCutoff(calendarDay, location); nonexistentHistoricalCivilDate(err) {
				// A date-line change skips a civil date. Keep the trend slot
				// aligned without reporting a phantom missing snapshot.
				day.missing = true
				continue
			} else if err != nil {
				return WealthReportBalances{}, err
			}
		}
		snapshot, found := byDate[label]
		if !found || (!snapshot.Complete && snapshot.ComponentCount == 0 && len(snapshot.Items) == 0) {
			day.missing = true
			if boundary && opts.allocations != nil {
				opts.allocations.missing[end] = true
			}
			if !opts.householdOnly {
				result.Sources = append(result.Sources, WealthReportBalanceSource{Date: day.date, Opening: opening, Reason: "snapshot"})
			}
			continue
		}
		if snapshot.Currency != base || snapshot.ComponentCount != len(snapshot.Items) {
			return WealthReportBalances{}, &domain.Error{Code: domain.ErrIntegrity, Message: "inconsistent report snapshot"}
		}
		if !opts.householdOnly {
			day.currencies = make(map[domain.CurrencyCode]*wealthTotals)
		}
		if boundary {
			day.positions = make(map[wealthBalanceKey]wealthPosition)
		}
		dayEvidence := evidence.forMarketDate(label)
		firstSource := len(result.Sources)
		clear(seen)
		for _, item := range snapshot.Items {
			if !opts.householdOnly {
				included[item.AccountID] = true
			}
			p, source, err := wealthBalanceLeaf(item, dayEvidence)
			if err != nil {
				return WealthReportBalances{}, err
			}
			if item.NativeCurrency == base && item.BaseAmountExact != "" && p.native.known && !p.base.amount.Equal(p.native.amount) {
				return WealthReportBalances{}, &domain.Error{Code: domain.ErrIntegrity, Message: "inconsistent report amount in household currency"}
			}
			key := wealthBalanceKey{item.AccountID, source.HoldingID, item.NativeCurrency}
			if _, duplicate := seen[key]; duplicate {
				return WealthReportBalances{}, &domain.Error{Code: domain.ErrIntegrity, Message: "duplicate report snapshot component"}
			}
			seen[key] = struct{}{}
			day.add(item.NativeCurrency, p)
			if !opts.householdOnly && item.NativeCurrency != "" {
				currencies[item.NativeCurrency] = true
			}
			if boundary {
				day.positions[key] = p
				if opts.allocations != nil {
					opts.allocations.add(end, item, p, dayEvidence)
				}
			}
			if !opts.householdOnly && (boundary || source.Reason != "") {
				source.Date, source.Opening = day.date, opening
				result.Sources = append(result.Sources, source)
			}
		}
		if !opts.householdOnly {
			// SQLite and the in-memory starting point need not enumerate rows
			// in the same order. Evidence order is part of the saved payload.
			slices.SortFunc(result.Sources[firstSource:], func(a, b WealthReportBalanceSource) int {
				return cmp.Or(cmp.Compare(a.AccountID, b.AccountID), cmp.Compare(a.HoldingID, b.HoldingID), cmp.Compare(a.Currency, b.Currency))
			})
		}
	}
	change := wealthBalanceChange(days[0], days[count])
	result.Household, err = wealthBalanceSeries(base, true, days[0], change, days[1:])
	if err != nil {
		return WealthReportBalances{}, err
	}
	if opts.householdOnly {
		return result, nil
	}
	addWealthActivityCurrencies(currencies, included, input, query, evidence)
	codes := make([]domain.CurrencyCode, 0, len(currencies))
	for currency := range currencies {
		codes = append(codes, currency)
	}
	slices.SortFunc(codes, func(a, b domain.CurrencyCode) int {
		if a == base && b != base {
			return -1
		}
		if b == base && a != base {
			return 1
		}
		return cmp.Compare(a, b)
	})
	result.Currencies = make([]WealthReportSeries, len(codes))
	for i, code := range codes {
		result.Currencies[i], err = wealthBalanceSeries(code, false, days[0], change, days[1:])
		if err != nil {
			return WealthReportBalances{}, err
		}
	}
	return result, nil
}

// Same-day entry and exit can leave no closing position. Activity identifies
// additional currencies only. It never replaces a missing snapshot amount.
func addWealthActivityCurrencies(currencies map[domain.CurrencyCode]bool, included map[domain.AccountID]bool, input AnalysisInputs, query domain.AnalysisQuery, evidence snapshotDisplayEvidence) {
	holdings := make(map[domain.HoldingID]domain.Holding, len(input.Portfolio.Holdings))
	for _, h := range input.Portfolio.Holdings {
		holdings[h.ID] = h
	}
	for _, activity := range input.Activities {
		date := activity.EffectiveAt.In(evidence.ledgerLocation).Format(time.DateOnly)
		if date < query.From || date > query.To {
			continue
		}
		for _, effect := range activity.Effects {
			if effect.Money == nil && effect.Quantity == nil {
				continue
			}
			component, ok := componentForEffect(effect, evidence.accounts, holdings, evidence.instruments)
			if !ok || component.Currency == "" {
				continue
			}
			account := evidence.accounts[component.AccountID]
			if included[account.ID] || (account.TrackingMode == domain.TrackingHoldings && domain.AccountEligibleForNetWorth(account)) {
				currencies[component.Currency] = true
			}
		}
	}
}
