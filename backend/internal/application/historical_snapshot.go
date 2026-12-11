package application

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"sort"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

type historicalQuoteCacheKey struct{}
type historicalSnapshotBatchKey struct{}

type historicalQuoteCache struct {
	instrumentQuotes map[domain.InstrumentID][]domain.InstrumentQuote
	fxQuotes         []domain.FXQuote
}

// BuildDailyValuationSnapshot reconstructs a closed local day from the
// Starting point plus immutable Activities. Transactions and positions use the
// household-local cutoff; daily market data is resolved by the requested local
// market-date label so an exchange close after household midnight is still
// eligible for that exchange's labelled trading day.
func (s *Service) BuildDailyValuationSnapshot(ctx context.Context, localDate string) (domain.DailyValuationSnapshot, bool, error) {
	var origin *domain.HistoryOrigin
	var err error
	expectedGeneration := -1
	resolverPolicy := domain.MarketDataResolverPolicy
	if batch, ok := ctx.Value(historicalSnapshotBatchKey{}).(*domain.HistoricalSnapshotBatch); ok && batch != nil {
		origin = &batch.Origin
		expectedGeneration = batch.InputGeneration
	} else {
		origin, err = s.HistoryOrigin(ctx)
		if err != nil {
			return domain.DailyValuationSnapshot{}, false, err
		}
		if origin == nil {
			return domain.DailyValuationSnapshot{}, false, &domain.Error{Code: domain.ErrMissingHistoryOrigin, Message: "ledger history origin is missing"}
		}
		state, stateErr := s.repository.DailySnapshotState(ctx, origin.HouseholdID)
		if stateErr != nil {
			return domain.DailyValuationSnapshot{}, false, stateErr
		}
		expectedGeneration = state.InputGeneration
	}
	location, err := time.LoadLocation(origin.Timezone)
	if err != nil {
		return domain.DailyValuationSnapshot{}, false, &domain.Error{Code: domain.ErrHistoryTimezoneRequired, Message: "stored Household timezone is invalid"}
	}
	parsedDate, err := time.Parse("2006-01-02", localDate)
	if err != nil || parsedDate.Format("2006-01-02") != localDate {
		return domain.DailyValuationSnapshot{}, false, &domain.Error{Code: domain.ErrValidation, Field: "localDate", Message: "local date must use YYYY-MM-DD"}
	}
	if localDate >= s.clock().In(location).Format("2006-01-02") {
		return domain.DailyValuationSnapshot{}, false, &domain.Error{Code: domain.ErrInvalidChangeTime, Field: "localDate", Message: "today is not a closed day"}
	}
	originDate := origin.StartedAt.In(location).Format("2006-01-02")
	if localDate < originDate {
		return domain.DailyValuationSnapshot{}, false, &domain.Error{Code: domain.ErrInvalidChangeTime, Field: "localDate", Message: "snapshot date precedes the Starting point"}
	}
	cutoff, err := historicalOverviewDayCutoff(parsedDate, location)
	if err != nil {
		return domain.DailyValuationSnapshot{}, false, err
	}
	snapshot, err := s.valueHistoricalSnapshot(ctx, origin, cutoff, localDate)
	if err != nil {
		return domain.DailyValuationSnapshot{}, false, err
	}
	snapshot.InputGeneration = expectedGeneration
	snapshot.ResolverPolicyVersion = resolverPolicy
	var appended bool
	ctx, unlock, err := s.beginWrite(ctx)
	if err != nil {
		return domain.DailyValuationSnapshot{}, false, err
	}
	if generationRepo, ok := s.repository.(GenerationAwareSnapshotRepository); ok && expectedGeneration >= 0 {
		appended, err = generationRepo.SaveDailyValuationSnapshotAndMarkCompletedAtGeneration(ctx, snapshot, s.clock(), expectedGeneration)
	} else {
		appended, err = s.repository.SaveDailyValuationSnapshotAndMarkCompleted(ctx, snapshot, s.clock())
	}
	unlock()
	if err == nil && appended {
		s.invalidateAnalysis()
	}
	return snapshot, appended, err
}

