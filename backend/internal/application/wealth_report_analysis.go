package application

import (
	"cmp"
	"context"
	"slices"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

type WealthReportAnalysis struct {
	Status             domain.Completeness    `json:"status"`
	Drivers            []WealthReportDriver   `json:"drivers"`
	ResidualIssueCount int                    `json:"residualIssueCount"`
	Income             *domain.MoneyView      `json:"income,omitempty"`
	Expenses           *domain.MoneyView      `json:"expenses,omitempty"`
	Savings            *domain.MoneyView      `json:"savings,omitempty"`
	InvestmentReturn   *domain.MoneyView      `json:"investmentReturn,omitempty"`
	ReturnStatus       domain.Completeness    `json:"returnStatus"`
	ReturnRate         *string                `json:"returnRate,omitempty"`
	RatedDays          int                    `json:"ratedDays"`
	TotalDays          int                    `json:"totalDays"`
	Exchanges          []WealthReportExchange `json:"exchanges"`
}

type WealthReportDriver struct {
	Key   string            `json:"key"`
	Money *domain.MoneyView `json:"money"`
}

type WealthReportExchange struct {
	ActivityID string            `json:"activityId"`
	Date       string            `json:"date"`
	Sold       domain.MoneyView  `json:"sold"`
	Bought     domain.MoneyView  `json:"bought"`
	Fee        *domain.MoneyView `json:"fee,omitempty"`
}

func (p WealthReportPeriod) query() domain.AnalysisQuery {
	return domain.AnalysisQuery{Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, From: p.From, To: p.To,
		Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: true}
}

// Resolve both analysis universes against the very same capture as the
// balance sheets. A historical account outside today's eligible universe
// cannot be silently dropped from the attribution.
func buildWealthReportAnalysis(ctx context.Context, input AnalysisInputs, query domain.AnalysisQuery) (WealthReportAnalysis, error) {
	result := WealthReportAnalysis{Status: domain.CompletenessUnavailable, ReturnStatus: domain.CompletenessUnavailable, Drivers: []WealthReportDriver{}, Exchanges: []WealthReportExchange{}}
	eligible := make(map[domain.AccountID]bool)
	for _, r := range input.Portfolio.Accounts {
		eligible[r.Account.ID] = domain.AccountEligibleForNetWorth(r.Account)
	}
	for _, s := range input.Snapshots {
		for _, item := range s.Items {
			if !eligible[item.AccountID] {
				return result, nil
			}
		}
	}
	assets, err := computeAnalysisForValuationUniverseContext(ctx, input, query, false)
	if err != nil {
		return result, err
	}
	returns, err := computeAnalysisForValuationUniverseContext(ctx, input, query, true)
	if err != nil {
		return result, err
	}
	projectWealthReportAnalysis(&result, assets, returns, input.Portfolio.Household.BaseCurrency)
	result.Exchanges, err = wealthReportExchanges(input, query, eligible)
	return result, err
}

func reportMoney(m *domain.SignedMoney) *domain.MoneyView {
	if m == nil {
		return nil
	}
	return &domain.MoneyView{Amount: m.CanonicalAmount(), Currency: m.Currency()}
}

func projectWealthReportAnalysis(out *WealthReportAnalysis, assets, returns domain.PeriodAnalysisResult, base domain.CurrencyCode) {
	change, buckets := foldAssetChangeAndWaterfall(assets, "", true)
	out.Status = change.Status
	out.ResidualIssueCount = change.ResidualIssueCount
	for _, row := range change.Waterfall {
		out.Drivers = append(out.Drivers, WealthReportDriver{Key: row.Key, Money: reportMoney(row.Amount)})
	}
	// Only the recorded income and spending buckets belong in savings.
	// Spending in the waterfall is signed, spending in the summary is a cost.
	income, hasIncome := buckets[domain.BucketIncome]
	spending, hasSpending := buckets[domain.BucketSpending]
	if hasIncome || out.Status == domain.CompletenessOK {
		out.Income = &domain.MoneyView{Amount: income.String(), Currency: base}
	}
	if hasSpending || out.Status == domain.CompletenessOK {
		out.Expenses = &domain.MoneyView{Amount: spending.Neg().String(), Currency: base}
	}
	if out.Income != nil && out.Expenses != nil {
		out.Savings = &domain.MoneyView{Amount: income.Add(spending).String(), Currency: base}
	}
	out.ReturnStatus = returnAvailability(returns, "").Status
	out.InvestmentReturn = reportMoney(returns.ReturnAmount)
	out.RatedDays, out.TotalDays = returns.Coverage.RatedDays, returns.Coverage.TotalDays
	if returns.ReturnRate != nil {
		rate := returns.ReturnRate.String()
		out.ReturnRate = &rate
	}
}

// Pair only explicitly recorded conversions. A reversal represents the
// opposite legs, with a negative fee for any fee that was refunded.
func wealthReportExchanges(input AnalysisInputs, query domain.AnalysisQuery, eligible map[domain.AccountID]bool) ([]WealthReportExchange, error) {
	location, err := time.LoadLocation(input.Origin.Timezone)
	if err != nil {
		return nil, err
	}
	originals := map[domain.ActivityID]bool{}
	for _, a := range input.Activities {
		if a.Kind == domain.ActivityFXConversion {
			originals[a.ID] = true
		}
	}
	results := []WealthReportExchange{}
	for _, a := range input.Activities {
		if a.Kind != domain.ActivityFXConversion && !(a.Kind == domain.ActivityReversal && a.ReversesActivityID != nil && originals[*a.ReversesActivityID]) {
			continue
		}
		date := a.EffectiveAt.In(location).Format(time.DateOnly)
		if date < query.From || date > query.To {
			continue
		}
		pair := WealthReportExchange{ActivityID: a.ID.String(), Date: date}
		for _, effect := range a.Effects {
			if effect.AccountID == nil || !eligible[*effect.AccountID] || effect.Money == nil {
				continue
			}
			amount := domain.MoneyView{Currency: effect.Money.Currency(), Amount: effect.Money.CanonicalAmount()}
			switch effect.Classification {
			case domain.ClassificationInternalTransfer:
				if effect.Direction == domain.EffectRemoved {
					pair.Sold = amount
				} else if effect.Direction == domain.EffectAdded {
					pair.Bought = amount
				}
			case domain.ClassificationFee:
				if effect.Direction == domain.EffectAdded {
					amount.Amount = effect.Money.Amount().Neg().String()
				}
				pair.Fee = &amount
			}
		}
		if pair.Sold.Currency != "" && pair.Bought.Currency != "" && pair.Sold.Currency != pair.Bought.Currency {
			results = append(results, pair)
		}
	}
	slices.SortFunc(results, func(a, b WealthReportExchange) int {
		return cmp.Or(cmp.Compare(a.Date, b.Date), cmp.Compare(a.ActivityID, b.ActivityID))
	})
	return results, nil
}
