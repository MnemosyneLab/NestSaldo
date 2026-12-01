package application

import (
	"context"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

type AccountView struct {
	Record    domain.AccountRecord
	Valuation *domain.AccountValuation
}

type AccountDetail struct {
	AccountView
	CashBalances []domain.AccountCashValue
}

// ListAccountViews reads account records and their current values from the same
// snapshot. Archived records remain selectable without a current valuation.
func (s *Service) ListAccountViews(ctx context.Context, filter domain.AccountFilter) ([]AccountView, error) {
	snapshot, err := s.repository.ReadPortfolioSnapshot(ctx, filter)
	if err != nil {
		return nil, err
	}
	valuations, _, err := s.valuation.ValueAccounts(snapshot)
	if err != nil {
		return nil, err
	}
	byID := make(map[domain.AccountID]*domain.AccountValuation, len(valuations))
	for i := range valuations {
		valuation := &valuations[i]
		display, err := s.valuation.projectAccountDisplayValue(snapshot, *valuation)
		if err != nil {
			return nil, err
		}
		valuation.DisplayValue = &display
		byID[valuation.Account.ID] = valuation
	}
	views := make([]AccountView, 0, len(snapshot.Accounts))
	for _, record := range snapshot.Accounts {
		views = append(views, AccountView{Record: record, Valuation: byID[record.Account.ID]})
	}
	return views, nil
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
		AccountView:  AccountView{Record: snapshot.Accounts[0]},
		CashBalances: latestCashValues(snapshot.CashValues),
	}
	valuations, _, err := s.valuation.ValueAccountCompositions(snapshot)
	if err != nil {
		return AccountDetail{}, err
	}
	if len(valuations) != 0 {
		result.Valuation = &valuations[0]
	}
	return result, nil
}