// valueHistoricalSnapshot only reads facts; it also values the Starting point
// without inserting a fictitious pre-history daily snapshot.
func (s *Service) valueHistoricalSnapshot(ctx context.Context, origin *domain.HistoryOrigin, cutoff time.Time, localDate string) (domain.DailyValuationSnapshot, error) {
	portfolio, err := s.historicalPortfolioSnapshot(ctx, origin, cutoff)
	if err != nil {
		return domain.DailyValuationSnapshot{}, err
	}
	return s.valueHistoricalPortfolioSnapshot(portfolio, cutoff, localDate)
}

func (s *Service) valueHistoricalPortfolioSnapshot(portfolio domain.PortfolioSnapshot, cutoff time.Time, localDate string) (domain.DailyValuationSnapshot, error) {
	// PortfolioSnapshot intentionally reports investment totals only. For a
	// daily balance-sheet snapshot, value every account and sign liabilities.
	valuation := NewValuationService(s.repository, func() time.Time { return cutoff })
	valuation.SetFXProviderKey(s.FXProviderKey)
	valuation.SetHistorical(true)
	valuation.SetHistoricalMarketDate(localDate)
	valuedAccounts, _, err := valuation.ValueAccounts(portfolio)
	if err != nil {
		return domain.DailyValuationSnapshot{}, err
	}
	assets, liabilities := decimal.Zero, decimal.Zero
	complete := true
	items := make([]domain.DailyValuationSnapshotItem, 0)
	eligibleMissing := 0
	baseCurrency := portfolio.Household.BaseCurrency
	for _, account := range valuedAccounts {
		if !domain.AccountEligibleForNetWorth(account.Account) {
			continue
		}
		if !account.Complete {
			complete = false
		}
		eligibleMissing += len(account.MissingInputs)
		for _, component := range account.Components {
			componentMissing := missingForComponent(component, account.MissingInputs)
			item := domain.DailyValuationSnapshotItem{ID: domain.NewDailyValuationSnapshotItemID(), AccountID: account.Account.ID, HoldingID: component.HoldingID, NativeAmount: component.NativeAmount, NativeCurrency: component.NativeCurrency, Complete: component.Available && len(componentMissing) == 0, InstrumentID: component.InstrumentID, StateObservationID: component.StateObservationID, PreferenceObservationID: component.PreferenceObservationID, FXPreferenceObservationID: component.FXPreferenceObservationID}
			if err := item.ValidateNativeAccountAmount(account.Account.AccountType); err != nil {
				return domain.DailyValuationSnapshot{}, err
			}
			if component.PriceEvidence != nil && component.PriceEvidence.ObservationID != "" {
				quoteID := component.PriceEvidence.ObservationID
				item.QuoteID = &quoteID
			}
			if component.FXEvidence != nil && component.FXEvidence.ObservationID != "" {
				fxQuoteID := component.FXEvidence.ObservationID
				item.FXQuoteID = &fxQuoteID
			}
			if component.BaseAmountExact != "" {
				exact, parseErr := domain.ParseAccountBaseAmount(component.BaseAmountExact, account.Account.AccountType)
				if parseErr != nil {
					return domain.DailyValuationSnapshot{}, parseErr
				}
				item.BaseAmountExact = exact
				amount, amountErr := decimal.NewFromString(exact)
				if amountErr != nil {
					return domain.DailyValuationSnapshot{}, &domain.Error{Code: domain.ErrIntegrity, Message: "historical base amount is invalid"}
				}
				rounded, roundErr := domain.NewAccountAmount(amount, baseCurrency, account.Account.AccountType)
				if roundErr != nil {
					return domain.DailyValuationSnapshot{}, roundErr
				}
				item.BaseAmount = &rounded
				if component.Available {
					projection := account.Account.ProjectBalance(amount)
					if projection.Role.IsLiability() {
						liabilities = liabilities.Add(projection.Magnitude)
					} else {
						assets = assets.Add(projection.Magnitude)
					}
				}
			}
			if !item.Complete {
				reason := missingReason(component, componentMissing)
				item.MissingReason = &reason
			}
			if account.Account.TrackingMode != domain.TrackingHoldings {
				item.ClassificationBasis = domain.ClassificationCurrentMetadataDerived
			}
			items = append(items, item)
		}
	}
	if len(portfolio.ReplayFundingGaps) > 0 {
		var extra int
		items, extra = annotateReplayFundingGaps(items, portfolio.ReplayFundingGaps)
		complete = false
		eligibleMissing += extra
	}
	assetsMoney, err := domain.NewMoney(assets, baseCurrency)
	if err != nil {
		return domain.DailyValuationSnapshot{}, err
	}
	liabilitiesMoney, err := domain.NewMoney(liabilities, baseCurrency)
	if err != nil {
		return domain.DailyValuationSnapshot{}, err
	}
	netWorthMoney, err := domain.NewSignedMoney(assets.Sub(liabilities), baseCurrency)
	if err != nil {
		return domain.DailyValuationSnapshot{}, err
	}
	hash := snapshotContentHash(localDate, cutoff, assetsMoney, liabilitiesMoney, netWorthMoney, items)
	snapshot := domain.DailyValuationSnapshot{ID: domain.NewDailyValuationSnapshotID(), HouseholdID: portfolio.Household.ID, LocalDate: localDate, CutoffAt: cutoff, ContentHash: hash, AssetsAmount: &assetsMoney, LiabilitiesAmount: &liabilitiesMoney, NetWorthAmount: &netWorthMoney, Currency: baseCurrency, Complete: complete && eligibleMissing == 0, ComponentCount: len(items), MissingCount: eligibleMissing, GenerationReason: "manual", CreatedAt: s.clock(), InputGeneration: 0, ResolverPolicyVersion: domain.MarketDataResolverPolicy, Items: items}
	return snapshot, nil
}

