package application

import (
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

// planAnalysisQuoteDependencies changes only quote hydration. Classification runs
// before output filtering, so all activity instruments (including opposite
// transfer legs, corrections and cost effects) remain dependencies. This planner
// never filters snapshots or portfolio metadata; snapshot admission is separate.
// Unknown references retain the full quote set.
func planAnalysisQuoteDependencies(input AnalysisInputs, query domain.AnalysisQuery) []domain.InstrumentID {
	full := make([]domain.InstrumentID, 0, len(input.Portfolio.Instruments))
	known := map[domain.InstrumentID]bool{}
	for _, instrument := range input.Portfolio.Instruments {
		full = append(full, instrument.ID)
		known[instrument.ID] = true
	}
	if query.Scope.Kind != domain.ScopeAccount || query.Scope.ID == "" {
		return full
	}
	accounts := map[domain.AccountID]bool{}
	for _, record := range input.Portfolio.Accounts {
		accounts[record.Account.ID] = true
	}
	selected := domain.AccountID(query.Scope.ID)
	if !accounts[selected] {
		return full
	}
	needed := map[domain.InstrumentID]bool{}
	holdings := map[domain.HoldingID]domain.Holding{}
	for _, holding := range input.Portfolio.Holdings {
		holdings[holding.ID] = holding
		if holding.AccountID == selected {
			needed[holding.InstrumentID] = true
		}
	}
	for _, snapshot := range input.Snapshots {
		for _, item := range snapshot.Items {
			if !accounts[item.AccountID] {
				return full
			}
			if item.AccountID == selected {
				if item.HoldingID != nil && item.InstrumentID == nil {
					return full
				}
				if item.InstrumentID != nil {
					needed[*item.InstrumentID] = true
				}
			}
		}
	}
	for _, activity := range input.Activities {
		if _, err := domain.ParseActivityKind(activity.Kind.String()); err != nil {
			return full
		}
		if activity.ProductContext != nil {
			needed[activity.ProductContext.InstrumentID] = true
		}
		if activity.TradeDetail != nil {
			needed[activity.TradeDetail.InstrumentID] = true
		}
		if activity.DividendDetail != nil {
			needed[activity.DividendDetail.InstrumentID] = true
		}
		for _, effects := range [][]domain.ActivityEffect{activity.Effects, activity.RecordedEffects} {
			for _, effect := range effects {
				if effect.AccountID != nil && !accounts[*effect.AccountID] {
					return full
				}
				if effect.InstrumentID != nil {
					needed[*effect.InstrumentID] = true
				}
				if effect.HoldingID != nil {
					holding, ok := holdings[*effect.HoldingID]
					if !ok || !accounts[holding.AccountID] {
						return full
					}
					needed[holding.InstrumentID] = true
				}
			}
		}
	}
	for id := range needed {
		if !known[id] {
			return full
		}
	}
	result := make([]domain.InstrumentID, 0, len(needed))
	for _, id := range full {
		if needed[id] {
			result = append(result, id)
		}
	}
	return result
}

// planAnalysisQuoteRead retains stamps even when they point before the selected
// window. A non-nil missing or withdrawn stamp stays unavailable, as it does in
// quoteForItem and fxQuoteForItem. Only unstamped items ask for an as-of quote.
func planAnalysisQuoteRead(input AnalysisInputs, query domain.AnalysisQuery, location *time.Location) domain.AnalysisQuoteRead {
	var read domain.AnalysisQuoteRead
	priceIDs := make(map[string]bool)
	fxIDs := make(map[string]bool)
	prices := make(map[domain.AnalysisInstrumentQuoteRequest]bool)
	fx := make(map[domain.AnalysisFXQuoteRequest]bool)
	household := input.Portfolio.Household
	base := household.BaseCurrency
	byDate := make(map[string]domain.DailyValuationSnapshot, len(input.Snapshots))
	addPrice := func(id domain.InstrumentID, at time.Time) {
		request := domain.AnalysisInstrumentQuoteRequest{InstrumentID: id, Cutoff: at.UTC()}
		if !prices[request] {
			prices[request] = true
			read.InstrumentFallback = append(read.InstrumentFallback, request)
		}
	}
	addFX := func(native domain.CurrencyCode, at time.Time) {
		if native == "" || native == base {
			return
		}
		request := domain.AnalysisFXQuoteRequest{
			Native: native, Base: base, Cutoff: at.UTC(),
			Preference: analysisFXPreference(input.Portfolio.FXPreferences, household.ID, native, base),
		}
		if !fx[request] {
			fx[request] = true
			read.FXFallback = append(read.FXFallback, request)
		}
	}
	for _, snapshot := range input.Snapshots {
		byDate[snapshot.LocalDate] = snapshot
		for _, item := range snapshot.Items {
			if item.QuoteID != nil {
				if !priceIDs[*item.QuoteID] {
					priceIDs[*item.QuoteID] = true
					read.InstrumentQuoteIDs = append(read.InstrumentQuoteIDs, *item.QuoteID)
				}
			} else if item.InstrumentID != nil && item.NativeAmount != "" && item.NativeAmount != "0" {
				addPrice(*item.InstrumentID, snapshot.CutoffAt)
			}
			if item.FXQuoteID != nil {
				if !fxIDs[*item.FXQuoteID] {
					fxIDs[*item.FXQuoteID] = true
					read.FXQuoteIDs = append(read.FXQuoteIDs, *item.FXQuoteID)
				}
			} else if item.NativeAmount != "" && (item.NativeAmount != "0" || item.HoldingID != nil && item.QuoteID != nil) {
				// A position quoted at zero needs no FX to value that close,
				// but a rebound uses its opening FX for price attribution.
				addFX(item.NativeCurrency, snapshot.CutoffAt)
			}
		}
	}
	accounts := make(map[domain.AccountID]domain.Account, len(input.Portfolio.Accounts))
	for _, record := range input.Portfolio.Accounts {
		accounts[record.Account.ID] = record.Account
	}
	holdings := make(map[domain.HoldingID]domain.Holding, len(input.Portfolio.Holdings))
	for _, holding := range input.Portfolio.Holdings {
		holdings[holding.ID] = holding
	}
	instruments := make(map[domain.InstrumentID]domain.Instrument, len(input.Portfolio.Instruments))
	for _, instrument := range input.Portfolio.Instruments {
		instruments[instrument.ID] = instrument
	}
	events := make(map[domain.ActivityID]domain.Activity, len(input.Activities))
	for _, activity := range input.Activities {
		events[activity.ID] = activity
	}
	for _, activity := range input.Activities {
		date := activity.EffectiveAt.In(location).Format(time.DateOnly)
		current, ok := byDate[date]
		if !ok || date < string(query.From) || date > string(query.To) {
			continue
		}
		trade, kind := activity.TradeDetail, activity.Kind
		if kind == domain.ActivityReversal && activity.ReversesActivityID != nil && activity.ProductContext == nil {
			if original, ok := events[*activity.ReversesActivityID]; ok {
				trade, kind = original.TradeDetail, original.Kind
			}
		}
		if trade != nil {
			addFX(trade.Gross.Currency(), activity.EffectiveAt)
			if trade.Fee != nil {
				addFX(trade.Fee.Currency(), activity.EffectiveAt)
			}
		}
		for _, effect := range activity.Effects {
			if effect.Money != nil {
				addFX(effect.Money.Currency(), activity.EffectiveAt)
			}
			if effect.CostUnitPrice != nil {
				if component, ok := componentForEffect(effect, accounts, holdings, instruments); ok {
					addFX(component.Currency, activity.EffectiveAt)
				}
			}
		}
		if kind == domain.ActivityPositionTransfer {
			// Transfer classification can inspect zero endpoints. A removed
			// position can also value the prior item as of the transfer day's close.
			for _, item := range current.Items {
				if item.InstrumentID != nil && item.QuoteID == nil {
					addPrice(*item.InstrumentID, current.CutoffAt)
				}
			}
			label, _ := time.Parse(time.DateOnly, date)
			previous, err := analysisPreviousExistingCivilDateLabel(label, location)
			if err == nil {
				prior := byDate[previous.Format(time.DateOnly)]
				for _, item := range prior.Items {
					if item.InstrumentID != nil && item.QuoteID == nil {
						addPrice(*item.InstrumentID, prior.CutoffAt)
						addPrice(*item.InstrumentID, current.CutoffAt)
					}
				}
			}
		}
	}
	return read
}
