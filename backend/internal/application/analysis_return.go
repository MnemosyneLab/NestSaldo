package application

import (
	"context"
	"fmt"
	"sort"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

const (
	geometricLinkIntermediateScale int32 = 32
	geometricLinkFinalScale        int32 = 16
)

func geometricLinkStep(linked, rate decimal.Decimal) decimal.Decimal {
	next := linked.Mul(decimal.NewFromInt(1).Add(rate))
	if next.Exponent() < -geometricLinkIntermediateScale {
		next = next.RoundBank(geometricLinkIntermediateScale)
	}
	return next
}

func finishGeometricLink(linked decimal.Decimal) decimal.Decimal {
	rate := linked.Sub(decimal.NewFromInt(1))
	if rate.Exponent() < -geometricLinkFinalScale {
		rate = rate.RoundBank(geometricLinkFinalScale)
	}
	return rate
}

func aggregateDailyReturnRate(dailyReturns []domain.DailyReturn) (*decimal.Decimal, domain.RateCoverage) {
	coverage := domain.RateCoverage{TotalDays: len(dailyReturns)}
	linked := decimal.NewFromInt(1)
	for _, daily := range dailyReturns {
		if daily.Rate == nil || daily.Status != domain.CompletenessOK {
			continue
		}
		linked = geometricLinkStep(linked, *daily.Rate)
		coverage.RatedDays++
	}
	if coverage.RatedDays == 0 || coverage.RatedDays*2 < coverage.TotalDays {
		return nil, coverage
	}
	rate := finishGeometricLink(linked)
	return &rate, coverage
}

// finalizeAnalysisReturns turns the component-level orthogonal projections
// into one daily return series and a geometrically linked period rate.
// AssetBuckets are intentionally not read here: return amount and Dietz
// capital are independent projections of the same classified effects.
func finalizeAnalysisReturns(ctx context.Context, result *domain.PeriodAnalysisResult, universe analysisUniverse, input AnalysisInputs, query domain.AnalysisQuery) error {
	if result == nil {
		return fmt.Errorf("analysis result is nil")
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	location, err := time.LoadLocation(input.Origin.Timezone)
	if err != nil {
		return err
	}
	valuationCurrency := input.Portfolio.Household.BaseCurrency
	if query.Valuation == domain.ValuationNative {
		for _, component := range universe.context.InvestmentUniverse.Components {
			if component.Currency != "" {
				valuationCurrency = component.Currency
				break
			}
		}
	}
	start, _, totalDays, err := analysisDateRange(query.From, query.To)
	if err != nil {
		return err
	}

	byDate := make(map[domain.LocalDate][]*domain.ComponentDay)
	for index := range result.Days {
		day := &result.Days[index]
		if universe.investmentComponentInUniverse(day.Component) {
			byDate[day.Date] = append(byDate[day.Date], day)
		}
	}
	result.DailyReturns = make([]domain.DailyReturn, 0, result.Coverage.TotalDays)
	periodReturn := decimal.Zero
	periodBeginning := decimal.Zero
	hasPeriodBeginning := false
	hasPeriodAmount := false
	for dayIndex := 0; dayIndex < totalDays; dayIndex++ {
		if err := ctx.Err(); err != nil {
			return err
		}
		date := start.AddDate(0, 0, dayIndex)
		localDate := domain.LocalDate(date.Format("2006-01-02"))
		componentDays := byDate[localDate]
		daily := domain.DailyReturn{Date: localDate, Status: domain.CompletenessUnavailable}
		dayStart, dayEnd, civilDateExists, boundsErr := analysisCivilDayBounds(date, location)
		if boundsErr != nil {
			return boundsErr
		}
		if !civilDateExists {
			result.DailyReturns = append(result.DailyReturns, daily)
			continue
		}
		amount := decimal.Zero
		var capital, coveredCapital dailyReturnCapital
		coveredAmount := decimal.Zero
		complete := len(componentDays) > 0
		hasKnownAmount := false
		hasKnownBeginning := false
		missingValue := false
		for _, componentDay := range componentDays {
			daily.ValuationMissing = daily.ValuationMissing || componentDay.ValuationMissing
			missingValue = missingValue || (componentDay.ValuationMissing && !componentDay.ValuationAwaitingConfirmation)
			if componentDay.Status != domain.CompletenessOK {
				complete = false
			}
			if componentDay.ReturnAmount != nil {
				amount = amount.Add(componentDay.ReturnAmount.Amount())
				hasKnownAmount = true
				hasPeriodAmount = true
			}
			knownBeginning := componentDay.BeginningValue.Currency() != ""
			covered := componentDay.Status == domain.CompletenessOK && knownBeginning && componentDay.ReturnAmount != nil
			if knownBeginning {
				beginning := componentDay.BeginningValue.Amount()
				capital.addBeginning(beginning)
				if covered {
					coveredCapital.addBeginning(beginning)
				}
				hasKnownBeginning = true
				if localDate == query.From {
					periodBeginning = periodBeginning.Add(beginning)
					hasPeriodBeginning = true
				}
			}
			for _, flow := range componentDay.DietzCapitalFlows {
				capital.addFlow(flow, dayStart, dayEnd)
				if covered {
					coveredCapital.addFlow(flow, dayStart, dayEnd)
				}
			}
			if covered {
				coveredAmount = coveredAmount.Add(componentDay.ReturnAmount.Amount())
			}
		}
		daily.ValuationAwaitingConfirmation = daily.ValuationMissing && !missingValue
		if hasKnownAmount || hasKnownBeginning {
			daily.Status = domain.CompletenessPartial
			if complete {
				daily.Status = domain.CompletenessOK
			}
		}
		if hasKnownAmount {
			amountMoney, moneyErr := newSigned(amount, valuationCurrency)
			if moneyErr != nil {
				return moneyErr
			}
			daily.Amount = &amountMoney
			daily.AmountExact = &amount
			periodReturn = periodReturn.Add(amount)
		}

		if hasKnownBeginning {
			invested := capital.amount()
			capitalMoney, moneyErr := newSigned(invested, valuationCurrency)
			if moneyErr != nil {
				return moneyErr
			}
			daily.InvestedCapital = &capitalMoney
			if complete && invested.IsPositive() {
				rate := amount.Div(invested)
				daily.Rate = &rate
				daily.Status = domain.CompletenessOK
			}
		}
		if daily.Status == domain.CompletenessPartial && !hasInternalDietzFlows(componentDays) {
			if invested := coveredCapital.amount(); invested.IsPositive() {
				rate := coveredAmount.Div(invested)
				daily.PartialRate = &rate
			}
		}
		result.DailyReturns = append(result.DailyReturns, daily)
	}

	if hasPeriodAmount {
		returnMoney, moneyErr := newSigned(periodReturn, valuationCurrency)
		if moneyErr != nil {
			return moneyErr
		}
		result.ReturnAmount = &returnMoney
	}
	if hasPeriodBeginning {
		beginningMoney, moneyErr := newSigned(periodBeginning, valuationCurrency)
		if moneyErr != nil {
			return moneyErr
		}
		result.InvestedCapital = &beginningMoney
	}
	// An undefined rate (zero/negative capital) does not make known amounts
	// incomplete. Keep rate coverage separate from data completeness.
	hasUsable, hasIncomplete := false, false
	for _, daily := range result.DailyReturns {
		hasUsable = hasUsable || daily.Status != domain.CompletenessUnavailable
		hasIncomplete = hasIncomplete || daily.Status != domain.CompletenessOK
	}
	result.Status = domain.CompletenessUnavailable
	if hasUsable {
		result.Status = domain.CompletenessOK
		if hasIncomplete {
			result.Status = domain.CompletenessPartial
		}
	}
	result.ReturnRate, result.Coverage = aggregateDailyReturnRate(result.DailyReturns)
	return nil
}

func hasInternalDietzFlows(days []*domain.ComponentDay) bool {
	// An internal capital leg may cross into or out of the valued subset.
	// Whole-portfolio Dietz flows cannot establish that subset's capital.
	for _, day := range days {
		for _, effect := range day.AttributedEffects {
			if effect.PotentialDietzCapitalFlow != nil {
				return true
			}
		}
	}
	return false
}

// ReturnDayCoverage explains why days were excluded from the linked rate.
// The remaining excluded days lack complete return inputs for other reasons.
type ReturnDayCoverage struct {
	MissingValuationDays  int
	AmountWithoutRateDays int
}

func returnDayCoverage(dailyReturns []domain.DailyReturn) ReturnDayCoverage {
	var coverage ReturnDayCoverage
	for _, day := range dailyReturns {
		switch {
		case day.Status == domain.CompletenessOK && day.Rate != nil:
		case day.ValuationMissing:
			coverage.MissingValuationDays++
		case day.Status == domain.CompletenessOK && day.Amount != nil:
			coverage.AmountWithoutRateDays++
		}
	}
	return coverage
}

func localDayBounds(date time.Time, location *time.Location) (time.Time, time.Time) {
	start, end, exists, err := analysisCivilDayBounds(date, location)
	if err != nil || !exists {
		return time.Time{}, time.Time{}
	}
	return start, end
}

func analysisReturnDayBounds(date, timezone string) (time.Time, time.Time) {
	location, err := time.LoadLocation(timezone)
	if err != nil {
		return time.Time{}, time.Time{}
	}
	localDate, err := time.Parse(time.DateOnly, date)
	if err != nil {
		return time.Time{}, time.Time{}
	}
	return localDayBounds(localDate, location)
}

// A session close stamped on a valuation can occur after ledger midnight.
// Move a civil boundary only when its valuation uses that date's verified
// session close. A carried quote does not move the boundary again.
func (u analysisUniverse) returnValuationWindow(start, end time.Time, previous, current domain.DailyValuationSnapshotItem, previousSnapshot, currentSnapshot domain.DailyValuationSnapshot, quotes []domain.InstrumentQuote) (time.Time, time.Time) {
	if close := u.stampedSessionClose(current, currentSnapshot, quotes); close.After(end) {
		end = close
	}
	if close := u.stampedSessionClose(previous, previousSnapshot, quotes); close.After(start) && close.Before(end) {
		start = close
	}
	return start, end
}

func (u analysisUniverse) stampedSessionClose(item domain.DailyValuationSnapshotItem, snapshot domain.DailyValuationSnapshot, quotes []domain.InstrumentQuote) time.Time {
	if item.QuoteID == nil {
		return time.Time{}
	}
	quote := u.quoteForItem(item, quotes, snapshot.CutoffAt)
	if quote == nil || quote.ObservationKind != string(InstrumentObservationClose) ||
		quote.TimestampBasis != string(TimestampBasisSessionClose) || quote.EffectiveDate != snapshot.LocalDate {
		return time.Time{}
	}
	if !quote.ValueEffectiveAt.IsZero() {
		return quote.ValueEffectiveAt
	}
	return quote.QuotedAt
}

func (u analysisUniverse) returnPurchaseCost(effect classifiedAnalysisEffect, principal decimal.Decimal, input AnalysisInputs, query domain.AnalysisQuery) (*decimal.Decimal, error) {
	trade := effect.activity.TradeDetail
	if trade == nil || trade.Side != domain.TradeBuy || effect.activity.ReversesActivityID != nil ||
		effect.effect.Target != domain.EffectTargetHoldingQuantity || !principal.IsPositive() {
		return nil, nil
	}
	cost := principal
	if trade.Fee != nil {
		fee, known, err := u.convertValuationAmount(trade.Fee.Amount(), trade.Fee.Currency(), effect.activity.EffectiveAt, input, query, effect.component.Currency)
		if err != nil || !known {
			return nil, err
		}
		cost = cost.Add(fee.RoundBank(exactMoneyScale))
	}
	return &cost, nil
}

func dietzFlowWeight(effectiveAt, dayStart, dayEnd time.Time) decimal.Decimal {
	dayLength := dayEnd.Sub(dayStart)
	if dayLength <= 0 {
		return decimal.Zero
	}
	remaining := dayEnd.Sub(effectiveAt)
	if remaining < 0 {
		return decimal.Zero
	}
	if remaining > dayLength {
		return decimal.NewFromInt(1)
	}
	return decimal.NewFromInt(remaining.Nanoseconds()).Div(decimal.NewFromInt(dayLength.Nanoseconds()))
}

type dailyReturnCapital struct {
	beginning     decimal.Decimal
	weightedFlows decimal.Decimal
	purchaseCost  decimal.Decimal
	hasExposure   bool
	hasOtherFlows bool
}

func (c *dailyReturnCapital) addBeginning(amount decimal.Decimal) {
	c.beginning = c.beginning.Add(amount)
	c.hasExposure = c.hasExposure || !amount.IsZero()
}

func (c *dailyReturnCapital) addFlow(flow domain.DietzCapitalFlow, dayStart, dayEnd time.Time) {
	amount := flow.Amount.Amount()
	if amount.IsZero() {
		return
	}
	var weight decimal.Decimal
	if flow.Weight != nil {
		weight = *flow.Weight
	} else {
		weight = dietzFlowWeight(flow.EffectiveAt, dayStart, dayEnd)
	}
	c.weightedFlows = c.weightedFlows.Add(amount.Mul(weight))
	if flow.PurchaseCost == nil {
		c.hasOtherFlows = true
	} else {
		c.purchaseCost = c.purchaseCost.Add(*flow.PurchaseCost)
	}
}

func (c dailyReturnCapital) amount() decimal.Decimal {
	// With no opening exposure and only purchases, performance starts when
	// capital is deployed. Use the actual outlay instead of weighting it over
	// the part of the day when the position did not yet exist.
	if !c.hasExposure && !c.hasOtherFlows && c.purchaseCost.IsPositive() {
		return c.purchaseCost
	}
	return c.beginning.Add(c.weightedFlows)
}

// GeometricLink links the supplied daily return rates. Omitted days do not
// contribute a rate.
func GeometricLink(rates []decimal.Decimal) decimal.Decimal {
	linked := decimal.NewFromInt(1)
	for _, rate := range rates {
		linked = geometricLinkStep(linked, rate)
	}
	return finishGeometricLink(linked)
}

// ModifiedDietzRate applies event-time weights within the supplied window.
// It returns false when invested capital is not positive; callers must not
// report that day as a synthetic 0% day.
func ModifiedDietzRate(beginning, returnAmount decimal.Decimal, flows []domain.DietzCapitalFlow, dayStart, dayEnd time.Time) (decimal.Decimal, bool) {
	capital := beginning
	for _, flow := range flows {
		capital = capital.Add(flow.Amount.Amount().Mul(dietzFlowWeight(flow.EffectiveAt, dayStart, dayEnd)))
	}
	if !capital.IsPositive() {
		return decimal.Zero, false
	}
	return returnAmount.Div(capital), true
}

type AnalysisGroupBy string

const (
	GroupByInstrument AnalysisGroupBy = "instrument"
	GroupByAccount    AnalysisGroupBy = "account"
	GroupByCurrency   AnalysisGroupBy = "currency"
	GroupByAssetClass AnalysisGroupBy = "asset_class"
)

type ReturnGroup struct {
	Key          string
	ReturnAmount decimal.Decimal
	AmountKnown  bool
	ReturnRate   *decimal.Decimal
	Coverage     domain.RateCoverage
	Status       domain.Completeness
}

// FoldReturnGroups folds the already-computed component days. It never
// replays activities. Return amounts are additive, while Dietz capital is
// rebuilt from each group's beginning values and the potential capital legs
// retained on AttributedEffect. This lets a group reclassify a household-
// internal trade as capital entering the instrument group, without doing a
// second engine pass.
func FoldReturnGroups(result domain.PeriodAnalysisResult, by AnalysisGroupBy) ([]ReturnGroup, error) {
	if canFoldReturnGroupsChronologically(result) {
		return foldReturnGroupsChronologically(result, by)
	}
	type groupFlow struct {
		flow       domain.DietzCapitalFlow
		activityID domain.ActivityID
	}
	type groupDay struct {
		amount   decimal.Decimal
		capital  dailyReturnCapital
		flows    []groupFlow
		cashLegs map[domain.ActivityID]bool
		complete bool
		usable   bool
		known    bool
	}
	type groupDateKey struct {
		group string
		date  domain.LocalDate
	}
	buckets := make(map[groupDateKey]groupDay)
	datesByGroup := make(map[string][]domain.LocalDate)
	datesOrdered := make(map[string]bool)
	hasFlowMetadata := false
	for _, day := range result.Days {
		// ComponentDay is also the Asset Changes granularity. Return folding must
		// select the same InvestmentUniverse as the daily linker, so excluded
		// cash/simple components and liabilities do not create return rows.
		if !returnEligibleComponent(day.Component, result.Query.IncludeCash) {
			continue
		}
		key := returnGroupKey(day.Component, by)
		if key == "" {
			return nil, fmt.Errorf("unsupported analysis group: %s", by)
		}
		bucketKey := groupDateKey{group: key, date: day.Date}
		bucket, exists := buckets[bucketKey]
		if !exists {
			bucket = groupDay{complete: true}
			dates := datesByGroup[key]
			if len(dates) == 0 {
				datesOrdered[key] = true
			} else if datesOrdered[key] && dates[len(dates)-1] > day.Date {
				datesOrdered[key] = false
			}
			datesByGroup[key] = append(datesByGroup[key], day.Date)
		}
		if day.Status != domain.CompletenessOK {
			bucket.complete = false
		}
		bucket.usable = bucket.usable || day.Status != domain.CompletenessUnavailable
		if day.ReturnAmount != nil {
			bucket.amount = bucket.amount.Add(day.ReturnAmount.Amount())
			bucket.known = true
		}
		if len(day.AttributedEffects) == 0 && day.InvestedCapital != nil {
			// Preserve compatibility with callers that construct ComponentDay
			// values by hand without the effect-level flow metadata.
			bucket.capital.addBeginning(day.InvestedCapital.Amount())
		} else {
			bucket.capital.addBeginning(day.BeginningValue.Amount())
		}
		for _, attributed := range day.AttributedEffects {
			flow := attributed.PotentialDietzCapitalFlow
			source := attributed.SourceEffect
			// Matched position legs can cross accounts only. In the shared
			// instrument, currency or asset class even offsetting flows would
			// suppress the full outlay rule for a first purchase.
			if flow != nil && by != GroupByAccount && source.Target == domain.EffectTargetHoldingQuantity && source.Classification == domain.ClassificationInternalTransfer {
				continue
			}
			if flow == nil {
				flow = attributed.DietzCapitalFlow
			}
			if flow == nil {
				continue
			}
			hasFlowMetadata = true
			if result.Query.IncludeCash && source.ActivityID != "" && source.Target == domain.EffectTargetAccountCash && source.Classification == domain.ClassificationTradePrincipal {
				if bucket.cashLegs == nil {
					bucket.cashLegs = make(map[domain.ActivityID]bool)
				}
				bucket.cashLegs[source.ActivityID] = true
			}
			bucket.flows = append(bucket.flows, groupFlow{flow: *flow, activityID: source.ActivityID})
		}
		buckets[bucketKey] = bucket
	}

	var location *time.Location
	if hasFlowMetadata {
		if result.AnalysisDayTimezone == "" {
			return nil, fmt.Errorf("analysis day timezone is required for group Dietz folding")
		}
		var err error
		location, err = time.LoadLocation(result.AnalysisDayTimezone)
		if err != nil {
			return nil, err
		}
	}
	keys := make([]string, 0, len(datesByGroup))
	for key := range datesByGroup {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	resultGroups := make([]ReturnGroup, 0, len(keys))
	for _, key := range keys {
		group := ReturnGroup{Key: key, Coverage: domain.RateCoverage{TotalDays: result.Coverage.TotalDays}}
		rates := make([]decimal.Decimal, 0, result.Coverage.TotalDays)
		completeDays, usableDays := 0, 0
		dates := datesByGroup[key]
		if !datesOrdered[key] {
			sort.Slice(dates, func(i, j int) bool { return dates[i] < dates[j] })
		}
		for _, date := range dates {
			daily := buckets[groupDateKey{group: key, date: date}]
			if daily.complete {
				completeDays++
			}
			if daily.usable {
				usableDays++
			}
			group.ReturnAmount = group.ReturnAmount.Add(daily.amount)
			group.AmountKnown = group.AmountKnown || daily.known
			if len(daily.flows) > 0 {
				localDate, err := time.Parse(time.DateOnly, string(date))
				if err != nil {
					return nil, err
				}
				dayStart, dayEnd := localDayBounds(localDate, location)
				for _, leg := range daily.flows {
					flow := leg.flow
					// A trade entirely inside the group cannot add or remove
					// invested capital. Pair its cash and holding legs on the
					// same clock so their time-weighted amounts cancel.
					if flow.Weight != nil && daily.cashLegs[leg.activityID] {
						flow.Weight = nil
					}
					daily.capital.addFlow(flow, dayStart, dayEnd)
				}
			}
			if capital := daily.capital.amount(); daily.complete && capital.IsPositive() {
				rates = append(rates, daily.amount.Div(capital))
			}
		}
		group.Coverage.RatedDays = len(rates)
		group.Status = returnGroupCompleteness(completeDays, usableDays, group.Coverage.TotalDays)
		if len(rates)*2 >= result.Coverage.TotalDays && len(rates) > 0 {
			rate := GeometricLink(rates)
			group.ReturnRate = &rate
		}
		resultGroups = append(resultGroups, group)
	}
	return resultGroups, nil
}

func canFoldReturnGroupsChronologically(result domain.PeriodAnalysisResult) bool {
	var previous domain.LocalDate
	for _, day := range result.Days {
		if !returnEligibleComponent(day.Component, result.Query.IncludeCash) {
			continue
		}
		if previous != "" && day.Date < previous {
			return false
		}
		previous = day.Date
		for _, attributed := range day.AttributedEffects {
			if attributed.PotentialDietzCapitalFlow != nil || attributed.DietzCapitalFlow != nil {
				return false
			}
		}
	}
	return true
}

func foldReturnGroupsChronologically(result domain.PeriodAnalysisResult, by AnalysisGroupBy) ([]ReturnGroup, error) {
	type groupState struct {
		key              string
		returnAmount     decimal.Decimal
		amountKnown      bool
		rates            []decimal.Decimal
		currentDate      domain.LocalDate
		currentAmount    decimal.Decimal
		currentBeginning decimal.Decimal
		currentLegacy    decimal.Decimal
		currentComplete  bool
		currentUsable    bool
		completeDays     int
		usableDays       int
	}
	groups := make([]groupState, 0)
	groupIndexes := make(map[string]int)
	active := make([]int, 0)
	currentDate := domain.LocalDate("")
	finalizeDate := func() {
		for _, index := range active {
			group := &groups[index]
			if group.currentComplete {
				group.completeDays++
			}
			if group.currentUsable {
				group.usableDays++
			}
			capital := group.currentBeginning.Add(group.currentLegacy)
			if group.currentComplete && capital.IsPositive() {
				group.rates = append(group.rates, group.currentAmount.Div(capital))
			}
			group.currentAmount = decimal.Zero
			group.currentBeginning = decimal.Zero
			group.currentLegacy = decimal.Zero
			group.currentComplete = true
			group.currentUsable = false
			group.currentDate = ""
		}
		active = active[:0]
	}
	for _, day := range result.Days {
		if !returnEligibleComponent(day.Component, result.Query.IncludeCash) {
			continue
		}
		if currentDate != "" && day.Date != currentDate {
			finalizeDate()
		}
		currentDate = day.Date
		key := returnGroupKey(day.Component, by)
		if key == "" {
			return nil, fmt.Errorf("unsupported analysis group: %s", by)
		}
		index, ok := groupIndexes[key]
		if !ok {
			index = len(groups)
			groupIndexes[key] = index
			groups = append(groups, groupState{key: key})
		}
		group := &groups[index]
		if group.currentDate != day.Date {
			group.currentDate = day.Date
			group.currentComplete = true
			active = append(active, index)
		}
		if day.Status != domain.CompletenessOK {
			group.currentComplete = false
		}
		group.currentUsable = group.currentUsable || day.Status != domain.CompletenessUnavailable
		if day.ReturnAmount != nil {
			amount := day.ReturnAmount.Amount()
			group.returnAmount = group.returnAmount.Add(amount)
			group.currentAmount = group.currentAmount.Add(amount)
			group.amountKnown = true
		}
		if len(day.AttributedEffects) == 0 && day.InvestedCapital != nil {
			group.currentLegacy = group.currentLegacy.Add(day.InvestedCapital.Amount())
		} else {
			group.currentBeginning = group.currentBeginning.Add(day.BeginningValue.Amount())
		}
	}
	if currentDate != "" {
		finalizeDate()
	}
	indices := make([]int, len(groups))
	for index := range groups {
		indices[index] = index
	}
	sort.Slice(indices, func(i, j int) bool { return groups[indices[i]].key < groups[indices[j]].key })
	resultGroups := make([]ReturnGroup, 0, len(indices))
	for _, index := range indices {
		group := groups[index]
		coverage := domain.RateCoverage{RatedDays: len(group.rates), TotalDays: result.Coverage.TotalDays}
		status := returnGroupCompleteness(group.completeDays, group.usableDays, coverage.TotalDays)
		row := ReturnGroup{Key: group.key, ReturnAmount: group.returnAmount, AmountKnown: group.amountKnown, Coverage: coverage, Status: status}
		if len(group.rates)*2 >= result.Coverage.TotalDays && len(group.rates) > 0 {
			rate := GeometricLink(group.rates)
			row.ReturnRate = &rate
		}
		resultGroups = append(resultGroups, row)
	}
	return resultGroups, nil
}

func returnEligibleComponent(component domain.ComponentID, includeCash bool) bool {
	if component.InstrumentID != nil {
		return true
	}
	return includeCash && component.Cash && (component.AssetClass == "" || component.AssetClass == string(domain.BucketCash))
}

func returnGroupKey(component domain.ComponentID, by AnalysisGroupBy) string {
	switch by {
	case GroupByAccount:
		return component.AccountID.String()
	case GroupByCurrency:
		return component.Currency.String()
	case GroupByInstrument:
		return analysisInstrumentGroupKey(component)
	case GroupByAssetClass:
		if component.AssetClass != "" {
			return component.AssetClass
		}
		return "unknown"
	default:
		return ""
	}
}

// Cash has no instrument ID. Its native currency identifies the cash sleeve,
// independently of the currency used to display the contribution amount.
func analysisInstrumentGroupKey(component domain.ComponentID) string {
	if component.InstrumentID != nil {
		return component.InstrumentID.String()
	}
	if component.Currency != "" {
		return domain.BucketCash + ":" + component.Currency.String()
	}
	return domain.BucketCash
}

func returnGroupCompleteness(complete, usable, total int) domain.Completeness {
	if total > 0 && complete == total {
		return domain.CompletenessOK
	}
	if usable > 0 {
		return domain.CompletenessPartial
	}
	return domain.CompletenessUnavailable
}