func makeHistoricalQuoteCache(batch domain.HistoricalSnapshotBatch) *historicalQuoteCache {
	cache := &historicalQuoteCache{instrumentQuotes: make(map[domain.InstrumentID][]domain.InstrumentQuote), fxQuotes: batch.FXQuoteFacts}
	for _, quote := range batch.InstrumentQuoteFacts {
		cache.instrumentQuotes[quote.InstrumentID] = append(cache.instrumentQuotes[quote.InstrumentID], quote)
	}
	return cache
}

func (s *Service) historicalPortfolioSnapshot(ctx context.Context, origin *domain.HistoryOrigin, cutoff time.Time) (domain.PortfolioSnapshot, error) {
	var batch *domain.HistoricalSnapshotBatch
	if value, ok := ctx.Value(historicalSnapshotBatchKey{}).(*domain.HistoricalSnapshotBatch); ok {
		batch = value
	}
	quotes, _ := ctx.Value(historicalQuoteCacheKey{}).(*historicalQuoteCache)
	return HistoricalReplay{repository: s.repository, batch: batch, quotes: quotes}.Snapshot(ctx, origin, cutoff)
}

// v4 resolves civil date labels across missing/repeated midnight and skipped
// days. Older snapshots are rebuilt append-only; ledger facts are unchanged.
const snapshotContentHashVersion = "v4"

// Only funding-gap snapshots need a new hash namespace for attribution. Keep
// unrelated history reusable; normal requested-range coverage rebuilds old gaps.
const fundingGapSnapshotHashPrefix = snapshotContentHashVersion + ":funding-v2:"

