package application

import (
	"cmp"
	"context"
	"slices"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

type AssetStructureResult struct {
	Currency     domain.CurrencyCode   `json:"currency"`
	Timezone     string                `json:"timezone"`
	OpeningBasis string                `json:"openingBasis"`
	Points       []AssetStructurePoint `json:"points"`
}

type AssetStructurePoint struct {
	Period        string                `json:"period"`
	Date          string                `json:"date"`
	BucketEnd     string                `json:"bucketEnd"`
	Quality       string                `json:"quality"`
	GapReason     string                `json:"gapReason,omitempty"`
	Positive      string                `json:"positive,omitempty"`
	Negative      string                `json:"negative,omitempty"`
	MissingDays   int                   `json:"missingDays"`
	BucketGaps    []string              `json:"bucketGaps,omitempty"`
	ContinuityRun int                   `json:"continuityRun"`
	Revision      int                   `json:"revision"`
	Assets        []AssetStructureValue `json:"assets"`
}

type AssetStructureValue struct {
	Key         string `json:"key"`
	Amount      string `json:"amount"`
	Percent     string `json:"percent"`
	Provisional bool   `json:"provisional"`
}

// AssetStructure batches the same historical snapshots used for Asset Changes,
// while requiring only the closing values relevant to allocation. Snapshot
// admission and the capture of metadata and quote evidence share the read gate.
func (s *Service) AssetStructure(ctx context.Context, query domain.AnalysisQuery, granularity AssetTrendGranularity) (AssetStructureResult, error) {
	if err := validateAssetTrendOptions(granularity, TrendAssets); err != nil {
		return AssetStructureResult{}, err
	}
	if err := query.Validate(); err != nil {
		return AssetStructureResult{}, err
	}
	query.Valuation = domain.ValuationBase
	var input AnalysisInputs
	var ownership structureOwnership
	var result AssetStructureResult
	err := s.WithRead(ctx, func(ctx context.Context) error {
		var err error
		input, err = s.analysisService().loadInputs(ctx, query)
		if err != nil {
			return err
		}
		if query.Filters.MemberID != nil {
			origin, err := s.repository.HistoryOriginData(ctx, input.Origin.ID)
			if err != nil {
				return err
			}
			states, err := s.repository.ListAccountStateObservations(ctx, input.Origin.HouseholdID)
			if err != nil {
				return err
			}
			ownership = captureStructureOwnership(origin, states)
		}
		return nil
	})
	if err == nil {
		result, err = projectAssetStructure(ctx, input, ownership, query, granularity)
	}
	return result, err
}

type structureOwnership struct {
	baseline map[domain.AccountID][]domain.OwnershipShare
	states   map[domain.AccountStateObservationID]*domain.AccountStateObservation
}

func captureStructureOwnership(origin domain.HistoryOriginData, states []domain.AccountStateObservation) structureOwnership {
	out := structureOwnership{baseline: map[domain.AccountID][]domain.OwnershipShare{}, states: map[domain.AccountStateObservationID]*domain.AccountStateObservation{}}
	for _, share := range origin.Ownership {
		out.baseline[share.AccountID] = append(out.baseline[share.AccountID], domain.OwnershipShare{MemberID: share.MemberID, ShareBPS: share.ShareBPS})
	}
	for i := range states {
		out.states[states[i].ID] = &states[i]
	}
	return out
}

func projectAssetStructure(ctx context.Context, input AnalysisInputs, ownership structureOwnership, query domain.AnalysisQuery, granularity AssetTrendGranularity) (AssetStructureResult, error) {
	start, end, _, err := analysisDateRange(query.From, query.To)
	if err != nil {
		return AssetStructureResult{}, err
	}
	location, err := time.LoadLocation(input.Origin.Timezone)
	if err != nil {
		return AssetStructureResult{}, err
	}
	result := AssetStructureResult{Currency: input.Portfolio.Household.BaseCurrency, Timezone: input.Origin.Timezone, Points: []AssetStructurePoint{}}
	accounts := make(map[domain.AccountID]domain.AccountRecord, len(input.Portfolio.Accounts))
	for _, record := range input.Portfolio.Accounts {
		accounts[record.Account.ID] = record
	}
	instruments := compositionInstruments(input.Portfolio)
	byDay := make(map[string]domain.DailyValuationSnapshot, len(input.Snapshots))
	for _, snapshot := range input.Snapshots {
		byDay[snapshot.LocalDate] = snapshot
	}
	evidence := newSnapshotDisplayEvidence(domain.HistoricalSnapshotBatch{Portfolio: input.Portfolio,
		InstrumentQuoteFacts: input.InstrumentQuotes, FXQuoteFacts: input.FXQuotes}, time.Time{}, 12*time.Hour)
	evidence.ledgerLocation = location
	evidence.balances = make(map[balanceDisplayKey]balanceDisplayValue)
	project := func(label string) (AssetStructurePoint, error) {
		return assetStructureClose(input, byDay[label], query, accounts, instruments, ownership, evidence, label)
	}
	if !input.Origin.StartedAt.IsZero() && input.Origin.StartedAt.In(location).Format(time.DateOnly) == query.From {
		result.OpeningBasis = "starting_point"
	} else {
		previous, err := analysisPreviousExistingCivilDateLabel(start, location)
		if err != nil {
			return result, err
		}
		opening, err := project(previous.Format(time.DateOnly))
		if err != nil {
			return result, err
		}
		if opening.GapReason == "snapshot" || opening.GapReason == "incomplete" {
			result.OpeningBasis = "missing"
		}
	}
	periodFor := newAssetTrendPeriodResolver(input.Origin.Timezone, granularity)
	var current AssetStructurePoint
	var run, gaps int
	var gapReasons []string
	flush := func() {
		if current.Period != "" {
			current.MissingDays = gaps
			current.BucketGaps = gapReasons
			result.Points = append(result.Points, current)
		}
	}
	for day := start; !day.After(end); day = day.AddDate(0, 0, 1) {
		if err := ctx.Err(); err != nil {
			return AssetStructureResult{}, err
		}
		_, _, exists, err := analysisCivilDayBounds(day, location)
		if err != nil {
			return result, err
		}
		if !exists {
			continue
		}
		label := day.Format(time.DateOnly)
		period, err := periodFor(label)
		if err != nil {
			return result, err
		}
		if current.Period != period {
			flush()
			current, gaps, gapReasons = AssetStructurePoint{}, 0, nil
		}
		point, err := project(label)
		if err != nil {
			return result, err
		}
		point.Period = period
		point.ContinuityRun = run
		if point.GapReason != "" {
			gaps++
			run++
			if !slices.Contains(gapReasons, point.GapReason) {
				gapReasons = append(gapReasons, point.GapReason)
			}
		}
		// Use the last usable close in each bucket. If none is usable,
		// retain the last attempted date and its reason for the data table.
		if point.GapReason == "" || current.Period == "" || current.GapReason != "" {
			current = point
		}
		current.BucketEnd = label
	}
	flush()
	return result, nil
}

func assetStructureClose(input AnalysisInputs, snapshot domain.DailyValuationSnapshot, query domain.AnalysisQuery,
	accounts map[domain.AccountID]domain.AccountRecord, instruments map[domain.InstrumentID]domain.Instrument,
	ownership structureOwnership, evidence snapshotDisplayEvidence, label string) (AssetStructurePoint, error) {
	point := AssetStructurePoint{Date: label, Quality: "missing", GapReason: "snapshot", Assets: []AssetStructureValue{}}
	if snapshot.ID == "" {
		return point, nil
	}
	point.Revision = snapshot.Revision
	if snapshot.Currency != input.Portfolio.Household.BaseCurrency ||
		(query.Scope.Kind != domain.ScopeAccount && snapshot.ComponentCount != len(snapshot.Items)) {
		point.GapReason = "incomplete"
		return point, nil
	}
	positive, negative := decimal.Zero, decimal.Zero
	classes := map[string]decimal.Decimal{}
	provisional := map[string]bool{}
	for _, item := range snapshot.Items {
		if snapshotItemIsKnownZero(item) {
			continue
		}
		// Admission to this persisted snapshot already applied the account's
		// inclusion and archive state at its cutoff. Use retained metadata
		// for the canonical class, as the historical valuation engine does.
		if query.Scope.Kind == domain.ScopeAccount && item.AccountID.String() != query.Scope.ID ||
			query.Filters.AccountID != nil && item.AccountID != *query.Filters.AccountID {
			continue
		}
		record, ok := accounts[item.AccountID]
		if !ok {
			point.GapReason = "incomplete"
			return point, nil
		}
		if valuationBalanceRole(record.Account, item.NativeAmount, snapshotItemBaseAmountString(item)).IsLiability() {
			continue
		}
		if member := query.Filters.MemberID; member != nil {
			var state *domain.AccountStateObservation
			if item.StateObservationID != nil {
				state = ownership.states[*item.StateObservationID]
			}
			shares := accountOwnershipAtAsOf(ownership.baseline[item.AccountID], record.Ownership.Shares(), state)
			if !slices.ContainsFunc(shares, func(share domain.OwnershipShare) bool { return share.MemberID == *member }) {
				continue
			}
		}
		instrument, _ := instrumentForItem(item, instruments)
		match := query
		match.Filters.MemberID = nil
		if !analysisItemMatches(match, record.Account, instrument, item, record.Ownership) {
			continue
		}
		class := itemAssetClass(record.Account, instrument, item)
		if class == domain.BucketCash && !query.IncludeCash {
			continue
		}
		valuation, exact, err := analysisDisplayLevel(item, true, record.Account, input, query, evidence, label)
		if err != nil {
			return point, err
		}
		if class == "unknown" || valuation.Total == nil || exact == nil {
			point.GapReason = "incomplete"
			return point, nil
		}
		if exact.IsNegative() {
			negative = negative.Add(*exact)
		} else if exact.IsPositive() {
			classes[class] = classes[class].Add(*exact)
			positive = positive.Add(*exact)
			quality := valuation.Quality
			missingEvidence := (item.QuoteID != nil && evidence.prices[*item.QuoteID].ObservationID == "") ||
				(item.FXQuoteID != nil && evidence.fx[*item.FXQuoteID].ObservationID == "")
			provisional[class] = provisional[class] || quality.Coverage != domain.CoverageVerified || missingEvidence
		}
	}
	point.Positive, point.Negative = positive.String(), negative.String()
	if positive.IsZero() {
		point.GapReason = "zero"
		return point, nil
	}
	point.GapReason, point.Quality = "", "verified"
	for key, amount := range classes {
		percent := amount.Mul(decimal.NewFromInt(100)).Div(positive)
		point.Assets = append(point.Assets, AssetStructureValue{Key: key, Amount: amount.String(), Percent: percent.String(), Provisional: provisional[key]})
		if provisional[key] {
			point.Quality = "provisional"
		}
	}
	slices.SortFunc(point.Assets, func(a, b AssetStructureValue) int { return cmp.Compare(a.Key, b.Key) })
	return point, nil
}
