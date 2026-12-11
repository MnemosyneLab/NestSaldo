package application

import (
	"context"
	"fmt"
	"sort"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

// AnalysisAvailability is shared by the analysis projections. Available is
// deliberately separate from Status: a partial result contains usable
// values, but the caller must not mistake it for a complete period.
type AnalysisAvailability struct {
	Available       bool
	Status          domain.Completeness
	MissingReason   string
	ValuationForced *string
}

type AssetChangeRow struct {
	Key    string
	Label  string
	Bucket domain.AttributionBucket
	Amount *domain.SignedMoney
}

type AssetChangeGroup struct {
	Key    string
	Label  string
	Amount *domain.SignedMoney
	Rows   []AssetChangeRow
}

type AssetChangeSummary struct {
	ChangeRate              *decimal.Decimal
	ChangeRateMissingReason string
	BeginningValue          *domain.SignedMoney
	EndingValue             *domain.SignedMoney
	Change                  *domain.SignedMoney
}

type AssetChangeResult struct {
	AnalysisAvailability
	Summary            AssetChangeSummary
	Waterfall          []AssetChangeRow
	Groups             []AssetChangeGroup
	ResidualIssueCount int
}

type AnalysisDimensionAmount struct {
	Key          string
	Label        string
	AccountID    string
	InstrumentID string
	Amount       *domain.SignedMoney
}

type AssetDriverDetailResult struct {
	AnalysisAvailability
	DriverKey       string
	ByInstrument    []AnalysisDimensionAmount
	ByAccount       []AnalysisDimensionAmount
	ResidualDetails []AssetResidualDetail
}

// AssetResidualDetail keeps the component/day identity of an unexplained
// difference. Residuals are not an aggregate-only driver: the user needs to
// know which valued component and closed day requires attention.
type AssetResidualDetail struct {
	Date         domain.LocalDate
	ComponentKey string
	AccountID    string
	HoldingID    string
	InstrumentID string
	Amount       *domain.SignedMoney
}

type AssetTrendGranularity string

const (
	TrendDay   AssetTrendGranularity = "day"
	TrendWeek  AssetTrendGranularity = "week"
	TrendMonth AssetTrendGranularity = "month"
)

type AssetTrendMetric string

const (
	TrendNetWorth           AssetTrendMetric = "net_worth"
	TrendAssets             AssetTrendMetric = "assets"
	TrendLiabilities        AssetTrendMetric = "liabilities"
	TrendIncome             AssetTrendMetric = "income"
	TrendSpending           AssetTrendMetric = "spending"
	TrendFees               AssetTrendMetric = "fees"
	TrendDividendInterest   AssetTrendMetric = "dividend_interest"
	TrendExternalFlow       AssetTrendMetric = "external_flow"
	TrendPriceChange        AssetTrendMetric = "price_change"
	TrendFXImpact           AssetTrendMetric = "fx_impact"
	TrendFXConversionSpread AssetTrendMetric = "fx_conversion_spread"
	TrendInvestmentReturn   AssetTrendMetric = "investment_return"
	TrendReturnRate         AssetTrendMetric = "return_rate"
	TrendNetChange          AssetTrendMetric = "net_change"
	TrendResidual           AssetTrendMetric = "residual"
)

type AssetTrendPoint struct {
	DisplayValuation *domain.ValuationAmount
	Period           string
	Value            *domain.SignedMoney
	Rate             *decimal.Decimal
	Coverage         domain.RateCoverage
	AnalysisAvailability
}

type AssetTrendResult struct {
	ValueChange *AssetChangeSummary
	AnalysisAvailability
	ReturnDayCoverage
	Points   []AssetTrendPoint
	Summary  *domain.SignedMoney
	Rate     *decimal.Decimal
	Coverage domain.RateCoverage
}

type AnalysisCategoryType string

const (
	CategoryIncome           AnalysisCategoryType = "income"
	CategorySpending         AnalysisCategoryType = "spending"
	CategoryFees             AnalysisCategoryType = "fees"
	CategoryDividendInterest AnalysisCategoryType = "dividend_interest"
	CategoryInvestmentReturn AnalysisCategoryType = "investment_return"
)

type CategoryRow struct {
	Key          string
	Label        string
	AccountID    string
	InstrumentID string
	AssetClass   string
	Amount       *domain.SignedMoney
}

type CategoriesResult struct {
	AnalysisAvailability
	Total *domain.SignedMoney
	Rows  []CategoryRow
}

type CategoryChild struct {
	Key          string
	Label        string
	AccountID    string
	InstrumentID string
	Amount       *domain.SignedMoney
}

type CategoryActivityRef struct {
	Date         domain.LocalDate
	ActivityID   string
	AccountID    string
	HoldingID    string
	InstrumentID string
	Amount       *domain.SignedMoney
}

type CategoryDetailResult struct {
	AnalysisAvailability
	Children     []CategoryChild
	ActivityRefs []CategoryActivityRef
}

func (s *Service) AssetChange(ctx context.Context, query domain.AnalysisQuery) (AssetChangeResult, error) {
	result, forced, err := s.analyzeAssetProjection(ctx, query)
	if err != nil {
		return AssetChangeResult{}, err
	}
	return foldAssetChange(result, forced), nil
}

func (s *Service) AssetDriverDetail(ctx context.Context, query domain.AnalysisQuery, driverKey string) (AssetDriverDetailResult, error) {
	if !isAssetBucket(domain.AttributionBucket(strings.TrimSpace(driverKey))) {
		return AssetDriverDetailResult{}, &domain.Error{Code: domain.ErrValidation, Field: "driverKey", Message: "asset driver is invalid"}
	}
	result, forced, err := s.analyzeAssetProjection(ctx, query)
	if err != nil {
		return AssetDriverDetailResult{}, err
	}
	return foldAssetDriverDetail(result, forced, driverKey), nil
}

func (s *Service) AssetTrend(ctx context.Context, query domain.AnalysisQuery, granularity AssetTrendGranularity, metric AssetTrendMetric) (AssetTrendResult, error) {
	if err := validateAssetTrendOptions(granularity, metric); err != nil {
		return AssetTrendResult{}, err
	}
	result, forced, err := s.analyzeAssetProjection(ctx, query)
	if err != nil {
		return AssetTrendResult{}, err
	}
	return foldAssetTrend(result, forced, granularity, metric)
}

func (s *Service) Categories(ctx context.Context, query domain.AnalysisQuery, categoryType AnalysisCategoryType) (CategoriesResult, error) {
	if err := validateCategoryType(categoryType); err != nil {
		return CategoriesResult{}, &domain.Error{Code: domain.ErrValidation, Field: "categoryType", Message: "analysis category is invalid"}
	}
	result, forced, err := s.analyzeAssetProjection(ctx, query)
	if err != nil {
		return CategoriesResult{}, err
	}
	return foldCategories(result, forced, categoryType), nil
}

func (s *Service) CategoryDetail(ctx context.Context, query domain.AnalysisQuery, categoryType AnalysisCategoryType, rowKey string) (CategoryDetailResult, error) {
	if err := validateCategoryType(categoryType); err != nil {
		return CategoryDetailResult{}, &domain.Error{Code: domain.ErrValidation, Field: "categoryType", Message: "analysis category is invalid"}
	}
	result, forced, err := s.analyzeAssetProjection(ctx, query)
	if err != nil {
		return CategoryDetailResult{}, err
	}
	return foldCategoryDetail(result, forced, categoryType, rowKey), nil
}

func (s *Service) analyzeAssetProjection(ctx context.Context, query domain.AnalysisQuery) (domain.PeriodAnalysisResult, string, error) {
	if s == nil {
		return domain.PeriodAnalysisResult{}, "", &domain.Error{Code: domain.ErrUnavailable, Message: "application service is not configured"}
	}
	return s.analysisService().ComputeWithValuationFallback(ctx, query)
}

func (s *Service) analyzeReturnProjection(ctx context.Context, query domain.AnalysisQuery) (domain.PeriodAnalysisResult, string, error) {
	if s == nil {
		return domain.PeriodAnalysisResult{}, "", &domain.Error{Code: domain.ErrUnavailable, Message: "application service is not configured"}
	}
	return s.analysisService().ComputeWithInvestmentValuationFallback(ctx, query)
}

func availability(result domain.PeriodAnalysisResult, forced string) AnalysisAvailability {
	hasUsableDay := false
	hasIncompleteDay := false
	for _, day := range result.Days {
		switch day.Status {
		case domain.CompletenessOK:
			hasUsableDay = true
		case domain.CompletenessPartial:
			hasUsableDay = true
			hasIncompleteDay = true
		case domain.CompletenessUnavailable:
			hasIncompleteDay = true
		}
	}
	status := domain.CompletenessUnavailable
	missingReason := "no usable asset days are available for this period"
	if hasUsableDay {
		status = domain.CompletenessOK
		missingReason = ""
		if hasIncompleteDay {
			status = domain.CompletenessPartial
			missingReason = "one or more asset days are incomplete"
			if specific := fundingGapReasonFromDays(result.Days); specific != "" {
				missingReason = specific
			}
		}
	}
	return AnalysisAvailability{Available: hasUsableDay, Status: status, MissingReason: missingReason, ValuationForced: forcedPointer(forced)}
}

func forcedPointer(forced string) *string {
	if forced == "" {
		return nil
	}
	value := forced
	return &value
}

func foldAssetChange(result domain.PeriodAnalysisResult, forced string) AssetChangeResult {
	return foldAssetChangeWithValuations(result, forced, true)
}

func foldAssetChangeWithValuations(result domain.PeriodAnalysisResult, forced string, useDisplayValuations bool) AssetChangeResult {
	asset, _ := foldAssetChangeAndWaterfall(result, forced, useDisplayValuations)
	return asset
}

func foldAssetChangeAndWaterfall(result domain.PeriodAnalysisResult, forced string, useDisplayValuations bool) (AssetChangeResult, map[domain.AttributionBucket]decimal.Decimal) {
	status := availability(result, forced)
	waterfall, currency := aggregateAssetWaterfall(result)

	summary := assetLevelSummaryWithValuations(result, TrendNetWorth, currency, useDisplayValuations)

	// SignedMoney is the four-decimal public contract. Round each driver only
	// after the exact period aggregation, then distribute a rounding remainder
	// deterministically when the exact total rounds to the same summary change.
	// A genuine exact-total mismatch is deliberately left visible so this is
	// not an epsilon that can hide attribution defects.
	waterfall = reconcileAssetWaterfall(waterfall, summary.Change)
	rows := make([]AssetChangeRow, 0, len(waterfall))
	for _, bucket := range orderedBuckets() {
		amount, ok := waterfall[bucket]
		if !ok || amount.IsZero() {
			continue
		}
		rows = append(rows, AssetChangeRow{Key: string(bucket), Label: assetBucketLabel(bucket), Bucket: bucket, Amount: signedPointer(amount, currency)})
	}
	groups := foldAssetGroups(waterfall, currency)
	return AssetChangeResult{AnalysisAvailability: status, Summary: summary, Waterfall: rows, Groups: groups, ResidualIssueCount: countResidualIssues(result)}, waterfall
}

func aggregateAssetWaterfall(result domain.PeriodAnalysisResult) (map[domain.AttributionBucket]decimal.Decimal, domain.CurrencyCode) {
	waterfall := make(map[domain.AttributionBucket]decimal.Decimal)
	var currency domain.CurrencyCode
	for _, day := range result.Days {
		if day.BeginningValue.Currency() != "" {
			currency = day.BeginningValue.Currency()
		}
		if len(day.AssetBucketExact) > 0 {
			for bucket, amount := range day.AssetBucketExact {
				waterfall[bucket] = waterfall[bucket].Add(amount)
			}
		}
		for bucket, amount := range day.AssetBuckets {
			if len(day.AssetBucketExact) == 0 {
				waterfall[bucket] = waterfall[bucket].Add(amount.Amount())
			}
			if currency == "" {
				currency = amount.Currency()
			}
		}
	}
	return waterfall, currency
}

func countResidualIssues(result domain.PeriodAnalysisResult) int {
	count := 0
	for _, day := range result.Days {
		amount, _, ok := assetBucketAmount(day, domain.BucketResidual)
		if !ok || amount.IsZero() {
			continue
		}
		count++
	}
	return count
}

const assetProjectionPrecision = 4

func reconcileAssetWaterfall(waterfall map[domain.AttributionBucket]decimal.Decimal, change *domain.SignedMoney) map[domain.AttributionBucket]decimal.Decimal {
	rounded := make(map[domain.AttributionBucket]decimal.Decimal, len(waterfall))
	exactTotal := decimal.Zero
	roundedTotal := decimal.Zero
	for bucket, amount := range waterfall {
		exactTotal = exactTotal.Add(amount)
		value := amount.RoundBank(assetProjectionPrecision)
		if !value.IsZero() {
			rounded[bucket] = value
		}
		roundedTotal = roundedTotal.Add(value)
	}
	if change == nil {
		return rounded
	}
	target := change.Amount().RoundBank(assetProjectionPrecision)
	if !exactTotal.RoundBank(assetProjectionPrecision).Equal(target) {
		return rounded
	}
	remainder := target.Sub(roundedTotal)
	if remainder.IsZero() {
		return rounded
	}
	bucket, ok := largestAssetBucket(waterfall)
	if !ok {
		return rounded
	}
	value := rounded[bucket].Add(remainder).RoundBank(assetProjectionPrecision)
	if value.IsZero() {
		delete(rounded, bucket)
	} else {
		rounded[bucket] = value
	}
	return rounded
}

func largestAssetBucket(values map[domain.AttributionBucket]decimal.Decimal) (domain.AttributionBucket, bool) {
	var selected domain.AttributionBucket
	best := decimal.Zero
	found := false
	for _, bucket := range orderedBuckets() {
		value, ok := values[bucket]
		if !ok || value.IsZero() {
			continue
		}
		if !found || value.Abs().GreaterThan(best) {
			selected, best, found = bucket, value.Abs(), true
		}
	}
	return selected, found
}

func assetBucketAmount(day domain.ComponentDay, bucket domain.AttributionBucket) (decimal.Decimal, domain.CurrencyCode, bool) {
	if len(day.AssetBucketExact) > 0 {
		amount, ok := day.AssetBucketExact[bucket]
		if !ok || amount.IsZero() {
			return decimal.Zero, "", false
		}
		currency := day.EndingValue.Currency()
		if currency == "" {
			currency = day.BeginningValue.Currency()
		}
		if currency == "" {
			currency = day.Component.Currency
		}
		return amount, currency, currency != ""
	}
	value, ok := day.AssetBuckets[bucket]
	if !ok || value.IsZero() {
		return decimal.Zero, "", false
	}
	return value.Amount(), value.Currency(), value.Currency() != ""
}

func foldAssetGroups(waterfall map[domain.AttributionBucket]decimal.Decimal, currency domain.CurrencyCode) []AssetChangeGroup {
	type groupDef struct {
		key     string
		label   string
		buckets []domain.AttributionBucket
	}
	defs := []groupDef{
		{key: "cash", label: "Cash flows", buckets: []domain.AttributionBucket{domain.BucketExternalFlow, domain.BucketIncome, domain.BucketSpending}},
		{key: "market", label: "Market & investment", buckets: []domain.AttributionBucket{domain.BucketDividendInterest, domain.BucketPriceChange, domain.BucketFXImpact, domain.BucketFXConversionSpread, domain.BucketFee}},
		{key: "other", label: "Other", buckets: []domain.AttributionBucket{domain.BucketLiabilityImpact, domain.BucketAdjustment, domain.BucketResidual}},
	}
	groups := make([]AssetChangeGroup, 0, len(defs))
	for _, def := range defs {
		amount := decimal.Zero
		rows := make([]AssetChangeRow, 0, len(def.buckets))
		for _, bucket := range def.buckets {
			value := waterfall[bucket]
			amount = amount.Add(value)
			if value.IsZero() {
				continue
			}
			rows = append(rows, AssetChangeRow{Key: string(bucket), Label: assetBucketLabel(bucket), Bucket: bucket, Amount: signedPointer(value, currency)})
		}
		if len(rows) == 0 {
			continue
		}
		groups = append(groups, AssetChangeGroup{Key: def.key, Label: def.label, Amount: signedPointer(amount, currency), Rows: rows})
	}
	return groups
}

func foldAssetDriverDetail(result domain.PeriodAnalysisResult, forced, driverKey string) AssetDriverDetailResult {
	bucket := domain.AttributionBucket(strings.TrimSpace(driverKey))
	waterfall, currency := aggregateAssetWaterfall(result)
	summary := assetLevelSummary(result, TrendNetWorth, currency)
	target := reconcileAssetWaterfall(waterfall, summary.Change)[bucket]
	return foldAssetDriverWithTarget(result, availability(result, forced), bucket, target)
}

func foldAssetDriverWithTarget(result domain.PeriodAnalysisResult, status AnalysisAvailability, bucket domain.AttributionBucket, target decimal.Decimal) AssetDriverDetailResult {
	byInstrument := make(map[string]decimal.Decimal)
	byAccount := make(map[string]decimal.Decimal)
	residualDetails := make([]AssetResidualDetail, 0)
	var currency domain.CurrencyCode
	for _, day := range result.Days {
		amount, amountCurrency, ok := assetBucketAmount(day, bucket)
		if !ok {
			continue
		}
		currency = amountCurrency
		component := day.Component
		if bucket == domain.BucketResidual {
			residualDetails = append(residualDetails, assetComponentDayDetail(day, signedPointer(amount, amountCurrency)))
		}
		accountKey := component.AccountID.String()
		byAccount[accountKey] = byAccount[accountKey].Add(amount)

		instrumentKey := analysisInstrumentGroupKey(component)
		byInstrument[instrumentKey] = byInstrument[instrumentKey].Add(amount)
	}
	byAccount = reconcileDimensionAmounts(byAccount, target)
	byInstrument = reconcileDimensionAmounts(byInstrument, target)
	instrumentRows := make(map[string]AnalysisDimensionAmount, len(byInstrument))
	for key, amount := range byInstrument {
		instrumentID := key
		if key == "cash" || strings.HasPrefix(key, "cash:") {
			instrumentID = ""
		}
		instrumentRows[key] = AnalysisDimensionAmount{Key: key, Label: key, InstrumentID: instrumentID, Amount: signedPointer(amount, currency)}
	}
	accountRows := make(map[string]AnalysisDimensionAmount, len(byAccount))
	for key, amount := range byAccount {
		accountRows[key] = AnalysisDimensionAmount{Key: key, Label: key, AccountID: key, Amount: signedPointer(amount, currency)}
	}
	sortAssetComponentDays(residualDetails)
	return AssetDriverDetailResult{AnalysisAvailability: status, DriverKey: string(bucket), ByInstrument: sortedDimensionAmounts(instrumentRows), ByAccount: sortedDimensionAmounts(accountRows), ResidualDetails: residualDetails}
}

func assetComponentDayDetail(day domain.ComponentDay, amount *domain.SignedMoney) AssetResidualDetail {
	component := day.Component
	detail := AssetResidualDetail{Date: day.Date, ComponentKey: component.Key(), AccountID: component.AccountID.String(), Amount: amount}
	if component.HoldingID != nil {
		detail.HoldingID = component.HoldingID.String()
	}
	if component.InstrumentID != nil {
		detail.InstrumentID = component.InstrumentID.String()
	}
	return detail
}

func sortAssetComponentDays(details []AssetResidualDetail) {
	sort.Slice(details, func(i, j int) bool {
		if details[i].Date != details[j].Date {
			return details[i].Date < details[j].Date
		}
		return details[i].ComponentKey < details[j].ComponentKey
	})
}

func reconcileDimensionAmounts(values map[string]decimal.Decimal, target decimal.Decimal) map[string]decimal.Decimal {
	rounded := make(map[string]decimal.Decimal, len(values))
	total := decimal.Zero
	for key, amount := range values {
		value := amount.RoundBank(assetProjectionPrecision)
		if !value.IsZero() {
			rounded[key] = value
		}
		total = total.Add(value)
	}
	remainder := target.Sub(total)
	if remainder.IsZero() || len(values) == 0 {
		return rounded
	}
	selected := ""
	best := decimal.Zero
	keys := make([]string, 0, len(values))
	for key := range values {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	for _, key := range keys {
		amount := values[key]
		if amount.IsZero() || selected != "" && !amount.Abs().GreaterThan(best) {
			continue
		}
		selected, best = key, amount.Abs()
	}
	if selected == "" {
		return rounded
	}
	value := rounded[selected].Add(remainder).RoundBank(assetProjectionPrecision)
	if value.IsZero() {
		delete(rounded, selected)
	} else {
		rounded[selected] = value
	}
	return rounded
}

func validateAssetTrendOptions(granularity AssetTrendGranularity, metric AssetTrendMetric) error {
	if granularity != TrendDay && granularity != TrendWeek && granularity != TrendMonth {
		return &domain.Error{Code: domain.ErrValidation, Field: "granularity", Message: "asset trend granularity is invalid"}
	}
	if !validTrendMetric(metric) {
		return &domain.Error{Code: domain.ErrValidation, Field: "metric", Message: "asset trend metric is invalid"}
	}
	return nil
}

func foldAssetTrend(result domain.PeriodAnalysisResult, forced string, granularity AssetTrendGranularity, metric AssetTrendMetric) (AssetTrendResult, error) {
	if err := validateAssetTrendOptions(granularity, metric); err != nil {
		return AssetTrendResult{}, err
	}
	if isTrendLevel(metric) {
		for _, day := range result.Days {
			if day.DisplayEnding != nil {
				return foldDisplayAssetLevels(result, forced, granularity, metric)
			}
		}
	}
	if metric == TrendReturnRate {
		return foldAssetTrendRates(result, forced, granularity)
	}
	type trendBucket struct {
		amount        decimal.Decimal
		currency      domain.CurrencyCode
		status        domain.Completeness
		hasValue      bool
		levelByDate   map[string]decimal.Decimal
		levelCurrency domain.CurrencyCode
	}
	periods := map[string]*trendBucket{}
	periodFor := newAssetTrendPeriodResolver(result.AnalysisDayTimezone, granularity)
	for _, day := range result.Days {
		period, err := periodFor(day.Date)
		if err != nil {
			return AssetTrendResult{}, err
		}
		bucket := periods[period]
		if bucket == nil {
			bucket = &trendBucket{status: day.Status, levelByDate: make(map[string]decimal.Decimal)}
			periods[period] = bucket
		} else {
			bucket.status = mergeCompleteness(bucket.status, day.Status)
		}
		if day.Status == domain.CompletenessUnavailable {
			continue
		}
		var amount decimal.Decimal
		var valueCurrency domain.CurrencyCode
		var ok bool
		if isTrendLevel(metric) {
			value, valueOK := trendDayValue(day, metric)
			if valueOK {
				amount, valueCurrency, ok = value.Amount(), value.Currency(), true
			}
		} else {
			amount, valueCurrency, ok = trendDayAmount(day, metric)
		}
		if !ok {
			if day.BeginningValue.Currency() == "" {
				continue
			}
			amount = decimal.Zero
			valueCurrency = day.BeginningValue.Currency()
		}
		if bucket.currency == "" {
			bucket.currency = valueCurrency
		}
		if isTrendLevel(metric) {
			// A level is a point-in-time total. First sum all components for
			// each local day, then select that period's last day. This avoids
			// both averaging levels and overwriting one component with another.
			date := string(day.Date)
			bucket.levelByDate[date] = bucket.levelByDate[date].Add(amount)
			bucket.levelCurrency = valueCurrency
		} else {
			// Keep the exact amount through the whole period. Rounding each
			// daily value here can erase several small non-zero days.
			bucket.amount = bucket.amount.Add(amount)
			bucket.hasValue = true
		}
	}
	keys := make([]string, 0, len(periods))
	for key := range periods {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	points := make([]AssetTrendPoint, 0, len(keys))
	var summary *domain.SignedMoney
	var flowSummary decimal.Decimal
	var flowCurrency domain.CurrencyCode
	hasFlowSummary := false
	for _, key := range keys {
		bucket := periods[key]
		if isTrendLevel(metric) {
			lastDate := ""
			for date := range bucket.levelByDate {
				if lastDate == "" || date > lastDate {
					lastDate = date
				}
			}
			if lastDate != "" {
				bucket.amount = bucket.levelByDate[lastDate]
				bucket.currency = bucket.levelCurrency
				bucket.hasValue = true
			}
		}
		point := AssetTrendPoint{Period: key, AnalysisAvailability: AnalysisAvailability{Available: bucket.status != domain.CompletenessUnavailable, Status: bucket.status, ValuationForced: forcedPointer(forced)}}
		if bucket.status == domain.CompletenessPartial {
			point.MissingReason = "one or more analysis days are incomplete"
		} else if bucket.status == domain.CompletenessUnavailable {
			point.MissingReason = "no complete analysis inputs are available for this period"
		}
		if bucket.hasValue {
			point.Value = signedPointer(bucket.amount, bucket.currency)
			if isTrendLevel(metric) {
				summary = point.Value
			} else {
				flowSummary = flowSummary.Add(bucket.amount)
				flowCurrency = bucket.currency
				hasFlowSummary = true
			}
		}
		points = append(points, point)
	}
	if !isTrendLevel(metric) && hasFlowSummary {
		summary = signedPointer(flowSummary, flowCurrency)
	}
	status := availability(result, forced)
	view := AssetTrendResult{AnalysisAvailability: status, Points: points, Summary: summary, Coverage: result.Coverage}
	if isTrendLevel(metric) {
		currency := domain.CurrencyCode("")
		if summary != nil {
			currency = summary.Currency()
		}
		change := assetLevelSummary(result, metric, currency)
		view.ValueChange = &change
	}
	return view, nil
}

func foldAssetTrendRates(result domain.PeriodAnalysisResult, forced string, granularity AssetTrendGranularity) (AssetTrendResult, error) {
	type rateBucket struct {
		factor    decimal.Decimal
		ratedDays int
		totalDays int
		status    domain.Completeness
	}
	periods := map[string]*rateBucket{}
	for _, daily := range result.DailyReturns {
		period, err := assetTrendPeriod(daily.Date, result.AnalysisDayTimezone, granularity)
		if err != nil {
			return AssetTrendResult{}, err
		}
		bucket := periods[period]
		if bucket == nil {
			bucket = &rateBucket{factor: decimal.NewFromInt(1), status: daily.Status}
			periods[period] = bucket
		} else {
			bucket.status = mergeCompleteness(bucket.status, daily.Status)
		}
		bucket.totalDays++
		if daily.Rate != nil && daily.Status == domain.CompletenessOK {
			bucket.factor = bucket.factor.Mul(decimal.NewFromInt(1).Add(*daily.Rate))
			bucket.ratedDays++
		}
	}
	keys := make([]string, 0, len(periods))
	for key := range periods {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	points := make([]AssetTrendPoint, 0, len(keys))
	for _, key := range keys {
		bucket := periods[key]
		if bucket.ratedDays < bucket.totalDays && bucket.status == domain.CompletenessOK {
			bucket.status = domain.CompletenessPartial
		}
		point := AssetTrendPoint{Period: key, Coverage: domain.RateCoverage{RatedDays: bucket.ratedDays, TotalDays: bucket.totalDays}, AnalysisAvailability: AnalysisAvailability{Available: bucket.status != domain.CompletenessUnavailable, Status: bucket.status, ValuationForced: forcedPointer(forced)}}
		if bucket.ratedDays > 0 && bucket.ratedDays*2 >= bucket.totalDays {
			rate := bucket.factor.Sub(decimal.NewFromInt(1))
			point.Rate = &rate
		}
		if bucket.status == domain.CompletenessPartial {
			point.MissingReason = "rate coverage is partial"
		} else if bucket.status == domain.CompletenessUnavailable {
			point.MissingReason = "no complete analysis inputs are available for this period"
		}
		points = append(points, point)
	}
	return AssetTrendResult{AnalysisAvailability: availability(result, forced), Points: points, Rate: result.ReturnRate, Coverage: result.Coverage, ReturnDayCoverage: returnDayCoverage(result.DailyReturns)}, nil
}

func foldCategories(result domain.PeriodAnalysisResult, forced string, categoryType AnalysisCategoryType) CategoriesResult {
	bucketSet := categoryBuckets(categoryType)
	type categoryAccumulator struct {
		row      CategoryRow
		amount   decimal.Decimal
		currency domain.CurrencyCode
	}
	rows := make(map[string]categoryAccumulator)
	var total decimal.Decimal
	var currency domain.CurrencyCode
	useReturnEffects := categoryType == CategoryDividendInterest && hasReturnComponent(result, domain.ReturnDividendInterest)
	for _, day := range result.Days {
		if useReturnEffects {
			for _, attributed := range day.AttributedEffects {
				if attributed.ReturnComponent == nil || *attributed.ReturnComponent != domain.ReturnDividendInterest {
					continue
				}
				amount := attributed.Amount.Amount()
				currency = attributed.Amount.Currency()
				total = total.Add(amount)
				rowKey, row := categoryRowForEffect(day.Component, categoryType, attributed)
				row.Key, row.Label = rowKey, rowKey
				accumulator := rows[rowKey]
				accumulator.row = row
				accumulator.amount = accumulator.amount.Add(amount)
				accumulator.currency = currency
				rows[rowKey] = accumulator
			}
			continue
		}
		amount := decimal.Zero
		for bucket := range bucketSet {
			value, valueCurrency, ok := assetBucketAmount(day, bucket)
			if !ok {
				continue
			}
			amount = amount.Add(value)
			currency = valueCurrency
		}
		if amount.IsZero() {
			continue
		}
		total = total.Add(amount)
		rowKey, row := categoryRowFor(day.Component, categoryType)
		row.Key, row.Label = rowKey, rowKey
		accumulator := rows[rowKey]
		accumulator.row = row
		accumulator.amount = accumulator.amount.Add(amount)
		accumulator.currency = currency
		rows[rowKey] = accumulator
	}
	resultRows := make([]CategoryRow, 0, len(rows))
	for _, accumulator := range rows {
		row := accumulator.row
		row.Amount = signedPointer(accumulator.amount, accumulator.currency)
		resultRows = append(resultRows, row)
	}
	sort.SliceStable(resultRows, func(i, j int) bool { return signedAmountGreater(resultRows[i].Amount, resultRows[j].Amount) })
	return CategoriesResult{AnalysisAvailability: availability(result, forced), Total: signedPointerIf(total, currency), Rows: resultRows}
}

func foldCategoryDetail(result domain.PeriodAnalysisResult, forced string, categoryType AnalysisCategoryType, rowKey string) CategoryDetailResult {
	bucketSet := categoryBuckets(categoryType)
	children := make(map[string]decimal.Decimal)
	refs := make([]CategoryActivityRef, 0)
	var currency domain.CurrencyCode
	useReturnEffects := categoryType == CategoryDividendInterest && hasReturnComponent(result, domain.ReturnDividendInterest)
	for _, day := range result.Days {
		if useReturnEffects {
			for _, attributed := range day.AttributedEffects {
				if attributed.ReturnComponent == nil || *attributed.ReturnComponent != domain.ReturnDividendInterest {
					continue
				}
				key, _ := categoryRowForEffect(day.Component, categoryType, attributed)
				if key != rowKey {
					continue
				}
				currency = attributed.Amount.Currency()
				children[day.Component.Key()] = children[day.Component.Key()].Add(attributed.Amount.Amount())
				refs = append(refs, categoryActivityRef(day, attributed))
			}
			continue
		}
		key, _ := categoryRowFor(day.Component, categoryType)
		if key != rowKey {
			continue
		}
		for bucket := range bucketSet {
			amount, amountCurrency, ok := assetBucketAmount(day, bucket)
			if !ok {
				continue
			}
			currency = amountCurrency
			children[day.Component.Key()] = children[day.Component.Key()].Add(amount)
		}
		for _, attributed := range day.AttributedEffects {
			if attributed.AssetBucket == nil || !bucketSet[*attributed.AssetBucket] {
				continue
			}
			refs = append(refs, categoryActivityRef(day, attributed))
		}
	}
	childRows := make([]CategoryChild, 0, len(children))
	for key, amount := range children {
		accountID, instrumentID := categoryChildDimensions(result, key)
		childRows = append(childRows, CategoryChild{Key: key, Label: key, AccountID: accountID, InstrumentID: instrumentID, Amount: signedPointer(amount, currency)})
	}
	sort.SliceStable(childRows, func(i, j int) bool { return signedAmountGreater(childRows[i].Amount, childRows[j].Amount) })
	sort.Slice(refs, func(i, j int) bool {
		if refs[i].Date != refs[j].Date {
			return refs[i].Date < refs[j].Date
		}
		return refs[i].ActivityID < refs[j].ActivityID
	})
	return CategoryDetailResult{AnalysisAvailability: availability(result, forced), Children: childRows, ActivityRefs: refs}
}

func categoryChildDimensions(result domain.PeriodAnalysisResult, key string) (string, string) {
	for _, day := range result.Days {
		if day.Component.Key() != key {
			continue
		}
		accountID := day.Component.AccountID.String()
		instrumentID := ""
		if day.Component.InstrumentID != nil {
			instrumentID = day.Component.InstrumentID.String()
		}
		return accountID, instrumentID
	}
	return "", ""
}

func hasReturnComponent(result domain.PeriodAnalysisResult, wanted domain.ReturnComponent) bool {
	for _, day := range result.Days {
		for _, attributed := range day.AttributedEffects {
			if attributed.ReturnComponent != nil && *attributed.ReturnComponent == wanted {
				return true
			}
		}
	}
	return false
}

func categoryRowForEffect(component domain.ComponentID, categoryType AnalysisCategoryType, attributed domain.AttributedEffect) (string, CategoryRow) {
	if categoryType == CategoryDividendInterest && attributed.RelatedInstrumentID != nil {
		key := attributed.RelatedInstrumentID.String()
		return key, CategoryRow{InstrumentID: key, AssetClass: component.AssetClass}
	}
	return categoryRowFor(component, categoryType)
}

func categoryActivityRef(day domain.ComponentDay, attributed domain.AttributedEffect) CategoryActivityRef {
	ref := CategoryActivityRef{Date: day.Date, ActivityID: attributed.SourceEffect.ActivityID.String(), AccountID: day.Component.AccountID.String(), Amount: &attributed.Amount}
	if attributed.RelatedHoldingID != nil {
		ref.HoldingID = attributed.RelatedHoldingID.String()
	} else if day.Component.HoldingID != nil {
		ref.HoldingID = day.Component.HoldingID.String()
	}
	if attributed.RelatedInstrumentID != nil {
		ref.InstrumentID = attributed.RelatedInstrumentID.String()
	} else if day.Component.InstrumentID != nil {
		ref.InstrumentID = day.Component.InstrumentID.String()
	}
	return ref
}

func trendDayValue(day domain.ComponentDay, metric AssetTrendMetric) (domain.SignedMoney, bool) {
	if isTrendLevel(metric) {
		value := day.EndingValue.Amount()
		currency := day.EndingValue.Currency()
		if day.EndingValue.Currency() == "" {
			value = day.BeginningValue.Amount()
			for _, bucket := range day.AssetBuckets {
				value = value.Add(bucket.Amount())
			}
			currency = day.BeginningValue.Currency()
		}
		if metric == TrendAssets || metric == TrendLiabilities {
			if metric == TrendAssets && value.IsNegative() {
				return domain.SignedMoney{}, false
			}
			if metric == TrendLiabilities {
				if !value.IsNegative() {
					return domain.SignedMoney{}, false
				}
				value = value.Neg()
			}
		}
		signed, err := domain.NewSignedMoney(value, currency)
		if err != nil {
			return domain.SignedMoney{}, false
		}
		return signed, true
	}
	amount, currency, ok := trendDayAmount(day, metric)
	if !ok {
		return domain.SignedMoney{}, false
	}
	value, err := domain.NewSignedMoney(amount, currency)
	if err != nil {
		return domain.SignedMoney{}, false
	}
	return value, true
}

func trendDayAmount(day domain.ComponentDay, metric AssetTrendMetric) (decimal.Decimal, domain.CurrencyCode, bool) {
	if metric == TrendInvestmentReturn {
		return sumDayBucketAmounts(day, map[domain.AttributionBucket]bool{domain.BucketPriceChange: true, domain.BucketFXImpact: true, domain.BucketFXConversionSpread: true, domain.BucketDividendInterest: true})
	}
	if metric == TrendNetChange {
		return sumDayBucketAmounts(day, allAssetBuckets())
	}
	bucket, ok := trendMetricBucket(metric)
	if !ok {
		return decimal.Zero, "", false
	}
	return assetBucketAmount(day, bucket)
}

func sumDayBucketAmounts(day domain.ComponentDay, wanted map[domain.AttributionBucket]bool) (decimal.Decimal, domain.CurrencyCode, bool) {
	amount := decimal.Zero
	var currency domain.CurrencyCode
	found := false
	for bucket := range wanted {
		value, valueCurrency, ok := assetBucketAmount(day, bucket)
		if !ok {
			continue
		}
		if !wanted[bucket] {
			continue
		}
		amount = amount.Add(value)
		currency = valueCurrency
		found = true
	}
	return amount, currency, found
}

// newAssetTrendPeriodResolver owns only scalar period keys for one projection.
// Resolve lazily to preserve the daily bypass and unused-timezone error behavior.
func newAssetTrendPeriodResolver(timezone string, granularity AssetTrendGranularity) func(domain.LocalDate) (string, error) {
	var location *time.Location
	var periods map[domain.LocalDate]string
	return func(date domain.LocalDate) (string, error) {
		if granularity == TrendDay {
			return string(date), nil
		}
		if period, ok := periods[date]; ok {
			return period, nil
		}
		if location == nil {
			var err error
			location, err = time.LoadLocation(timezone)
			if err != nil {
				return "", err
			}
		}
		period, err := assetTrendPeriodInLocation(date, location, granularity)
		if err != nil {
			return "", err
		}
		if periods == nil {
			periods = make(map[domain.LocalDate]string)
		}
		periods[date] = period
		return period, nil
	}
}

func assetTrendPeriod(date domain.LocalDate, timezone string, granularity AssetTrendGranularity) (string, error) {
	if granularity == TrendDay {
		return string(date), nil
	}
	location, err := time.LoadLocation(timezone)
	if err != nil {
		return "", err
	}
	return assetTrendPeriodInLocation(date, location, granularity)
}

func assetTrendPeriodInLocation(date domain.LocalDate, location *time.Location, granularity AssetTrendGranularity) (string, error) {
	parsed, err := time.ParseInLocation("2006-01-02", string(date), location)
	if err != nil {
		return "", err
	}
	if granularity == TrendMonth {
		return parsed.Format("2006-01"), nil
	}
	shift := (int(parsed.Weekday()) + 6) % 7
	monday := parsed.AddDate(0, 0, -shift)
	return monday.Format("2006-01-02"), nil
}

func isTrendLevel(metric AssetTrendMetric) bool {
	return metric == TrendNetWorth || metric == TrendAssets || metric == TrendLiabilities
}

func validTrendMetric(metric AssetTrendMetric) bool {
	if isTrendLevel(metric) || metric == TrendInvestmentReturn || metric == TrendReturnRate || metric == TrendNetChange {
		return true
	}
	_, ok := trendMetricBucket(metric)
	return ok
}

func trendMetricBucket(metric AssetTrendMetric) (domain.AttributionBucket, bool) {
	switch metric {
	case TrendIncome:
		return domain.BucketIncome, true
	case TrendSpending:
		return domain.BucketSpending, true
	case TrendFees:
		return domain.BucketFee, true
	case TrendDividendInterest:
		return domain.BucketDividendInterest, true
	case TrendExternalFlow:
		return domain.BucketExternalFlow, true
	case TrendPriceChange:
		return domain.BucketPriceChange, true
	case TrendFXImpact:
		return domain.BucketFXImpact, true
	case TrendFXConversionSpread:
		return domain.BucketFXConversionSpread, true
	case TrendResidual:
		return domain.BucketResidual, true
	default:
		return "", false
	}
}

func categoryBuckets(categoryType AnalysisCategoryType) map[domain.AttributionBucket]bool {
	switch categoryType {
	case CategoryIncome:
		return map[domain.AttributionBucket]bool{domain.BucketIncome: true}
	case CategorySpending:
		return map[domain.AttributionBucket]bool{domain.BucketSpending: true}
	case CategoryFees:
		return map[domain.AttributionBucket]bool{domain.BucketFee: true}
	case CategoryDividendInterest:
		return map[domain.AttributionBucket]bool{domain.BucketDividendInterest: true}
	case CategoryInvestmentReturn:
		return map[domain.AttributionBucket]bool{domain.BucketPriceChange: true, domain.BucketFXImpact: true, domain.BucketFXConversionSpread: true}
	default:
		return map[domain.AttributionBucket]bool{}
	}
}

func categoryRowFor(component domain.ComponentID, categoryType AnalysisCategoryType) (string, CategoryRow) {
	row := CategoryRow{}
	if categoryType == CategoryIncome || categoryType == CategorySpending || categoryType == CategoryFees {
		key := component.AccountID.String()
		row.AccountID = key
		return key, row
	}
	if component.InstrumentID != nil {
		key := component.InstrumentID.String()
		row.InstrumentID = key
		row.AssetClass = component.AssetClass
		return key, row
	}
	key := component.AssetClass
	if key == "" {
		key = domain.BucketCash
	}
	row.AssetClass = key
	return key, row
}

func mergeCompleteness(left, right domain.Completeness) domain.Completeness {
	if left == domain.CompletenessUnavailable && right == domain.CompletenessUnavailable {
		return domain.CompletenessUnavailable
	}
	if left == domain.CompletenessPartial || right == domain.CompletenessPartial || left == domain.CompletenessUnavailable || right == domain.CompletenessUnavailable {
		return domain.CompletenessPartial
	}
	return domain.CompletenessOK
}

func allAssetBuckets() map[domain.AttributionBucket]bool {
	result := make(map[domain.AttributionBucket]bool)
	for _, bucket := range orderedBuckets() {
		result[bucket] = true
	}
	return result
}

func orderedBuckets() []domain.AttributionBucket {
	return []domain.AttributionBucket{domain.BucketExternalFlow, domain.BucketIncome, domain.BucketSpending, domain.BucketDividendInterest, domain.BucketPriceChange, domain.BucketFXImpact, domain.BucketFXConversionSpread, domain.BucketFee, domain.BucketLiabilityImpact, domain.BucketAdjustment, domain.BucketResidual}
}

func isAssetBucket(bucket domain.AttributionBucket) bool {
	for _, candidate := range orderedBuckets() {
		if candidate == bucket {
			return true
		}
	}
	return false
}

func assetBucketLabel(bucket domain.AttributionBucket) string {
	labels := map[domain.AttributionBucket]string{
		domain.BucketExternalFlow: "External flows", domain.BucketIncome: "Income", domain.BucketSpending: "Spending", domain.BucketDividendInterest: "Dividend & interest", domain.BucketPriceChange: "Price change", domain.BucketFXImpact: "Holding-period FX change", domain.BucketFXConversionSpread: "FX conversion spread", domain.BucketFee: "Fees", domain.BucketLiabilityImpact: "Liability impact", domain.BucketAdjustment: "Adjustments", domain.BucketResidual: "Unexplained difference",
	}
	if label, ok := labels[bucket]; ok {
		return label
	}
	return string(bucket)
}

func sortedDimensionAmounts(values map[string]AnalysisDimensionAmount) []AnalysisDimensionAmount {
	result := make([]AnalysisDimensionAmount, 0, len(values))
	for _, value := range values {
		result = append(result, value)
	}
	sort.Slice(result, func(i, j int) bool { return result[i].Key < result[j].Key })
	return result
}

func signedPointer(value decimal.Decimal, currency domain.CurrencyCode) *domain.SignedMoney {
	if currency == "" {
		return nil
	}
	signed, err := domain.NewSignedMoney(value, currency)
	if err != nil {
		return nil
	}
	return &signed
}

func signedPointerIf(value decimal.Decimal, currency domain.CurrencyCode) *domain.SignedMoney {
	if value.IsZero() && currency == "" {
		return nil
	}
	return signedPointer(value, currency)
}

func validateCategoryType(categoryType AnalysisCategoryType) error {
	if len(categoryBuckets(categoryType)) == 0 {
		return fmt.Errorf("unsupported analysis category: %s", categoryType)
	}
	return nil
}

// assetLevelSummary compares actual period boundaries, never the first and last
// sampled chart points. Deposits/withdrawals are included; this is not a return.
func assetLevelSummary(result domain.PeriodAnalysisResult, metric AssetTrendMetric, currency domain.CurrencyCode) AssetChangeSummary {
	return assetLevelSummaryWithValuations(result, metric, currency, true)
}

func assetLevelSummaryWithValuations(result domain.PeriodAnalysisResult, metric AssetTrendMetric, currency domain.CurrencyCode, useDisplayValuations bool) AssetChangeSummary {
	beginning, openingCurrency := assetLevelBoundary(result, metric, result.Query.From, true, useDisplayValuations)
	ending, closingCurrency := assetLevelBoundary(result, metric, result.Query.To, false, useDisplayValuations)
	if currency == "" {
		currency = openingCurrency
		if currency == "" {
			currency = closingCurrency
		}
	}
	beginningOK, endingOK := openingCurrency != "", closingCurrency != ""
	summary := AssetChangeSummary{}
	if beginningOK {
		summary.BeginningValue = signedPointer(beginning, currency)
	}
	if endingOK {
		summary.EndingValue = signedPointer(ending, currency)
	}
	if beginningOK && endingOK {
		summary.Change = signedPointer(ending.Sub(beginning), currency)
	}
	switch {
	case availability(result, "").Status != domain.CompletenessOK:
		summary.ChangeRateMissingReason = "incomplete"
	case !beginningOK || !endingOK || summary.BeginningValue == nil || summary.EndingValue == nil:
		summary.ChangeRateMissingReason = "missing_boundary"
	case !beginning.IsPositive():
		summary.ChangeRateMissingReason = "nonpositive_beginning"
	default:
		rate := ending.Sub(beginning).Div(beginning).Round(12)
		summary.ChangeRate = &rate
	}
	return summary
}

// Include priced components independently of the completeness of attribution.
// Historical Overview likewise includes carried valuations in its known subtotal.
func assetLevelBoundary(result domain.PeriodAnalysisResult, metric AssetTrendMetric, date domain.LocalDate, opening, useDisplayValuations bool) (decimal.Decimal, domain.CurrencyCode) {
	total := decimal.Zero
	var currency domain.CurrencyCode
	for _, day := range result.Days {
		if day.Date != date {
			continue
		}
		display, exact := day.DisplayEnding, day.DisplayEndingExact
		if opening {
			display, exact = day.DisplayBeginning, day.DisplayBeginningExact
		}
		var value decimal.Decimal
		var unit domain.CurrencyCode
		liability := day.DisplayLiability
		if opening && day.DisplayBeginningRole != "" {
			liability = day.DisplayBeginningRole.IsLiability()
		}
		if useDisplayValuations && display != nil {
			if display.KnownSubtotal == nil {
				continue
			}
			unit = display.KnownSubtotal.Currency
			if exact != nil {
				value = *exact
			} else {
				var err error
				value, err = decimal.NewFromString(display.KnownSubtotal.Amount)
				if err != nil {
					continue
				}
			}
		} else {
			// The attribution precision proof and manually constructed results
			// use the component values rounded at the financial boundary.
			if day.Status == domain.CompletenessUnavailable {
				continue
			}
			money := day.BeginningValue
			if !opening {
				money, _ = trendDayValue(day, TrendNetWorth)
			}
			value, unit = money.Amount(), money.Currency()
			liability = value.IsNegative()
		}
		if unit == "" {
			continue
		}
		currency = unit
		switch {
		case metric == TrendNetWorth || metric == TrendAssets && !liability:
			total = total.Add(value)
		case metric == TrendLiabilities && liability:
			total = total.Sub(value)
		}
	}
	return total, currency
}

// Levels use the actual final requested day of each bucket. Missing final
// endpoints never cause a search inward for a more convenient complete date.
func foldDisplayAssetLevels(result domain.PeriodAnalysisResult, forced string, granularity AssetTrendGranularity, metric AssetTrendMetric) (AssetTrendResult, error) {
	type level struct {
		a        displayAccumulator
		currency domain.CurrencyCode
	}
	dates := map[string]*level{}
	lastByPeriod := map[string]string{}
	periodFor := newAssetTrendPeriodResolver(result.AnalysisDayTimezone, granularity)
	for _, day := range result.Days {
		date := string(day.Date)
		period, err := periodFor(day.Date)
		if err != nil {
			return AssetTrendResult{}, err
		}
		if date > lastByPeriod[period] {
			lastByPeriod[period] = date
		}
		l := dates[date]
		if l == nil {
			l = &level{}
			dates[date] = l
		}
		if metric == TrendAssets && day.DisplayLiability || metric == TrendLiabilities && !day.DisplayLiability {
			continue
		}
		v := day.DisplayEnding
		if v == nil {
			l.a.omitUnknown()
			continue
		}
		l.currency = v.Currency
		q := v.Quality
		l.a.quality.IncludedCount += q.IncludedCount
		l.a.quality.ValuedCount += q.ValuedCount
		l.a.quality.UnpricedCount += q.UnpricedCount
		l.a.quality.ProvisionalCount += q.ProvisionalCount
		l.a.quality.CarriedCount += q.CarriedCount
		l.a.quality.StaleCount += q.StaleCount
		for _, r := range q.Reasons {
			l.a.reason(r)
		}
		if q.OldestMarketDate != nil && (l.a.quality.OldestMarketDate == nil || *q.OldestMarketDate < *l.a.quality.OldestMarketDate) {
			l.a.quality.OldestMarketDate = q.OldestMarketDate
		}
		if q.NewestMarketDate != nil && (l.a.quality.NewestMarketDate == nil || *q.NewestMarketDate > *l.a.quality.NewestMarketDate) {
			l.a.quality.NewestMarketDate = q.NewestMarketDate
		}
		l.a.uncertain = l.a.uncertain || (q.Availability != domain.ValuationFull && q.UnpricedCount == 0)
		if v.KnownSubtotal != nil {
			var value decimal.Decimal
			if day.DisplayEndingExact != nil {
				value = *day.DisplayEndingExact
			} else {
				// Compatibility for manually constructed kernel results; production leaves
				// retain their exact source decimal separately from the rounded view.
				var err error
				value, err = decimal.NewFromString(v.KnownSubtotal.Amount)
				if err != nil {
					return AssetTrendResult{}, err
				}
			}
			if metric == TrendLiabilities {
				value = value.Neg()
			}
			l.a.sum = l.a.sum.Add(value)
			l.currency = v.KnownSubtotal.Currency
		}
	}
	periods := make([]string, 0, len(lastByPeriod))
	for p := range lastByPeriod {
		periods = append(periods, p)
	}
	sort.Strings(periods)
	view := AssetTrendResult{AnalysisAvailability: AnalysisAvailability{ValuationForced: forcedPointer(forced)},
		Coverage: result.Coverage, Points: make([]AssetTrendPoint, 0, len(periods))}
	allVerified := len(periods) > 0
	for _, p := range periods {
		l := dates[lastByPeriod[p]]
		if l.currency == "" {
			for _, d := range result.Days {
				if d.DisplayEnding != nil && d.DisplayEnding.KnownSubtotal != nil {
					l.currency = d.DisplayEnding.KnownSubtotal.Currency
					break
				}
			}
		}
		v, err := l.a.amount(l.currency, true)
		if err != nil {
			return view, err
		}
		point := AssetTrendPoint{Period: p, DisplayValuation: &v, AnalysisAvailability: AnalysisAvailability{Available: v.KnownSubtotal != nil, Status: domain.CompletenessPartial, ValuationForced: forcedPointer(forced)}}
		switch {
		case !point.Available:
			point.Status = domain.CompletenessUnavailable
			point.MissingReason = "no valuation is available for this period"
		case v.Total != nil && v.Quality.Coverage == domain.CoverageVerified:
			point.Status = domain.CompletenessOK
			point.Value = signedPointer(l.a.sum, l.currency)
		case v.Total != nil:
			point.MissingReason = "valuation awaiting confirmation"
		default:
			point.MissingReason = "one or more valuation inputs are missing"
		}
		allVerified = allVerified && point.Status == domain.CompletenessOK
		view.Available = view.Available || point.Available
		view.Points = append(view.Points, point)
		view.Summary = point.Value
	}
	switch {
	case allVerified:
		view.Status = domain.CompletenessOK
	case view.Available:
		view.Status = domain.CompletenessPartial
		view.MissingReason = "one or more closing valuations are incomplete or awaiting confirmation"
	default:
		view.Status = domain.CompletenessUnavailable
		view.MissingReason = "no closing valuations are available"
	}
	currency := domain.CurrencyCode("")
	if view.Summary != nil {
		currency = view.Summary.Currency()
	}
	change := assetLevelSummary(result, metric, currency)
	view.ValueChange = &change
	return view, nil
}
