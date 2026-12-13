package application

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"log/slog"
	"strings"
	"sync"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

// AnalysisService loads the immutable inputs for the analysis calculation and
// owns the bounded memo consumed by the analysis projections.
type AnalysisService struct {
	repository      Repository
	now             func() time.Time
	ensureSnapshots func(context.Context, string, string) error
	valueOpening    func(context.Context, *domain.HistoryOrigin, time.Time, string) (domain.DailyValuationSnapshot, error)

	// memoMu protects the bounded memo and generation. The generation is
	// intentionally process-local: persisted analytics inputs remain the
	// source of truth and a process restart starts with an empty memo.
	memoMu                 sync.Mutex
	analysisDataGeneration uint64
	memo                   []analysisMemoEntry
	structureMemo          []assetStructureMemoEntry
	periodMemo             *periodAnalysisMemo
}

const analysisMemoCapacity = 2
const assetStructureMemoCapacity = 4

type analysisMemoEntry struct {
	key             string
	generation      uint64
	result          domain.PeriodAnalysisResult
	valuationForced string
}

type assetStructureMemoEntry struct {
	key      string
	stamp    readCacheStamp
	todayKey string
	location *time.Location
	result   AssetStructureResult
}

// ComputeAnalysis exposes the pure analysis kernel for deterministic tests
// and non-Desktop callers.  Repository loading and closed-day maintenance stay
// in AnalysisService.Compute.
func ComputeAnalysis(input AnalysisInputs, query domain.AnalysisQuery) (domain.PeriodAnalysisResult, error) {
	return computeAnalysis(input, query)
}

func NewAnalysisService(repository Repository, clocks ...func() time.Time) *AnalysisService {
	now := time.Now
	if len(clocks) > 0 && clocks[0] != nil {
		now = clocks[0]
	}
	builder := &Service{repository: repository, now: now}
	return &AnalysisService{repository: repository, now: now, valueOpening: builder.valueHistoricalSnapshot}
}

func (s *AnalysisService) SetSnapshotEnsurer(ensure func(context.Context, string, string) error) {
	s.ensureSnapshots = ensure
}

func (s *AnalysisService) Compute(ctx context.Context, query domain.AnalysisQuery) (domain.PeriodAnalysisResult, error) {
	if err := ctx.Err(); err != nil {
		return domain.PeriodAnalysisResult{}, err
	}
	if err := query.Validate(); err != nil {
		return domain.PeriodAnalysisResult{}, err
	}
	if _, _, _, err := analysisDateRange(query.From, query.To); err != nil {
		return domain.PeriodAnalysisResult{}, err
	}
	if s == nil || s.repository == nil {
		return domain.PeriodAnalysisResult{}, &domain.Error{Code: domain.ErrUnavailable, Message: "analysis repository is not configured"}
	}
	key := analysisMemoKey(query, false)
	if result, _, ok := s.memoResult(key, false); ok {
		return result, nil
	}
	generation := s.memoGeneration()

	result, err := s.computeUncachedUniverse(ctx, query, false)
	if err != nil {
		return domain.PeriodAnalysisResult{}, err
	}
	s.memoize(generation, analysisMemoEntry{key: key, generation: generation, result: result})
	return result, nil
}

// ComputeWithValuationFallback is the projection-facing calculation path for
// native valuation. Native is still rejected by the analysis kernel when the
// selected universe has multiple currencies, but the same loaded inputs are
// then computed once as base valuation. Both query keys are memoized so a
// repeated projection does not reload the portfolio and ledger.
func (s *AnalysisService) ComputeWithValuationFallback(ctx context.Context, query domain.AnalysisQuery) (domain.PeriodAnalysisResult, string, error) {
	return s.computeWithValuationFallback(ctx, query, false)
}

// ComputeWithInvestmentValuationFallback is the Return Analysis calculation
// path. Native valuation is validated against the InvestmentUniverse, while
// Asset Changes continue to use the full AnalysisUniverse.
func (s *AnalysisService) ComputeWithInvestmentValuationFallback(ctx context.Context, query domain.AnalysisQuery) (domain.PeriodAnalysisResult, string, error) {
	return s.computeWithValuationFallback(ctx, query, true)
}

