package application

import (
	"context"
	"slices"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

type AccountView struct {
	Record    domain.AccountRecord
	Valuation *domain.AccountValuation
	baseExact decimal.Decimal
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
