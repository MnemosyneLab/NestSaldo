package application

import (
	"cmp"
	"slices"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

// The household and its base currency are different scopes. Only the former
// translates assets and shows how much each original currency contributes.
type WealthReportAllocation struct {
	Currency     string                      `json:"currency"`
	Household    bool                        `json:"household"`
	Opening      WealthReportAmount          `json:"opening"`
	Closing      WealthReportAmount          `json:"closing"`
	Classes      []WealthReportAllocationRow `json:"classes"`
	Institutions []WealthReportAllocationRow `json:"institutions"`
	Currencies   []WealthReportAllocationRow `json:"currencies"`
}

type WealthReportAllocationRow struct {
	Key          string             `json:"key"`
	Name         string             `json:"name"`
	Opening      WealthReportAmount `json:"opening"`
	Closing      WealthReportAmount `json:"closing"`
	Change       *domain.MoneyView  `json:"change,omitempty"`
	OpeningShare *string            `json:"openingShare,omitempty"`
	ClosingShare *string            `json:"closingShare,omitempty"`
	ShareChange  *string            `json:"shareChange,omitempty"`
}

type allocationPair [2]wealthSum
type allocationGroups map[string]*allocationPair

type allocationScope struct {
	total                             allocationPair
	classes, institutions, currencies allocationGroups
}

// Collect at the point where the balance sheet has resolved both valuations.
// In particular, an uncertain conversion need not taint an original price.
type wealthAllocationBook struct {
	household allocationScope
	native    map[domain.CurrencyCode]*allocationScope
	missing   [2]bool
}

func (g *allocationGroups) add(key string, end int, value wealthValue) {
	if *g == nil {
		*g = make(allocationGroups)
	}
	if (*g)[key] == nil {
		(*g)[key] = new(allocationPair)
	}
	(*g)[key][end].add(value)
}

func (s *allocationScope) add(end int, class, institution string, value wealthValue) {
	s.total[end].add(value)
	s.classes.add(class, end, value)
	s.institutions.add(institution, end, value)
}

// Negative asset balances are outside the positive-asset denominator.
// A credit-card overpayment has already been projected to the asset side.
func positiveAsset(value wealthValue) wealthValue {
	if value.amount.IsNegative() {
		value.amount = decimal.Zero
	}
	return value
}

func (b *wealthAllocationBook) add(end int, item domain.DailyValuationSnapshotItem, p wealthPosition, evidence snapshotDisplayEvidence) {
	account := evidence.accounts[item.AccountID]
	// With neither balance available, a card may have an overpayment.
	// Do not publish a full denominator by assuming its balance is debt.
	unknownCard := account.AccountType == domain.TypeCreditCard && !p.base.known && !p.native.known
	if p.liability && !unknownCard {
		return
	}
	instrument, _ := instrumentForItem(item, evidence.instruments)
	class := itemAssetClass(account, instrument, item)
	if class == "" {
		class = "unknown"
	}
	institution := ""
	if account.InstitutionID != nil {
		institution = account.InstitutionID.String()
	}
	code := item.NativeCurrency
	base := positiveAsset(p.base)
	b.household.add(end, class, institution, base)
	b.household.currencies.add(code.String(), end, base)
	if code == "" {
		return
	}
	if b.native == nil {
		b.native = make(map[domain.CurrencyCode]*allocationScope)
	}
	if b.native[code] == nil {
		b.native[code] = new(allocationScope)
	}
	b.native[code].add(end, class, institution, positiveAsset(p.native))
}

// A group absent from a captured boundary is zero. With no inventory at
// that boundary even a group found only on the other date is unknown.
func (p allocationPair) amounts(code domain.CurrencyCode, missing [2]bool) (WealthReportAmount, WealthReportAmount, error) {
	for i, gap := range missing {
		if gap {
			p[i] = wealthSum{missing: true}
		}
	}
	opening, err := p[0].project(code)
	if err != nil {
		return WealthReportAmount{}, WealthReportAmount{}, err
	}
	closing, err := p[1].project(code)
	return opening, closing, err
}

// Compute weights before rounding individual amounts for the money contract.
func allocationShare(amount, total wealthSum, denominator WealthReportAmount) *decimal.Decimal {
	if !verifiedReportAmount(denominator) || denominator.Amount == "0" || !total.value.IsPositive() {
		return nil
	}
	return new(amount.value.Div(total.value))
}

func (g allocationGroups) rows(code domain.CurrencyCode, names map[string]string, total allocationPair, missing [2]bool, result WealthReportAllocation) ([]WealthReportAllocationRow, error) {
	rows := make([]WealthReportAllocationRow, 0, len(g))
	for key, pair := range g {
		if !pair[0].missing && !pair[1].missing && pair[0].value.IsZero() && pair[1].value.IsZero() {
			continue
		}
		row := WealthReportAllocationRow{Key: key, Name: names[key]}
		var err error
		row.Opening, row.Closing, err = pair.amounts(code, missing)
		if err != nil {
			return nil, err
		}
		change := WealthReportAmountComparison{Before: &row.Opening, After: &row.Closing}
		if err := change.compare(true); err != nil {
			return nil, err
		}
		if change.Delta != nil {
			row.Change = &domain.MoneyView{Amount: *change.Delta, Currency: code}
		}
		before := allocationShare(pair[0], total[0], result.Opening)
		after := allocationShare(pair[1], total[1], result.Closing)
		if before != nil {
			row.OpeningShare = new(before.String())
		}
		if after != nil {
			row.ClosingShare = new(after.String())
		}
		if before != nil && after != nil {
			row.ShareChange = new(after.Sub(*before).String())
		}
		rows = append(rows, row)
	}
	slices.SortFunc(rows, func(a, b WealthReportAllocationRow) int {
		return cmp.Or(g[b.Key][1].value.Cmp(g[a.Key][1].value), g[b.Key][0].value.Cmp(g[a.Key][0].value), cmp.Compare(a.Key, b.Key))
	})
	return rows, nil
}

func (b *wealthAllocationBook) project(input AnalysisInputs, balances WealthReportBalances) ([]WealthReportAllocation, error) {
	names := make(map[string]string, len(input.Portfolio.Institutions))
	for _, item := range input.Portfolio.Institutions {
		names[item.ID.String()] = item.Name
	}
	var rows []WealthReportAllocation
	appendScope := func(scope *allocationScope, code domain.CurrencyCode, household bool) error {
		if scope == nil {
			return nil
		}
		out := WealthReportAllocation{Currency: code.String(), Household: household}
		var err error
		out.Opening, out.Closing, err = scope.total.amounts(code, b.missing)
		if err != nil {
			return err
		}
		if out.Classes, err = scope.classes.rows(code, nil, scope.total, b.missing, out); err != nil {
			return err
		}
		if len(out.Classes) == 0 {
			return nil
		}
		if out.Institutions, err = scope.institutions.rows(code, names, scope.total, b.missing, out); err != nil {
			return err
		}
		if out.Currencies, err = scope.currencies.rows(code, nil, scope.total, b.missing, out); err != nil {
			return err
		}
		rows = append(rows, out)
		return nil
	}
	if err := appendScope(&b.household, domain.CurrencyCode(balances.Household.Currency), true); err != nil {
		return nil, err
	}
	for _, s := range balances.Currencies {
		code := domain.CurrencyCode(s.Currency)
		if err := appendScope(b.native[code], code, false); err != nil {
			return nil, err
		}
	}
	return rows, nil
}