func (s *AnalysisService) computeWithValuationFallback(ctx context.Context, query domain.AnalysisQuery, investmentOnly bool) (domain.PeriodAnalysisResult, string, error) {
	if err := ctx.Err(); err != nil {
		return domain.PeriodAnalysisResult{}, "", err
	}
	if err := query.Validate(); err != nil {
		return domain.PeriodAnalysisResult{}, "", err
	}
	if _, _, _, err := analysisDateRange(query.From, query.To); err != nil {
		return domain.PeriodAnalysisResult{}, "", err
	}
	if s == nil || s.repository == nil {
		return domain.PeriodAnalysisResult{}, "", &domain.Error{Code: domain.ErrUnavailable, Message: "analysis repository is not configured"}
	}
	if query.Valuation != domain.ValuationNative {
		if !investmentOnly {
			result, err := s.Compute(ctx, query)
			return result, "", err
		}
		key := analysisMemoKey(query, true)
		if result, _, ok := s.memoResult(key, false); ok {
			return result, "", nil
		}
		generation := s.memoGeneration()
		result, err := s.computeUncachedUniverse(ctx, query, true)
		if err != nil {
			return domain.PeriodAnalysisResult{}, "", err
		}
		s.memoize(generation, analysisMemoEntry{key: key, generation: generation, result: result})
		return result, "", nil
	}

	nativeKey := analysisMemoKey(query, investmentOnly)
	if result, forced, ok := s.memoResult(nativeKey, true); ok {
		return result, forced, nil
	}
	generation := s.memoGeneration()
	input, err := s.loadInputs(ctx, query)
	if err != nil {
		return domain.PeriodAnalysisResult{}, "", err
	}
	result, forced, err := computeCapturedValuation(ctx, input, query, investmentOnly)
	if err != nil {
		return domain.PeriodAnalysisResult{}, "", err
	}
	entries := []analysisMemoEntry{{key: nativeKey, generation: generation, result: result, valuationForced: forced}}
	if forced != "" {
		query.Valuation = domain.ValuationBase
		entries = append(entries, analysisMemoEntry{key: analysisMemoKey(query, investmentOnly), generation: generation, result: result})
	}
	s.memoize(generation, entries...)
	return result, forced, nil
}

func isNativeValuationError(err error) bool {
	var domainErr *domain.Error
	return errors.As(err, &domainErr) && domainErr != nil && domainErr.Code == domain.ErrValidation && domainErr.Field == "valuation"
}

func (s *AnalysisService) memoResult(key string, includeForced bool) (domain.PeriodAnalysisResult, string, bool) {
	s.memoMu.Lock()
	defer s.memoMu.Unlock()
	generation := s.analysisDataGeneration
	for index := range s.memo {
		entry := s.memo[index]
		if entry.key != key || entry.generation != generation || (!includeForced && entry.valuationForced != "") {
			continue
		}
		if index > 0 {
			copy(s.memo[1:index+1], s.memo[0:index])
			s.memo[0] = entry
		}
		return entry.result, entry.valuationForced, true
	}
	return domain.PeriodAnalysisResult{}, "", false
}

func (s *AnalysisService) memoGeneration() uint64 {
	s.memoMu.Lock()
	defer s.memoMu.Unlock()
	return s.analysisDataGeneration
}

func (s *AnalysisService) memoize(generation uint64, entries ...analysisMemoEntry) {
	s.memoMu.Lock()
	defer s.memoMu.Unlock()
	// A successful mutation may have happened while the repository read was
	// in flight. Never publish that old-generation result into the new memo.
	if generation != s.analysisDataGeneration {
		return
	}
	// Insert in reverse so the caller's first entry remains the most recently
	// used one. This matters when a fallback publishes native and base aliases.
	for index := len(entries) - 1; index >= 0; index-- {
		entry := entries[index]
		for memoIndex := range s.memo {
			if s.memo[memoIndex].key == entry.key {
				s.memo = append(s.memo[:memoIndex], s.memo[memoIndex+1:]...)
				break
			}
		}
		s.memo = append([]analysisMemoEntry{entry}, s.memo...)
	}
	if len(s.memo) > analysisMemoCapacity {
		s.memo = s.memo[:analysisMemoCapacity]
	}
}

