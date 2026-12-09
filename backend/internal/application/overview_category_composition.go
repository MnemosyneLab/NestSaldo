package application

import (
	"sort"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

// Overview composition uses the same availability and quote-evidence rules
// as the headline. An unpriced component still has a category when its
// account or instrument gives us one.
type overviewComposition map[string]*displayAccumulator

func (rows overviewComposition) add(key string, component domain.ValuationComponent, date string, zone *time.Location) (provisional bool, err error) {
	bucket := rows[key]
	if bucket == nil {
		bucket = &displayAccumulator{ledgerLocation: zone}
		rows[key] = bucket
	}
	before := bucket.quality.ProvisionalCount
	err = bucket.add(component, component.MissingInputs, date, true)
	return bucket.quality.ProvisionalCount > before, err
}

func (rows overviewComposition) finish() []domain.OverviewCategory {
	total := decimal.Zero
	for _, bucket := range rows {
		total = total.Add(bucket.sum)
	}
	result := make([]domain.OverviewCategory, 0, len(rows))
	for key, bucket := range rows {
		row := domain.OverviewCategory{Key: key, MissingCount: bucket.quality.UnpricedCount, ProvisionalCount: bucket.quality.ProvisionalCount}
		if bucket.quality.ValuedCount > 0 {
			value := bucket.sum
			row.Amount = &value
			if !total.IsZero() {
				// Fractions are projected from exact amounts. Keep enough
				// digits for a tiny nonzero proportion to survive formatting.
				row.ShareRatio = value.DivRound(total, 48).String()
			}
		}
		result = append(result, row)
	}
	sort.Slice(result, func(i, j int) bool {
		a, b := result[i], result[j]
		if a.Amount == nil || b.Amount == nil {
			if (a.Amount == nil) != (b.Amount == nil) {
				return a.Amount != nil
			}
		} else if cmp := a.Amount.Cmp(*b.Amount); cmp != 0 {
			return cmp > 0
		}
		return a.Key < b.Key
	})
	return result
}
