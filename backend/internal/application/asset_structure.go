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
// while loading only the metadata, snapshots, and snapshot-referenced quote
// evidence required to project closing allocations.
func (s *Service) AssetStructure(ctx context.Context, query domain.AnalysisQuery, granularity AssetTrendGranularity) (AssetStructureResult, error) {
	if err := ctx.Err(); err != nil {
		return AssetStructureResult{}, err
	}
	if err := validateAssetTrendOptions(granularity, TrendAssets); err != nil {
		return AssetStructureResult{}, err
	}
	if err := query.Validate(); err != nil {
		return AssetStructureResult{}, err
	}
	if _, _, _, err := analysisDateRange(query.From, query.To); err != nil {
		return AssetStructureResult{}, err
	}
	query.Valuation = domain.ValuationBase
	key := assetStructureMemoKey(query, granularity)
	var result AssetStructureResult
	var hit bool
	var captured assetStructureInputs
	var readStamp readCacheStamp
	err := s.WithRead(ctx, func(ctx context.Context) error {
		now := s.clock()
		for range 2 {
			beforeMaintenance, err := s.readCacheStamp(ctx)
			if err != nil {
				return err
			}
			if result, hit = s.analysisService().structureMemoResult(key, beforeMaintenance, now); hit {
				return nil
			}

			window, maintenanceErr := s.loadAssetStructureWindow(ctx, query, now)
			if maintenanceErr == nil {
				maintenanceErr = s.ensureSnapshotCoverage(ctx, window.household.ID, window.since.Format(time.DateOnly), string(query.To))
			}
			beforeCapture, err := s.readCacheStamp(ctx)
			if err != nil {
				return err
			}
			// Maintenance can write on our connection. An external commit or
			// a new connection invalidates both the coverage plan and the stamp.
			if !beforeMaintenance.sameDatabaseThroughMaintenance(beforeCapture) {
				continue
			}
			if maintenanceErr != nil {
				return maintenanceErr
			}

			inputs, captureErr := s.loadAssetStructureInputs(ctx, query, now)
			afterCapture, err := s.readCacheStamp(ctx)
			if err != nil {
				return err
			}
			if beforeCapture != afterCapture {
				continue
			}
			captured, readStamp = inputs, afterCapture
			return captureErr
		}
		return &domain.Error{Code: domain.ErrConflict, Message: "asset structure inputs changed during capture"}
	})
	if err != nil || hit {
		return result, err
	}
	result, err = projectAssetStructure(ctx, captured.input, captured.ownership, query, granularity)
	if err != nil {
		return AssetStructureResult{}, err
	}
	// Projection runs outside the gate. Publish only if the captured stamp is
	// still current, under the same gate used by other cache readers and writers.
	_ = s.WithRead(ctx, func(ctx context.Context) error {
		if currentStamp, err := s.readCacheStamp(ctx); err == nil && currentStamp == readStamp {
			s.analysisService().memoizeStructure(assetStructureMemoEntry{
				key:      key,
				stamp:    readStamp,
				todayKey: captured.todayKey,
				location: captured.location,
				result:   cloneAssetStructureResult(result),
			})
		}
		return nil
	})
	return result, nil
}

type readCacheStamp struct {
	analysisGeneration uint64
	writeRevision      uint64
	hasDBVersion       bool
	dbVersion          domain.DatabaseReadVersion
}

func (s readCacheStamp) sameDatabaseThroughMaintenance(other readCacheStamp) bool {
	return s.hasDBVersion == other.hasDBVersion &&
		s.dbVersion.ConnectionID == other.dbVersion.ConnectionID &&
		s.dbVersion.DataVersion == other.dbVersion.DataVersion &&
		s.dbVersion.SchemaVersion == other.dbVersion.SchemaVersion
}

func (s *Service) readCacheStamp(ctx context.Context) (readCacheStamp, error) {
	if err := ctx.Err(); err != nil {
		return readCacheStamp{}, err
	}
	if s == nil || s.repository == nil {
		return readCacheStamp{}, &domain.Error{Code: domain.ErrUnavailable, Message: "analysis repository is not configured"}
	}
	stamp := readCacheStamp{
		analysisGeneration: s.analysisService().AnalysisDataGeneration(),
		writeRevision:      s.writes.currentRevision(),
	}
	if reader, ok := s.repository.(DatabaseVersionReader); ok {
		version, err := reader.DatabaseReadVersion(ctx)
		if err != nil {
			return readCacheStamp{}, err
		}
		stamp.hasDBVersion = true
		stamp.dbVersion = version
	}
	return stamp, nil
}

func assetStructureMemoKey(query domain.AnalysisQuery, granularity AssetTrendGranularity) string {
	return analysisQueryHash(query) + "|structure|" + string(granularity)
}