// Invalidate drops all cached periods and advances the input generation. It
// is called only after an analytics input has been persisted successfully.
func (s *AnalysisService) Invalidate() {
	if s == nil {
		return
	}
	s.memoMu.Lock()
	s.analysisDataGeneration++
	s.memo = nil
	s.structureMemo = nil
	s.periodMemo = nil
	s.memoMu.Unlock()
}

func (s *AnalysisService) AnalysisDataGeneration() uint64 {
	if s == nil {
		return 0
	}
	s.memoMu.Lock()
	defer s.memoMu.Unlock()
	return s.analysisDataGeneration
}

func (s *AnalysisService) MemoEntryCount() int {
	if s == nil {
		return 0
	}
	s.memoMu.Lock()
	defer s.memoMu.Unlock()
	return len(s.memo)
}

func analysisMemoKey(query domain.AnalysisQuery, investmentOnly bool) string {
	key := analysisQueryHash(query)
	if investmentOnly {
		return key + "|investment-universe"
	}
	return key
}

func analysisQueryHash(query domain.AnalysisQuery) string {
	// Keep field order explicit. This is a canonical representation, not a
	// fmt dump of a struct whose formatting could change with a Go release.
	parts := []string{
		string(query.Scope.Kind), query.Scope.ID, query.From, query.To,
		string(query.Valuation), string(query.Basis), fmt.Sprintf("%t", query.IncludeCash),
	}
	filters := query.Filters
	parts = append(parts, optionalAnalysisID(filters.AccountID), optionalAnalysisCurrency(filters.Currency), strings.ToLower(strings.TrimSpace(filters.AssetClass)), optionalAnalysisID(filters.InstrumentID), optionalAnalysisID(filters.MemberID))
	digest := sha256.Sum256([]byte(strings.Join(parts, "\x00")))
	return hex.EncodeToString(digest[:])
}

func optionalAnalysisID[T interface{ String() string }](value *T) string {
	if value == nil {
		return ""
	}
	return (*value).String()
}

func optionalAnalysisCurrency(value *domain.CurrencyCode) string {
	if value == nil {
		return ""
	}
	return value.String()
}

func (s *AnalysisService) computeUncachedUniverse(ctx context.Context, query domain.AnalysisQuery, investmentOnly bool) (result domain.PeriodAnalysisResult, resultErr error) {
	if err := ctx.Err(); err != nil {
		return domain.PeriodAnalysisResult{}, err
	}
	started := time.Now()
	defer func() {
		slog.Debug("analysis computed", "from", query.From, "to", query.To, "scope", query.Scope.Kind, "investment_only", investmentOnly, "status", result.Status, "failed", resultErr != nil, "elapsed_ms", time.Since(started).Milliseconds())
	}()
	input, err := s.loadInputs(ctx, query)
	if err != nil {
		return domain.PeriodAnalysisResult{}, err
	}
	return computeAnalysisForValuationUniverseContext(ctx, input, query, investmentOnly)
}

type analysisOpeningEvidenceRepository interface {
	LoadAnalysisOpeningEvidence(context.Context, domain.PortfolioSnapshot, time.Time, string, bool) (domain.HistoricalSnapshotBatch, error)
}

type analysisActivityRepository interface {
	LoadAnalysisActivities(context.Context, domain.HouseholdID, time.Time, time.Time, []domain.AccountID) ([]domain.Activity, error)
}

type analysisQuoteEvidenceRepository interface {
	LoadAnalysisQuoteEvidence(context.Context, domain.HouseholdID, domain.AnalysisQuoteRead) ([]domain.InstrumentQuote, []domain.FXQuote, error)
}

type analysisSnapshotSourceRepository interface {
	ReadAnalysisSnapshotSources(context.Context, domain.HouseholdID, []domain.DailyValuationSnapshot) (domain.PortfolioSnapshot, error)
}

func (s *AnalysisService) loadInputs(ctx context.Context, query domain.AnalysisQuery) (AnalysisInputs, error) {
	return s.loadInputsWithMaintenance(ctx, query, s.ensureSnapshots)
}

