package application

import (
	"context"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

// UpcomingActions performs one local read; it never plans or executes a mutation.
func (s *Service) UpcomingActions(ctx context.Context) (domain.UpcomingActions, error) {
	result, err := s.UpcomingActionsRead(ctx)
	return result.Actions, err
}

type UpcomingActionsReadResult struct {
	Actions          domain.UpcomingActions
	SourceAccountIDs map[string]string
}

// UpcomingActionsRead retains authoritative account identity for check filters
// without parsing display keys or querying products after the capture.
func (s *Service) UpcomingActionsRead(ctx context.Context) (UpcomingActionsReadResult, error) {
	asOf := s.clock()
	snapshot, err := s.productDetailSnapshot(ctx)
	if err != nil {
		return UpcomingActionsReadResult{}, err
	}
	if snapshot.Portfolio.Origin == nil {
		return UpcomingActionsReadResult{}, missingHistoryOrigin()
	}
	valuation := *s.valuation
	valuation.now = func() time.Time { return asOf }
	valuation.readContext = ctx
	provider, ttl := valuation.providerKey(), valuation.quoteTTL()
	valuation.fxProviderKey = func() string { return provider }
	valuation.quoteCacheTTL = func() time.Duration { return ttl }
	sources, err := s.liquiditySourcesWithValuation(snapshot, &valuation)
	if err != nil {
		return UpcomingActionsReadResult{}, err
	}
	actions, err := domain.ProjectUpcomingActions(asOf, snapshot.Portfolio.Origin.Timezone, snapshot.Portfolio.Household.BaseCurrency, sources, snapshot.Portfolio.Accounts)
	if err != nil {
		return UpcomingActionsReadResult{}, err
	}
	ids := map[string]string{}
	for _, source := range sources {
		ids[source.Ref.Key()] = source.AccountID.String()
	}
	return UpcomingActionsReadResult{Actions: actions, SourceAccountIDs: ids}, nil
}
