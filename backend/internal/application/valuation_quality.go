package application

import (
	"sort"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

// One entry per included leaf, irrespective of missing-reason count. Project
// the existing exact amounts; never select quotes or feed the return kernel.
type displayAccumulator struct {
	ledgerLocation *time.Location
	quality        domain.ValuationQuality
	sum            decimal.Decimal
	uncertain      bool
}

// omitUnknown counts a cash sleeve historical replay could not materialize.
// The known subtotal is unchanged and the total stays unpublished.
func (a *displayAccumulator) omitUnknown() {
	a.quality.IncludedCount++
	a.quality.UnpricedCount++
	a.reason(domain.ReasonAccountValueMissing)
}

func (a *displayAccumulator) reason(r domain.ValuationReason) {
	for _, old := range a.quality.Reasons {
		if old == r {
			return
		}
	}
	a.quality.Reasons = append(a.quality.Reasons, r)
}

// Valuation emits canonical amounts. An unavailable or provisional zero is not
// evidence that the component has no exposure.
func knownZeroValuation(c domain.ValuationComponent) bool {
	return c.Available && c.NativeAmount == "0" && c.BaseAmountExact == "0" && len(c.MissingInputs) == 0
}

func (a *displayAccumulator) add(c domain.ValuationComponent, missing []domain.MissingInputView, target string, current bool) error {
	if knownZeroValuation(c) && len(missing) == 0 {
		return nil
	}
	a.quality.IncludedCount++
	available := c.Available && c.BaseAmountExact != ""
	provisional, carried, stale := false, false, false
	for _, m := range missing {
		switch m.Kind {
		case domain.MissingHistoryCoverage:
			provisional = true
			a.reason(domain.ReasonHistoryUnverified)
		case domain.MissingInstrumentPrice, domain.MissingInstrument:
			available = false
			a.reason(domain.ReasonPriceMissing)
		case domain.MissingFXRate:
			available = false
			a.reason(domain.ReasonFXMissing)
		case domain.MissingAccountValue:
			available = false
			a.reason(domain.ReasonAccountValueMissing)
		case domain.MissingHoldingAmount:
			available = false
			a.reason(domain.ReasonEvidenceUnavailable)
		}
	}
	for n, e := range []*domain.QuoteEvidenceView{c.PriceEvidence, c.FXEvidence} {
		if e == nil {
			continue
		}
		if current && e.Source != domain.QuoteSourceManual && e.Freshness != domain.FreshnessManual && !e.ClosedCarry {
			provisional = true
		}
		date := valuationEvidenceDate(e, a.ledgerLocation)
		if date != "" {
			if current {
				dates := &a.quality.PriceReferenceDates
				if n == 1 {
					dates = &a.quality.FXReferenceDates
				}
				addReferenceDate(dates, date)
			}
			if a.quality.OldestMarketDate == nil || date < *a.quality.OldestMarketDate {
				d := date
				a.quality.OldestMarketDate = &d
			}
			if a.quality.NewestMarketDate == nil || date > *a.quality.NewestMarketDate {
				d := date
				a.quality.NewestMarketDate = &d
			}
			if target != "" && date < target && e.Source != domain.QuoteSourceManual && e.Freshness != domain.FreshnessManual && !e.ClosedCarry {
				carried = true
				if current {
					a.quality.OldestCarriedMarketDate = earlierMarketDate(a.quality.OldestCarriedMarketDate, &date)
				}
				if n == 0 {
					a.reason(domain.ReasonCarriedPrice)
					if c.InstrumentType == domain.InstrumentMutualFund || c.InstrumentType == domain.InstrumentBankInvestmentProduct {
						a.reason(domain.ReasonCarriedNAV)
					}
				} else {
					a.reason(domain.ReasonCarriedFX)
				}
			}
		}
		stale = stale || (e.Freshness == domain.FreshnessStale && !e.ClosedCarry)
	}
	if available {
		value, err := decimal.NewFromString(c.BaseAmountExact)
		if err != nil {
			return &domain.Error{Code: domain.ErrIntegrity, Message: "display valuation amount is invalid"}
		}
		a.sum = a.sum.Add(value)
		a.quality.ValuedCount++
	} else {
		a.quality.UnpricedCount++
		if len(missing) == 0 {
			a.reason(domain.ReasonEvidenceUnavailable)
		}
	}
	if provisional {
		a.quality.ProvisionalCount++
	}
	if carried {
		a.quality.CarriedCount++
	}
	if stale {
		a.quality.StaleCount++
	}
	return nil
}

// Keep market dates assigned by their source. If only an instant is known,
// report its ledger reference day without inferring a trading session.
func valuationEvidenceDate(e *domain.QuoteEvidenceView, ledgerLocation *time.Location) string {
	if e.EffectiveDate != "" {
		return e.EffectiveDate
	}
	at := e.ValueEffectiveAt
	if at.IsZero() {
		at = e.QuotedAt
	}
	if at.IsZero() {
		return ""
	}
	if ledgerLocation != nil {
		at = at.In(ledgerLocation)
	}
	return at.Format(time.DateOnly)
}

func (a displayAccumulator) amount(currency domain.CurrencyCode, signed bool) (domain.ValuationAmount, error) {
	q := a.quality
	q.Availability = domain.ValuationFull
	q.Coverage = domain.CoverageVerified
	if q.UnpricedCount > 0 {
		q.Availability = domain.ValuationPartial
		q.Coverage = domain.CoverageProvisional
	}
	if q.IncludedCount > 0 && q.ValuedCount == 0 {
		q.Availability = domain.ValuationNone
		q.Coverage = domain.CoverageUnavailable
	}
	if q.ProvisionalCount > 0 && q.Coverage == domain.CoverageVerified {
		q.Coverage = domain.CoverageProvisional
	}
	q.Reasons = append([]domain.ValuationReason{}, q.Reasons...)
	sort.Slice(q.Reasons, func(i, j int) bool { return q.Reasons[i] < q.Reasons[j] })
	if a.uncertain && q.Availability == domain.ValuationFull {
		q.Availability = domain.ValuationPartial
		q.Coverage = domain.CoverageProvisional
		q.Reasons = append(q.Reasons, domain.ReasonEvidenceUnavailable)
	}
	out := domain.ValuationAmount{Currency: currency, Quality: q}
	if q.ValuedCount > 0 || q.IncludedCount == 0 {
		var value domain.MoneyView
		if signed {
			m, err := domain.NewSignedMoney(a.sum, currency)
			if err != nil {
				return out, err
			}
			value = domain.MoneyView{Amount: m.CanonicalAmount(), Currency: currency}
		} else {
			m, err := domain.NewMoney(a.sum, currency)
			if err != nil {
				return out, err
			}
			value = domain.MoneyView{Amount: m.CanonicalAmount(), Currency: currency}
		}
		out.KnownSubtotal = &value
		if q.Availability == domain.ValuationFull {
			out.Total = &value
		}
	}
	return out, nil
}
func addReferenceDate(dates *domain.ReferenceDates, date string) {
	if date == "" {
		return
	}
	if dates.Oldest == "" || date < dates.Oldest {
		dates.Oldest = date
	}
	if dates.Newest == "" || date > dates.Newest {
		dates.Newest = date
	}
}

func earlierMarketDate(a, b *string) *string {
	if b != nil && (a == nil || *b < *a) {
		return b
	}
	return a
}

func householdDisplay(assets, liabilities displayAccumulator, currency domain.CurrencyCode) (domain.HouseholdDisplayValuation, error) {
	a, err := assets.amount(currency, false)
	if err != nil {
		return domain.HouseholdDisplayValuation{}, err
	}
	l, err := liabilities.amount(currency, false)
	if err != nil {
		return domain.HouseholdDisplayValuation{}, err
	}
	n := assets
	n.uncertain = assets.uncertain || liabilities.uncertain
	n.sum = assets.sum.Sub(liabilities.sum)
	n.quality.IncludedCount += liabilities.quality.IncludedCount
	n.quality.ValuedCount += liabilities.quality.ValuedCount
	n.quality.UnpricedCount += liabilities.quality.UnpricedCount
	n.quality.ProvisionalCount += liabilities.quality.ProvisionalCount
	n.quality.CarriedCount += liabilities.quality.CarriedCount
	n.quality.StaleCount += liabilities.quality.StaleCount
	n.quality.Reasons = append([]domain.ValuationReason{}, assets.quality.Reasons...)
	for _, r := range liabilities.quality.Reasons {
		n.reason(r)
	}
	n.quality.OldestMarketDate = earlierMarketDate(n.quality.OldestMarketDate, l.Quality.OldestMarketDate)
	n.quality.OldestCarriedMarketDate = earlierMarketDate(n.quality.OldestCarriedMarketDate, l.Quality.OldestCarriedMarketDate)
	if l.Quality.NewestMarketDate != nil && (n.quality.NewestMarketDate == nil || *l.Quality.NewestMarketDate > *n.quality.NewestMarketDate) {
		n.quality.NewestMarketDate = l.Quality.NewestMarketDate
	}
	addReferenceDate(&n.quality.PriceReferenceDates, l.Quality.PriceReferenceDates.Oldest)
	addReferenceDate(&n.quality.PriceReferenceDates, l.Quality.PriceReferenceDates.Newest)
	addReferenceDate(&n.quality.FXReferenceDates, l.Quality.FXReferenceDates.Oldest)
	addReferenceDate(&n.quality.FXReferenceDates, l.Quality.FXReferenceDates.Newest)
	net, err := n.amount(currency, true)
	return domain.HouseholdDisplayValuation{Assets: a, Liabilities: l, NetWorth: net}, err
}
func displayLedgerLocation(origin *domain.HistoryOrigin) (*time.Location, error) {
	if origin == nil {
		return nil, missingHistoryOrigin()
	}
	return time.LoadLocation(origin.Timezone)
}

func displayDate(p domain.PortfolioSnapshot, now time.Time) (string, error) {
	location, err := displayLedgerLocation(p.Origin)
	if err != nil {
		return "", err
	}
	return now.In(location).Format(time.DateOnly), nil
}

// Read coverage status from the stored snapshot evidence.
func coverageOnlySnapshotItem(item domain.DailyValuationSnapshotItem) bool {
	return !item.Complete && snapshotItemBaseAmountString(item) != "" && item.MissingReason != nil && *item.MissingReason == snapshotHistoryCoverageMissingReason
}

func misclassifiedSnapshotCashCoverage(item domain.DailyValuationSnapshotItem) bool {
	// Older snapshots copied another currency's FX gap onto same-account
	// domestic cash. Its recorded balance needs no price or FX evidence.
	return coverageOnlySnapshotItem(item) && item.InstrumentID == nil && item.BaseAmount != nil &&
		item.NativeCurrency == item.BaseAmount.Currency() && item.QuoteID == nil && item.FXQuoteID == nil
}

// projectComponentSide uses the unrounded native balance to classify even a
// component whose base-currency quote is missing. A returned copy carries a
// non-negative base magnitude for balance-sheet subtotals.
func projectComponentSide(account domain.Account, component domain.ValuationComponent) (domain.BalanceSheetRole, domain.ValuationComponent) {
	role := valuationBalanceRole(account, component.NativeAmount, component.BaseAmountExact)
	if role == domain.RoleAsset && account.IsLiability() {
		component.BaseAmountExact = strings.TrimPrefix(component.BaseAmountExact, "-")
	}
	return role, component
}

func valuationBalanceRole(account domain.Account, native, base string) domain.BalanceSheetRole {
	if account.AccountType == domain.TypeCreditCard {
		if native == "" {
			native = base
		}
		if stored, err := decimal.NewFromString(native); err == nil {
			return account.ProjectBalance(stored).Role
		}
	}
	return account.BalanceSheetRole
}

func currentHouseholdDisplay(accounts []domain.AccountValuation, p domain.PortfolioSnapshot, date string, location *time.Location) (domain.HouseholdDisplayValuation, error) {
	assets := displayAccumulator{ledgerLocation: location}
	liabilities := displayAccumulator{ledgerLocation: location}
	for _, account := range accounts {
		if !domain.AccountEligibleForNetWorth(account.Account) {
			continue
		}
		for _, c := range account.Components {
			target := &assets
			role, projected := projectComponentSide(account.Account, c)
			if role.IsLiability() {
				target = &liabilities
			}
			if err := target.add(projected, c.MissingInputs, date, true); err != nil {
				return domain.HouseholdDisplayValuation{}, err
			}
		}
	}
	return householdDisplay(assets, liabilities, p.Household.BaseCurrency)
}
func portfolioDisplay(accounts []domain.AccountValuation, p domain.PortfolioSnapshot, now time.Time, current bool) (domain.ValuationAmount, error) {
	location, err := displayLedgerLocation(p.Origin)
	if err != nil {
		return domain.ValuationAmount{}, err
	}
	date := now.In(location).Format(time.DateOnly)
	a := displayAccumulator{ledgerLocation: location}
	for _, account := range accounts {
		for _, c := range account.Components {
			if c.InstrumentID == nil {
				continue
			}
			if err := a.add(c, c.MissingInputs, date, current); err != nil {
				return domain.ValuationAmount{}, err
			}
		}
	}
	return a.amount(p.Household.BaseCurrency, false)
}

type balanceDisplayKey struct {
	currency  domain.CurrencyCode
	amount    string
	liability bool
}
type balanceDisplayValue struct {
	view  domain.ValuationAmount
	exact decimal.Decimal
}
type snapshotDisplayEvidence struct {
	ledgerLocation      *time.Location
	balances            map[balanceDisplayKey]balanceDisplayValue
	priceBasis, fxBasis map[string][]string
	prices, fx          map[string]domain.QuoteEvidenceView
	liabilities         map[domain.AccountID]bool
	accounts            map[domain.AccountID]domain.Account
	instruments         map[domain.InstrumentID]domain.Instrument
	originPreferences   map[domain.InstrumentID]domain.QuoteSourceKind
	preferences         map[domain.InstrumentPreferenceObservationID]domain.QuoteSourceKind
	closures            []domain.InstrumentClosure
	marketDate          string
}

func newSnapshotDisplayEvidence(b domain.HistoricalSnapshotBatch, now time.Time, ttl time.Duration) snapshotDisplayEvidence {
	e := snapshotDisplayEvidence{priceBasis: map[string][]string{}, fxBasis: map[string][]string{}, prices: map[string]domain.QuoteEvidenceView{}, fx: map[string]domain.QuoteEvidenceView{}, liabilities: map[domain.AccountID]bool{}, accounts: map[domain.AccountID]domain.Account{}, instruments: map[domain.InstrumentID]domain.Instrument{}}
	e.closures = b.Portfolio.InstrumentClosures
	e.originPreferences = map[domain.InstrumentID]domain.QuoteSourceKind{}
	for id, source := range b.Portfolio.OriginInstrumentSources {
		e.originPreferences[id] = source
	}
	e.preferences = map[domain.InstrumentPreferenceObservationID]domain.QuoteSourceKind{}
	for id, source := range b.Portfolio.InstrumentPreferenceSources {
		e.preferences[id] = source
	}
	for _, p := range b.OriginData.InstrumentPreferences {
		e.originPreferences[p.InstrumentID] = p.SourceKind
	}
	for _, p := range b.InstrumentPreferenceFacts {
		e.preferences[p.ID] = p.SourceKind
	}
	for _, i := range b.Portfolio.Instruments {
		e.instruments[i.ID] = i
	}
	for _, a := range b.Portfolio.Accounts {
		e.liabilities[a.Account.ID] = a.Account.IsLiability()
		e.accounts[a.Account.ID] = a.Account
	}
	for _, q := range b.InstrumentQuoteFacts {
		v := quoteEvidence(q.ID.String(), q.SourceKind, q.SourceKey, q.QuotedAt, q.Delayed, now, ttl)
		v.EffectiveDate = q.EffectiveDate
		v.ValueEffectiveAt = q.ValueEffectiveAt
		v.FetchedAt = q.FetchedAt
		e.prices[q.ID.String()] = v
		e.priceBasis[q.ID.String()] = priceCompatibility(q)
	}
	for _, q := range b.FXQuoteFacts {
		v := quoteEvidence(q.ID.String(), q.SourceKind, q.SourceKey, q.QuotedAt, q.Delayed, now, ttl)
		v.EffectiveDate = q.EffectiveDate
		v.ValueEffectiveAt = q.ValueEffectiveAt
		v.FetchedAt = q.FetchedAt
		e.fx[q.ID.String()] = v
		e.fxBasis[q.ID.String()] = fxCompatibility(q)
	}
	return e
}
func snapshotDisplayItem(item domain.DailyValuationSnapshotItem, e snapshotDisplayEvidence) (domain.ValuationComponent, []domain.MissingInputView, bool) {
	c := domain.ValuationComponent{AccountID: item.AccountID, HoldingID: item.HoldingID, InstrumentID: item.InstrumentID, NativeAmount: item.NativeAmount, NativeCurrency: item.NativeCurrency, BaseAmountExact: snapshotItemBaseAmountString(item), Available: snapshotItemBaseAmountString(item) != ""}
	if snapshotItemIsKnownZero(item) {
		c.Available, c.BaseAmountExact = true, "0"
		return c, nil, false
	}
	var instrument domain.Instrument
	if item.InstrumentID != nil {
		instrument = e.instruments[*item.InstrumentID]
		instrument.ID = *item.InstrumentID
		c.InstrumentType = instrument.Type
	}
	hydrated := true
	if item.QuoteID != nil {
		v, ok := e.prices[*item.QuoteID]
		if ok {
			preference := domain.QuoteSourceKind("")
			if item.InstrumentID != nil {
				preference = e.originPreferences[*item.InstrumentID]
			}
			if item.PreferenceObservationID != nil {
				preference = e.preferences[*item.PreferenceObservationID]
			}
			// The snapshot records the selected closing quote and historical source.
			v = closingQuoteEvidence(v, instrument, e.marketDate, e.closures, item.InstrumentID != nil, preference == domain.QuoteSourceManual)
			c.PriceEvidence = &v
		} else {
			hydrated = false
		}
	}
	if item.FXQuoteID != nil {
		v, ok := e.fx[*item.FXQuoteID]
		if ok {
			v = closingQuoteEvidence(v, domain.Instrument{Type: domain.InstrumentStock}, e.marketDate, nil, true, false)
			c.FXEvidence = &v
		} else {
			hydrated = false
		}
	}
	if item.Complete {
		return c, nil, false
	}
	if item.MissingReason != nil {
		reason := *item.MissingReason
		withCoverage := reason == snapshotHoldingAmountMissingReason+"; "+snapshotHistoryCoverageMissingReason
		if reason == snapshotHoldingAmountMissingReason || withCoverage {
			missing := []domain.MissingInputView{{Kind: domain.MissingHoldingAmount}}
			if withCoverage {
				missing = append(missing, domain.MissingInputView{Kind: domain.MissingHistoryCoverage})
			}
			return c, missing, false
		}
	}
	if misclassifiedSnapshotCashCoverage(item) {
		return c, nil, false
	}
	if coverageOnlySnapshotItem(item) && hydrated && (c.PriceEvidence != nil || c.FXEvidence != nil) {
		return c, []domain.MissingInputView{{Kind: domain.MissingHistoryCoverage}}, false
	}
	if c.Available {
		return c, []domain.MissingInputView{{Kind: domain.MissingHistoryCoverage}}, true
	}
	kind := domain.MissingAccountValue
	if item.InstrumentID != nil {
		kind = domain.MissingInstrumentPrice
	}
	if item.NativeAmount != "" {
		kind = domain.MissingFXRate
	}
	missing := []domain.MissingInputView{{Kind: kind}}
	if item.MissingReason != nil && *item.MissingReason == snapshotHistoryCoverageMissingReason {
		missing = append(missing, domain.MissingInputView{Kind: domain.MissingHistoryCoverage})
	}
	return c, missing, false
}
func snapshotDisplay(snapshot domain.DailyValuationSnapshot, e snapshotDisplayEvidence) (domain.HouseholdDisplayValuation, domain.ValuationAmount, error) {
	a := displayAccumulator{ledgerLocation: e.ledgerLocation}
	l := displayAccumulator{ledgerLocation: e.ledgerLocation}
	p := displayAccumulator{ledgerLocation: e.ledgerLocation}
	if snapshot.ID == "" {
		unknown := domain.ValuationAmount{Currency: snapshot.Currency, Quality: domain.ValuationQuality{Availability: domain.ValuationNone, Coverage: domain.CoverageUnavailable, Reasons: []domain.ValuationReason{domain.ReasonEvidenceUnavailable}}}
		return domain.HouseholdDisplayValuation{Assets: unknown, Liabilities: unknown, NetWorth: unknown}, unknown, nil
	}

	e.marketDate = snapshot.LocalDate
	for _, item := range snapshot.Items {
		c, missing, uncertain := snapshotDisplayItem(item, e)
		target := &a
		role, projected := projectComponentSide(e.accounts[item.AccountID], c)
		if role.IsLiability() {
			target = &l
		}
		if err := target.add(projected, missing, snapshot.LocalDate, false); err != nil {
			return domain.HouseholdDisplayValuation{}, domain.ValuationAmount{}, err
		}
		target.uncertain = target.uncertain || uncertain
		if item.InstrumentID != nil {
			if err := p.add(c, missing, snapshot.LocalDate, false); err != nil {
				return domain.HouseholdDisplayValuation{}, domain.ValuationAmount{}, err
			}
			p.uncertain = p.uncertain || uncertain
		}
	}
	// A snapshot without its component evidence is incomplete.
	if snapshot.ID != "" && len(snapshot.Items) == 0 && snapshot.ComponentCount > 0 {
		a.quality.IncludedCount = snapshot.ComponentCount
		a.quality.UnpricedCount = snapshot.ComponentCount
		a.reason(domain.ReasonEvidenceUnavailable)
		p = a
	}
	h, err := householdDisplay(a, l, snapshot.Currency)
	if err != nil {
		return h, domain.ValuationAmount{}, err
	}
	portfolio, err := p.amount(snapshot.Currency, false)
	return h, portfolio, err
}
