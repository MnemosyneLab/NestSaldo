package application

import (
	"context"
	"slices"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

type InvestmentPosition struct {
	Holdings      domain.InstrumentHoldingsView
	BaseValue     *domain.MoneyView
	WeightBPS     *int
	PriceEvidence *domain.QuoteEvidenceView
}

type InvestmentAssets struct {
	Portfolio domain.PortfolioValuation
	Positions []InvestmentPosition
}

// InvestmentAssets captures valuation facts and cost history together. A
// filtered table retains the full replay inputs for cost carried by transfers.
func (s *Service) InvestmentAssets(ctx context.Context, accountID *domain.AccountID,
	instrumentID *domain.InstrumentID, includeClosed bool) (InvestmentAssets, error) {
	inputs, err := s.repository.ReadGainSnapshot(ctx)
	if err != nil {
		return InvestmentAssets{}, err
	}
	snapshot := inputs.Portfolio
	if accountID != nil {
		index := slices.IndexFunc(snapshot.Accounts, func(record domain.AccountRecord) bool { return record.Account.ID == *accountID })
		if index < 0 {
			return InvestmentAssets{}, &domain.Error{Code: domain.ErrNotFound, Field: "accountId", Message: "account was not found"}
		}
		snapshot.Accounts = snapshot.Accounts[index : index+1]
	}
	retained := func(position domain.Holding) bool {
		return (accountID == nil || position.AccountID == *accountID) && (includeClosed || !position.Quantity.IsZero())
	}
	visible := func(position domain.Holding) bool {
		return retained(position) && (instrumentID == nil || position.InstrumentID == *instrumentID)
	}
	groups, _, err := s.gain.instrumentHoldingsFrom(ctx, inputs, visible)
	if err != nil {
		return InvestmentAssets{}, err
	}
	snapshot.Holdings = slices.DeleteFunc(slices.Clone(snapshot.Holdings), func(position domain.Holding) bool { return !retained(position) })
	portfolio, err := s.valuation.PortfolioSnapshot(snapshot)
	if err != nil {
		return InvestmentAssets{}, err
	}
	positions, err := projectInvestmentPositions(groups, portfolio)
	if err != nil {
		return InvestmentAssets{}, err
	}
	return InvestmentAssets{Portfolio: portfolio, Positions: positions}, nil
}

func projectInvestmentPositions(groups []domain.InstrumentHoldingsView, portfolio domain.PortfolioValuation) ([]InvestmentPosition, error) {
	values := map[string]decimal.Decimal{}
	missing := map[string]bool{}
	quotes := map[string]*domain.QuoteEvidenceView{}
	denominator := decimal.Zero
	for _, account := range portfolio.Accounts {
		for _, component := range account.Components {
			if component.InstrumentID == nil {
				continue
			}
			id := component.InstrumentID.String()
			if candidate := component.PriceEvidence; candidate != nil && (quotes[id] == nil || candidate.QuotedAt.After(quotes[id].QuotedAt)) {
				quotes[id] = candidate
			}
			if !component.Available || component.BaseAmountExact == "" {
				missing[id] = true
				continue
			}
			value, err := decimal.NewFromString(component.BaseAmountExact)
			if err != nil {
				return nil, &domain.Error{Code: domain.ErrIntegrity, Field: "amount", Message: "stored position valuation is invalid"}
			}
			values[id] = values[id].Add(value)
			denominator = denominator.Add(value)
		}
	}
	weights := map[string]int{}
	if portfolio.Complete && denominator.IsPositive() {
		allocations, err := makeAllocations(values, nil, denominator, portfolio.Currency)
		if err != nil {
			return nil, err
		}
		for _, allocation := range allocations {
			weights[allocation.Key] = allocation.ShareBPS
		}
	}
	result := make([]InvestmentPosition, 0, len(groups))
	for _, group := range groups {
		id := group.InstrumentID.String()
		row := InvestmentPosition{Holdings: group, PriceEvidence: quotes[id]}
		if group.Amounts.Quantity == "0" {
			// This row is reachable only through the explicit closed-position list.
			row.BaseValue = &domain.MoneyView{Amount: "0", Currency: portfolio.Currency}
		} else if value, ok := values[id]; ok && !missing[id] {
			amount, err := moneyView(value, portfolio.Currency)
			if err != nil {
				return nil, err
			}
			row.BaseValue = &amount
		}
		if bps, ok := weights[id]; ok && !missing[id] {
			row.WeightBPS = &bps
		}
		result = append(result, row)
	}
	return result, nil
}