func (s *AnalysisService) loadInputsWithMaintenance(ctx context.Context, query domain.AnalysisQuery, ensure func(context.Context, string, string) error) (AnalysisInputs, error) {
	if err := ctx.Err(); err != nil {
		return AnalysisInputs{}, err
	}
	if _, _, _, err := analysisDateRange(query.From, query.To); err != nil {
		return AnalysisInputs{}, err
	}
	var portfolio domain.PortfolioSnapshot
	var err error
	if portfolioReader, ok := s.repository.(AnalysisPortfolioRepository); ok {
		portfolio, err = portfolioReader.ReadAnalysisPortfolioSnapshot(ctx, domain.AccountFilter{IncludeArchived: true})
	} else {
		portfolio, err = s.repository.ReadPortfolioSnapshot(ctx, domain.AccountFilter{IncludeArchived: true})
	}
	if err != nil {
		return AnalysisInputs{}, err
	}
	if portfolio.Household == nil {
		return AnalysisInputs{}, &domain.Error{Code: domain.ErrNotFound, Message: "household was not found"}
	}
	origin := portfolio.Origin
	if origin == nil {
		return AnalysisInputs{}, &domain.Error{Code: domain.ErrMissingHistoryOrigin, Message: "ledger history origin is missing"}
	}
	location, err := time.LoadLocation(origin.Timezone)
	if err != nil {
		return AnalysisInputs{}, &domain.Error{Code: domain.ErrHistoryTimezoneRequired, Message: "stored Household timezone is invalid"}
	}
	today := s.now().In(location).Format("2006-01-02")
	originDate := origin.StartedAt.In(location).Format("2006-01-02")
	if query.From < domain.LocalDate(originDate) {
		return AnalysisInputs{}, &domain.Error{Code: domain.ErrInvalidChangeTime, Field: "from", Message: "analysis range precedes the Starting point"}
	}
	if query.To >= domain.LocalDate(today) {
		return AnalysisInputs{}, &domain.Error{Code: domain.ErrInvalidChangeTime, Field: "to", Message: "analysis range must end on a closed day"}
	}
	snapshotFrom := string(query.From)
	if query.From > domain.LocalDate(originDate) {
		fromDate, parseErr := time.Parse("2006-01-02", string(query.From))
		if parseErr != nil {
			return AnalysisInputs{}, &domain.Error{Code: domain.ErrValidation, Field: "from", Message: "date must use YYYY-MM-DD"}
		}
		previousDate, previousErr := analysisPreviousExistingCivilDateLabel(fromDate, location)
		if previousErr != nil {
			return AnalysisInputs{}, previousErr
		}
		candidate := previousDate.Format("2006-01-02")
		if candidate > originDate {
			snapshotFrom = candidate
		} else {
			snapshotFrom = originDate
		}
	}
	if ensure != nil {
		if err := ensure(ctx, snapshotFrom, string(query.To)); err != nil {
			return AnalysisInputs{}, err
		}
	}
	sinceAt, err := time.Parse("2006-01-02", snapshotFrom)
	if err != nil {
		return AnalysisInputs{}, &domain.Error{Code: domain.ErrValidation, Field: "from", Message: "date must use YYYY-MM-DD"}
	}
	untilAt, err := time.Parse("2006-01-02", string(query.To))
	if err != nil {
		return AnalysisInputs{}, &domain.Error{Code: domain.ErrValidation, Field: "to", Message: "date must use YYYY-MM-DD"}
	}
	endLabel, err := time.Parse(time.DateOnly, string(query.To))
	if err != nil {
		return AnalysisInputs{}, &domain.Error{Code: domain.ErrValidation, Field: "to", Message: "date must use YYYY-MM-DD"}
	}
	activityCutoff, err := analysisCivilDateCutoffAtOrBefore(endLabel, location)
	if err != nil {
		return AnalysisInputs{}, err
	}
	var snapshots []domain.DailyValuationSnapshot
	reader, canScope := s.repository.(AnalysisSnapshotRepository)
	var selected domain.AccountID
	if query.Scope.Kind == domain.ScopeAccount {
		selected = domain.AccountID(query.Scope.ID)
	} else if query.Filters.AccountID != nil {
		selected = *query.Filters.AccountID
	}
	if canScope && selected != "" {
		known := make([]domain.AccountID, 0, len(portfolio.Accounts))
		for _, record := range portfolio.Accounts {
			known = append(known, record.Account.ID)
		}
		snapshots, err = reader.LoadAnalysisAccountSnapshots(ctx, portfolio.Household.ID, sinceAt, untilAt, selected, known)
	} else {
		snapshots, err = s.repository.ListDailyValuationSnapshots(ctx, portfolio.Household.ID, sinceAt, untilAt)
	}
	if err != nil {
		return AnalysisInputs{}, err
	}
	for index := range snapshots {
		normalizeSnapshotZeroCash(&snapshots[index])
	}
	var activities []domain.Activity
	if activityReader, ok := s.repository.(analysisActivityRepository); ok {
		startLabel, parseErr := time.Parse(time.DateOnly, string(query.From))
		if parseErr != nil {
			return AnalysisInputs{}, parseErr
		}
		priorClose, boundsErr := analysisCivilDateCutoffAtOrBefore(startLabel.AddDate(0, 0, -1), location)
		if boundsErr != nil {
			return AnalysisInputs{}, boundsErr
		}
		earliestCutoff := priorClose
		if query.From == domain.LocalDate(originDate) {
			earliestCutoff = origin.StartedAt
		}
		for _, snapshot := range snapshots {
			if snapshot.CutoffAt.Before(earliestCutoff) {
				earliestCutoff = snapshot.CutoffAt
			}
		}
		var existence []domain.AccountID
		for _, record := range portfolio.Accounts {
			if record.Account.CreatedAt.After(earliestCutoff) {
				existence = append(existence, record.Account.ID)
			}
		}
		activities, err = activityReader.LoadAnalysisActivities(ctx, portfolio.Household.ID, priorClose.Add(time.Millisecond), activityCutoff, existence)
	} else {
		activities, err = s.repository.ListActivitiesUntil(ctx, portfolio.Household.ID, activityCutoff)
	}
	if err != nil {
		return AnalysisInputs{}, err
	}
	quoteReader, narrowQuotes := s.repository.(analysisQuoteEvidenceRepository)
	var fxQuotes []domain.FXQuote
	openingEvidenceReader, narrowOpening := s.repository.(analysisOpeningEvidenceRepository)
	if !narrowQuotes || (query.From == domain.LocalDate(originDate) && !narrowOpening) {
		fxQuotes, err = s.repository.ListFXQuotes(ctx, portfolio.Household.ID)
		if err != nil {
			return AnalysisInputs{}, err
		}
	}
	loadQuotes := func(quoteIDs []domain.InstrumentID) ([]domain.InstrumentQuote, error) {
		if batchReader, ok := s.repository.(AnalysisQuoteBatchRepository); ok {
			return batchReader.LoadAnalysisQuoteBatch(ctx, portfolio.Household.ID, quoteIDs)
		}
		quotes := make([]domain.InstrumentQuote, 0)
		for _, id := range quoteIDs {
			loaded, quoteErr := s.repository.ListInstrumentQuotes(ctx, id)
			if quoteErr != nil {
				return nil, quoteErr
			}
			quotes = append(quotes, loaded...)
		}
		return quotes, nil
	}
	var instrumentQuotes []domain.InstrumentQuote
	quotesLoaded := false
	if query.From == domain.LocalDate(originDate) {
		// Value the immutable Starting point before applying any activities.
		// Its prior-date label is an in-memory opening basis, never a stored
		// close or a claim that we tracked the day before history began.
		var batch domain.HistoricalSnapshotBatch
		var loadErr error
		// Subtracting a day at the origin's local wall time can land back
		// on the origin date when a time zone has skipped an entire day.
		previous, err := analysisPreviousExistingCivilDateLabel(origin.StartedAt.In(location), location)
		if err != nil {
			return AnalysisInputs{}, err
		}
		openingDate := previous.Format(time.DateOnly)
		if narrowOpening {
			priceDescending := query.Scope.Kind != domain.ScopeAccount || query.Scope.ID == ""
			batch, loadErr = openingEvidenceReader.LoadAnalysisOpeningEvidence(ctx, portfolio, origin.StartedAt, openingDate, priceDescending)
		} else if openingReader, ok := s.repository.(AnalysisOpeningBatchRepository); ok {
			reuseFullQuotes := !narrowQuotes && (query.Scope.Kind != domain.ScopeAccount || query.Scope.ID == "")
			if reuseFullQuotes {
				fullQuoteIDs := planAnalysisQuoteDependencies(AnalysisInputs{Portfolio: portfolio, Snapshots: snapshots, Activities: activities}, query)
				instrumentQuotes, err = loadQuotes(fullQuoteIDs)
				if err != nil {
					return AnalysisInputs{}, err
				}
				quotesLoaded = true
			}
			batch, loadErr = openingReader.LoadAnalysisOpeningBatch(ctx, origin.HouseholdID, origin.StartedAt, !reuseFullQuotes)
			if loadErr == nil {
				batch.FXQuoteFacts = fxQuotes
				if reuseFullQuotes {
					batch.InstrumentQuoteFacts = instrumentQuotes
				}
			}
		} else {
			batch, loadErr = s.repository.LoadHistoricalSnapshotBatch(ctx, origin.HouseholdID, origin.StartedAt)
		}
		if loadErr != nil {
			return AnalysisInputs{}, loadErr
		}
		batch.Activities = nil
		openingCtx := context.WithValue(ctx, historicalSnapshotBatchKey{}, &batch)
		opening, valueErr := s.valueOpening(openingCtx, origin, origin.StartedAt, openingDate)
		if valueErr != nil {
			return AnalysisInputs{}, valueErr
		}
		snapshots = append(snapshots, opening)
	}
	input := AnalysisInputs{Origin: *origin, Portfolio: portfolio, Snapshots: snapshots, Activities: activities}
	if narrowQuotes {
		read := planAnalysisQuoteRead(input, query, location)
		instrumentQuotes, fxQuotes, err = quoteReader.LoadAnalysisQuoteEvidence(ctx, portfolio.Household.ID, read)
		if err != nil {
			return AnalysisInputs{}, err
		}
	} else if !quotesLoaded {
		quoteIDs := planAnalysisQuoteDependencies(input, query)
		instrumentQuotes, err = loadQuotes(quoteIDs)
		if err != nil {
			return AnalysisInputs{}, err
		}
	}
	var readSources func(context.Context, domain.HouseholdID, []domain.DailyValuationSnapshot) (domain.PortfolioSnapshot, error)
	if reader, ok := s.repository.(analysisSnapshotSourceRepository); ok {
		readSources = reader.ReadAnalysisSnapshotSources
	} else if reader, ok := s.repository.(snapshotQuoteEvidenceRepository); ok {
		readSources = reader.ReadSnapshotQuoteEvidence
	}
	if readSources != nil {
		evidence, readErr := readSources(ctx, portfolio.Household.ID, snapshots)
		if readErr != nil {
			return AnalysisInputs{}, readErr
		}
		portfolio.InstrumentClosures = evidence.InstrumentClosures
		portfolio.OriginInstrumentSources = evidence.OriginInstrumentSources
		portfolio.InstrumentPreferenceSources = evidence.InstrumentPreferenceSources
	}
	input.Portfolio = portfolio
	input.InstrumentQuotes, input.FXQuotes = instrumentQuotes, fxQuotes
	return input, nil
}

