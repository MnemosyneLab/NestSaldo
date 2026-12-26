package application

import (
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/shopspring/decimal"
)

// A market reference shared by the two quantity legs, independent of cost basis.
type positionTransferMark struct {
	price   decimal.Decimal
	fxQuote *domain.FXQuote
}

func isPairedPositionTransfer(activity domain.Activity, endpoints []domain.ComponentID) bool {
	if activity.Kind != domain.ActivityPositionTransfer || len(activity.Effects) != 2 || len(endpoints) != 2 {
		return false
	}
	for i, leg := range activity.Effects {
		component := endpoints[i]
		if leg.Target != domain.EffectTargetHoldingQuantity || leg.Classification != domain.ClassificationInternalTransfer ||
			leg.HoldingID == nil || leg.Quantity == nil || leg.InstrumentID == nil || component.InstrumentID == nil || *component.InstrumentID != *leg.InstrumentID {
			return false
		}
	}
	a, b := activity.Effects[0], activity.Effects[1]
	return *a.HoldingID != *b.HoldingID && *a.InstrumentID == *b.InstrumentID &&
		a.Direction != b.Direction && a.Quantity.Decimal().Equal(b.Quantity.Decimal())
}

func (u analysisUniverse) classifyPositionTransfer(activity domain.Activity, endpoints []domain.ComponentID, close domain.DailyValuationSnapshot, input AnalysisInputs, query domain.AnalysisQuery) ([]classifiedAnalysisEffect, error) {
	mark := u.positionTransferClose(endpoints[0], close, input, query)
	amount := decimal.Zero
	if mark != nil {
		native := activity.Effects[0].Quantity.Decimal().Mul(mark.price)
		exact, available, err := convertForAnalysis(native, endpoints[0].Currency, input.Portfolio.Household.BaseCurrency, mark.fxQuote, query.Valuation)
		if err != nil {
			return nil, err
		}
		if available {
			amount, err = analysisRationalDecimal(exact)
			if err != nil {
				return nil, err
			}
		} else {
			mark = nil
		}
	}
	results := make([]classifiedAnalysisEffect, 2)
	for i, leg := range activity.Effects {
		signed := signedDirection(leg.Direction, amount)
		results[i] = classifiedAnalysisEffect{
			activity: activity, effect: leg, component: endpoints[i], neutral: true,
			amount: signed, amountKnown: mark != nil, transferMark: mark,
			potentialDietzAmount: signed, potentialDietzKnown: mark != nil,
		}
	}
	return results, nil
}

// A full transfer can leave either or both endpoints at zero (A → B → C).
// Use the instrument's adopted close across the selected holdings so each hop
// cancels and the source retains the day's price and currency movements.
func (u analysisUniverse) positionTransferClose(component domain.ComponentID, close domain.DailyValuationSnapshot, input AnalysisInputs, query domain.AnalysisQuery) *positionTransferMark {
	for _, item := range close.Items {
		if item.InstrumentID == nil || *item.InstrumentID != *component.InstrumentID || item.NativeCurrency != component.Currency ||
			!u.componentInUniverse(componentIDForItem(item, u.accounts[item.AccountID])) || snapshotItemIsKnownZero(item) {
			continue
		}
		quote := u.quoteForItem(item, input.InstrumentQuotes, close.CutoffAt)
		if !item.Complete || quote == nil {
			return nil
		}
		mark := &positionTransferMark{price: quote.UnitPrice.Decimal()}
		if query.Valuation == domain.ValuationBase {
			var ok bool
			mark.fxQuote, ok = u.fxQuoteForItem(item, input, close.CutoffAt)
			if !ok {
				return nil
			}
		}
		return mark
	}
	// With no remaining exposure, the holding bridge uses the last sale
	// price and event FX. The same evidence must reach the emptied source.
	var sale *domain.Activity
	for i := range input.Activities {
		event := &input.Activities[i]
		trade := event.TradeDetail
		if trade == nil || trade.Side != domain.TradeSell || trade.InstrumentID != *component.InstrumentID ||
			activityLocalDate(*event, input.Origin.Timezone) != close.LocalDate || sale != nil && event.EffectiveAt.Before(sale.EffectiveAt) {
			continue
		}
		owner, ok := u.returnOwner(&trade.HoldingID, &trade.InstrumentID)
		if ok && u.componentInUniverse(owner) {
			sale = event
		}
	}
	if sale == nil {
		return nil
	}
	mark := &positionTransferMark{price: sale.TradeDetail.UnitPrice.Decimal()}
	household := input.Portfolio.Household
	if query.Valuation == domain.ValuationBase && component.Currency != household.BaseCurrency {
		mark.fxQuote = fxQuoteAt(input.FXQuotes, input.Portfolio.FXPreferences, household.ID, component.Currency, household.BaseCurrency, sale.EffectiveAt)
		if mark.fxQuote == nil {
			return nil
		}
	}
	return mark
}