func (s *AnalysisService) structureMemoResult(key string, stamp readCacheStamp, now time.Time) (AssetStructureResult, bool) {
	s.memoMu.Lock()
	defer s.memoMu.Unlock()
	for index := range s.structureMemo {
		entry := s.structureMemo[index]
		if entry.key != key || entry.stamp != stamp || entry.location == nil {
			continue
		}
		if now.In(entry.location).Format(time.DateOnly) != entry.todayKey {
			continue
		}
		if index > 0 {
			copy(s.structureMemo[1:index+1], s.structureMemo[0:index])
			s.structureMemo[0] = entry
		}
		return cloneAssetStructureResult(entry.result), true
	}
	return AssetStructureResult{}, false
}

func (s *AnalysisService) memoizeStructure(entry assetStructureMemoEntry) {
	s.memoMu.Lock()
	defer s.memoMu.Unlock()
	if entry.stamp.analysisGeneration != s.analysisDataGeneration {
		return
	}
	for index := range s.structureMemo {
		if s.structureMemo[index].key == entry.key {
			s.structureMemo = append(s.structureMemo[:index], s.structureMemo[index+1:]...)
			break
		}
	}
	s.structureMemo = append([]assetStructureMemoEntry{entry}, s.structureMemo...)
	if len(s.structureMemo) > assetStructureMemoCapacity {
		s.structureMemo = s.structureMemo[:assetStructureMemoCapacity]
	}
}

func cloneAssetStructureResult(src AssetStructureResult) AssetStructureResult {
	out := src
	if src.Points != nil {
		out.Points = make([]AssetStructurePoint, len(src.Points))
		for i, point := range src.Points {
			if point.BucketGaps != nil {
				copied := make([]string, len(point.BucketGaps))
				copy(copied, point.BucketGaps)
				point.BucketGaps = copied
			}
			if point.Assets != nil {
				copied := make([]AssetStructureValue, len(point.Assets))
				copy(copied, point.Assets)
				point.Assets = copied
			}
			out.Points[i] = point
		}
	}
	return out
}

type assetStructureWindow struct {
	household *domain.Household
	origin    *domain.HistoryOrigin
	location  *time.Location
	todayKey  string
	since     time.Time
	until     time.Time
}

func (s *Service) loadAssetStructureWindow(ctx context.Context, query domain.AnalysisQuery, now time.Time) (assetStructureWindow, error) {
	household, err := s.repository.Household(ctx)
	if err != nil {
		return assetStructureWindow{}, err
	}
	if household == nil {
		return assetStructureWindow{}, &domain.Error{Code: domain.ErrNotFound, Message: "household was not found"}
	}
	origin, err := s.repository.HistoryOrigin(ctx, household.ID)
	if err != nil {
		return assetStructureWindow{}, err
	}
	if origin == nil {
		return assetStructureWindow{}, &domain.Error{Code: domain.ErrMissingHistoryOrigin, Message: "ledger history origin is missing"}
	}
	location, err := time.LoadLocation(origin.Timezone)
	if err != nil {
		return assetStructureWindow{}, &domain.Error{Code: domain.ErrHistoryTimezoneRequired, Message: "stored Household timezone is invalid"}
	}
	today := now.In(location).Format(time.DateOnly)
	originDate := origin.StartedAt.In(location).Format(time.DateOnly)
	if query.From < domain.LocalDate(originDate) {
		return assetStructureWindow{}, &domain.Error{Code: domain.ErrInvalidChangeTime, Field: "from", Message: "analysis range precedes the Starting point"}
	}
	if query.To >= domain.LocalDate(today) {
		return assetStructureWindow{}, &domain.Error{Code: domain.ErrInvalidChangeTime, Field: "to", Message: "analysis range must end on a closed day"}
	}
	snapshotFrom := string(query.From)
	if query.From > domain.LocalDate(originDate) {
		fromDate, parseErr := time.Parse(time.DateOnly, string(query.From))
		if parseErr != nil {
			return assetStructureWindow{}, &domain.Error{Code: domain.ErrValidation, Field: "from", Message: "date must use YYYY-MM-DD"}
		}
		previousDate, previousErr := analysisPreviousExistingCivilDateLabel(fromDate, location)
		if previousErr != nil {
			return assetStructureWindow{}, previousErr
		}
		candidate := previousDate.Format(time.DateOnly)
		if candidate > originDate {
			snapshotFrom = candidate
		} else {
			snapshotFrom = originDate
		}
	}
	sinceAt, err := time.Parse(time.DateOnly, snapshotFrom)
	if err != nil {
		return assetStructureWindow{}, &domain.Error{Code: domain.ErrValidation, Field: "from", Message: "date must use YYYY-MM-DD"}
	}
	untilAt, err := time.Parse(time.DateOnly, string(query.To))
	if err != nil {
		return assetStructureWindow{}, &domain.Error{Code: domain.ErrValidation, Field: "to", Message: "date must use YYYY-MM-DD"}
	}
	return assetStructureWindow{household: household, origin: origin, location: location, todayKey: today, since: sinceAt, until: untilAt}, nil
}

