package application

import (
	"sort"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

// AnalysisInputs is the immutable read set consumed by the analysis kernel.
// Keeping the pure input type public makes the calculation independently
// testable without opening a database, while AnalysisService supplies it from
// the repository in one application-level read flow.
type AnalysisInputs struct {
	Origin           domain.HistoryOrigin
	Portfolio        domain.PortfolioSnapshot
	Snapshots        []domain.DailyValuationSnapshot
	Activities       []domain.Activity
	InstrumentQuotes []domain.InstrumentQuote
	FXQuotes         []domain.FXQuote
}

type analysisUniverse struct {
	activities              map[domain.ActivityID]domain.Activity
	displayEvidence         snapshotDisplayEvidence
	activityPresence        map[componentActivityKey]bool
	activityChecked         map[componentActivityKey]bool
	stampedQuotes           map[stampedInstrumentQuoteKey]*domain.InstrumentQuote
	stampedFXQuotes         map[string]*domain.FXQuote
	context                 domain.ResolvedAnalysisContext
	accounts                map[domain.AccountID]domain.Account
	ownership               map[domain.AccountID]domain.Ownership
	instruments             map[domain.InstrumentID]domain.Instrument
	holdings                map[domain.HoldingID]domain.Holding
	componentKeys           map[string]struct{}
	investmentComponentKeys map[string]struct{}
	unknownAccountDates     map[string]struct{}
}

func resolveAnalysisUniverse(input AnalysisInputs, query domain.AnalysisQuery) (analysisUniverse, error) {
	if input.Portfolio.Household == nil {
		return analysisUniverse{}, &domain.Error{Code: domain.ErrNotFound, Message: "household was not found"}
	}
	if err := query.Validate(); err != nil {
		return analysisUniverse{}, err
	}
	accounts := make(map[domain.AccountID]domain.Account, len(input.Portfolio.Accounts))
	ownership := make(map[domain.AccountID]domain.Ownership, len(input.Portfolio.Accounts))
	for _, record := range input.Portfolio.Accounts {
		accounts[record.Account.ID] = record.Account
		ownership[record.Account.ID] = record.Ownership
	}
	instruments := make(map[domain.InstrumentID]domain.Instrument, len(input.Portfolio.Instruments))
	for _, instrument := range input.Portfolio.Instruments {
		instruments[instrument.ID] = instrument
	}
	holdings := make(map[domain.HoldingID]domain.Holding, len(input.Portfolio.Holdings))
	for _, holding := range input.Portfolio.Holdings {
		holdings[holding.ID] = holding
	}

	componentsByKey := make(map[string]domain.ComponentID)
	type exposureEvidence struct {
		nonzeroOrUnknown bool
		zeroCloses       int
	}
	exposureByKey := make(map[string]exposureEvidence)
	unknownAccountDates := make(map[string]struct{})
	for _, snapshot := range input.Snapshots {
		for _, item := range snapshot.Items {
			account, ok := accounts[item.AccountID]
			if !ok {
				// Historical snapshots can retain an archived account. Its
				// current record is still required for sign and scope matching;
				// an absent record is an integrity error rather than a guessed
				// asset, so the date is marked incomplete instead of dropping
				// the item silently.
				unknownAccountDates[snapshot.LocalDate] = struct{}{}
				continue
			}
			if !domain.AccountEligibleForNetWorth(account) {
				continue
			}
			instrument, _ := instrumentForItem(item, instruments)
			if !analysisItemMatches(query, account, instrument, item, ownership[item.AccountID]) {
				continue
			}
			component := componentIDForItem(item, account)
			component.AssetClass = itemAssetClass(account, instrument, item)
			key := component.Key()
			componentsByKey[key] = component
			evidence := exposureByKey[key]
			// A held position can be worth zero. Its stamped price is still
			// evidence of exposure, including an entire period at zero.
			if !snapshotItemIsKnownZero(item) || (item.HoldingID != nil && item.QuoteID != nil) {
				evidence.nonzeroOrUnknown = true
			} else {
				evidence.zeroCloses++
			}
			exposureByKey[key] = evidence
		}
	}
	components := make(domain.Components, 0, len(componentsByKey))
	var observedZeroCash domain.Components
	_, _, days, err := analysisDateRange(query.From, query.To)
	if err != nil {
		return analysisUniverse{}, err
	}
	for key, component := range componentsByKey {
		evidence := exposureByKey[key]
		if len(input.Snapshots) == days+1 && !evidence.nonzeroOrUnknown {
			knownCloses := evidence.zeroCloses
			if knownCloses < len(input.Snapshots) {
				// A complete close before the account existed is also known zero.
				// For an existing account, absent evidence must stay visible.
				for _, snapshot := range input.Snapshots {
					if snapshot.Complete && accountAbsentBeforeCreation(accounts[component.AccountID], snapshot.CutoffAt, input) {
						knownCloses++
					}
				}
			}
			if knownCloses == len(input.Snapshots) && !componentHasActivityInRange(component, input.Activities, query.From, query.To) {
				// Keep direct zero observations for a selected balance account's
				// return, without adding empty currencies to other queries.
				accountSelected := query.Scope.Kind == domain.ScopeAccount || query.Filters.AccountID != nil
				account := accounts[component.AccountID]
				if accountSelected && query.IncludeCash && component.Cash && account.TrackingMode == domain.TrackingBalance &&
					!account.IsLiability() && evidence.zeroCloses == len(input.Snapshots) {
					observedZeroCash = append(observedZeroCash, component)
				}
				continue
			}
		}
		components = append(components, component)
	}
	sort.Slice(components, func(i, j int) bool { return components[i].Key() < components[j].Key() })

	accountsIn := make([]domain.AccountID, 0)
	instrumentsIn := make([]domain.InstrumentID, 0)
	currenciesIn := make([]domain.CurrencyCode, 0)
	assetClassesIn := make([]string, 0)
	seenAccounts := map[domain.AccountID]bool{}
	seenInstruments := map[domain.InstrumentID]bool{}
	seenCurrencies := map[domain.CurrencyCode]bool{}
	seenClasses := map[string]bool{}
	for _, component := range components {
		if !seenAccounts[component.AccountID] {
			accountsIn = append(accountsIn, component.AccountID)
			seenAccounts[component.AccountID] = true
		}
		if component.InstrumentID != nil && !seenInstruments[*component.InstrumentID] {
			instrumentsIn = append(instrumentsIn, *component.InstrumentID)
			seenInstruments[*component.InstrumentID] = true
		}
		if component.Currency != "" && !seenCurrencies[component.Currency] {
			currenciesIn = append(currenciesIn, component.Currency)
			seenCurrencies[component.Currency] = true
		}
		class := componentAssetClass(component, accounts, instruments)
		if class != "" && !seenClasses[class] {
			assetClassesIn = append(assetClassesIn, class)
			seenClasses[class] = true
		}
	}
	sort.Slice(accountsIn, func(i, j int) bool { return accountsIn[i] < accountsIn[j] })
	sort.Slice(instrumentsIn, func(i, j int) bool { return instrumentsIn[i] < instrumentsIn[j] })
	sort.Slice(currenciesIn, func(i, j int) bool { return currenciesIn[i] < currenciesIn[j] })
	sort.Strings(assetClassesIn)
	context := domain.ResolvedAnalysisContext{
		Universe:            domain.AnalysisUniverse{Accounts: accountsIn, Instruments: instrumentsIn, Currencies: currenciesIn, AssetClasses: assetClassesIn, Components: components},
		InvestmentUniverse:  domain.InvestmentUniverse{Components: investmentComponents(components, query.IncludeCash, accounts)},
		AnalysisDayTimezone: input.Origin.Timezone,
	}
	if len(context.InvestmentUniverse.Components) == 0 && len(observedZeroCash) == 1 {
		context.InvestmentUniverse.Components = observedZeroCash
	}
	componentKeys := make(map[string]struct{}, len(components))
	for _, component := range components {
		componentKeys[component.Key()] = struct{}{}
	}
	investmentComponentKeys := make(map[string]struct{}, len(context.InvestmentUniverse.Components))
	for _, component := range context.InvestmentUniverse.Components {
		investmentComponentKeys[component.Key()] = struct{}{}
	}
	activities := make(map[domain.ActivityID]domain.Activity, len(input.Activities))
	for _, activity := range input.Activities {
		activities[activity.ID] = activity
	}
	return analysisUniverse{
		activities: activities,
		context:    context, accounts: accounts, ownership: ownership, instruments: instruments, holdings: holdings,
		componentKeys: componentKeys, investmentComponentKeys: investmentComponentKeys, unknownAccountDates: unknownAccountDates,
	}, nil
}

func (u analysisUniverse) hasUnknownAccount(localDate string) bool {
	_, ok := u.unknownAccountDates[localDate]
	return ok
}

func snapshotsInAnalysisWindow(snapshots []domain.DailyValuationSnapshot, from, to domain.LocalDate, location *time.Location) ([]domain.DailyValuationSnapshot, error) {
	start, end, err := analysisSnapshotBounds(from, to, location)
	if err != nil {
		return nil, err
	}
	filtered := make([]domain.DailyValuationSnapshot, 0, len(snapshots))
	for _, snapshot := range snapshots {
		if snapshot.LocalDate < start || snapshot.LocalDate > end {
			continue
		}
		filtered = append(filtered, snapshot)
	}
	return filtered, nil
}

func analysisSnapshotBounds(from, to domain.LocalDate, location *time.Location) (string, string, error) {
	parsed, err := time.Parse("2006-01-02", string(from))
	if err != nil {
		return "", "", &domain.Error{Code: domain.ErrValidation, Field: "from", Message: "date must use YYYY-MM-DD"}
	}
	previous, err := analysisPreviousExistingCivilDateLabel(parsed, location)
	if err != nil {
		return "", "", err
	}
	return previous.Format("2006-01-02"), string(to), nil
}

func analysisItemMatches(query domain.AnalysisQuery, account domain.Account, instrument *domain.Instrument, item domain.DailyValuationSnapshotItem, ownership domain.Ownership) bool {
	filters := query.Filters
	if filters.AccountID != nil && account.ID != *filters.AccountID {
		return false
	}
	if filters.Currency != nil && item.NativeCurrency != *filters.Currency {
		return false
	}
	if filters.InstrumentID != nil && (item.InstrumentID == nil || *item.InstrumentID != *filters.InstrumentID) {
		return false
	}
	if filters.MemberID != nil && !ownershipContains(ownership, *filters.MemberID) {
		return false
	}
	if filters.AssetClass != "" && !strings.EqualFold(filters.AssetClass, itemAssetClass(account, instrument, item)) {
		return false
	}
	switch query.Scope.Kind {
	case domain.ScopeHousehold:
		return true
	case domain.ScopeAccount:
		return account.ID.String() == query.Scope.ID
	case domain.ScopeCurrency:
		return item.NativeCurrency.String() == strings.ToUpper(query.Scope.ID)
	case domain.ScopeInstrument:
		return item.InstrumentID != nil && item.InstrumentID.String() == query.Scope.ID
	case domain.ScopeAssetClass:
		return strings.EqualFold(query.Scope.ID, itemAssetClass(account, instrument, item))
	default:
		return false
	}
}

func ownershipContains(ownership domain.Ownership, memberID domain.MemberID) bool {
	for _, share := range ownership.Shares() {
		if share.MemberID == memberID {
			return true
		}
	}
	return false
}

func componentIDForItem(item domain.DailyValuationSnapshotItem, account domain.Account) domain.ComponentID {
	component := domain.ComponentID{AccountID: item.AccountID, Currency: item.NativeCurrency}
	if item.HoldingID != nil {
		component.HoldingID = item.HoldingID
		component.InstrumentID = item.InstrumentID
		return component
	}
	component.Cash = itemAssetClass(account, nil, item) == domain.BucketCash
	return component
}

func componentForEffect(effect domain.ActivityEffect, accounts map[domain.AccountID]domain.Account, holdings map[domain.HoldingID]domain.Holding, instruments map[domain.InstrumentID]domain.Instrument) (domain.ComponentID, bool) {
	if effect.HoldingID != nil {
		holding, ok := holdings[*effect.HoldingID]
		if !ok {
			return domain.ComponentID{}, false
		}
		if _, ok := accounts[holding.AccountID]; !ok {
			return domain.ComponentID{}, false
		}
		instrumentID := holding.InstrumentID
		instrument, ok := instruments[instrumentID]
		if !ok {
			return domain.ComponentID{AccountID: holding.AccountID, HoldingID: effect.HoldingID, InstrumentID: &instrumentID, AssetClass: "unknown"}, true
		}
		return domain.ComponentID{AccountID: holding.AccountID, HoldingID: effect.HoldingID, InstrumentID: &instrumentID, Currency: instrument.QuoteCurrency, AssetClass: string(instrument.Type)}, true
	}
	if effect.AccountID == nil || effect.Money == nil {
		return domain.ComponentID{}, false
	}
	account, ok := accounts[*effect.AccountID]
	if !ok {
		return domain.ComponentID{}, false
	}
	return domain.ComponentID{AccountID: account.ID, Currency: effect.Money.Currency(), AssetClass: itemAssetClass(account, nil, domain.DailyValuationSnapshotItem{NativeCurrency: effect.Money.Currency()}), Cash: itemAssetClass(account, nil, domain.DailyValuationSnapshotItem{}) == domain.BucketCash}, true
}

func instrumentForItem(item domain.DailyValuationSnapshotItem, instruments map[domain.InstrumentID]domain.Instrument) (*domain.Instrument, bool) {
	if item.InstrumentID == nil {
		return nil, false
	}
	instrument, ok := instruments[*item.InstrumentID]
	if !ok {
		return nil, false
	}
	return &instrument, true
}

func investmentComponents(components domain.Components, includeCash bool, accounts map[domain.AccountID]domain.Account) domain.Components {
	result := make(domain.Components, 0, len(components))
	for _, component := range components {
		account, accountOK := accounts[component.AccountID]
		if component.InstrumentID != nil || (includeCash && component.Cash && accountOK && !account.IsLiability()) {
			result = append(result, component)
		}
	}
	return result
}

func itemAssetClass(account domain.Account, instrument *domain.Instrument, item domain.DailyValuationSnapshotItem) string {
	if instrument != nil {
		return string(instrument.Type)
	}
	if item.HoldingID == nil {
		if account.TrackingMode == domain.TrackingHoldings {
			return domain.ClassifyCashBalance(account).Bucket
		}
		class, err := domain.ClassifySimpleAccount(account.AccountType, account.BalanceSheetRole, account.TrackingMode)
		if err == nil {
			return class.Bucket
		}
		return "unknown"
	}
	return "unknown"
}

func componentAssetClass(component domain.ComponentID, accounts map[domain.AccountID]domain.Account, instruments map[domain.InstrumentID]domain.Instrument) string {
	if component.InstrumentID != nil {
		if instrument, ok := instruments[*component.InstrumentID]; ok {
			return string(instrument.Type)
		}
	}
	if account, ok := accounts[component.AccountID]; ok && (component.Cash || component.HoldingID == nil) {
		return itemAssetClass(account, nil, domain.DailyValuationSnapshotItem{})
	}
	return "unknown"
}

func (u analysisUniverse) componentInUniverse(component domain.ComponentID) bool {
	_, ok := u.componentKeys[component.Key()]
	return ok
}
