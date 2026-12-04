package application

import (
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

type overviewBreakdown struct {
	amounts  map[string]decimal.Decimal
	coverage map[string]domain.OverviewBreakdownCoverage
}

func newOverviewBreakdown() overviewBreakdown {
	return overviewBreakdown{amounts: map[string]decimal.Decimal{}, coverage: map[string]domain.OverviewBreakdownCoverage{}}
}

func (b overviewBreakdown) add(key string, amount decimal.Decimal, coverage domain.OverviewBreakdownCoverage) {
	b.amounts[key] = b.amounts[key].Add(amount)
	existing := b.coverage[key]
	existing.HasKnownValue = existing.HasKnownValue || coverage.HasKnownValue
	existing.MissingCount += coverage.MissingCount
	b.coverage[key] = existing
}

func (b overviewBreakdown) finish(denominator decimal.Decimal, labels, icons map[string]string) []domain.BreakdownItem {
	rows := makeBreakdownWithLabels(b.amounts, denominator, labels)
	for index := range rows {
		key := rows[index].Key
		rows[index].OverviewCoverage = b.coverage[key]
		rows[index].OverviewIconKey = icons[key]
	}
	return rows
}
