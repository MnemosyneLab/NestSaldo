package application

import (
	"context"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

// A report's boundaries use closing inventories, but flows and event links
// belong to the account scope at the time of the transaction. A loan can be
// paid off and archived before that day's first and only closing snapshot.
type reportAccountHistory map[domain.AccountID]*reportAccountStates

type reportAccountStates struct {
	baseline *domain.HistoryOriginAccountState
	changes  []domain.AccountStateObservation
}

func (s *Service) reportAccountHistory(ctx context.Context, input AnalysisInputs) (reportAccountHistory, error) {
	if len(input.Activities) == 0 {
		return nil, nil
	}
	origin, err := s.repository.HistoryOriginData(ctx, input.Origin.ID)
	if err != nil {
		return nil, err
	}
	observations, err := s.repository.ListAccountStateObservations(ctx, input.Origin.HouseholdID)
	if err != nil {
		return nil, err
	}
	history := make(reportAccountHistory)
	for i := range origin.AccountStates {
		state := &origin.AccountStates[i]
		history[state.AccountID] = &reportAccountStates{baseline: state}
	}
	for _, observation := range observations {
		id := observation.AccountID
		if history[id] == nil {
			history[id] = &reportAccountStates{}
		}
		history[id].changes = append(history[id].changes, observation)
	}
	return history, nil
}

func (history reportAccountHistory) includes(a domain.Account, at time.Time, fallback bool) bool {
	states := history[a.ID]
	if states == nil {
		return fallback
	}
	// Match historical replay for backdated activity on a later-created
	// account. Never project a subsequent archive or preference backwards.
	cutoff := at
	if a.CreatedAt.After(cutoff) {
		cutoff = a.CreatedAt
	}
	if state := latestAccountObservation(states.changes, a.ID, cutoff); state != nil {
		a.IncludeInNetWorth, a.ArchivedAt = state.IncludeInNetWorth, state.ArchivedAt
	} else if states.baseline != nil {
		a.IncludeInNetWorth, a.ArchivedAt = states.baseline.IncludeInNetWorth, states.baseline.ArchivedAt
	} else {
		return fallback
	}
	if a.ArchivedAt != nil && a.ArchivedAt.After(at) {
		a.ArchivedAt = nil
	}
	return domain.AccountEligibleForNetWorth(a)
}

// The analysis kernel resolves its universe from today's eligible accounts
// present in at least one inventory. A same-day archive can leave no such
// evidence. Even offsetting income and spending can then disappear without
// changing the net worth reconciliation. Check both directions of that
// mismatch before publishing a household or per-currency attribution.
type reportAnalysisScope struct {
	eligible map[domain.AccountID]bool
	mismatch map[domain.CurrencyCode]bool
}

func (history reportAccountHistory) analysisScope(input AnalysisInputs, p WealthReportPeriod, loc *time.Location) reportAnalysisScope {
	scope := reportAnalysisScope{eligible: make(map[domain.AccountID]bool), mismatch: make(map[domain.CurrencyCode]bool)}
	accounts := make(map[domain.AccountID]domain.Account, len(input.Portfolio.Accounts))
	for _, r := range input.Portfolio.Accounts {
		accounts[r.Account.ID] = r.Account
		scope.eligible[r.Account.ID] = domain.AccountEligibleForNetWorth(r.Account)
	}
	present := make(map[domain.AccountID]bool)
	for _, snapshot := range input.Snapshots {
		for _, item := range snapshot.Items {
			present[item.AccountID] = true
			if !scope.eligible[item.AccountID] {
				scope.mismatch[item.NativeCurrency] = true
			}
		}
	}
	if len(input.Activities) == 0 {
		return scope
	}
	holdings := make(map[domain.HoldingID]domain.Holding, len(input.Portfolio.Holdings))
	for _, h := range input.Portfolio.Holdings {
		holdings[h.ID] = h
	}
	instruments := make(map[domain.InstrumentID]domain.Instrument, len(input.Portfolio.Instruments))
	for _, i := range input.Portfolio.Instruments {
		instruments[i.ID] = i
	}
	for _, a := range input.Activities {
		// Earlier activity can be retained to classify a reversal. Only
		// effects in the period being calculated belong in this check.
		date := a.EffectiveAt.In(loc).Format(time.DateOnly)
		if date < p.From || date > p.To {
			continue
		}
		for _, effect := range a.Effects {
			component, ok := componentForEffect(effect, accounts, holdings, instruments)
			if !ok {
				continue
			}
			id := component.AccountID
			inKernel := scope.eligible[id] && present[id]
			if history.includes(accounts[id], a.EffectiveAt, scope.eligible[id]) != inKernel {
				scope.mismatch[component.Currency] = true
			}
		}
	}
	return scope
}
