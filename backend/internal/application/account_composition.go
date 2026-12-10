package application

import (
	"sort"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

// Namespaced keys keep explicit other, unknown metadata and the synthetic
// remainder distinct. No classification is inferred from an instrument's name.
const accountCompositionRemainderKey = "account-composition:remainder"
const accountCompositionDetailLimit = 10

// ValueAccountCompositions opts account-page reads into this projection. Other
// valuation consumers (history, liquidity and portfolio) keep their existing
// calculation paths and do not pay for presentation-specific aggregation.
func (v *ValuationService) ValueAccountCompositions(snapshot domain.PortfolioSnapshot) ([]domain.AccountValuation, []domain.MissingInputView, error) {
	accounts, missing, err := v.ValueAccounts(snapshot)
	if err != nil || snapshot.Household == nil {
		return accounts, missing, err
	}
	instruments := compositionInstruments(snapshot)
	for i := range accounts {
		composition, err := projectAccountComposition(accounts[i], instruments, snapshot.Household.BaseCurrency)
		if err != nil {
			return nil, nil, err
		}
		accounts[i].Composition = &composition
		display, err := v.projectAccountDisplayValue(snapshot, accounts[i])
		if err != nil {
			return nil, nil, err
		}
		accounts[i].DisplayValue = &display
	}
	return accounts, missing, nil
}

func compositionInstruments(snapshot domain.PortfolioSnapshot) map[domain.InstrumentID]domain.Instrument {
	instruments := make(map[domain.InstrumentID]domain.Instrument, len(snapshot.Instruments))
	for _, instrument := range snapshot.Instruments {
		instruments[instrument.ID] = instrument
	}
	return instruments
}

func projectAccountComposition(account domain.AccountValuation, instruments map[domain.InstrumentID]domain.Instrument, currency domain.CurrencyCode) (domain.AccountComposition, error) {
	result := domain.AccountComposition{Currency: currency, Complete: account.Complete, Status: "empty", Types: []domain.AccountCompositionItem{}, Details: []domain.AccountCompositionItem{}, DetailSlices: []domain.AccountCompositionItem{}}
	if account.Account.IsLiability() || account.Account.TrackingMode != domain.TrackingHoldings {
		result.Status = "unsupported"
		return result, nil
	}
	groups := map[string]*domain.AccountCompositionItem{}
	total := decimal.Zero
	invalid := false
	for _, component := range account.Components {
		if knownZeroValuation(component) {
			continue
		}
		typeKey := "cash"
		key := "account-composition:cash:" + component.NativeCurrency.String()
		label := component.NativeCurrency.String()
		identityLabel := ""
		if component.InstrumentID != nil {
			typeKey = "unknown"
			if instrument, ok := instruments[*component.InstrumentID]; ok {
				identityLabel = instrument.SelectionLabel()
				for _, known := range domain.AllInstrumentTypes() {
					if instrument.Type == known {
						typeKey = string(known)
						break
					}
				}
			}
			key = "account-composition:instrument:" + component.InstrumentID.String()
			if component.HoldingID != nil {
				key = "account-composition:holding:" + component.HoldingID.String()
			}
			label = domain.InstrumentDisplayName(component.InstrumentShortName, component.InstrumentName, component.InstrumentSymbol, component.InstrumentProviderSymbol)
			if label == "" {
				label = component.InstrumentID.String()
			}
		}
		item := domain.AccountCompositionItem{Key: key, TypeKey: typeKey, Label: label, IdentityLabel: identityLabel, DetailRefs: []string{key}, NativeAmount: component.NativeAmount, NativeCurrency: component.NativeCurrency}
		if component.Available && component.BaseAmountExact != "" {
			amount, err := decimal.NewFromString(component.BaseAmountExact)
			if err != nil {
				return result, &domain.Error{Code: domain.ErrIntegrity, Field: "amount", Message: "stored valuation amount is invalid"}
			}
			invalid = invalid || amount.IsNegative()
			total = total.Add(amount)
			item.BaseAmountExact = amount.String()
			item.BaseAmount = component.BaseAmount
			item.ValuedCount = 1
			result.ValuedCount++
		} else {
			item.MissingCount = 1
			result.MissingCount++
		}
		result.Details = append(result.Details, item)
		if groups[typeKey] == nil {
			groups[typeKey] = &domain.AccountCompositionItem{Key: "account-composition:type:" + typeKey, TypeKey: typeKey, Label: typeKey, DetailRefs: []string{}}
		}
		addCompositionItem(groups[typeKey], item)
	}
	result.Complete = account.Complete && result.MissingCount == 0
	if result.ValuedCount > 0 {
		result.TotalExact = total.String()
	}
	switch {
	case invalid:
		result.Status = "invalid"
	case result.ValuedCount == 0 && result.MissingCount > 0:
		result.Status = "unavailable"
	case total.IsPositive() && result.MissingCount > 0:
		result.Status = "partial"
	case total.IsPositive():
		result.Status = "ready"
	}
	for _, group := range groups {
		sort.Strings(group.DetailRefs)
		result.Types = append(result.Types, *group)
	}
	sortCompositionItems(result.Types)
	sortCompositionItems(result.Details)
	// Types are a different partition and must be allocated from their exact
	// totals; adding rounded leaf shares would bias groups with many holdings.
	// Details are allocated once. DetailSlices copy the unchanged top ten and
	// add the remainder's assigned shares without reallocating any originals.
	if !invalid && total.IsPositive() {
		for _, rows := range [][]domain.AccountCompositionItem{result.Types, result.Details} {
			values := make(map[string]decimal.Decimal, len(rows))
			for _, row := range rows {
				if row.BaseAmountExact != "" {
					values[row.Key], _ = decimal.NewFromString(row.BaseAmountExact)
				}
			}
			allocations, err := makeAllocations(values, nil, total, currency)
			if err != nil {
				return result, err
			}
			shares := make(map[string]int, len(allocations))
			for _, allocation := range allocations {
				shares[allocation.Key] = allocation.ShareBPS
			}
			for i := range rows {
				rows[i].ShareBPS = shares[rows[i].Key]
			}
		}
	}
	result.DetailSlices = append(result.DetailSlices, result.Details...)
	if len(result.Details) > accountCompositionDetailLimit {
		remainder := domain.AccountCompositionItem{Key: accountCompositionRemainderKey, DetailRefs: []string{}}
		for _, item := range result.Details[accountCompositionDetailLimit:] {
			addCompositionItem(&remainder, item)
		}
		result.DetailSlices = append(append([]domain.AccountCompositionItem{}, result.Details[:accountCompositionDetailLimit]...), remainder)
	}
	for _, rows := range [][]domain.AccountCompositionItem{result.Types, result.Details, result.DetailSlices} {
		for i := range rows {
			if rows[i].BaseAmountExact == "" {
				continue
			}
			amount, _ := decimal.NewFromString(rows[i].BaseAmountExact)
			signed, err := domain.NewSignedMoney(amount, currency)
			if err != nil {
				return result, err
			}
			rows[i].BaseAmount = &domain.MoneyView{Amount: signed.CanonicalAmount(), Currency: signed.Currency()}
		}
	}
	return result, nil
}

func addCompositionItem(group *domain.AccountCompositionItem, item domain.AccountCompositionItem) {
	group.DetailRefs = append(group.DetailRefs, item.DetailRefs...)
	group.ShareBPS += item.ShareBPS
	group.ValuedCount += item.ValuedCount
	group.MissingCount += item.MissingCount
	if item.BaseAmountExact != "" {
		value, _ := decimal.NewFromString(item.BaseAmountExact)
		sum := decimal.Zero
		if group.BaseAmountExact != "" {
			sum, _ = decimal.NewFromString(group.BaseAmountExact)
		}
		group.BaseAmountExact = sum.Add(value).String()
	}
}

func sortCompositionItems(items []domain.AccountCompositionItem) {
	sort.Slice(items, func(i, j int) bool {
		left, right := items[i], items[j]
		if (left.BaseAmountExact == "") != (right.BaseAmountExact == "") {
			return left.BaseAmountExact != ""
		}
		l, _ := decimal.NewFromString(left.BaseAmountExact)
		r, _ := decimal.NewFromString(right.BaseAmountExact)
		if !l.Equal(r) {
			return l.GreaterThan(r)
		}
		return left.Key < right.Key
	})
}

// AccountCompositionChart describes the positive rows folded into the native
// account donut's Other slice. The full partitions and their shares stay intact.
type AccountCompositionChart struct {
	ByType   *AccountCompositionChartRemainder `json:"byType,omitempty"`
	ByDetail *AccountCompositionChartRemainder `json:"byDetail,omitempty"`
}

type AccountCompositionChartRemainder struct {
	Keys         []string `json:"keys"`
	AmountExact  string   `json:"amountExact"`
	ShareBPS     int      `json:"shareBps"`
	MissingCount int      `json:"missingCount"`
}

func NativeAccountCompositionChart(composition *domain.AccountComposition) (*AccountCompositionChart, error) {
	if composition == nil || (composition.Status != "ready" && composition.Status != "partial") {
		return nil, nil
	}
	byType, err := accountCompositionChartRemainder(composition.Types)
	if err != nil {
		return nil, err
	}
	byDetail, err := accountCompositionChartRemainder(composition.Details)
	if err != nil || (byType == nil && byDetail == nil) {
		return nil, err
	}
	return &AccountCompositionChart{ByType: byType, ByDetail: byDetail}, nil
}

func accountCompositionChartRemainder(ranked []domain.AccountCompositionItem) (*AccountCompositionChartRemainder, error) {
	const visible = 7
	if len(ranked) <= visible {
		return nil, nil
	}
	// Both canonical partitions are already sorted by exact amount, then key.
	// Only positive rows form slices, so a zero or unavailable row ends the scan.
	var result AccountCompositionChartRemainder
	total := decimal.Zero
	for _, row := range ranked[visible:] {
		if row.BaseAmountExact == "" {
			break
		}
		amount, err := decimal.NewFromString(row.BaseAmountExact)
		if err != nil {
			return nil, &domain.Error{Code: domain.ErrIntegrity, Field: "amount", Message: "stored valuation amount is invalid"}
		}
		if !amount.IsPositive() {
			break
		}
		total = total.Add(amount)
		result.Keys = append(result.Keys, row.Key)
		result.ShareBPS += row.ShareBPS
		result.MissingCount += row.MissingCount
	}
	if len(result.Keys) == 0 {
		return nil, nil
	}
	result.AmountExact = total.String()
	return &result, nil
}
