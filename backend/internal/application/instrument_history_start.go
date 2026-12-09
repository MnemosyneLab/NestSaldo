package application

import (
	"context"
	"slices"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

type instrumentExposure struct {
	ranges  []DateRange
	opening bool
}

func (s *Service) instrumentHistoryExposure(ctx context.Context, origin domain.HistoryOrigin, now time.Time, through string) (map[domain.InstrumentID]instrumentExposure, error) {
	components, err := s.repository.ListHistoryOriginComponents(ctx, origin.ID)
	if err != nil {
		return nil, err
	}
	activities, err := s.repository.ListActivitiesUntil(ctx, origin.HouseholdID, now)
	if err != nil {
		return nil, err
	}
	portfolio, err := s.repository.ReadPortfolioSnapshot(ctx, domain.AccountFilter{IncludeArchived: true})
	if err != nil {
		return nil, err
	}
	return instrumentExposureOnCloses(origin, components, activities, portfolio.Holdings, through)
}

// Exposure uses end-of-day quantities from the same opening facts and
// effective quantity legs as replay. A transaction can still require its own
// price or FX evidence without requiring a close for a position that is flat.
func instrumentExposureOnCloses(origin domain.HistoryOrigin, components []domain.HistoryOriginComponent,
	activities []domain.Activity, holdings []domain.Holding, through string) (map[domain.InstrumentID]instrumentExposure, error) {
	location, err := time.LoadLocation(origin.Timezone)
	if err != nil {
		return nil, err
	}
	first := origin.StartedAt.In(location).Format(time.DateOnly)
	holdingInstruments := make(map[domain.HoldingID]domain.InstrumentID, len(holdings))
	for _, holding := range holdings {
		holdingInstruments[holding.ID] = holding.InstrumentID
	}
	initial := make(map[domain.InstrumentID]decimal.Decimal)
	changes := make(map[domain.InstrumentID]map[string]decimal.Decimal)
	for _, component := range components {
		if component.Kind != domain.HistoryOriginHoldingQuantity || component.InstrumentID == nil || component.Quantity == nil || component.Quantity.IsZero() {
			continue
		}
		id := *component.InstrumentID
		initial[id] = initial[id].Add(component.Quantity.Decimal())
		changes[id] = make(map[string]decimal.Decimal)
	}
	for _, activity := range activities {
		date := activity.EffectiveAt.In(location).Format(time.DateOnly)
		if activity.EffectiveAt.Before(origin.StartedAt) || date > through {
			continue
		}
		for _, effect := range activity.Effects {
			if effect.Target != domain.EffectTargetHoldingQuantity || effect.Quantity == nil || effect.Quantity.IsZero() {
				continue
			}
			var id domain.InstrumentID
			if effect.HoldingID != nil {
				id = holdingInstruments[*effect.HoldingID]
			}
			if id == "" && effect.InstrumentID != nil {
				id = *effect.InstrumentID
			}
			if id == "" {
				continue
			}
			if changes[id] == nil {
				changes[id] = make(map[string]decimal.Decimal)
			}
			delta := effect.Quantity.Decimal()
			if effect.Direction == domain.EffectRemoved {
				delta = delta.Neg()
			}
			changes[id][date] = changes[id][date].Add(delta)
		}
	}
	result := make(map[domain.InstrumentID]instrumentExposure, len(changes))
	for id, deltas := range changes {
		dates := make([]string, 0, len(deltas))
		for date := range deltas {
			dates = append(dates, date)
		}
		slices.Sort(dates)
		quantity := initial[id]
		exposure := instrumentExposure{opening: !quantity.IsZero()}
		start := ""
		if exposure.opening {
			start = first
		}
		for _, date := range dates {
			quantity = quantity.Add(deltas[date])
			switch {
			case start == "" && !quantity.IsZero():
				start = date
			case start != "" && quantity.IsZero():
				previous, err := previousLocalDate(date)
				if err != nil {
					return nil, err
				}
				if previous >= start {
					exposure.ranges = append(exposure.ranges, DateRange{Start: MarketDate(start), End: MarketDate(previous)})
				}
				start = ""
			}
		}
		if start != "" && start <= through {
			exposure.ranges = append(exposure.ranges, DateRange{Start: MarketDate(start), End: MarketDate(through)})
		}
		if exposure.opening || len(exposure.ranges) > 0 {
			result[id] = exposure
		}
	}
	return result, nil
}