func snapshotContentHash(localDate string, cutoff time.Time, assets, liabilities domain.Money, netWorth domain.SignedMoney, items []domain.DailyValuationSnapshotItem) string {
	sort.Slice(items, func(i, j int) bool {
		return snapshotItemSortKey(items[i]) < snapshotItemSortKey(items[j])
	})
	hash := sha256.New()
	fmt.Fprintf(hash, "%s|%s|%s|%s|%s|%s", localDate, cutoff.UTC().Format(time.RFC3339Nano), assets.CanonicalAmount(), liabilities.CanonicalAmount(), netWorth.CanonicalAmount(), assets.Currency().String())
	for _, item := range items {
		fmt.Fprintf(hash, "|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%t|%s", item.AccountID.String(), snapshotItemHoldingIDString(item), snapshotItemInstrumentIDString(item), snapshotItemStateObservationIDString(item), snapshotItemPreferenceObservationIDString(item), snapshotItemFXPreferenceObservationIDString(item), item.NativeAmount, item.NativeCurrency.String(), snapshotItemBaseAmountString(item), snapshotItemQuoteIDString(item), snapshotItemFXQuoteIDString(item), item.Complete, snapshotItemMissingReasonString(item))
	}
	prefix := snapshotContentHashVersion + ":"
	if fundingGapItemReason(items...) != "" {
		prefix = fundingGapSnapshotHashPrefix
	}
	return prefix + hex.EncodeToString(hash.Sum(nil))
}

func snapshotHashNeedsRebuild(contentHash string) bool {
	return !strings.HasPrefix(contentHash, snapshotContentHashVersion+":")
}

func snapshotNeedsRebuild(snapshot domain.DailyValuationSnapshot) bool {
	return snapshotHashNeedsRebuild(snapshot.ContentHash) ||
		(fundingGapItemReason(snapshot.Items...) != "" && !strings.HasPrefix(snapshot.ContentHash, fundingGapSnapshotHashPrefix))
}

func snapshotItemSortKey(item domain.DailyValuationSnapshotItem) string {
	return fmt.Sprintf("%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%t|%s", item.AccountID.String(), snapshotItemHoldingIDString(item), snapshotItemInstrumentIDString(item), snapshotItemStateObservationIDString(item), snapshotItemPreferenceObservationIDString(item), snapshotItemFXPreferenceObservationIDString(item), item.NativeAmount, item.NativeCurrency.String(), snapshotItemBaseAmountString(item), snapshotItemQuoteIDString(item), snapshotItemFXQuoteIDString(item), item.Complete, snapshotItemMissingReasonString(item))
}

func snapshotItemHoldingIDString(item domain.DailyValuationSnapshotItem) string {
	if item.HoldingID == nil {
		return ""
	}
	return item.HoldingID.String()
}

func snapshotItemInstrumentIDString(item domain.DailyValuationSnapshotItem) string {
	if item.InstrumentID == nil {
		return ""
	}
	return item.InstrumentID.String()
}

func snapshotItemQuoteIDString(item domain.DailyValuationSnapshotItem) string {
	if item.QuoteID == nil {
		return ""
	}
	return *item.QuoteID
}

func snapshotItemStateObservationIDString(item domain.DailyValuationSnapshotItem) string {
	if item.StateObservationID == nil {
		return ""
	}
	return item.StateObservationID.String()
}

func snapshotItemPreferenceObservationIDString(item domain.DailyValuationSnapshotItem) string {
	if item.PreferenceObservationID == nil {
		return ""
	}
	return item.PreferenceObservationID.String()
}

func snapshotItemFXQuoteIDString(item domain.DailyValuationSnapshotItem) string {
	if item.FXQuoteID == nil {
		return ""
	}
	return *item.FXQuoteID
}

func snapshotItemFXPreferenceObservationIDString(item domain.DailyValuationSnapshotItem) string {
	if item.FXPreferenceObservationID == nil {
		return ""
	}
	return item.FXPreferenceObservationID.String()
}

func snapshotItemMissingReasonString(item domain.DailyValuationSnapshotItem) string {
	if item.MissingReason == nil {
		return ""
	}
	return *item.MissingReason
}

