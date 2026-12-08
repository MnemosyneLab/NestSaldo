package application

import (
	"cmp"
	"context"
	"slices"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

type AccountInstitutionGroup struct {
	InstitutionID   *domain.InstitutionID
	InstitutionName string
	AccountIDs      []domain.AccountID
	ActiveCount     int
	ArchivedCount   int
	MissingCount    int
	Total           *domain.SignedMoneyView
	KnownSubtotal   *domain.SignedMoneyView
}

type institutionAccounts struct {
	AccountInstitutionGroup
	exact    decimal.Decimal
	hasValue bool
}

// GroupAccountViews aggregates before presentation rounding. The group and
// rows use the same snapshot and the same exact membership after filtering.
func (s *Service) GroupAccountViews(ctx context.Context, filter domain.AccountFilter) ([]AccountView, []AccountInstitutionGroup, error) {
	views, currency, err := s.readAccountViews(ctx, filter)
	if err != nil {
		return nil, nil, err
	}
	groups := make(map[domain.InstitutionID]*institutionAccounts)
	magnitudes := make(map[domain.AccountID]decimal.Decimal, len(views))
	for _, view := range views {
		account := view.Record.Account
		var institutionID domain.InstitutionID
		if account.InstitutionID != nil {
			institutionID = *account.InstitutionID
		}
		group := groups[institutionID]
		if group == nil {
			group = &institutionAccounts{AccountInstitutionGroup: AccountInstitutionGroup{
				InstitutionID: account.InstitutionID, InstitutionName: view.Record.InstitutionName,
			}}
			groups[institutionID] = group
		}
		group.AccountIDs = append(group.AccountIDs, account.ID)
		if account.ArchivedAt != nil {
			group.ArchivedCount++
			continue
		}
		group.ActiveCount++
		valuation := view.Valuation
		if valuation == nil || valuation.BaseValue == nil || !valuation.Complete {
			group.MissingCount++
		}
		if valuation == nil || valuation.BaseValue == nil {
			continue
		}
		amount := view.baseExact
		magnitudes[account.ID] = amount.Abs()
		if account.IsLiability() {
			amount = amount.Neg()
		}
		group.exact = group.exact.Add(amount)
		group.hasValue = true
	}
	ordered := make([]*institutionAccounts, 0, len(groups))
	for _, group := range groups {
		slices.SortStableFunc(group.AccountIDs, func(left, right domain.AccountID) int {
			a, hasA := magnitudes[left]
			b, hasB := magnitudes[right]
			switch {
			case hasA && hasB:
				return b.Cmp(a)
			case hasA:
				return -1
			case hasB:
				return 1
			default:
				return 0
			}
		})
		if group.hasValue {
			amount, err := signedMoneyView(group.exact, currency)
			if err != nil {
				return nil, nil, err
			}
			group.KnownSubtotal = &amount
			if group.MissingCount == 0 {
				group.Total = &amount
			}
		}
		ordered = append(ordered, group)
	}
	slices.SortFunc(ordered, func(left, right *institutionAccounts) int {
		if left.InstitutionID == nil {
			if right.InstitutionID == nil {
				return 0
			}
			return 1
		}
		if right.InstitutionID == nil {
			return -1
		}
		if left.hasValue != right.hasValue {
			if left.hasValue {
				return -1
			}
			return 1
		}
		return cmp.Or(right.exact.Cmp(left.exact), cmp.Compare(left.InstitutionName, right.InstitutionName),
			cmp.Compare(*left.InstitutionID, *right.InstitutionID))
	})
	result := make([]AccountInstitutionGroup, 0, len(ordered))
	for _, group := range ordered {
		result = append(result, group.AccountInstitutionGroup)
	}
	return views, result, nil
}
