package application

import (
	"context"
	"slices"
	"strings"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

type AccountView struct {
	Record          domain.AccountRecord
	Valuation       *domain.AccountValuation
	MemberBaseValue *domain.SignedMoneyView
	baseExact       decimal.Decimal
}

// Keep fractional units until presentation. Ownership uses integer basis
// points, so scaling the product is exact even for converted balances.
func ownershipAmount(value decimal.Decimal, share domain.OwnershipShare) decimal.Decimal {
	return value.Mul(decimal.New(int64(share.ShareBPS), -4))
}

type AccountOwnershipPreview struct {
	domain.OwnershipShare
	OpeningAmount *domain.MoneyView
}

// PreviewAccountOwnership uses the same ordered split and opening balance
// convention as CreateAccount. It neither writes nor reserves an account.
func PreviewAccountOwnership(input AccountInput) ([]AccountOwnershipPreview, error) {
	shares, err := resolveOwnership(input)
	if err != nil {
		return nil, err
	}
	if len(input.Ownership) > 0 {
		if _, err := domain.ParseOwnership(shares); err != nil {
			return nil, err
		}
	}
	mode, err := domain.ParseTrackingMode(input.TrackingMode)
	if err != nil {
		return nil, err
	}
	var opening *domain.Money
	if mode != domain.TrackingHoldings && strings.TrimSpace(input.InitialAmount) != "" {
		primary, err := domain.ParseAccountType(input.AccountType)
		if err != nil {
			return nil, err
		}
		currency, err := domain.ParseSupportedCurrency(strings.ToUpper(strings.TrimSpace(input.DefaultCurrency)))
		if err != nil {
			return nil, err
		}
		amount, err := domain.ParseAccountAmount(input.InitialAmount, currency, primary)
		if err != nil {
			return nil, err
		}
		opening = &amount
	}
	result := make([]AccountOwnershipPreview, len(shares))
	for i, share := range shares {
		result[i].OwnershipShare = share
		if opening != nil {
			result[i].OpeningAmount = &domain.MoneyView{
				Amount: ownershipAmount(opening.Amount(), share).String(), Currency: opening.Currency(),
			}
		}
	}
	return result, nil
}

type AccountDetail struct {
	AccountView
	CashBalances  []domain.AccountCashValue
	ValuationDate string
}

// ListAccountViews reads account records and their current values from the same
// snapshot. Archived records remain selectable without a current valuation.
func (s *Service) ListAccountViews(ctx context.Context, filter domain.AccountFilter) ([]AccountView, error) {
	views, _, err := s.readAccountViews(ctx, filter)
	return views, err
}

func (s *Service) readAccountViews(ctx context.Context, filter domain.AccountFilter) ([]AccountView, domain.CurrencyCode, error) {
	snapshot, err := s.repository.ReadPortfolioSnapshot(ctx, filter)
	if err != nil {
		return nil, "", err
	}
	if snapshot.Household == nil {
		return []AccountView{}, "", nil
	}
	valuations, _, err := s.valuation.evaluate(snapshot)
	if err != nil {
		return nil, "", err
	}
	byID := make(map[domain.AccountID]*valuedAccount, len(valuations))
	for i := range valuations {
		valuation := &valuations[i]
		display, err := s.valuation.projectAccountDisplayValue(snapshot, valuation.model)
		if err != nil {
			return nil, "", err
		}
		valuation.model.DisplayValue = &display
		byID[valuation.model.Account.ID] = valuation
	}
	views := make([]AccountView, 0, len(snapshot.Accounts))
	for _, record := range snapshot.Accounts {
		view := AccountView{Record: record}
		if valuation := byID[record.Account.ID]; valuation != nil {
			view.Valuation, view.baseExact = &valuation.model, valuation.baseExact
			if filter.MemberID != nil && valuation.model.BaseValue != nil {
				for _, share := range record.Ownership.Shares() {
					if share.MemberID == *filter.MemberID {
						net := record.Account.ProjectBalance(valuation.baseExact).Net
						view.MemberBaseValue = &domain.SignedMoneyView{
							Amount: ownershipAmount(net, share).String(), Currency: snapshot.Household.BaseCurrency,
						}
						break
					}
				}
			}
		}
		views = append(views, view)
	}
	return views, snapshot.Household.BaseCurrency, nil
}

// ReadAccountDetail scopes portfolio inputs to the selected account ID. Native
// cash facts remain accessible after archiving for a read-only account detail.
func (s *Service) ReadAccountDetail(ctx context.Context, id domain.AccountID) (AccountDetail, error) {
	snapshot, err := s.repository.ReadPortfolioSnapshot(ctx, domain.AccountFilter{
		AccountIDs: []domain.AccountID{id}, IncludeArchived: true,
	})
	if err != nil {
		return AccountDetail{}, err
	}
	if len(snapshot.Accounts) == 0 {
		return AccountDetail{}, &domain.Error{Code: domain.ErrNotFound, Message: "account was not found"}
	}
	result := AccountDetail{
		AccountView: AccountView{Record: snapshot.Accounts[0]},
		CashBalances: slices.DeleteFunc(latestCashValues(snapshot.CashValues), func(value domain.AccountCashValue) bool {
			return value.Amount.IsZero()
		}),
	}
	valuations, _, err := s.valuation.ValueAccountCompositions(snapshot)
	if err != nil {
		return AccountDetail{}, err
	}
	if len(valuations) != 0 {
		result.Valuation = &valuations[0]
		if snapshot.Origin != nil {
			date, _, err := domain.LocalCivilDate(s.now(), snapshot.Origin.Timezone)
			if err != nil {
				return AccountDetail{}, err
			}
			result.ValuationDate = date
		}
	}
	return result, nil
}