func missingForComponent(component domain.ValuationComponent, missing []domain.MissingInputView) []domain.MissingInputView {
	result := make([]domain.MissingInputView, 0)
	for _, item := range missing {
		if item.AccountID != component.AccountID {
			continue
		}
		if component.InstrumentID != nil {
			if item.InstrumentID != nil && *item.InstrumentID == *component.InstrumentID {
				result = append(result, item)
			}
			continue
		}
		if item.InstrumentID == nil && (item.QuoteCurrency == "" || item.QuoteCurrency == component.NativeCurrency) {
			result = append(result, item)
		}
	}
	return result
}

const snapshotHoldingAmountMissingReason = "holding amount exceeds the supported range"
const snapshotHistoryCoverageMissingReason = "historical market-data coverage is unverified"

func missingReason(component domain.ValuationComponent, missing []domain.MissingInputView) string {
	holdingAmount, coverage := false, false
	for _, item := range missing {
		holdingAmount = holdingAmount || item.Kind == domain.MissingHoldingAmount
		coverage = coverage || item.Kind == domain.MissingHistoryCoverage
	}
	if holdingAmount {
		reason := snapshotHoldingAmountMissingReason
		if coverage {
			reason += "; " + snapshotHistoryCoverageMissingReason
		}
		return reason
	}
	if coverage {
		return snapshotHistoryCoverageMissingReason
	}
	if component.InstrumentID != nil {
		return "missing instrument price or FX rate"
	}
	return "missing account value or FX rate"
}

func snapshotItemBaseAmountString(item domain.DailyValuationSnapshotItem) string {
	if item.BaseAmountExact != "" {
		return item.BaseAmountExact
	}
	if item.BaseAmount == nil {
		return ""
	}
	return item.BaseAmount.CanonicalAmount()
}

func snapshotItemIsKnownZero(item domain.DailyValuationSnapshotItem) bool {
	if item.NativeAmount != "0" {
		return false
	}
	base := snapshotItemBaseAmountString(item)
	if item.Complete {
		return base == "0"
	}
	// In older snapshots, a known zero account balance could lack a base
	// amount only because conversion incorrectly demanded an FX observation.
	return item.HoldingID == nil && item.InstrumentID == nil && (base == "" || base == "0") &&
		item.MissingReason != nil && (*item.MissingReason == snapshotHistoryCoverageMissingReason ||
		*item.MissingReason == "missing account value or FX rate")
}

func normalizeSnapshotZeroCash(snapshot *domain.DailyValuationSnapshot) {
	for i := range snapshot.Items {
		item := &snapshot.Items[i]
		if item.Complete || !snapshotItemIsKnownZero(*item) {
			continue
		}
		item.Complete, item.BaseAmountExact, item.MissingReason, item.FXQuoteID = true, "0", nil, nil
		if snapshot.MissingCount > 0 {
			snapshot.MissingCount--
			snapshot.Complete = snapshot.MissingCount == 0
		}
	}
}

func (s *Service) RebuildHistoricalSnapshots(ctx context.Context, startDate, endDate string) (int, error) {
	start, end, err := snapshotDateBounds(startDate, endDate)
	if err != nil {
		return 0, err
	}
	if end.After(start.AddDate(0, 0, snapshotChunkDays-1)) {
		return 0, &domain.Error{Code: domain.ErrValidation, Field: "dateRange", Message: "a snapshot rebuild is limited to 31 days"}
	}
	origin, location, err := s.snapshotRebuildContext(ctx, startDate, endDate)
	if err != nil {
		return 0, err
	}
	dates, cutoff, err := snapshotRebuildDates(ctx, start, end, location)
	if err != nil || len(dates) == 0 {
		return 0, err
	}
	batch, err := s.repository.LoadHistoricalSnapshotBatch(ctx, origin.HouseholdID, cutoff)
	if err != nil {
		return 0, err
	}
	ctx = context.WithValue(ctx, historicalQuoteCacheKey{}, makeHistoricalQuoteCache(batch))
	ctx = context.WithValue(ctx, historicalSnapshotBatchKey{}, &batch)
	appended := 0
	for _, date := range dates {
		if err := ctx.Err(); err != nil {
			return appended, err
		}
		_, changed, buildErr := s.BuildDailyValuationSnapshot(ctx, date)
		if buildErr != nil {
			return appended, buildErr
		}
		if changed {
			appended++
		}
	}
	return appended, nil
}