type assetStructureInputs struct {
	input     AnalysisInputs
	ownership structureOwnership
	location  *time.Location
	todayKey  string
}

// loadAssetStructureInputs captures projection inputs after coverage maintenance.
// It omits activities, full quote histories, current latest-quote scans, and
// synthetic origin opening replays.
func (s *Service) loadAssetStructureInputs(ctx context.Context, query domain.AnalysisQuery, now time.Time) (assetStructureInputs, error) {
	window, err := s.loadAssetStructureWindow(ctx, query, now)
	if err != nil {
		return assetStructureInputs{}, err
	}
	household, origin := window.household, window.origin
	accounts, err := s.repository.ListAccountRecords(ctx, household.ID, domain.AccountFilter{IncludeArchived: true})
	if err != nil {
		return assetStructureInputs{}, err
	}
	instruments, err := s.repository.ListInstruments(ctx, household.ID, true)
	if err != nil {
		return assetStructureInputs{}, err
	}
	var snapshots []domain.DailyValuationSnapshot
	if reader, ok := s.repository.(AnalysisSnapshotRepository); ok && query.Scope.Kind == domain.ScopeAccount && query.Scope.ID != "" {
		known := make([]domain.AccountID, 0, len(accounts))
		for _, record := range accounts {
			known = append(known, record.Account.ID)
		}
		snapshots, err = reader.LoadAnalysisAccountSnapshots(ctx, household.ID, window.since, window.until, domain.AccountID(query.Scope.ID), known)
	} else {
		snapshots, err = s.repository.ListDailyValuationSnapshots(ctx, household.ID, window.since, window.until)
	}
	if err != nil {
		return assetStructureInputs{}, err
	}
	for index := range snapshots {
		normalizeSnapshotZeroCash(&snapshots[index])
	}
	portfolio := domain.PortfolioSnapshot{
		Household:   household,
		Origin:      origin,
		Accounts:    accounts,
		Instruments: instruments,
	}
	var instrumentQuotes []domain.InstrumentQuote
	var fxQuotes []domain.FXQuote
	if reader, ok := s.repository.(snapshotQuoteEvidenceRepository); ok {
		evidence, readErr := reader.ReadSnapshotQuoteEvidence(ctx, household.ID, snapshots)
		if readErr != nil {
			return assetStructureInputs{}, readErr
		}
		instrumentQuotes = evidence.InstrumentQuotes
		fxQuotes = evidence.FXQuotes
		portfolio.InstrumentClosures = evidence.InstrumentClosures
		portfolio.OriginInstrumentSources = evidence.OriginInstrumentSources
		portfolio.InstrumentPreferenceSources = evidence.InstrumentPreferenceSources
	} else {
		fxQuotes, err = s.repository.ListFXQuotes(ctx, household.ID)
		if err != nil {
			return assetStructureInputs{}, err
		}
		seen := make(map[domain.InstrumentID]bool)
		var quoteInstrumentIDs []domain.InstrumentID
		for _, snapshot := range snapshots {
			for _, item := range snapshot.Items {
				if item.InstrumentID != nil && !seen[*item.InstrumentID] {
					seen[*item.InstrumentID] = true
					quoteInstrumentIDs = append(quoteInstrumentIDs, *item.InstrumentID)
				}
			}
		}
		if batchReader, ok := s.repository.(AnalysisQuoteBatchRepository); ok {
			instrumentQuotes, err = batchReader.LoadAnalysisQuoteBatch(ctx, household.ID, quoteInstrumentIDs)
			if err != nil {
				return assetStructureInputs{}, err
			}
		} else {
			for _, id := range quoteInstrumentIDs {
				quotes, quoteErr := s.repository.ListInstrumentQuotes(ctx, id)
				if quoteErr != nil {
					return assetStructureInputs{}, quoteErr
				}
				instrumentQuotes = append(instrumentQuotes, quotes...)
			}
		}
	}
	var ownership structureOwnership
	if query.Filters.MemberID != nil {
		baseline, err := s.repository.HistoryOriginData(ctx, origin.ID)
		if err != nil {
			return assetStructureInputs{}, err
		}
		states, err := s.repository.ListAccountStateObservations(ctx, origin.HouseholdID)
		if err != nil {
			return assetStructureInputs{}, err
		}
		ownership = captureStructureOwnership(baseline, states)
	}
	input := AnalysisInputs{
		Origin:           *origin,
		Portfolio:        portfolio,
		Snapshots:        snapshots,
		InstrumentQuotes: instrumentQuotes,
		FXQuotes:         fxQuotes,
	}
	return assetStructureInputs{input: input, ownership: ownership, location: window.location, todayKey: window.todayKey}, nil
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
