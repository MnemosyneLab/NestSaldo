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
