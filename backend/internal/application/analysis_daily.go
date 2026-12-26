package application

import (
	"context"
	"fmt"
	"math/big"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

type holdingBridge struct {
	price      decimal.Decimal
	fx         decimal.Decimal
	exactPrice *big.Rat
	exactFX    *big.Rat
	partial    bool
}

func computeAnalysis(input AnalysisInputs, query domain.AnalysisQuery) (domain.PeriodAnalysisResult, error) {
	return computeAnalysisContext(context.Background(), input, query)
}

func computeAnalysisContext(ctx context.Context, input AnalysisInputs, query domain.AnalysisQuery) (domain.PeriodAnalysisResult, error) {
	return computeAnalysisForValuationUniverseContext(ctx, input, query, false)
}

func computeAnalysisForValuationUniverse(input AnalysisInputs, query domain.AnalysisQuery, investmentOnly bool) (domain.PeriodAnalysisResult, error) {
	return computeAnalysisForValuationUniverseContext(context.Background(), input, query, investmentOnly)
}

func computeAnalysisForValuationUniverseContext(ctx context.Context, input AnalysisInputs, query domain.AnalysisQuery, investmentOnly bool) (domain.PeriodAnalysisResult, error) {
	return computeAnalysisForValuationUniverseWithEvidence(ctx, input, query, investmentOnly, nil)
}

func computeAnalysisForValuationUniverseWithEvidence(ctx context.Context, input AnalysisInputs, query domain.AnalysisQuery, investmentOnly bool, sharedEvidence *snapshotDisplayEvidence) (domain.PeriodAnalysisResult, error) {
	if err := ctx.Err(); err != nil {
		return domain.PeriodAnalysisResult{}, err
	}
	if err := query.Validate(); err != nil {
		return domain.PeriodAnalysisResult{}, err
	}
	start, _, totalDays, err := analysisDateRange(query.From, query.To)
	if err != nil {
		return domain.PeriodAnalysisResult{}, err
	}
	if input.Portfolio.Household == nil {
		return domain.PeriodAnalysisResult{}, &domain.Error{Code: domain.ErrNotFound, Message: "household was not found"}
	}
	if input.Origin.Timezone == "" {
		return domain.PeriodAnalysisResult{}, &domain.Error{Code: domain.ErrHistoryTimezoneRequired, Field: "timezone", Message: "analysis requires the History Origin timezone"}
	}
	location, err := time.LoadLocation(input.Origin.Timezone)
	if err != nil {
		return domain.PeriodAnalysisResult{}, &domain.Error{Code: domain.ErrHistoryTimezoneRequired, Field: "timezone", Message: "analysis requires a valid History Origin timezone"}
	}
	input.Snapshots, err = snapshotsInAnalysisWindow(input.Snapshots, query.From, query.To, location)
	if err != nil {
		return domain.PeriodAnalysisResult{}, err
	}
	universe, err := resolveAnalysisUniverse(input, query)
	if err != nil {
		return domain.PeriodAnalysisResult{}, err
	}
	universe.activityPresence = make(map[componentActivityKey]bool)
	universe.activityChecked = make(map[componentActivityKey]bool)
	universe.indexStampedQuotes(input)
	if sharedEvidence != nil {
		universe.displayEvidence = *sharedEvidence
		universe.displayEvidence.marketDate = ""
	} else {
		universe.displayEvidence = newSnapshotDisplayEvidence(domain.HistoricalSnapshotBatch{Portfolio: input.Portfolio, InstrumentQuoteFacts: input.InstrumentQuotes, FXQuoteFacts: input.FXQuotes}, time.Time{}, 12*time.Hour)
	}
	universe.displayEvidence.ledgerLocation = location
	universe.displayEvidence.balances = make(map[balanceDisplayKey]balanceDisplayValue)
	valuationComponents := universe.context.Universe.Components
	if investmentOnly {
		valuationComponents = universe.context.InvestmentUniverse.Components
	}
	if query.Valuation == domain.ValuationNative && len(investmentCurrencies(valuationComponents)) > 1 {
		return domain.PeriodAnalysisResult{}, &domain.Error{Code: domain.ErrValidation, Field: "valuation", Message: "native valuation requires a single component currency"}
	}
	byDate := make(map[string]domain.DailyValuationSnapshot, len(input.Snapshots))
	for _, snapshot := range input.Snapshots {
		byDate[snapshot.LocalDate] = snapshot
	}
	result := domain.PeriodAnalysisResult{Query: query, AnalysisDayTimezone: input.Origin.Timezone, Days: make([]domain.ComponentDay, 0, totalDays*len(valuationComponents)), Coverage: domain.RateCoverage{TotalDays: totalDays}, Status: domain.CompletenessOK}
	// An input capture can cover several report periods. Keep prior events
	// in the universe for reversals, but index only the dates visited here.
	activitiesByDate := make(map[string][]domain.Activity, min(totalDays, len(input.Activities)))
	for _, activity := range input.Activities {
		localDate := activity.EffectiveAt.In(location).Format(time.DateOnly)
		if localDate < query.From || localDate > query.To {
			continue
		}
		activitiesByDate[localDate] = append(activitiesByDate[localDate], activity)
	}
	previousItems := make(map[string]domain.DailyValuationSnapshotItem)
	firstPreviousLabel, err := analysisPreviousExistingCivilDateLabel(start, location)
	if err != nil {
		return domain.PeriodAnalysisResult{}, err
	}
	firstPreviousDate := firstPreviousLabel.Format("2006-01-02")
	if previousSnapshot, ok := byDate[firstPreviousDate]; ok {
		previousItems = snapshotItemsByComponent(previousSnapshot, universe.accounts, universe.instruments)
	}
	for dayIndex := 0; dayIndex < totalDays; dayIndex++ {
		if err := ctx.Err(); err != nil {
			return domain.PeriodAnalysisResult{}, err
		}
		date := start.AddDate(0, 0, dayIndex)
		localDate := date.Format("2006-01-02")
		daySnapshot, hasDay := byDate[localDate]
		_, _, civilDateExists, boundsErr := analysisCivilDayBounds(date, location)
		if boundsErr != nil {
			return domain.PeriodAnalysisResult{}, boundsErr
		}
		hasDay = hasDay && civilDateExists
		if !hasDay {
			daySnapshot = domain.DailyValuationSnapshot{}
		}
		previousLabel, previousLabelErr := analysisPreviousExistingCivilDateLabel(date, location)
		if previousLabelErr != nil {
			return domain.PeriodAnalysisResult{}, previousLabelErr
		}
		previousDate := previousLabel.Format("2006-01-02")
		previousSnapshot, hasPrevious := byDate[previousDate]
		var previous *domain.DailyValuationSnapshot
		if hasPrevious {
			previous = &previousSnapshot
		}
		endItems := snapshotItemsByComponent(daySnapshot, universe.accounts, universe.instruments)
		var effects []classifiedAnalysisEffect
		if hasDay {
			for _, activity := range activitiesByDate[localDate] {
				classified, classifyErr := universe.classifyActivity(activity, daySnapshot, previous, input, query)
				if classifyErr != nil {
					return domain.PeriodAnalysisResult{}, classifyErr
				}
				effects = append(effects, classified...)
			}
		}
		effectsByComponent := make(map[string][]classifiedAnalysisEffect)
		for _, effect := range effects {
			effectsByComponent[effect.component.Key()] = append(effectsByComponent[effect.component.Key()], effect)
		}
		for _, component := range valuationComponents {
			key := component.Key()
			day, err := buildComponentDay(localDate, component, previousItems[key], endItems[key], previousSnapshot, daySnapshot, hasPrevious, hasDay, effectsByComponent[key], input, query, universe, investmentOnly)
			if err != nil {
				return domain.PeriodAnalysisResult{}, err
			}
			if day.Status == domain.CompletenessOK && (universe.hasUnknownAccount(localDate) || universe.hasUnknownAccount(previousDate)) {
				day.Status = domain.CompletenessPartial
			}
			if universe.hasUnknownAccount(previousDate) {
				markDisplayEvidenceUnavailable(day.DisplayBeginning)
			}
			if universe.hasUnknownAccount(localDate) {
				markDisplayEvidenceUnavailable(day.DisplayEnding)
			}
			result.Days = append(result.Days, day)
		}
		// A skipped label has no observation and must not break continuity between
		// its surrounding existing days. A missing observation on an existing
		// day still clears the baseline so analysis never bridges a genuine gap.
		if civilDateExists {
			previousItems = endItems
		}
	}
	if err := finalizeAnalysisReturns(ctx, &result, universe, input, query); err != nil {
		return domain.PeriodAnalysisResult{}, err
	}
	return result, nil
}

func markDisplayEvidenceUnavailable(value *domain.ValuationAmount) {
	if value == nil {
		return
	}
	value.Total = nil
	value.Quality.Availability = domain.ValuationPartial
	value.Quality.Coverage = domain.CoverageProvisional
	value.Quality.Reasons = append(value.Quality.Reasons, domain.ReasonEvidenceUnavailable)
}

func (u *analysisUniverse) indexStampedQuotes(input AnalysisInputs) {
	u.stampedQuotes = make(map[stampedInstrumentQuoteKey]*domain.InstrumentQuote, len(input.InstrumentQuotes))
	for index := range input.InstrumentQuotes {
		quote := &input.InstrumentQuotes[index]
		key := stampedInstrumentQuoteKey{quote.ID.String(), quote.InstrumentID, quote.Currency}
		if _, exists := u.stampedQuotes[key]; !exists {
			u.stampedQuotes[key] = quote
		}
	}
	u.stampedFXQuotes = make(map[string]*domain.FXQuote, len(input.FXQuotes))
	for index := range input.FXQuotes {
		quote := &input.FXQuotes[index]
		if _, exists := u.stampedFXQuotes[quote.ID.String()]; !exists {
			u.stampedFXQuotes[quote.ID.String()] = quote
		}
	}
}

func investmentCurrencies(components domain.Components) map[domain.CurrencyCode]struct{} {
	currencies := make(map[domain.CurrencyCode]struct{})
	for _, component := range components {
		if component.Currency != "" {
			currencies[component.Currency] = struct{}{}
		}
	}
	return currencies
}

func snapshotItemsByComponent(snapshot domain.DailyValuationSnapshot, accounts map[domain.AccountID]domain.Account, instruments map[domain.InstrumentID]domain.Instrument) map[string]domain.DailyValuationSnapshotItem {
	result := make(map[string]domain.DailyValuationSnapshotItem, len(snapshot.Items))
	for _, item := range snapshot.Items {
		account, ok := accounts[item.AccountID]
		if !ok {
			continue
		}
		component := componentIDForItem(item, account)
		if component.InstrumentID != nil {
			if instrument, ok := instruments[*component.InstrumentID]; ok {
				component.Currency = instrument.QuoteCurrency
			}
		}
		result[component.Key()] = item
	}
	return result
}

func buildComponentDay(date string, component domain.ComponentID, previous, current domain.DailyValuationSnapshotItem, previousSnapshot, currentSnapshot domain.DailyValuationSnapshot, hasPrevious, hasCurrent bool, effects []classifiedAnalysisEffect, input AnalysisInputs, query domain.AnalysisQuery, universe analysisUniverse, investmentOnly bool) (day domain.ComponentDay, err error) {
	day = domain.ComponentDay{Date: domain.LocalDate(date), Component: component, AssetBuckets: make(map[domain.AttributionBucket]domain.SignedMoney), AssetBucketExact: make(map[domain.AttributionBucket]decimal.Decimal), ReturnComponents: make(map[domain.ReturnComponent]domain.SignedMoney), DietzCapitalFlows: make([]domain.DietzCapitalFlow, 0), AttributedEffects: make([]domain.AttributedEffect, 0), Status: domain.CompletenessOK}
	defer func() {
		if err != nil {
			return
		}
		applyFundingGapMark(&day, previous, current)
	}()
	account := universe.accounts[component.AccountID]
	// A complete snapshot before an account existed legitimately omits it.
	// Existing rows always win, including backdated activity and missing values.
	if hasPrevious && previousSnapshot.Complete && previous.AccountID == "" && accountAbsentBeforeCreation(account, previousSnapshot.CutoffAt, input) {
		previous = zeroValuationItem(component, current)
	}
	if hasCurrent && currentSnapshot.Complete && current.AccountID == "" && accountAbsentBeforeCreation(account, currentSnapshot.CutoffAt, input) {
		current = zeroValuationItem(component, previous)
	}
	// A trade can create a holding component, close it, or create a foreign
	// cash sleeve on the same day. The snapshot legitimately omits a zero
	// balance component at one side of that boundary, but dropping the whole
	// day would also drop the known trade leg and make the household Asset
	// Changes waterfall fail to reconcile. An activity is the only safe proof
	// that the missing side is an opening zero; without one, keep the day
	// unavailable so missing valuation data is never guessed as zero.
	openingKnown := previousSnapshot.Complete && currentSnapshot.Complete
	if !component.Cash && snapshotFundingGapAnnotated(previousSnapshot) && snapshotFundingGapAnnotated(currentSnapshot) {
		openingKnown = true
	}
	if (len(effects) > 0 || universe.componentHasActivityInRange(component, input.Activities, query.From, query.To)) && openingKnown {
		previousMissing := previous.AccountID == ""
		currentMissing := current.AccountID == ""
		if previousMissing && !currentMissing && analysisSnapshotItemComplete(current) {
			previous = zeroValuationItem(component, current)
			hasPrevious = true
		}
		if currentMissing && !previousMissing && analysisSnapshotItemComplete(previous) {
			current = zeroValuationItem(component, previous)
			hasCurrent = true
		}
		if previousMissing && currentMissing {
			previous = zeroValuationItem(component, domain.DailyValuationSnapshotItem{})
			current = zeroValuationItem(component, previous)
			hasPrevious, hasCurrent = true, true
		}
	}
	// Independent level projection precedes the strict-return guard.
	if day.Date == query.From || investmentOnly {
		display, exact, displayErr := analysisDisplayLevel(previous, hasPrevious, account, input, query, universe.displayEvidence, previousSnapshot.LocalDate)
		if displayErr != nil {
			return domain.ComponentDay{}, displayErr
		}
		day.DisplayBeginning, day.DisplayBeginningExact = &display, exact
		day.DisplayBeginningRole = valuationBalanceRole(account, previous.NativeAmount, snapshotItemBaseAmountString(previous))
	}
	display, displayExact, displayErr := analysisDisplayLevel(current, hasCurrent, account, input, query, universe.displayEvidence, date)
	if displayErr != nil {
		return domain.ComponentDay{}, displayErr
	}
	day.DisplayEnding = &display
	day.DisplayEndingExact = displayExact
	day.DisplayLiability = valuationBalanceRole(account, current.NativeAmount, snapshotItemBaseAmountString(current)).IsLiability()
	// Record payment evidence before a missing boundary can end the calculation.
	if query.Valuation == domain.ValuationBase && input.Portfolio.Household != nil {
		base := input.Portfolio.Household.BaseCurrency
		for i := range effects {
			effect := &effects[i]
			payment := effect.effect.Money
			if effect.returnComponent != nil && !effect.returnKnown && payment != nil && payment.Currency() != base {
				day.MissingPaymentFXPairs = append(day.MissingPaymentFXPairs, payment.Currency().String()+"/"+base.String())
			}
		}
	}
	previousComplete := analysisSnapshotItemComplete(previous)
	currentComplete := analysisSnapshotItemComplete(current)
	if !hasPrevious || !hasCurrent || !previousComplete || !currentComplete {
		day.ValuationMissing = true
		day.ValuationAwaitingConfirmation = len(day.MissingPaymentFXPairs) == 0 && hasPrevious && hasCurrent &&
			analysisSnapshotItemHasEstimatedValue(previous, query.Valuation) &&
			analysisSnapshotItemHasEstimatedValue(current, query.Valuation)
		day.Status = domain.CompletenessUnavailable
		if hasPrevious && hasCurrent && (previousComplete || currentComplete) {
			day.Status = domain.CompletenessPartial
		}
		if fundingGapItemReason(previous, current) != "" && currentComplete && input.Portfolio.Household != nil {
			ending, endOK, endErr := snapshotItemValue(current, account, query.Valuation, input.Portfolio.Household.BaseCurrency)
			if endErr != nil {
				return domain.ComponentDay{}, endErr
			}
			if endOK {
				signed, signErr := newSigned(ending, valueCurrency(current, query.Valuation, input.Portfolio.Household.BaseCurrency))
				if signErr != nil {
					return domain.ComponentDay{}, signErr
				}
				day.EndingValue = signed
				day.Status = domain.CompletenessPartial
			}
		}
		return day, nil
	}
	baseCurrency := input.Portfolio.Household.BaseCurrency
	begin, beginOK, err := snapshotItemValue(previous, account, query.Valuation, baseCurrency)
	if err != nil {
		return domain.ComponentDay{}, err
	}
	ending, endOK, err := snapshotItemValue(current, account, query.Valuation, baseCurrency)
	if err != nil {
		return domain.ComponentDay{}, err
	}
	if !beginOK || !endOK {
		day.ValuationMissing = true
		day.Status = domain.CompletenessPartial
		return day, nil
	}
	day.BeginningValue, err = newSigned(begin, valueCurrency(previous, query.Valuation, baseCurrency))
	if err != nil {
		return domain.ComponentDay{}, err
	}
	day.EndingValue, err = newSigned(ending, valueCurrency(current, query.Valuation, baseCurrency))
	if err != nil {
		return domain.ComponentDay{}, err
	}
	delta := ending.Sub(begin)
	directTotal := decimal.Zero
	neutralTotal := decimal.Zero
	var capital dailyReturnCapital
	capital.addBeginning(day.BeginningValue.Amount())
	var capitalStart, capitalEnd, marketStart, marketEnd time.Time
	currency := valueCurrency(current, query.Valuation, baseCurrency)
	buckets := make(map[domain.AttributionBucket]dailyPaymentSum)
	payments := make(map[domain.ReturnComponent]dailyPaymentSum)
	for _, effect := range effects {
		if effect.returnComponent != nil && !effect.returnKnown {
			// A priced holding can still have an unpriced dividend or fee.
			// Its cash leg may be outside the investment scope. Keep the
			// other returns, but do not attribute a synthetic zero or rate
			// this day without the activity-time exchange rate.
			day.Status = domain.CompletenessPartial
			day.ValuationMissing = true
			continue
		}
		if effect.amountKnown {
			if effect.bucket != nil && !effect.amount.IsZero() {
				key := *effect.bucket
				sum := buckets[key]
				if err := sum.add(effect.amount, &effect, currency); err != nil {
					return domain.ComponentDay{}, err
				}
				buckets[key] = sum
				directTotal = directTotal.Add(effect.amount)
			} else if effect.neutral {
				neutralTotal = neutralTotal.Add(effect.amount)
			}
		}
		if effect.returnComponent != nil && !effect.returnAmount.IsZero() {
			key := *effect.returnComponent
			sum := payments[key]
			if err := sum.add(effect.returnAmount, &effect, currency); err != nil {
				return domain.ComponentDay{}, err
			}
			payments[key] = sum
		}
		var dietzFlow, potentialDietzFlow *domain.DietzCapitalFlow
		if effect.dietzKnown || effect.potentialDietzKnown {
			if capitalEnd.IsZero() {
				capitalStart, capitalEnd = analysisReturnDayBounds(date, input.Origin.Timezone)
				marketStart, marketEnd = universe.returnValuationWindow(capitalStart, capitalEnd, previous, current, previousSnapshot, currentSnapshot, input.InstrumentQuotes)
			}
			amount := effect.potentialDietzAmount
			if effect.dietzKnown {
				amount = effect.dietzAmount
			}
			money, flowErr := newSigned(amount, currency)
			if flowErr != nil {
				return domain.ComponentDay{}, flowErr
			}
			purchaseCost, costErr := universe.returnPurchaseCost(effect, money.Amount(), input, query)
			if costErr != nil {
				return domain.ComponentDay{}, costErr
			}
			flow := domain.DietzCapitalFlow{Amount: money, EffectiveAt: effect.activity.EffectiveAt, PurchaseCost: purchaseCost}
			if effect.effect.Classification == domain.ClassificationTradePrincipal && effect.effect.Target == domain.EffectTargetHoldingQuantity &&
				(!marketStart.Equal(capitalStart) || !marketEnd.Equal(capitalEnd)) {
				weight := dietzFlowWeight(flow.EffectiveAt, marketStart, marketEnd)
				flow.Weight = &weight
			}
			if effect.dietzKnown {
				dietzFlow = &flow
				day.DietzCapitalFlows = append(day.DietzCapitalFlows, flow)
				capital.addFlow(flow, capitalStart, capitalEnd)
			} else {
				potentialDietzFlow = &flow
			}
		}
		// Category details must reference only amounts included in the bucket.
		if (effect.bucket != nil && effect.amountKnown) || effect.returnComponent != nil || dietzFlow != nil || potentialDietzFlow != nil {
			projectionAmount := effect.amount
			if effect.returnComponent != nil {
				projectionAmount = effect.returnAmount
			}
			attributedAmount, amountErr := newSigned(projectionAmount, currency)
			if amountErr != nil {
				return domain.ComponentDay{}, amountErr
			}
			day.AttributedEffects = append(day.AttributedEffects, domain.AttributedEffect{
				AssetBucket: effect.bucket, ReturnComponent: effect.returnComponent,
				DietzCapitalFlow: dietzFlow, PotentialDietzCapitalFlow: potentialDietzFlow,
				Amount: attributedAmount, SourceEffect: effect.effect, Component: effect.component,
				RelatedHoldingID: effect.relatedHolding, RelatedInstrumentID: effect.relatedInstrument,
			})
		}
	}
	// Each event keeps its own display amount above. Project one Money value
	// per component and bucket only after all of this day's payments are in.
	for bucket, sum := range buckets {
		day.AssetBuckets[bucket], day.AssetBucketExact[bucket], err = sum.project(currency)
		if err != nil {
			return domain.ComponentDay{}, err
		}
	}
	for key, sum := range payments {
		day.ReturnComponents[key], _, err = sum.project(currency)
		if err != nil {
			return domain.ComponentDay{}, err
		}
	}
	bridge := holdingBridge{}
	if component.HoldingID != nil {
		bridge, err = computeHoldingBridge(component, previous, current, previousSnapshot.CutoffAt, currentSnapshot.CutoffAt, effects, input, query, universe)
	} else if component.InstrumentID == nil {
		bridge, err = computeCashBridge(component, previous, current, previousSnapshot.CutoffAt, currentSnapshot.CutoffAt, effects, input, query, universe)
	}
	if err != nil {
		return domain.ComponentDay{}, err
	}
	if bridge.price.Sign() != 0 {
		exact := bridge.exactPrice
		if exact == nil {
			exact = rationalFromDecimal(bridge.price)
		}
		attributedAmount, err := newSignedRational(exact, currency)
		if err != nil {
			return domain.ComponentDay{}, err
		}
		addExactBucket(day.AssetBucketExact, domain.BucketPriceChange, bridge.price)
		if !attributedAmount.IsZero() {
			day.AssetBuckets[domain.BucketPriceChange] = attributedAmount
			if universe.investmentComponentInUniverse(component) {
				day.ReturnComponents[domain.ReturnPriceChange] = attributedAmount
			}
		}
		priceBucket := domain.BucketPriceChange
		var priceReturn *domain.ReturnComponent
		if universe.investmentComponentInUniverse(component) {
			value := domain.ReturnPriceChange
			priceReturn = &value
		}
		day.AttributedEffects = append(day.AttributedEffects, domain.AttributedEffect{AssetBucket: &priceBucket, ReturnComponent: priceReturn, Amount: attributedAmount, Component: component})
	}
	if bridge.fx.Sign() != 0 {
		exact := bridge.exactFX
		if exact == nil {
			exact = rationalFromDecimal(bridge.fx)
		}
		attributedAmount, err := newSignedRational(exact, currency)
		if err != nil {
			return domain.ComponentDay{}, err
		}
		addExactBucket(day.AssetBucketExact, domain.BucketFXImpact, bridge.fx)
		if !attributedAmount.IsZero() {
			day.AssetBuckets[domain.BucketFXImpact] = attributedAmount
			if universe.investmentComponentInUniverse(component) {
				day.ReturnComponents[domain.ReturnFXImpact] = attributedAmount
			}
		}
		fxBucket := domain.BucketFXImpact
		var fxReturn *domain.ReturnComponent
		if universe.investmentComponentInUniverse(component) {
			value := domain.ReturnFXImpact
			fxReturn = &value
		}
		day.AttributedEffects = append(day.AttributedEffects, domain.AttributedEffect{AssetBucket: &fxBucket, ReturnComponent: fxReturn, Amount: attributedAmount, Component: component})
	}
	knownInternal := neutralTotal
	tolerance := residualTolerance(currency, begin)
	var unexplained decimal.Decimal
	var residualMoney domain.SignedMoney
	var hasResidual bool
	if bridge.exactPrice == nil && bridge.exactFX == nil {
		// Components without an exact FX bridge (notably base-currency cash)
		// already have finite decimal drivers. Keep their high-volume residual
		// reconciliation on the decimal path instead of constructing and
		// reducing exact Rat values that cannot improve the result.
		unexplained = delta.Sub(directTotal).Sub(knownInternal).Sub(bridge.price).Sub(bridge.fx)
		residualMoney, err = newSigned(unexplained, currency)
		if err != nil {
			return domain.ComponentDay{}, err
		}
		hasResidual = unexplained.Abs().GreaterThan(tolerance)
	} else {
		bridgePriceExact := bridge.exactPrice
		if bridgePriceExact == nil {
			bridgePriceExact = rationalFromDecimal(bridge.price)
		}
		bridgeFXExact := bridge.exactFX
		if bridgeFXExact == nil {
			bridgeFXExact = rationalFromDecimal(bridge.fx)
		}
		unexplainedExact := rationalFromDecimal(delta)
		unexplainedExact.Sub(unexplainedExact, rationalFromDecimal(directTotal))
		unexplainedExact.Sub(unexplainedExact, rationalFromDecimal(knownInternal))
		unexplainedExact.Sub(unexplainedExact, bridgePriceExact)
		unexplainedExact.Sub(unexplainedExact, bridgeFXExact)
		var projectionErr error
		unexplained, projectionErr = analysisRationalDecimal(unexplainedExact)
		if projectionErr != nil {
			return domain.ComponentDay{}, projectionErr
		}
		residualMoney, err = newSignedRational(unexplainedExact, currency)
		if err != nil {
			return domain.ComponentDay{}, err
		}
		hasResidual = new(big.Rat).Abs(new(big.Rat).Set(unexplainedExact)).Cmp(rationalFromDecimal(tolerance)) > 0
	}
	if hasResidual {
		day.Status = domain.CompletenessPartial
		bucket := domain.BucketResidual
		day.AssetBuckets[bucket] = residualMoney
		addExactBucket(day.AssetBucketExact, bucket, unexplained)
		day.Residual = &domain.Residual{Amount: residualMoney, Tolerance: tolerance, Visible: true}
	} else if bridge.partial {
		day.Status = domain.CompletenessPartial
	}
	// Asset Changes is defined over the whole resolved universe, while Return
	// Analysis is defined over its independent InvestmentUniverse. Keep return
	// fields absent on excluded cash/liability components so a later group fold
	// cannot accidentally put them back into a return denominator.
	if !universe.investmentComponentInUniverse(component) {
		return day, nil
	}
	total, sumErr := sumReturnComponents(day.ReturnComponents)
	if sumErr != nil {
		return domain.ComponentDay{}, sumErr
	}
	returnMoney, returnErr := newSigned(total.Amount(), currency)
	if returnErr != nil {
		return domain.ComponentDay{}, returnErr
	}
	day.ReturnAmount = &returnMoney
	if len(day.DietzCapitalFlows) > 0 {
		day.DietzFlow, err = newSigned(capital.weightedFlows, currency)
		if err != nil {
			return domain.ComponentDay{}, err
		}
	}
	denominator := capital.amount()
	invested, err := newSigned(denominator, currency)
	if err != nil {
		return domain.ComponentDay{}, err
	}
	day.InvestedCapital = &invested
	if day.Status == domain.CompletenessOK && denominator.IsPositive() {
		rate := day.ReturnAmount.Amount().Div(denominator)
		day.ReturnRate = &rate
	}
	return day, nil
}

func componentHasActivityInRange(component domain.ComponentID, activities []domain.Activity, from, to domain.LocalDate) bool {
	for _, activity := range activities {
		if activity.EffectiveLocalDate < from || activity.EffectiveLocalDate > to {
			continue
		}
		if holding := component.HoldingID; holding != nil &&
			((activity.DividendDetail != nil && activity.DividendDetail.HoldingID == *holding) ||
				(activity.TradeDetail != nil && activity.TradeDetail.HoldingID == *holding) ||
				(activity.ProductContext != nil && activity.ProductContext.HoldingID == *holding)) {
			return true
		}
		for _, effect := range activity.Effects {
			if componentEffectMatches(component, effect) {
				return true
			}
		}
	}
	return false
}

type componentActivityKey struct {
	accountID     domain.AccountID
	holdingID     domain.HoldingID
	hasHolding    bool
	instrumentID  domain.InstrumentID
	hasInstrument bool
	currency      domain.CurrencyCode
	assetClass    string
	cash          bool
}

func (u analysisUniverse) componentHasActivityInRange(component domain.ComponentID, activities []domain.Activity, from, to domain.LocalDate) bool {
	key := componentActivityKey{accountID: component.AccountID, currency: component.Currency, assetClass: component.AssetClass, cash: component.Cash}
	if component.HoldingID != nil {
		key.holdingID = *component.HoldingID
		key.hasHolding = true
	}
	if component.InstrumentID != nil {
		key.instrumentID = *component.InstrumentID
		key.hasInstrument = true
	}
	if u.activityChecked[key] {
		return u.activityPresence[key]
	}
	present := componentHasActivityInRange(component, activities, from, to)
	if u.activityChecked != nil {
		u.activityChecked[key] = true
		u.activityPresence[key] = present
	}
	return present
}

func accountAbsentBeforeCreation(account domain.Account, cutoff time.Time, input AnalysisInputs) bool {
	if cutoff.IsZero() || account.CreatedAt.IsZero() || !account.CreatedAt.After(cutoff) {
		return false
	}
	for _, snapshot := range input.Snapshots {
		if snapshot.CutoffAt.After(cutoff) {
			continue
		}
		for _, item := range snapshot.Items {
			if item.AccountID == account.ID {
				return false
			}
		}
	}
	for _, activity := range input.Activities {
		if activity.EffectiveAt.After(cutoff) {
			continue
		}
		for _, effect := range activity.Effects {
			if effect.AccountID != nil && *effect.AccountID == account.ID {
				return false
			}
			if effect.HoldingID != nil {
				for _, holding := range input.Portfolio.Holdings {
					if holding.ID == *effect.HoldingID && holding.AccountID == account.ID {
						return false
					}
				}
			}
		}
	}
	return true
}

func componentEffectMatches(component domain.ComponentID, effect domain.ActivityEffect) bool {
	if component.HoldingID != nil {
		return effect.HoldingID != nil && *effect.HoldingID == *component.HoldingID
	}
	return effect.HoldingID == nil && effect.AccountID != nil && *effect.AccountID == component.AccountID &&
		effect.Money != nil && (component.Currency == "" || effect.Money.Currency() == component.Currency) &&
		(effect.Target == domain.EffectTargetAccountCash || effect.Target == domain.EffectTargetAccountValue)
}

func zeroValuationItem(component domain.ComponentID, template domain.DailyValuationSnapshotItem) domain.DailyValuationSnapshotItem {
	item := domain.DailyValuationSnapshotItem{
		AccountID:       component.AccountID,
		HoldingID:       component.HoldingID,
		InstrumentID:    component.InstrumentID,
		NativeAmount:    "0",
		NativeCurrency:  component.Currency,
		BaseAmountExact: "0",
		Complete:        true,
	}
	if item.NativeCurrency == "" {
		item.NativeCurrency = template.NativeCurrency
	}
	return item
}

func analysisSnapshotItemComplete(item domain.DailyValuationSnapshotItem) bool {
	return item.Complete || misclassifiedSnapshotCashCoverage(item)
}

func analysisSnapshotItemHasEstimatedValue(item domain.DailyValuationSnapshotItem, valuation domain.Valuation) bool {
	if item.AccountID == "" || (!analysisSnapshotItemComplete(item) && !coverageOnlySnapshotItem(item)) {
		return false
	}
	if valuation == domain.ValuationNative {
		return item.NativeAmount != ""
	}
	return snapshotItemBaseAmountString(item) != ""
}

func snapshotItemValue(item domain.DailyValuationSnapshotItem, account domain.Account, valuation domain.Valuation, baseCurrency domain.CurrencyCode) (decimal.Decimal, bool, error) {
	if !analysisSnapshotItemComplete(item) {
		return decimal.Zero, false, nil
	}
	if valuation == domain.ValuationNative {
		if item.NativeAmount == "" {
			return decimal.Zero, false, nil
		}
		value, err := decimal.NewFromString(item.NativeAmount)
		return signedForAccount(value, account), err == nil, err
	}
	if item.BaseAmountExact != "" {
		value, err := decimal.NewFromString(item.BaseAmountExact)
		return signedForAccount(value, account), err == nil, err
	}
	if item.BaseAmount == nil {
		return decimal.Zero, false, nil
	}
	return signedForAccount(item.BaseAmount.Amount(), account), true, nil
}

func signedForAccount(value decimal.Decimal, account domain.Account) decimal.Decimal {
	return account.ProjectBalance(value).Net
}

func valueCurrency(item domain.DailyValuationSnapshotItem, valuation domain.Valuation, baseCurrency domain.CurrencyCode) domain.CurrencyCode {
	if valuation == domain.ValuationNative && item.NativeCurrency != "" {
		return item.NativeCurrency
	}
	return baseCurrency
}

func newSigned(value decimal.Decimal, currency domain.CurrencyCode) (domain.SignedMoney, error) {
	return domain.NewSignedMoney(value, currency)
}

func newSignedRational(value *big.Rat, currency domain.CurrencyCode) (domain.SignedMoney, error) {
	if err := domain.CheckExactMoneyRange(value); err != nil {
		return domain.SignedMoney{}, err
	}
	return domain.NewSignedMoney(decimalAtMoneyBoundary(value), currency)
}

func analysisRationalDecimal(value *big.Rat) (decimal.Decimal, error) {
	return domain.ExactFXIntermediateDecimal(value)
}

// Direct and native payments are finite decimals. Only a reciprocal FX
// quote can leave a repeating quotient, so keep that part rational until
// the same component's half-even Money boundary.
type dailyPaymentSum struct {
	finite  decimal.Decimal
	inverse *big.Rat
}

func (s *dailyPaymentSum) add(value decimal.Decimal, effect *classifiedAnalysisEffect, currency domain.CurrencyCode) error {
	quote, money := effect.paymentFX, effect.effect.Money
	if quote == nil || quote.BaseCurrency != currency || money == nil {
		s.finite = s.finite.Add(value)
		return nil
	}
	amount, err := domain.ConvertFXAmountExact(money.Amount(), money.Currency(), currency, *quote)
	if err != nil {
		return err
	}
	if value.IsNegative() {
		amount.Neg(amount)
	}
	if s.inverse == nil {
		s.inverse = amount
	} else {
		s.inverse.Add(s.inverse, amount)
	}
	return nil
}

func (s dailyPaymentSum) project(currency domain.CurrencyCode) (domain.SignedMoney, decimal.Decimal, error) {
	if s.inverse == nil {
		money, err := newSigned(s.finite, currency)
		return money, s.finite, err
	}
	total := new(big.Rat).Add(s.inverse, rationalFromDecimal(s.finite))
	exact, err := analysisRationalDecimal(total)
	if err != nil {
		return domain.SignedMoney{}, decimal.Zero, err
	}
	// Round directly from the ratio. The bounded decimal is retained for
	// higher-period asset projections and must not determine a Money tie.
	money, err := newSigned(decimalAtMoneyBoundary(total), currency)
	return money, exact, err
}

func addExactBucket(buckets map[domain.AttributionBucket]decimal.Decimal, bucket domain.AttributionBucket, amount decimal.Decimal) {
	if buckets == nil || amount.IsZero() {
		return
	}
	buckets[bucket] = buckets[bucket].Add(amount)
}

func sumReturnComponents(components map[domain.ReturnComponent]domain.SignedMoney) (domain.SignedMoney, error) {
	if len(components) == 0 {
		return domain.SignedMoney{}, nil
	}
	var currency domain.CurrencyCode
	total := decimal.Zero
	for _, value := range components {
		currency = value.Currency()
		total = total.Add(value.Amount())
	}
	return newSigned(total, currency)
}

func residualTolerance(currency domain.CurrencyCode, beginning decimal.Decimal) decimal.Decimal {
	places := domain.CurrencyFractionDigits(currency)
	floor := decimal.New(2, int32(-places))
	relative := beginning.Abs().Mul(decimal.New(1, -9))
	if relative.GreaterThan(floor) {
		return relative
	}
	return floor
}

// Keep the selected payment-time quote for exact aggregation of inverse
// amounts. An unavailable foreign valuation still leaves a partial day.
func (u analysisUniverse) convertAmount(value decimal.Decimal, currency domain.CurrencyCode, at time.Time, input AnalysisInputs, query domain.AnalysisQuery, targetCurrency domain.CurrencyCode) (decimal.Decimal, *domain.FXQuote, bool, error) {
	if query.Valuation == domain.ValuationNative {
		if currency != targetCurrency {
			return decimal.Zero, nil, false, &domain.Error{Code: domain.ErrValidation, Field: "valuation", Message: "native amount currency does not match the selected universe"}
		}
		return value, nil, true, nil
	}
	base := input.Portfolio.Household.BaseCurrency
	if currency == base {
		return value, nil, true, nil
	}
	quote := fxQuoteAt(input.FXQuotes, input.Portfolio.FXPreferences, input.Portfolio.Household.ID, currency, base, at)
	if quote == nil {
		return decimal.Zero, nil, false, nil
	}
	converted, err := domain.ConvertFXAmount(value, currency, base, *quote)
	if err != nil {
		return decimal.Zero, nil, false, nil
	}
	return converted, quote, true, nil
}

func analysisFXPreference(preferences []domain.FXPreference, householdID domain.HouseholdID, native, base domain.CurrencyCode) domain.QuoteSourceKind {
	for _, preference := range preferences {
		if preference.HouseholdID == householdID && ((preference.CurrencyA == native && preference.CurrencyB == base) || (preference.CurrencyA == base && preference.CurrencyB == native)) {
			return preference.SourceKind
		}
	}
	return ""
}

func fxQuoteAt(quotes []domain.FXQuote, preferences []domain.FXPreference, householdID domain.HouseholdID, native, base domain.CurrencyCode, cutoff time.Time) *domain.FXQuote {
	preferred := analysisFXPreference(preferences, householdID, native, base)
	var selection currentQuoteSelection[*domain.FXQuote]
	for index := range quotes {
		quote := &quotes[index]
		if quote.HouseholdID != householdID || quote.QuotedAt.After(cutoff) || (preferred != "" && !quoteSourceAllowed(preferred, quote.SourceKind)) {
			continue
		}
		if !((quote.BaseCurrency == native && quote.QuoteCurrency == base) || (quote.BaseCurrency == base && quote.QuoteCurrency == native)) {
			continue
		}
		selection.add(quote, fxQuoteOrder(*quote))
	}
	selected := selection.selected()
	return selected
}

type stampedInstrumentQuoteKey struct {
	id           string
	instrumentID domain.InstrumentID
	currency     domain.CurrencyCode
}

func (u analysisUniverse) quoteForItem(item domain.DailyValuationSnapshotItem, quotes []domain.InstrumentQuote, cutoff time.Time) *domain.InstrumentQuote {
	if item.InstrumentID == nil {
		return nil
	}
	if item.QuoteID != nil {
		if u.stampedQuotes != nil {
			return u.stampedQuotes[stampedInstrumentQuoteKey{*item.QuoteID, *item.InstrumentID, item.NativeCurrency}]
		}
		for index := range quotes {
			if quotes[index].ID.String() == *item.QuoteID && quotes[index].InstrumentID == *item.InstrumentID && quotes[index].Currency == item.NativeCurrency {
				return &quotes[index]
			}
		}
		return nil
	}
	var selection currentQuoteSelection[*domain.InstrumentQuote]
	for index := range quotes {
		quote := &quotes[index]
		if quote.InstrumentID != *item.InstrumentID || quote.QuotedAt.After(cutoff) {
			continue
		}
		selection.add(quote, instrumentQuoteOrder(*quote))
	}
	return selection.selected()
}

func (u analysisUniverse) fxQuoteForItem(item domain.DailyValuationSnapshotItem, input AnalysisInputs, cutoff time.Time) (*domain.FXQuote, bool) {
	base := input.Portfolio.Household.BaseCurrency
	if item.NativeCurrency == base {
		return nil, true
	}
	if item.FXQuoteID != nil {
		if u.stampedFXQuotes != nil {
			quote := u.stampedFXQuotes[*item.FXQuoteID]
			if quote != nil && quote.HouseholdID == input.Portfolio.Household.ID && ((quote.BaseCurrency == item.NativeCurrency && quote.QuoteCurrency == base) || (quote.BaseCurrency == base && quote.QuoteCurrency == item.NativeCurrency)) {
				return quote, true
			}
			return nil, false
		}
		for _, quote := range input.FXQuotes {
			if quote.ID.String() == *item.FXQuoteID {
				if quote.HouseholdID == input.Portfolio.Household.ID && ((quote.BaseCurrency == item.NativeCurrency && quote.QuoteCurrency == base) || (quote.BaseCurrency == base && quote.QuoteCurrency == item.NativeCurrency)) {
					return &quote, true
				}
				return nil, false
			}
		}
		return nil, false
	}
	quote := fxQuoteAt(input.FXQuotes, input.Portfolio.FXPreferences, input.Portfolio.Household.ID, item.NativeCurrency, base, cutoff)
	return quote, quote != nil
}

func convertAtFXQuote(amount decimal.Decimal, native, base domain.CurrencyCode, quote *domain.FXQuote) (*big.Rat, bool, error) {
	if native == base || amount.IsZero() {
		return rationalFromDecimal(amount), true, nil
	}
	if quote == nil {
		return nil, false, nil
	}
	converted, err := domain.ConvertFXAmountExact(amount, native, base, *quote)
	return converted, err == nil, err
}

func convertForAnalysis(amount decimal.Decimal, native, base domain.CurrencyCode, quote *domain.FXQuote, valuation domain.Valuation) (*big.Rat, bool, error) {
	if valuation == domain.ValuationNative {
		return rationalFromDecimal(amount), true, nil
	}
	return convertAtFXQuote(amount, native, base, quote)
}

func projectedHoldingBridge(price, fx *big.Rat, partial bool) (holdingBridge, error) {
	priceProjection, err := analysisRationalDecimal(price)
	if err != nil {
		return holdingBridge{}, err
	}
	fxProjection, err := analysisRationalDecimal(fx)
	if err != nil {
		return holdingBridge{}, err
	}
	return holdingBridge{price: priceProjection, fx: fxProjection, exactPrice: price, exactFX: fx, partial: partial}, nil
}

func computeCashBridge(component domain.ComponentID, previous, current domain.DailyValuationSnapshotItem, previousCutoff, currentCutoff time.Time, effects []classifiedAnalysisEffect, input AnalysisInputs, query domain.AnalysisQuery, universe analysisUniverse) (holdingBridge, error) {
	if query.Valuation == domain.ValuationNative {
		return holdingBridge{}, nil
	}
	base := input.Portfolio.Household.BaseCurrency
	if previous.NativeCurrency == base && current.NativeCurrency == base {
		// A base-currency cash component cannot have an FX driver. Avoid
		// reparsing native amounts and looking up quotes on the hot path.
		return holdingBridge{}, nil
	}
	// Cash FX is a path calculation.  Keep each recorded cash movement at its
	// event FX; otherwise an omitted/incorrect movement can be silently
	// absorbed by the ending-value difference and leave no residual.
	if previous.NativeAmount == "" || current.NativeAmount == "" {
		return holdingBridge{partial: true}, nil
	}
	openingNative, err := decimal.NewFromString(previous.NativeAmount)
	if err != nil {
		return holdingBridge{}, err
	}
	zeroClose := current.NativeAmount == "0"
	if openingNative.IsZero() && zeroClose && len(effects) == 0 {
		return holdingBridge{}, nil
	}
	if account, ok := universe.accounts[component.AccountID]; ok && account.IsLiability() {
		openingNative = openingNative.Neg()
	}
	var openFXQuote *domain.FXQuote
	openOK := true
	if previous.NativeCurrency != base && !openingNative.IsZero() {
		openFXQuote, openOK = universe.fxQuoteForItem(previous, input, previousCutoff)
	}
	var closeFXQuote *domain.FXQuote
	closeOK := true
	if !zeroClose && current.NativeCurrency != base {
		closeFXQuote, closeOK = universe.fxQuoteForItem(current, input, currentCutoff)
	}
	if !closeOK || (!openOK && !openingNative.IsZero()) {
		return holdingBridge{partial: true}, nil
	}
	// At a zero close, opening cash and all movements cancel in native
	// currency. The closing-rate terms cancel too; only event and opening FX remain.
	atClose := func(amount decimal.Decimal) (*big.Rat, bool, error) {
		if zeroClose {
			return new(big.Rat), true, nil
		}
		return convertAtFXQuote(amount, component.Currency, base, closeFXQuote)
	}
	openingAtClose, closeAvailable, err := atClose(openingNative)
	if err != nil {
		return holdingBridge{}, err
	}
	if !closeAvailable {
		return holdingBridge{partial: true}, nil
	}
	openingAtOpen := new(big.Rat)
	if openingNative.IsZero() {
		openingAtOpen.SetInt64(0)
	} else {
		convertedOpening, openAvailable, conversionErr := convertAtFXQuote(openingNative, component.Currency, base, openFXQuote)
		if conversionErr != nil {
			return holdingBridge{}, conversionErr
		}
		if !openAvailable {
			return holdingBridge{partial: true}, nil
		}
		openingAtOpen.Set(convertedOpening)
	}
	fxImpact := new(big.Rat).Sub(openingAtClose, openingAtOpen)
	closingNative := openingNative
	partial := false
	for _, effect := range effects {
		if !effect.amountKnown || effect.effect.Money == nil {
			if effect.effect.Money != nil {
				partial = true
			}
			continue
		}
		if effect.effect.Target != domain.EffectTargetAccountCash && effect.effect.Target != domain.EffectTargetAccountValue {
			continue
		}
		movementNative := signedDirection(effect.effect.Direction, effect.effect.Money.Amount())
		if account, ok := universe.accounts[component.AccountID]; ok && account.IsLiability() && effect.effect.Target == domain.EffectTargetAccountValue {
			movementNative = movementNative.Neg()
		}
		if movementNative.IsZero() {
			continue
		}
		closingNative = closingNative.Add(movementNative)
		var eventFXQuote *domain.FXQuote
		var eventOK bool
		if component.Currency == base {
			eventOK = true
		} else {
			eventFXQuote = fxQuoteAt(input.FXQuotes, input.Portfolio.FXPreferences, input.Portfolio.Household.ID, component.Currency, base, effect.activity.EffectiveAt)
			eventOK = eventFXQuote != nil
		}
		if !eventOK {
			return holdingBridge{partial: true}, nil
		}
		movementAtClose, closeAvailable, conversionErr := atClose(movementNative)
		if conversionErr != nil {
			return holdingBridge{}, conversionErr
		}
		movementAtEvent, eventAvailable, conversionErr := convertAtFXQuote(movementNative, component.Currency, base, eventFXQuote)
		if conversionErr != nil {
			return holdingBridge{}, conversionErr
		}
		if !closeAvailable || !eventAvailable {
			return holdingBridge{partial: true}, nil
		}
		fxImpact.Add(fxImpact, new(big.Rat).Sub(movementAtClose, movementAtEvent))
	}
	if zeroClose && !closingNative.IsZero() {
		return holdingBridge{partial: true}, nil
	}
	return projectedHoldingBridge(new(big.Rat), fxImpact, partial)
}

// A trade's authoritative price is the ratio of recorded gross to quantity.
// Keep the ratio intact when a final sale also prices other lots or transfers.
type holdingMark struct {
	price   decimal.Decimal
	trade   *domain.TradeDetail
	fxQuote *domain.FXQuote
}

func (m holdingMark) value(quantity decimal.Decimal, fx *domain.FXQuote, native, base domain.CurrencyCode, valuation domain.Valuation) (*big.Rat, bool, error) {
	if m.trade == nil {
		return convertForAnalysis(quantity.Mul(m.price), native, base, fx, valuation)
	}
	if m.trade.Quantity.IsZero() {
		return nil, false, nil
	}
	gross := m.trade.Gross.Amount()
	units := m.trade.Quantity.Decimal()
	if quantity.Abs().Equal(units) {
		if quantity.IsNegative() {
			gross = gross.Neg()
		}
		return convertForAnalysis(gross, native, base, fx, valuation)
	}
	// Only this segment's share was exposed to its entry FX. Converting
	// the entire closing trade at that rate can overflow before allocation.
	share := rationalFromDecimal(gross.Mul(quantity))
	share.Quo(share, rationalFromDecimal(units))
	if share.Sign() == 0 || valuation == domain.ValuationNative || native == base {
		if err := domain.CheckExactMoneyRange(share); err != nil {
			return nil, false, err
		}
		return share, true, nil
	}
	if fx == nil {
		return nil, false, domain.CheckExactMoneyRange(share)
	}
	converted, err := domain.ConvertFXRationalExact(share, native, base, *fx)
	return converted, err == nil, err
}

func computeHoldingBridge(component domain.ComponentID, previous, current domain.DailyValuationSnapshotItem, previousCutoff, currentCutoff time.Time, effects []classifiedAnalysisEffect, input AnalysisInputs, query domain.AnalysisQuery, universe analysisUniverse) (holdingBridge, error) {
	if previous.NativeAmount == "" || current.NativeAmount == "" {
		return holdingBridge{partial: true}, nil
	}
	opening, err := decimal.NewFromString(previous.NativeAmount)
	if err != nil {
		return holdingBridge{}, err
	}
	closing, err := decimal.NewFromString(current.NativeAmount)
	if err != nil {
		return holdingBridge{}, err
	}
	// Empty holdings have no adopted quote. A held position at a confirmed
	// price of zero retains the snapshot's quote ID.
	if opening.IsZero() && closing.IsZero() && previous.QuoteID == nil && current.QuoteID == nil && len(effects) == 0 {
		return holdingBridge{}, nil
	}
	var openQuote, closeQuote *domain.InstrumentQuote
	q0, qc, closePrice := decimal.Zero, decimal.Zero, decimal.Zero
	if !opening.IsZero() || previous.QuoteID != nil {
		openQuote = universe.quoteForItem(previous, input.InstrumentQuotes, previousCutoff)
		if openQuote == nil || !opening.IsZero() && openQuote.UnitPrice.IsZero() {
			return holdingBridge{partial: true}, nil
		}
		if !openQuote.UnitPrice.IsZero() {
			q0 = opening.Div(openQuote.UnitPrice.Decimal())
		}
	}
	if !closing.IsZero() || current.QuoteID != nil {
		closeQuote = universe.quoteForItem(current, input.InstrumentQuotes, currentCutoff)
		if closeQuote == nil || !closing.IsZero() && closeQuote.UnitPrice.IsZero() {
			return holdingBridge{partial: true}, nil
		}
		closePrice = closeQuote.UnitPrice.Decimal()
		if !closePrice.IsZero() {
			qc = closing.Div(closePrice)
		}
	}
	openAtZero := openQuote != nil && openQuote.UnitPrice.IsZero()
	closeAtZero := closeQuote != nil && closeQuote.UnitPrice.IsZero()
	type segment struct {
		quantity decimal.Decimal
		holdingMark
	}
	segments := make([]segment, 0, 1+len(effects))
	seenTrades := make(map[domain.ActivityID]bool)
	var openFXQuote, closeFXQuote *domain.FXQuote
	openOK, closeOK := true, true
	if query.Valuation == domain.ValuationBase {
		if !q0.IsZero() || (openAtZero && !closeAtZero) {
			openFXQuote, openOK = universe.fxQuoteForItem(previous, input, previousCutoff)
		}
		if !qc.IsZero() {
			closeFXQuote, closeOK = universe.fxQuoteForItem(current, input, currentCutoff)
		}
	}
	// A zero-priced opening may transfer out at zero. Require its FX only
	// if the closing mark below produces a nonzero amount to convert.
	if (!openOK && !openAtZero) || !closeOK {
		return holdingBridge{partial: true}, nil
	}
	if !q0.IsZero() || openAtZero {
		segments = append(segments, segment{quantity: q0, holdingMark: holdingMark{price: openQuote.UnitPrice.Decimal(), fxQuote: openFXQuote}})
	}
	expected := q0
	transferredOut := decimal.Zero
	var transferClose *holdingMark
	for _, effect := range effects {
		if effect.activity.TradeDetail != nil && effect.activity.TradeDetail.HoldingID == *component.HoldingID {
			// A trade fee may be projected onto this holding as a return-only
			// effect in addition to the physical quantity leg. The trade path is
			// an activity-level fact and must be walked once, not once per effect.
			if seenTrades[effect.activity.ID] {
				continue
			}
			seenTrades[effect.activity.ID] = true
			quantity := effect.activity.TradeDetail.Quantity.Decimal()
			if effect.activity.TradeDetail.Side == domain.TradeSell {
				quantity = quantity.Neg()
			}
			var eventFXQuote *domain.FXQuote
			eventOK := true
			if query.Valuation == domain.ValuationBase {
				if effect.activity.TradeDetail.Gross.Currency() != input.Portfolio.Household.BaseCurrency {
					eventFXQuote = fxQuoteAt(input.FXQuotes, input.Portfolio.FXPreferences, input.Portfolio.Household.ID, effect.activity.TradeDetail.Gross.Currency(), input.Portfolio.Household.BaseCurrency, effect.activity.EffectiveAt)
					eventOK = eventFXQuote != nil
				}
			}
			if !eventOK {
				return holdingBridge{partial: true}, nil
			}
			segments = append(segments, segment{quantity: quantity, holdingMark: holdingMark{trade: effect.activity.TradeDetail, fxQuote: eventFXQuote}})
			expected = expected.Add(quantity)
		}
		if effect.activity.Kind == domain.ActivityPositionTransfer && effect.effect.Quantity != nil && effect.effect.HoldingID != nil && *effect.effect.HoldingID == *component.HoldingID {
			if effect.neutral && effect.effect.Classification == domain.ClassificationInternalTransfer {
				// Equal and opposite segments at one mark keep both sides balanced,
				// including zero closes after a purchase, onward transfer or sale.
				transferClose = effect.transferMark
				if transferClose == nil {
					return holdingBridge{partial: true}, nil
				}
				quantity := signedDirection(effect.effect.Direction, effect.effect.Quantity.Decimal())
				segments = append(segments, segment{quantity: quantity, holdingMark: *transferClose})
				expected = expected.Add(quantity)
				continue
			}
			// A priced adjustment establishes a new valuation segment just
			// like a trade. Keep its notional in Adjustment and attribute only
			// the movement after that entry to price/FX returns.
			if effect.effect.Classification == domain.ClassificationRemeasurement && effect.effect.CostUnitPrice != nil {
				quantity := effect.effect.Quantity.Decimal()
				if effect.effect.Direction == domain.EffectRemoved {
					quantity = quantity.Neg()
				}
				var eventFXQuote *domain.FXQuote
				if query.Valuation == domain.ValuationBase && component.Currency != input.Portfolio.Household.BaseCurrency {
					eventFXQuote = fxQuoteAt(input.FXQuotes, input.Portfolio.FXPreferences, input.Portfolio.Household.ID, component.Currency, input.Portfolio.Household.BaseCurrency, effect.activity.EffectiveAt)
					if eventFXQuote == nil {
						return holdingBridge{partial: true}, nil
					}
				}
				segments = append(segments, segment{quantity: quantity, holdingMark: holdingMark{price: effect.effect.CostUnitPrice.Decimal(), fxQuote: eventFXQuote}})
			}
			if effect.effect.Direction == domain.EffectAdded {
				expected = expected.Add(effect.effect.Quantity.Decimal())
			} else if effect.effect.Classification == domain.ClassificationInternalTransfer || (effect.effect.CostUnitPrice == nil && effect.bucket != nil && *effect.bucket == domain.BucketAdjustment && effect.amountKnown) {
				expected = expected.Sub(effect.effect.Quantity.Decimal())
				transferredOut = transferredOut.Add(effect.effect.Quantity.Decimal())
			} else {
				expected = expected.Sub(effect.effect.Quantity.Decimal())
			}
		}
	}
	// Snapshots retain the exact amount and adopted price, not the unit count.
	// At a zero price, solve the quantity from the other endpoint and the
	// signed ledger movements. Never substitute the present-day position.
	switch {
	case openAtZero && !closeAtZero:
		q0 = qc.Sub(expected)
		if !q0.IsPositive() {
			return holdingBridge{partial: true}, nil
		}
		segments[0].quantity = q0
		expected = qc
	case closeAtZero:
		if !openAtZero && !expected.IsPositive() {
			return holdingBridge{partial: true}, nil
		}
		// With two zero marks, only priced movements contribute to return.
		qc = expected
	}
	quantityMismatch := expected.Sub(qc).Abs().GreaterThan(decimal.NewFromFloat(1e-8))
	// Unpriced position adjustments carry only quantity evidence. Treat the
	// adjustment as a corporate-action restatement only when the native
	// notional proves that quantity and price moved inversely.  Otherwise the
	// unexplained amount remains a visible residual instead of fabricating a
	// zero-valued acquisition or price change.
	if openQuote != nil && closeQuote != nil && corporateActionRestatement(component, effects, q0, qc, openQuote.UnitPrice.Decimal(), closePrice) && len(segments) == 1 {
		ratio := qc.Div(q0)
		segments[0].quantity = qc
		segments[0].price = openQuote.UnitPrice.Decimal().Div(ratio)
	}
	if transferredOut.Sign() > 0 && len(segments) == 1 {
		segments[0].quantity = segments[0].quantity.Sub(transferredOut)
		if segments[0].quantity.IsNegative() {
			return holdingBridge{partial: true}, nil
		}
	}
	// For a reconciled zero close, the sale and entry segments offset in
	// quantity. Their combined return comes from the recorded transaction
	// prices and event FX; there is no remaining notional to mark at the close.
	// Use the last recorded segment as the reference for splitting price and FX.
	closeMark := holdingMark{price: closePrice, fxQuote: closeFXQuote}
	if closing.IsZero() && !closeAtZero {
		net := decimal.Zero
		for _, item := range segments {
			net = net.Add(item.quantity)
		}
		if quantityMismatch || net.Abs().GreaterThan(decimal.NewFromFloat(1e-8)) {
			return holdingBridge{partial: true}, nil
		}
		if transferClose != nil {
			// The receiver can sell out while other units remain in the
			// household. Use their close for the same price/FX split as
			// selling those units directly from the source.
			closeMark = *transferClose
		} else if len(segments) > 0 {
			closeMark = segments[len(segments)-1].holdingMark
		}
	}
	price, fx := new(big.Rat), new(big.Rat)
	base := input.Portfolio.Household.BaseCurrency
	for _, item := range segments {
		atEntry, available, conversionErr := item.value(item.quantity, item.fxQuote, component.Currency, base, query.Valuation)
		if conversionErr != nil {
			return holdingBridge{}, conversionErr
		}
		if !available {
			return holdingBridge{partial: true}, nil
		}
		closingAtSegment, available, conversionErr := closeMark.value(item.quantity, item.fxQuote, component.Currency, base, query.Valuation)
		if conversionErr != nil {
			return holdingBridge{}, conversionErr
		}
		if !available {
			return holdingBridge{partial: true}, nil
		}
		price.Add(price, new(big.Rat).Sub(closingAtSegment, atEntry))
		if query.Valuation == domain.ValuationBase {
			closingAtClose, closeAvailable, conversionErr := closeMark.value(item.quantity, closeMark.fxQuote, component.Currency, base, query.Valuation)
			if conversionErr != nil {
				return holdingBridge{}, conversionErr
			}
			if !closeAvailable {
				return holdingBridge{partial: true}, nil
			}
			fx.Add(fx, new(big.Rat).Sub(closingAtClose, closingAtSegment))
		}
	}
	return projectedHoldingBridge(price, fx, quantityMismatch)
}

func corporateActionRestatement(component domain.ComponentID, effects []classifiedAnalysisEffect, openingQuantity, closingQuantity, openingPrice, closingPrice decimal.Decimal) bool {
	if openingQuantity.IsZero() || closingQuantity.IsZero() || openingPrice.IsZero() || closingPrice.IsZero() || openingQuantity.Equal(closingQuantity) {
		return false
	}
	quantityDelta := decimal.Zero
	seen := false
	for _, effect := range effects {
		if effect.activity.TradeDetail != nil || effect.activity.Kind != domain.ActivityPositionTransfer || effect.effect.HoldingID == nil || *effect.effect.HoldingID != *component.HoldingID || effect.effect.Classification != domain.ClassificationRemeasurement || effect.effect.CostUnitPrice != nil || effect.effect.Quantity == nil {
			continue
		}
		seen = true
		quantity := effect.effect.Quantity.Decimal()
		if effect.effect.Direction == domain.EffectRemoved {
			quantity = quantity.Neg()
		}
		quantityDelta = quantityDelta.Add(quantity)
	}
	if !seen || !quantityDelta.Equal(closingQuantity.Sub(openingQuantity)) {
		return false
	}
	// The two notional values must agree to the same tolerance used for
	// holding quantities.  This accepts decimal quote precision without
	// mistaking a manual value change for a split.
	openingNotional := openingQuantity.Mul(openingPrice)
	closingNotional := closingQuantity.Mul(closingPrice)
	tolerance := decimal.NewFromFloat(1e-8).Mul(decimal.Max(openingNotional.Abs(), closingNotional.Abs()).Add(decimal.NewFromInt(1)))
	return openingNotional.Sub(closingNotional).Abs().LessThanOrEqual(tolerance)
}

func inferredQuantity(item domain.DailyValuationSnapshotItem, quote *domain.InstrumentQuote) (decimal.Decimal, error) {
	if item.NativeAmount == "0" {
		return decimal.Zero, nil
	}
	if quote == nil || quote.UnitPrice.IsZero() {
		return decimal.Zero, fmt.Errorf("holding quote is unavailable")
	}
	value, err := decimal.NewFromString(item.NativeAmount)
	if err != nil {
		return decimal.Zero, err
	}
	return value.Div(quote.UnitPrice.Decimal()), nil
}

func analysisDisplayLevel(item domain.DailyValuationSnapshotItem, present bool, account domain.Account, input AnalysisInputs, query domain.AnalysisQuery, e snapshotDisplayEvidence, date string) (domain.ValuationAmount, *decimal.Decimal, error) {
	// Unquoted complete balances have no date-dependent market quality. Reuse
	// their immutable projection within this capture instead of parsing, rounding
	// and allocating the same value for every component/day. Quoted and
	// provisional values retain the normal selected-evidence path.
	cacheable := present && item.AccountID != "" && item.Complete && item.QuoteID == nil && item.FXQuoteID == nil && e.balances != nil
	var key balanceDisplayKey
	if cacheable {
		amount := snapshotItemBaseAmountString(item)
		if query.Valuation == domain.ValuationNative {
			amount = item.NativeAmount
		}
		cacheable = amount != ""
		key = balanceDisplayKey{currency: valueCurrency(item, query.Valuation, input.Portfolio.Household.BaseCurrency), amount: amount, liability: account.IsLiability()}
		if cached, ok := e.balances[key]; ok {
			exact := cached.exact
			return cached.view, &exact, nil
		}
	}
	e.marketDate = date
	c, missing, uncertain := snapshotDisplayItem(item, e)
	if !present || item.AccountID == "" {
		c.Available = false
		c.BaseAmountExact = ""
		missing = []domain.MissingInputView{{Kind: domain.MissingAccountValue}}
	}
	currency := valueCurrency(item, query.Valuation, input.Portfolio.Household.BaseCurrency)
	if query.Valuation == domain.ValuationNative {
		c.BaseAmountExact = item.NativeAmount
		c.Available = present && item.AccountID != "" && item.NativeAmount != ""
		c.FXEvidence = nil
		filtered := []domain.MissingInputView{}
		for _, m := range missing {
			if m.Kind != domain.MissingFXRate {
				filtered = append(filtered, m)
			}
		}
		missing = filtered
	}
	if c.BaseAmountExact != "" && account.IsLiability() {
		value, err := decimal.NewFromString(c.BaseAmountExact)
		if err != nil {
			return domain.ValuationAmount{}, nil, err
		}
		c.BaseAmountExact = account.ProjectBalance(value).Net.String()
	}
	a := displayAccumulator{ledgerLocation: e.ledgerLocation, uncertain: uncertain}
	if err := a.add(c, missing, date, false); err != nil {
		return domain.ValuationAmount{}, nil, err
	}
	value, err := a.amount(currency, true)
	if err != nil {
		return value, nil, err
	}
	if value.KnownSubtotal == nil {
		return value, nil, nil
	}
	exact := a.sum
	if cacheable {
		e.balances[key] = balanceDisplayValue{view: value, exact: exact}
	}
	return value, &exact, nil
}
