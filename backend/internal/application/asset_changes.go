package application

import (
	"context"
	"sort"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

type AssetChangesPreset struct {
	Key  string `json:"key"`
	From string `json:"from"`
	To   string `json:"to"`
}

type AssetChangesCalendar struct {
	Timezone       string               `json:"timezone"`
	OriginDate     string               `json:"originDate"`
	Today          string               `json:"today"`
	LastClosedDate string               `json:"lastClosedDate"`
	DefaultFrom    string               `json:"defaultFrom,omitempty"`
	DefaultTo      string               `json:"defaultTo,omitempty"`
	MaxDays        int                  `json:"maxDays"`
	Presets        []AssetChangesPreset `json:"presets"`
}

type AssetChangesOpening struct {
	From         string `json:"from"`
	To           string `json:"to"`
	OpeningDate  string `json:"openingDate,omitempty"`
	OpeningBasis string `json:"openingBasis"`
}

type NativeAssetChangeResult struct {
	AssetChangeResult
	AssetChangesOpening
	SummaryCoverage     AssetChangeSummaryCoverage
	AttributedTotal     *domain.SignedMoney
	AttributionGap      *domain.SignedMoney
	WaterfallReconciles bool
}

type AssetChangeSummaryCoverage struct {
	BeginningValue domain.Completeness `json:"beginningValue"`
	EndingValue    domain.Completeness `json:"endingValue"`
	Change         domain.Completeness `json:"change"`
}

func (s *Service) AssetChangesCalendar(ctx context.Context) (AssetChangesCalendar, error) {
	origin, err := s.HistoryOrigin(ctx)
	if err != nil {
		return AssetChangesCalendar{}, err
	}
	if origin == nil {
		return AssetChangesCalendar{}, missingHistoryOrigin()
	}
	calendar, err := assetChangesCalendar(*origin, s.clock())
	if err != nil || calendar.DefaultTo == "" {
		return calendar, err
	}
	// Prefer a validated closed-day valuation when one is available. Keep the
	// full closed-day bounds for explicit ranges and calendar navigation.
	latest, err := s.repository.LatestCompleteValuationDate(ctx, origin.HouseholdID,
		calendar.OriginDate, calendar.LastClosedDate, snapshotContentHashVersion+":")
	if err != nil || latest == "" || latest == calendar.DefaultTo {
		return calendar, err
	}
	location, err := time.LoadLocation(origin.Timezone)
	if err != nil {
		return AssetChangesCalendar{}, err
	}
	err = setAssetChangesDefaultRange(&calendar, latest, location)
	return calendar, err
}

func assetChangesCalendar(origin domain.HistoryOrigin, now time.Time) (AssetChangesCalendar, error) {
	location, err := time.LoadLocation(origin.Timezone)
	if err != nil {
		return AssetChangesCalendar{}, &domain.Error{Code: domain.ErrHistoryTimezoneRequired, Message: "invalid history timezone"}
	}
	closed, err := wealthHistoryCalendarInLocation(origin, now, location)
	if err != nil {
		return AssetChangesCalendar{}, err
	}
	calendar := AssetChangesCalendar{Timezone: closed.Timezone, OriginDate: closed.OriginDate, Today: closed.Today,
		LastClosedDate: closed.LastClosedDate, MaxDays: maxAnalysisRangeDays, Presets: []AssetChangesPreset{}}
	if calendar.OriginDate > calendar.LastClosedDate {
		return calendar, nil
	}
	first, err := time.Parse(time.DateOnly, calendar.OriginDate)
	if err != nil {
		return AssetChangesCalendar{}, err
	}
	last, err := time.Parse(time.DateOnly, calendar.LastClosedDate)
	if err != nil {
		return AssetChangesCalendar{}, err
	}
	if err := setAssetChangesDefaultRange(&calendar, calendar.LastClosedDate, location); err != nil {
		return AssetChangesCalendar{}, err
	}
	for _, preset := range []struct {
		key  string
		from time.Time
	}{
		{"1d", last}, {"1w", last.AddDate(0, 0, -6)},
		{"1m", shiftCivilMonthsClamped(last, -1).AddDate(0, 0, 1)},
		{"3m", shiftCivilMonthsClamped(last, -3).AddDate(0, 0, 1)},
		{"6m", shiftCivilMonthsClamped(last, -6).AddDate(0, 0, 1)},
		{"1y", shiftCivilMonthsClamped(last, -12).AddDate(0, 0, 1)},
		{"all", first},
	} {
		from, err := assetChangesRangeStart(preset.from, first, location)
		if err != nil {
			return AssetChangesCalendar{}, err
		}
		label := from.Format(time.DateOnly)
		if _, _, _, err := analysisDateRange(label, calendar.LastClosedDate); err == nil {
			calendar.Presets = append(calendar.Presets, AssetChangesPreset{Key: preset.key, From: label, To: calendar.LastClosedDate})
		}
	}
	return calendar, nil
}

func setAssetChangesDefaultRange(calendar *AssetChangesCalendar, end string, location *time.Location) error {
	first, err := time.Parse(time.DateOnly, calendar.OriginDate)
	if err != nil {
		return err
	}
	last, err := time.Parse(time.DateOnly, end)
	if err != nil {
		return err
	}
	const defaultDays = 30
	from, err := assetChangesRangeStart(last.AddDate(0, 0, 1-defaultDays), first, location)
	if err != nil {
		return err
	}
	calendar.DefaultFrom, calendar.DefaultTo = from.Format(time.DateOnly), end
	return nil
}

func assetChangesRangeStart(from, origin time.Time, location *time.Location) (time.Time, error) {
	if from.Before(origin) {
		from = origin
	}
	return validWealthHistoryDate(from, location, 1)
}

func shiftCivilMonthsClamped(day time.Time, amount int) time.Time {
	month := time.Date(day.Year(), day.Month()+time.Month(amount), 1, 0, 0, 0, 0, time.UTC)
	lastDay := month.AddDate(0, 1, -1).Day()
	return month.AddDate(0, 0, min(day.Day(), lastDay)-1)
}

// NativeAssetChange shares the period engine and waterfall with the existing
// desktop projection. Analysis may fill the local derived daily-snapshot cache.
// It never fetches provider data or changes ledger facts.
func (s *Service) NativeAssetChange(ctx context.Context, query domain.AnalysisQuery) (NativeAssetChangeResult, error) {
	period, forced, err := s.analyzeAssetProjection(ctx, query)
	if err != nil {
		return NativeAssetChangeResult{}, err
	}
	origin, err := s.HistoryOrigin(ctx)
	if err != nil {
		return NativeAssetChangeResult{}, err
	}
	if origin == nil {
		return NativeAssetChangeResult{}, missingHistoryOrigin()
	}
	opening, err := assetChangesOpening(*origin, query)
	if err != nil {
		return NativeAssetChangeResult{}, err
	}
	result := NativeAssetChangeResult{AssetChangeResult: foldAssetChange(period, forced), AssetChangesOpening: opening}
	result.SummaryCoverage = qualifyNativeAssetSummary(period, &result.Summary)
	result.AttributedTotal, result.AttributionGap, result.WaterfallReconciles =
		assetWaterfallTotals(result.AssetChangeResult, result.SummaryCoverage.Change == domain.CompletenessOK)
	return result, nil
}

// A partial endpoint retains its valued subtotal. A partial change compares
// only components valued at both endpoints, so a missing leg can't look like
// a new asset or a loss. The period's attribution coverage is independent.
func qualifyNativeAssetSummary(period domain.PeriodAnalysisResult, summary *AssetChangeSummary) AssetChangeSummaryCoverage {
	opening := make(map[string]decimal.Decimal)
	openVerified, closeVerified := true, true
	var comparableCurrency domain.CurrencyCode
	var comparableChange decimal.Decimal
	for _, day := range period.Days {
		if day.Date == period.Query.From {
			openVerified = openVerified && verifiedAssetBoundary(day.DisplayBeginning)
			if day.DisplayBeginningExact != nil {
				opening[day.Component.Key()] = *day.DisplayBeginningExact
			}
		}
		if day.Date == period.Query.To {
			closeVerified = closeVerified && verifiedAssetBoundary(day.DisplayEnding)
			if start, ok := opening[day.Component.Key()]; ok && day.DisplayEndingExact != nil && day.DisplayEnding != nil {
				comparableChange = comparableChange.Add(day.DisplayEndingExact.Sub(start))
				comparableCurrency = day.DisplayEnding.Currency
			}
		}
	}
	coverage := AssetChangeSummaryCoverage{
		BeginningValue: assetBoundaryCoverage(summary.BeginningValue, openVerified),
		EndingValue:    assetBoundaryCoverage(summary.EndingValue, closeVerified),
	}
	if coverage.BeginningValue != domain.CompletenessOK || coverage.EndingValue != domain.CompletenessOK {
		summary.Change = signedPointer(comparableChange, comparableCurrency)
		if summary.ChangeRate != nil {
			summary.ChangeRate, summary.ChangeRateMissingReason = nil, "incomplete"
		}
	}
	coverage.Change = assetBoundaryCoverage(summary.Change, openVerified && closeVerified)
	return coverage
}

func verifiedAssetBoundary(value *domain.ValuationAmount) bool {
	return value != nil && value.Total != nil && value.Quality.Coverage == domain.CoverageVerified
}

func assetBoundaryCoverage(amount *domain.SignedMoney, verified bool) domain.Completeness {
	if amount == nil {
		return domain.CompletenessUnavailable
	}
	if !verified {
		return domain.CompletenessPartial
	}
	return domain.CompletenessOK
}

// Compare the exact public signed amounts shown in the waterfall with its
// period change. The explicit residual bucket stays inside the waterfall.
func assetWaterfallTotals(result AssetChangeResult, changeComplete bool) (attributed, gap *domain.SignedMoney, reconciled bool) {
	total := decimal.Zero
	var currency domain.CurrencyCode
	complete := changeComplete && result.Available && result.Status == domain.CompletenessOK
	for _, row := range result.Waterfall {
		if row.Amount == nil {
			complete = false
			continue
		}
		if currency != "" && row.Amount.Currency() != currency {
			return nil, nil, false
		}
		currency = row.Amount.Currency()
		total = total.Add(row.Amount.Amount())
	}
	change := result.Summary.Change
	// A fully valued change may have no attributed rows, for example when
	// the two legs of an internal cash transfer have different base values.
	// Its entire signed change then remains outside the waterfall.
	if currency == "" && complete && change != nil {
		currency = change.Currency()
	}
	if currency == "" {
		return nil, nil, false
	}
	attributed = signedPointer(total, currency)
	if !complete || change == nil || change.Currency() != currency {
		return attributed, nil, false
	}
	difference := change.Amount().Sub(total)
	return attributed, signedPointer(difference, currency), difference.IsZero()
}

func assetChangesOpening(origin domain.HistoryOrigin, query domain.AnalysisQuery) (AssetChangesOpening, error) {
	from, _, _, err := analysisDateRange(query.From, query.To)
	if err != nil {
		return AssetChangesOpening{}, err
	}
	location, err := time.LoadLocation(origin.Timezone)
	if err != nil {
		return AssetChangesOpening{}, &domain.Error{Code: domain.ErrHistoryTimezoneRequired, Message: "invalid history timezone"}
	}
	opening := AssetChangesOpening{From: query.From, To: query.To, OpeningBasis: "starting_point"}
	if origin.StartedAt.In(location).Format(time.DateOnly) == query.From {
		return opening, nil
	}
	day, err := analysisPreviousExistingCivilDateLabel(from, location)
	if err != nil {
		return AssetChangesOpening{}, err
	}
	opening.OpeningBasis, opening.OpeningDate = "closed_day", day.Format(time.DateOnly)
	return opening, nil
}

type AssetDriverEvidence struct {
	ActivityRefs  []CategoryActivityRef
	ComponentDays []AssetResidualDetail
}

func (s *Service) NativeAssetDriverDetail(ctx context.Context, query domain.AnalysisQuery, driverKey string) (AssetDriverDetailResult, AssetDriverEvidence, error) {
	driverKey = strings.TrimSpace(driverKey)
	bucket := domain.AttributionBucket(driverKey)
	if !isAssetBucket(bucket) {
		return AssetDriverDetailResult{}, AssetDriverEvidence{}, &domain.Error{Code: domain.ErrValidation, Field: "driverKey", Message: "asset driver is invalid"}
	}
	period, forced, err := s.analyzeAssetProjection(ctx, query)
	if err != nil {
		return AssetDriverDetailResult{}, AssetDriverEvidence{}, err
	}
	evidence := AssetDriverEvidence{ActivityRefs: []CategoryActivityRef{}, ComponentDays: []AssetResidualDetail{}}
	for _, day := range period.Days {
		if err := ctx.Err(); err != nil {
			return AssetDriverDetailResult{}, AssetDriverEvidence{}, err
		}
		if bucket != domain.BucketResidual {
			if amount, currency, ok := assetBucketAmount(day, bucket); ok && !amount.IsZero() {
				evidence.ComponentDays = append(evidence.ComponentDays, assetComponentDayDetail(day, signedPointer(amount, currency)))
			}
		}
		for _, effect := range day.AttributedEffects {
			if effect.AssetBucket != nil && *effect.AssetBucket == bucket && effect.SourceEffect.ActivityID != "" {
				evidence.ActivityRefs = append(evidence.ActivityRefs, categoryActivityRef(day, effect))
			}
		}
	}
	sortAssetComponentDays(evidence.ComponentDays)
	sort.SliceStable(evidence.ActivityRefs, func(i, j int) bool {
		left, right := evidence.ActivityRefs[i], evidence.ActivityRefs[j]
		if left.Date != right.Date {
			return left.Date < right.Date
		}
		return left.ActivityID < right.ActivityID
	})
	return foldAssetDriverDetail(period, forced, driverKey), evidence, nil
}