// Analyze is the application-facing convenience method used by future Desktop
// services. It does not expose a second calculation path.
func (s *Service) Analyze(ctx context.Context, query domain.AnalysisQuery) (domain.PeriodAnalysisResult, error) {
	if s == nil {
		return domain.PeriodAnalysisResult{}, &domain.Error{Code: domain.ErrUnavailable, Message: "application service is not configured"}
	}
	return s.analysisService().Compute(ctx, query)
}

func (s *Service) analysisService() *AnalysisService {
	if s.analysis == nil {
		s.analysis = s.newAnalysisService()
	}
	return s.analysis
}

func (s *Service) newAnalysisService() *AnalysisService {
	analysis := NewAnalysisService(s.repository, s.clock)
	analysis.SetSnapshotEnsurer(s.ensureClosedDaySnapshots)
	// Use the same valuation and FX provider selection as the stored closes.
	analysis.valueOpening = s.valueHistoricalSnapshot
	return analysis
}

// invalidateAnalysis is intentionally best-effort and has no repository
// side effects. Callers invoke it only after a mutation has been persisted so
// a failed or preview operation cannot invalidate a valid memo.
func (s *Service) invalidateAnalysis() {
	if s == nil {
		return
	}
	if s.analysis != nil {
		s.analysis.Invalidate()
	}
	s.clearLiveNetWorthCache()
}
