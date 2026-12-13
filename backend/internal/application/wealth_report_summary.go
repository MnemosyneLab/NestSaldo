package application

import (
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

// A complete valuation alone says nothing about how cash flows were
// classified. Require recorded income and reject unexplained movements
// before aggregation, even if opposite adjustments cancel for the period.
func recordedCashFlowsComparable(days []domain.ComponentDay) bool {
	income := false
	for _, day := range days {
		if day.Status != domain.CompletenessOK {
			return false
		}
		for _, key := range []domain.AttributionBucket{domain.BucketAdjustment, domain.BucketResidual, domain.BucketExternalFlow} {
			if amount, _, ok := assetBucketAmount(day, key); ok && !amount.IsZero() {
				return false
			}
		}
		for _, effect := range day.AttributedEffects {
			if effect.AssetBucket == nil {
				continue
			}
			switch *effect.AssetBucket {
			case domain.BucketIncome, domain.BucketSpending:
				if effect.SourceEffect.ActivityID == "" {
					return false
				}
				income = income || *effect.AssetBucket == domain.BucketIncome
			case domain.BucketAdjustment, domain.BucketResidual, domain.BucketExternalFlow:
				return false
			}
		}
	}
	return income
}

// Facts are deterministic and locale independent. A language change only
// reformats them. Their amounts and driver keys refer to this saved series.
type WealthReportSummaryFact struct {
	Key    string            `json:"key"`
	Money  *domain.MoneyView `json:"money,omitempty"`
	Driver string            `json:"driver,omitempty"`
}

func verifiedReportAmount(amount WealthReportAmount) bool {
	return amount.Status == string(domain.CompletenessOK) && !amount.Estimated && amount.Amount != ""
}

func wealthReportSummaryFacts(series WealthReportSeries, a WealthReportAnalysis) []WealthReportSummaryFact {
	delta := series.Change.NetWorth
	if !verifiedReportAmount(series.Opening.NetWorth) || !verifiedReportAmount(series.Closing.NetWorth) || !verifiedReportAmount(delta) {
		return []WealthReportSummaryFact{{Key: "incomplete"}}
	}
	facts := []WealthReportSummaryFact{{Key: "change", Money: &domain.MoneyView{Currency: domain.CurrencyCode(series.Currency), Amount: delta.Amount}}}
	if a.Status != domain.CompletenessOK || a.ResidualIssueCount > 0 || a.AttributionGap == nil || a.AttributionGap.Amount != "0" {
		return append(facts, WealthReportSummaryFact{Key: "gap"})
	}
	if a.Savings != nil && (a.Income != nil && a.Income.Amount != "0" || a.Expenses != nil && a.Expenses.Amount != "0") {
		facts = append(facts, WealthReportSummaryFact{Key: "savings", Money: a.Savings})
	}
	// Stable driver order breaks ties. Keep the signed impact, and never
	// describe a residual, zero or missing amount as the cause of a change.
	var largest WealthReportDriver
	magnitude := decimal.Zero
	for _, row := range a.Drivers {
		if row.Money == nil || row.Money.Currency.String() != series.Currency || row.Key == string(domain.BucketResidual) {
			continue
		}
		value, err := decimal.NewFromString(row.Money.Amount)
		if err == nil && value.Abs().GreaterThan(magnitude) {
			largest, magnitude = row, value.Abs()
		}
	}
	if largest.Money != nil {
		facts = append(facts, WealthReportSummaryFact{Key: "driver", Driver: largest.Key, Money: largest.Money})
	}
	return facts
}