const snapshotChunkDays = 31

func snapshotDateBounds(startDate, endDate string) (time.Time, time.Time, error) {
	start, err := time.Parse("2006-01-02", startDate)
	if err != nil {
		return time.Time{}, time.Time{}, &domain.Error{Code: domain.ErrValidation, Field: "dateRange", Message: "snapshot date range is invalid"}
	}
	end, err := time.Parse("2006-01-02", endDate)
	if err != nil || end.Before(start) {
		return time.Time{}, time.Time{}, &domain.Error{Code: domain.ErrValidation, Field: "dateRange", Message: "snapshot date range is invalid"}
	}
	return start, end, nil
}

func (s *Service) snapshotRebuildContext(ctx context.Context, startDate, endDate string) (*domain.HistoryOrigin, *time.Location, error) {
	origin, err := s.HistoryOrigin(ctx)
	if err != nil {
		return nil, nil, err
	}
	if origin == nil {
		return nil, nil, &domain.Error{Code: domain.ErrMissingHistoryOrigin, Message: "ledger history origin is missing"}
	}
	location, err := time.LoadLocation(origin.Timezone)
	if err != nil {
		return nil, nil, &domain.Error{Code: domain.ErrHistoryTimezoneRequired, Message: "stored Household timezone is invalid"}
	}
	if startDate < origin.StartedAt.In(location).Format("2006-01-02") || endDate >= s.clock().In(location).Format("2006-01-02") {
		return nil, nil, &domain.Error{Code: domain.ErrInvalidChangeTime, Field: "dateRange", Message: "snapshot range must contain closed dates on or after the Starting point"}
	}
	return origin, location, nil
}

func snapshotRebuildDates(ctx context.Context, start, end time.Time, location *time.Location) ([]string, time.Time, error) {
	// Preflight every UTC label before writing. A date-line jump leaves a gap;
	// resolving local midnights would normalize it into a different date.
	dates := make([]string, 0, snapshotChunkDays)
	var cutoff time.Time
	for day := start; !day.After(end); day = day.AddDate(0, 0, 1) {
		if err := ctx.Err(); err != nil {
			return nil, time.Time{}, err
		}
		resolved, resolveErr := historicalOverviewDayCutoff(day, location)
		if nonexistentHistoricalCivilDate(resolveErr) {
			continue
		}
		if resolveErr != nil {
			return nil, time.Time{}, resolveErr
		}
		cutoff = resolved
		dates = append(dates, day.Format("2006-01-02"))
	}
	return dates, cutoff, nil
}

func nonexistentHistoricalCivilDate(err error) bool {
	var problem *domain.Error
	return errors.As(err, &problem) && problem.Code == domain.ErrInvalidChangeTime && problem.Field == "localDate"
}

func (s *Service) CompleteDailySnapshotRange(ctx context.Context, householdID domain.HouseholdID, targetDate string) error {
	err := s.WithWrite(ctx, func(ctx context.Context) error {
		return s.repository.CompleteDailySnapshotRange(ctx, householdID, targetDate, s.clock())
	})
	if err == nil {
		s.invalidateAnalysis()
	}
	return err
}

func (s *Service) DailySnapshotState(ctx context.Context, householdID domain.HouseholdID) (domain.DailySnapshotState, error) {
	return s.repository.DailySnapshotState(ctx, householdID)
}
