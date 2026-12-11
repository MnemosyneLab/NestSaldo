package application

import (
	"context"
	"slices"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

func (s *Service) NetWorthTrend(ctx context.Context, trendRange domain.TrendRange) (domain.NetWorthTrend, error) {
	window, err := s.closedTrendWindow(ctx, trendRange)
	if err != nil {
		return domain.NetWorthTrend{}, err
	}
	if window == nil {
		return domain.NetWorthTrend{Range: trendRange}, nil
	}
	points := make([]domain.NetWorthTrendPoint, 0, len(window.snapshots)+1)
	var firstScope, firstBasis, lastScope, lastBasis string
	compatible := true
	for _, snapshot := range window.snapshots {
		if snapshot.LocalDate >= window.todayKey {
			continue
		}
		status := domain.TrendPointIncomplete
		if snapshot.ID == "" {
			status = domain.TrendPointMissing
		}
		var netWorth *domain.SignedMoney
		var assets *domain.Money
		var liabilities *domain.Money
		if snapshot.Complete && snapshot.ID != "" {
			netWorth = snapshot.NetWorthAmount
			assets = snapshot.AssetsAmount
			liabilities = snapshot.LiabilitiesAmount
			status = domain.TrendPointComplete
		}
		if snapshot.Currency == "" {
			snapshot.Currency = window.currency
		}
		display, _, err := snapshotDisplay(snapshot, window.evidence)
		if err != nil {
			return domain.NetWorthTrend{}, err
		}
		scope, basis := snapshotValuationCompatibility(snapshot, window.evidence)
		if len(points) == 0 {
			firstScope, firstBasis = scope, basis
		} else if lastScope != scope || lastBasis != basis {
			compatible = false
		}
		lastScope, lastBasis = scope, basis
		points = append(points, domain.NetWorthTrendPoint{
			DisplayValuation: display,
			CutoffAt:         snapshot.CutoffAt,
			LocalDate:        snapshot.LocalDate,
			NetWorth:         netWorth,
			Assets:           assets,
			Liabilities:      liabilities,
			Status:           status,
			Complete:         snapshot.Complete,
			MissingCount:     snapshot.MissingCount,
		})
	}
	if window.todayKey != "" && window.includeCurrent {
		current, err := s.currentNetWorthForTrend(ctx, window.origin.HouseholdID, window.todayKey, window.capturedAt)
		if err != nil {
			return domain.NetWorthTrend{}, err
		}
		point := domain.NetWorthTrendPoint{
			Current: true, DisplayValuation: current.display,
			CutoffAt:  current.valuationReadAt,
			LocalDate: window.todayKey, Complete: current.complete,
			MissingCount: current.missingCount, Status: domain.TrendPointIncomplete,
		}
		if current.complete {
			netWorth, err := domain.NewSignedMoney(current.netWorth, current.currency)
			if err != nil {
				return domain.NetWorthTrend{}, err
			}
			assets, err := domain.NewMoney(current.assets, current.currency)
			if err != nil {
				return domain.NetWorthTrend{}, err
			}
			liabilities, err := domain.NewMoney(current.liabilities, current.currency)
			if err != nil {
				return domain.NetWorthTrend{}, err
			}
			point.NetWorth = &netWorth
			point.Assets = &assets
			point.Liabilities = &liabilities
			point.Status = domain.TrendPointComplete
		}
		if len(points) > 0 {
			compatible = compatible && lastScope == current.displayScopeKey && lastBasis == current.displayBasisKey
		} else {
			firstScope, firstBasis = current.displayScopeKey, current.displayBasisKey
		}
		lastScope, lastBasis = current.displayScopeKey, current.displayBasisKey
		points = append(points, point)
	}
	if len(points) == 0 {
		return domain.NetWorthTrend{Range: trendRange, Currency: window.currency, CurrentDate: window.todayKey,
			ValuationTimezone: window.timezone, SummaryReason: "insufficient_history"}, nil
	}
	start, end, change, err := wealthTrendSummary(points, window.currency)
	if err != nil {
		return domain.NetWorthTrend{}, err
	}
	complete := true
	for _, point := range points {
		if !point.Complete {
			complete = false
		}
	}
	reason := ""
	if len(points) < 2 {
		reason = "insufficient_history"
	} else if start == nil || end == nil {
		reason = "missing_boundary"
	}
	var estimated *domain.SignedMoney
	if len(points) > 1 {
		first, last := points[0].DisplayValuation.NetWorth.Total, points[len(points)-1].DisplayValuation.NetWorth.Total
		if compatible && firstScope == lastScope && firstBasis == lastBasis && first != nil && last != nil && first.Currency == last.Currency {
			a, e1 := decimal.NewFromString(first.Amount)
			b, e2 := decimal.NewFromString(last.Amount)
			if e1 != nil || e2 != nil {
				return domain.NetWorthTrend{}, &domain.Error{Code: domain.ErrIntegrity, Message: "invalid display endpoint"}
			}
			v, e := domain.NewSignedMoney(b.Sub(a), window.currency)
			if e != nil {
				return domain.NetWorthTrend{}, e
			}
			estimated = &v
		}
	}
	return domain.NetWorthTrend{EstimatedChange: estimated, Range: trendRange, Currency: window.currency, Points: points, Start: start, End: end, Change: change,
		StartDate: points[0].LocalDate, EndDate: points[len(points)-1].LocalDate, Complete: complete, SummaryReason: reason,
		CurrentDate: window.todayKey, ValuationTimezone: window.timezone}, nil
}

func (s *Service) PortfolioTrend(ctx context.Context, trendRange domain.TrendRange) (domain.PortfolioTrend, error) {
	window, err := s.closedTrendWindow(ctx, trendRange)
	if err != nil {
		return domain.PortfolioTrend{}, err
	}
	if window == nil {
		return domain.PortfolioTrend{Range: trendRange}, nil
	}
	replay, err := s.portfolioScopeReplay(ctx, window)
	if err != nil {
		return domain.PortfolioTrend{}, err
	}
	points := make([]domain.PortfolioTrendPoint, 0, len(window.snapshots)+1)
	for _, snapshot := range window.snapshots {
		if snapshot.LocalDate >= window.todayKey {
			continue
		}
		if replay != nil && snapshot.ID != "" {
			point, err := s.replayPortfolioTrendPoint(ctx, window, replay, snapshot)
			if err != nil {
				return domain.PortfolioTrend{}, err
			}
			points = append(points, point)
			continue
		}
		point, include, err := portfolioPointFromSnapshot(snapshot, window.currency)
		if err != nil {
			return domain.PortfolioTrend{}, err
		}
		if include {
			if snapshot.Currency == "" {
				snapshot.Currency = window.currency
			}
			_, display, err := snapshotDisplay(snapshot, window.evidence)
			if err != nil {
				return domain.PortfolioTrend{}, err
			}
			point.DisplayValuation = display
			points = append(points, point)
		}
	}
	if window.todayKey != "" && window.includeCurrent {
		current, err := s.Portfolio(ctx, domain.AccountFilter{})
		if err != nil {
			return domain.PortfolioTrend{}, err
		}
		point, err := portfolioTrendValuation(current, window.todayKey, true)
		if err != nil {
			return domain.PortfolioTrend{}, err
		}
		points = append(points, point)
	}
	if len(points) == 0 {
		return domain.PortfolioTrend{Range: trendRange, Currency: window.currency}, nil
	}
	return domain.PortfolioTrend{Range: trendRange, Currency: window.currency, Points: points}, nil
}

// Net-worth snapshots omit accounts excluded from the household balance sheet.
// Portfolio still includes positions in those accounts. Use the existing replay
// only when an eligible investment account could be absent from those snapshots.
func (s *Service) portfolioScopeReplay(ctx context.Context, window *closedTrendWindow) (*HistoricalReplay, error) {
	if len(window.snapshots) == 0 {
		return nil, nil
	}
	accounts, err := s.ListAccounts(ctx, domain.AccountFilter{IncludeArchived: true})
	if err != nil {
		return nil, err
	}
	id := window.origin.HouseholdID
	candidates := make(map[domain.AccountID]bool)
	replayNeeded := false
	for _, record := range accounts {
		a := record.Account
		if a.TrackingMode == domain.TrackingHoldings && !a.IsLiability() {
			candidates[a.ID] = true
			replayNeeded = replayNeeded || !a.IncludeInNetWorth
		}
	}
	if len(candidates) == 0 {
		return nil, nil
	}
	if !replayNeeded {
		origin, err := s.repository.HistoryOriginData(ctx, window.origin.ID)
		if err != nil {
			return nil, err
		}
		for _, a := range origin.AccountStates {
			replayNeeded = replayNeeded || (candidates[a.AccountID] && !a.IncludeInNetWorth)
		}
	}
	if !replayNeeded {
		states, err := s.repository.ListAccountStateObservations(ctx, id)
		if err != nil {
			return nil, err
		}
		for _, a := range states {
			replayNeeded = replayNeeded || (candidates[a.AccountID] && !a.IncludeInNetWorth)
		}
	}
	if !replayNeeded {
		return nil, nil
	}
	batch, err := s.repository.LoadHistoricalSnapshotBatch(ctx, id, window.capturedAt)
	if err != nil {
		return nil, err
	}
	if batch.InputGeneration != window.inputGeneration {
		return nil, &domain.Error{Code: domain.ErrConflict, Message: "historical valuation inputs changed; retry the read"}
	}
	return &HistoricalReplay{repository: s.repository, batch: &batch, quotes: makeHistoricalQuoteCache(batch)}, nil
}

func (s *Service) replayPortfolioTrendPoint(ctx context.Context, window *closedTrendWindow, replay *HistoricalReplay, snap domain.DailyValuationSnapshot) (domain.PortfolioTrendPoint, error) {
	portfolio, err := replay.Snapshot(ctx, window.origin, snap.CutoffAt)
	if err != nil {
		return domain.PortfolioTrendPoint{}, err
	}
	valuation := NewValuationService(s.repository, func() time.Time { return snap.CutoffAt })
	valuation.SetFXProviderKey(s.FXProviderKey)
	valuation.SetHistorical(true)
	valuation.SetHistoricalMarketDate(snap.LocalDate)
	result, err := valuation.PortfolioSnapshot(portfolio)
	if err != nil {
		return domain.PortfolioTrendPoint{}, err
	}
	return portfolioTrendValuation(result, snap.LocalDate, false)
}

func portfolioTrendValuation(value domain.PortfolioValuation, date string, current bool) (domain.PortfolioTrendPoint, error) {
	point := domain.PortfolioTrendPoint{
		Current: current, LocalDate: date, DisplayValuation: value.DisplayValuation,
		Complete: value.Complete, MissingCount: len(value.MissingInputs), Status: domain.TrendPointIncomplete,
	}
	if value.Complete {
		point.Status = domain.TrendPointComplete
		if value.ValuedSubtotal != nil {
			money, err := domain.ParseMoney(value.ValuedSubtotal.Amount, value.ValuedSubtotal.Currency)
			if err != nil {
				return domain.PortfolioTrendPoint{}, err
			}
			point.ValuedSubtotal = &money
		}
	}
	return point, nil
}

type closedTrendWindow struct {
	inputGeneration int
	origin          *domain.HistoryOrigin
	evidence        snapshotDisplayEvidence
	capturedAt      time.Time
	includeCurrent  bool
	currency        domain.CurrencyCode
	timezone        string
	todayKey        string
	snapshots       []domain.DailyValuationSnapshot
}

type readOnlyTrendKey struct{}

// WithReadOnlyTrend excludes snapshot maintenance in a read-only desktop session.
// Dirty and unpublished days remain gaps. Other callers retain maintenance.
func WithReadOnlyTrend(ctx context.Context) context.Context {
	return context.WithValue(ctx, readOnlyTrendKey{}, true)
}

func (s *Service) closedTrendWindow(ctx context.Context, trendRange domain.TrendRange) (*closedTrendWindow, error) {
	household, err := s.repository.Household(ctx)
	if err != nil {
		return nil, err
	}
	if household == nil {
		return nil, nil
	}
	origin, err := s.repository.HistoryOrigin(ctx, household.ID)
	if err != nil {
		return nil, err
	}
	if origin == nil {
		return nil, missingHistoryOrigin()
	}
	window := &closedTrendWindow{origin: origin, currency: household.BaseCurrency, includeCurrent: true, capturedAt: s.clock(), timezone: origin.Timezone}
	location, err := time.LoadLocation(origin.Timezone)
	if err != nil {
		return nil, err
	}
	nowLocal := window.capturedAt.In(location)
	year, month, day := nowLocal.Date()
	// Calendar arithmetic uses UTC labels, never household midnight instants.
	// Missing midnight can normalize backward; a skipped day can stall AddDate.
	today := time.Date(year, month, day, 0, 0, 0, 0, time.UTC)
	window.todayKey = today.Format("2006-01-02")
	customFrom, customTo, custom := trendRange.DateBounds()
	if custom {
		window.includeCurrent = customFrom <= window.todayKey && customTo >= window.todayKey
	}
	originDate := origin.StartedAt.In(location).Format("2006-01-02")
	if originDate >= window.todayKey {
		return window, nil
	}
	originLabel, _ := time.Parse("2006-01-02", originDate)
	since, err := trendSince(trendRange, today, originLabel)
	if err != nil {
		return nil, err
	}
	if since.Before(originLabel) {
		since = originLabel
	}
	first := since
	last := today.AddDate(0, 0, -1)
	if custom && customTo < last.Format("2006-01-02") {
		last, _ = time.Parse("2006-01-02", customTo)
	}
	if first.After(last) {
		return window, nil
	}
	readOnly, _ := ctx.Value(readOnlyTrendKey{}).(bool)
	left := first.Format(time.DateOnly)
	if !readOnly {
		if err := s.ensureClosedDaySnapshots(ctx, left, last.Format(time.DateOnly)); err != nil {
			return nil, err
		}
	}
	// The repository filters local-date labels, independently of UTC offsets.
	sinceDate, _ := time.Parse("2006-01-02", first.Format("2006-01-02"))
	untilDate, _ := time.Parse("2006-01-02", last.Format("2006-01-02"))
	generationBefore, err := s.repository.DailySnapshotState(ctx, household.ID)
	if err != nil {
		return nil, err
	}
	snapshots, err := s.repository.ListDailyValuationSnapshots(ctx, household.ID, sinceDate, untilDate)
	if err != nil {
		return nil, err
	}
	if readOnly {
		_, generationAware := s.repository.(GenerationAwareSnapshotRepository)
		snapshots = slices.DeleteFunc(snapshots, func(snapshot domain.DailyValuationSnapshot) bool {
			return !usableDailySnapshot(snapshot, generationBefore, snapshot.LocalDate, left, generationAware)
		})
	}
	// Hydrate only selected immutable evidence, without panorama profile limits.
	if len(snapshots) > 0 {
		if reader, ok := s.repository.(snapshotQuoteEvidenceRepository); ok {
			facts, err := reader.ReadSnapshotQuoteEvidence(ctx, household.ID, snapshots)
			if err != nil {
				return nil, err
			}
			window.evidence = newSnapshotDisplayEvidence(domain.HistoricalSnapshotBatch{Portfolio: facts, InstrumentQuoteFacts: facts.InstrumentQuotes, FXQuoteFacts: facts.FXQuotes}, window.capturedAt, s.QuoteCacheTTL())
		}
	}
	window.evidence.ledgerLocation = location
	generationAfter, err := s.repository.DailySnapshotState(ctx, household.ID)
	if err != nil {
		return nil, err
	}
	if generationBefore.InputGeneration != generationAfter.InputGeneration {
		return nil, &domain.Error{Code: domain.ErrConflict, Message: "historical valuation inputs changed; retry the read"}
	}
	window.inputGeneration = generationAfter.InputGeneration
	byDate := make(map[string]domain.DailyValuationSnapshot, len(snapshots))
	for _, snapshot := range snapshots {
		normalizeSnapshotZeroCash(&snapshot)
		byDate[snapshot.LocalDate] = snapshot
	}
	for cursor := first; !cursor.After(last); cursor = cursor.AddDate(0, 0, 1) {
		key := cursor.Format("2006-01-02")
		if snapshot, ok := byDate[key]; ok {
			window.snapshots = append(window.snapshots, snapshot)
			continue
		}
		// A missing day is a first-class gap, never a zero-valued snapshot.
		window.snapshots = append(window.snapshots, domain.DailyValuationSnapshot{LocalDate: key, Currency: window.currency, MissingCount: 1})
	}
	return window, nil
}

func trendSince(trendRange domain.TrendRange, today, origin time.Time) (time.Time, error) {
	if from, _, ok := trendRange.DateBounds(); ok {
		return time.ParseInLocation("2006-01-02", from, today.Location())
	}
	switch trendRange {
	case domain.Trend30Days:
		return today.AddDate(0, 0, -29), nil
	case domain.TrendYearToDate:
		return time.Date(today.Year(), time.January, 1, 0, 0, 0, 0, today.Location()), nil
	case domain.TrendOneYear:
		return today.AddDate(0, 0, -364), nil
	case domain.TrendAllTime:
		return origin, nil
	default:
		return time.Time{}, &domain.Error{Code: domain.ErrValidation, Field: "range", Message: "trend range is not supported"}
	}
}

func wealthTrendSummary(points []domain.NetWorthTrendPoint, currency domain.CurrencyCode) (*domain.SignedMoney, *domain.SignedMoney, *domain.SignedMoney, error) {
	if len(points) == 0 {
		return nil, nil, nil, nil
	}
	var start, end *domain.SignedMoney
	if points[0].Complete {
		start = points[0].NetWorth
	}
	if points[len(points)-1].Complete {
		end = points[len(points)-1].NetWorth
	}
	if len(points) < 2 || start == nil || end == nil {
		return start, end, nil, nil
	}
	change, err := domain.NewSignedMoney(end.Amount().Sub(start.Amount()), currency)
	if err != nil {
		return nil, nil, nil, err
	}
	return start, end, &change, nil
}

func portfolioPointFromSnapshot(snapshot domain.DailyValuationSnapshot, currency domain.CurrencyCode) (domain.PortfolioTrendPoint, bool, error) {
	if snapshot.ID == "" {
		return domain.PortfolioTrendPoint{LocalDate: snapshot.LocalDate, Status: domain.TrendPointMissing, MissingCount: 1}, true, nil
	}
	valued := decimal.Zero
	missing := 0
	hasInstrument := false
	for _, item := range snapshot.Items {
		if item.InstrumentID == nil || snapshotItemIsKnownZero(item) {
			continue
		}
		hasInstrument = true
		exact := snapshotItemBaseAmountString(item)
		if exact != "" {
			amount, parseErr := decimal.NewFromString(exact)
			if parseErr != nil {
				return domain.PortfolioTrendPoint{}, false, &domain.Error{Code: domain.ErrIntegrity, Message: "stored snapshot base amount is invalid"}
			}
			valued = valued.Add(amount)
		}
		if !item.Complete || exact == "" {
			missing++
		}
	}
	if !hasInstrument {
		return domain.PortfolioTrendPoint{}, false, nil
	}
	if missing > 0 {
		return domain.PortfolioTrendPoint{LocalDate: snapshot.LocalDate, Status: domain.TrendPointIncomplete, MissingCount: missing}, true, nil
	}
	money, err := domain.NewMoney(valued, currency)
	if err != nil {
		return domain.PortfolioTrendPoint{}, false, err
	}
	return domain.PortfolioTrendPoint{
		LocalDate:      snapshot.LocalDate,
		ValuedSubtotal: &money,
		Status:         domain.TrendPointComplete,
		Complete:       true,
	}, true, nil
}

// ensureClosedDaySnapshots retains the caller's inclusive local-date contract.
// Analysis supplies its predecessor (or origin); trends supply their chart window.
func (s *Service) ensureClosedDaySnapshots(ctx context.Context, startDate, endDate string) error {
	if startDate == "" || endDate == "" || startDate > endDate {
		return nil
	}
	return s.withSnapshotMaintenance(ctx, func(ctx context.Context) error {
		household, err := s.requireHousehold(ctx)
		if err != nil {
			return err
		}
		return s.ensureSnapshotCoverage(ctx, household.ID, startDate, endDate)
	})
}

type snapshotQuoteEvidenceRepository interface {
	ReadSnapshotQuoteEvidence(context.Context, domain.HouseholdID, []domain.DailyValuationSnapshot) (domain.PortfolioSnapshot, error)
}

type liveNetWorthCacheEntry struct {
	householdID      domain.HouseholdID
	currency         domain.CurrencyCode
	todayKey         string
	valuationReadAt  time.Time
	complete         bool
	missingCount     int
	netWorth         decimal.Decimal
	assets           decimal.Decimal
	liabilities      decimal.Decimal
	display          domain.HouseholdDisplayValuation
	displayScopeKey  string
	displayBasisKey  string
	stamp            readCacheStamp
	fxProviderKey    string
	quoteCacheTTL    time.Duration
	nextTransitionAt time.Time
}

func (s *Service) storeLiveNetWorthCache(entry *liveNetWorthCacheEntry) {
	if s == nil || entry == nil {
		return
	}
	copied := *entry
	copied.display = cloneHouseholdDisplayValuation(entry.display)
	s.liveNetWorthMu.Lock()
	s.liveNetWorth = &copied
	s.liveNetWorthMu.Unlock()
}

func (s *Service) clearLiveNetWorthCache() {
	if s == nil {
		return
	}
	s.liveNetWorthMu.Lock()
	s.liveNetWorth = nil
	s.liveNetWorthMu.Unlock()
}

func (s *Service) cachedLiveNetWorth(ctx context.Context, householdID domain.HouseholdID, todayKey string, capturedAt time.Time) (*liveNetWorthCacheEntry, bool) {
	s.liveNetWorthMu.Lock()
	entry := s.liveNetWorth
	s.liveNetWorthMu.Unlock()
	if entry == nil || entry.householdID != householdID || entry.todayKey != todayKey {
		return nil, false
	}
	if entry.fxProviderKey != s.FXProviderKey() || entry.quoteCacheTTL != s.QuoteCacheTTL() {
		return nil, false
	}
	if capturedAt.Before(entry.valuationReadAt) {
		return nil, false
	}
	if !entry.nextTransitionAt.IsZero() && !capturedAt.Before(entry.nextTransitionAt) {
		return nil, false
	}
	stamp, err := s.readCacheStamp(ctx)
	if err != nil || !stamp.hasDBVersion || stamp != entry.stamp {
		return nil, false
	}
	copied := *entry
	copied.display = cloneHouseholdDisplayValuation(entry.display)
	return &copied, true
}

func (s *Service) currentNetWorthForTrend(ctx context.Context, householdID domain.HouseholdID, todayKey string, capturedAt time.Time) (*liveNetWorthCacheEntry, error) {
	if cached, ok := s.cachedLiveNetWorth(ctx, householdID, todayKey, capturedAt); ok {
		return cached, nil
	}
	current, err := s.overviewAtWithOptions(ctx, domain.AccountFilter{}, capturedAt, false)
	if err != nil {
		return nil, err
	}
	return &liveNetWorthCacheEntry{
		householdID:     householdID,
		currency:        current.Currency,
		todayKey:        current.ValuationReadDate,
		valuationReadAt: current.ValuationReadAt,
		complete:        current.Complete,
		missingCount:    len(current.MissingInputs),
		netWorth:        current.NetWorth,
		assets:          current.Assets,
		liabilities:     current.Liabilities,
		display:         current.DisplayValuation,
		displayScopeKey: current.DisplayScopeKey,
		displayBasisKey: current.DisplayBasisKey,
	}, nil
}

// nextValuationFreshnessTransition returns the earliest instant at which any
// non-manual quote used in valuations would change freshness classification
// (fresh/delayed -> stale at QuotedAt+ttl, or future-skewed -> valid at
// QuotedAt-QuoteClockSkewTolerance). Returns zero when no future transition exists.
func nextValuationFreshnessTransition(valuations []domain.AccountValuation, ttl time.Duration) time.Time {
	if ttl <= 0 {
		ttl = 12 * time.Hour
	}
	var earliest time.Time
	consider := func(at time.Time) {
		if at.IsZero() {
			return
		}
		if earliest.IsZero() || at.Before(earliest) {
			earliest = at
		}
	}
	for _, valuation := range valuations {
		if !domain.AccountEligibleForNetWorth(valuation.Account) {
			continue
		}
		for _, component := range valuation.Components {
			for _, evidence := range []*domain.QuoteEvidenceView{component.PriceEvidence, component.FXEvidence} {
				if evidence == nil || evidence.Source == domain.QuoteSourceManual || evidence.Freshness == domain.FreshnessManual || evidence.ClosedCarry || evidence.QuotedAt.IsZero() {
					continue
				}
				switch evidence.Freshness {
				case domain.FreshnessStale:
					// Already stale; remains stale as time advances.
				case domain.FreshnessUnavailable:
					if !evidence.QuotedAt.Before(domain.ProviderObservationEarliest()) {
						consider(evidence.QuotedAt.Add(-domain.QuoteClockSkewTolerance))
					}
				default:
					consider(evidence.QuotedAt.Add(ttl))
				}
			}
		}
	}
	return earliest
}

func cloneHouseholdDisplayValuation(src domain.HouseholdDisplayValuation) domain.HouseholdDisplayValuation {
	return domain.HouseholdDisplayValuation{
		Assets:      cloneValuationAmount(src.Assets),
		Liabilities: cloneValuationAmount(src.Liabilities),
		NetWorth:    cloneValuationAmount(src.NetWorth),
	}
}

func cloneValuationAmount(src domain.ValuationAmount) domain.ValuationAmount {
	out := src
	if src.Total != nil {
		copied := *src.Total
		out.Total = &copied
	}
	if src.KnownSubtotal != nil {
		copied := *src.KnownSubtotal
		out.KnownSubtotal = &copied
	}
	out.Quality = cloneValuationQuality(src.Quality)
	return out
}

func cloneValuationQuality(src domain.ValuationQuality) domain.ValuationQuality {
	out := src
	if src.OldestCarriedMarketDate != nil {
		copied := *src.OldestCarriedMarketDate
		out.OldestCarriedMarketDate = &copied
	}
	if src.OldestMarketDate != nil {
		copied := *src.OldestMarketDate
		out.OldestMarketDate = &copied
	}
	if src.NewestMarketDate != nil {
		copied := *src.NewestMarketDate
		out.NewestMarketDate = &copied
	}
	if src.Reasons != nil {
		copied := make([]domain.ValuationReason, len(src.Reasons))
		copy(copied, src.Reasons)
		out.Reasons = copied
	}
	return out
}
