package application

import (
	"context"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

// ReconciliationWorkbench adds current instrument display names and native
// quick-check eligibility to the session view.
type ReconciliationWorkbench struct {
	domain.ReconciliationSession
	LedgerDate             string            `json:"ledgerDate,omitempty"`
	QuickProductItemIDs    []string          `json:"quickProductItemIds,omitempty"`
	InstrumentDisplayNames map[string]string `json:"instrumentDisplayNames,omitempty"`
}

func (s *Service) ReconciliationWorkbench(ctx context.Context, id string) (ReconciliationWorkbench, error) {
	unlock, err := s.beginPreviewRead(ctx)
	if err != nil {
		return ReconciliationWorkbench{}, err
	}
	defer unlock()
	session, err := s.getReconciliationSession(ctx, id)
	result := ReconciliationWorkbench{ReconciliationSession: session}
	if err != nil {
		return result, err
	}
	instrumentIDs := map[string]bool{}
	var candidates []domain.ReconciliationItem
	for _, account := range session.Accounts {
		for _, item := range account.Items {
			if item.InstrumentID != "" {
				instrumentIDs[item.InstrumentID] = true
			}
			if session.Status == "in_progress" && item.Kind == "product" && quickReconciliationCandidate(item) {
				candidates = append(candidates, item)
			}
		}
	}
	if len(instrumentIDs) != 0 {
		instruments, err := s.repository.ListInstruments(ctx, domain.HouseholdID(session.HouseholdID), true)
		if err != nil {
			return result, err
		}
		result.InstrumentDisplayNames = make(map[string]string, len(instrumentIDs))
		for _, instrument := range instruments {
			id := instrument.ID.String()
			if name := instrument.DisplayLabel(); instrumentIDs[id] && name != "" {
				result.InstrumentDisplayNames[id] = name
			}
		}
	}
	if len(candidates) == 0 {
		return result, nil
	}
	dates, err := s.reconciliationDates(ctx, s.clock().UTC().Format(time.RFC3339Nano))
	if err != nil {
		return result, err
	}
	products, err := s.quickReconciliationProducts(ctx, dates.current)
	if err != nil {
		return result, err
	}
	result.LedgerDate = dates.current
	for _, item := range candidates {
		if matchesQuickReconciliationProduct(item, products[item.ProductID]) {
			result.QuickProductItemIDs = append(result.QuickProductItemIDs, item.ID)
		}
	}
	return result, nil
}

func (s *Service) quickReconciliationProducts(ctx context.Context, today string) (map[string]domain.ProductContract, error) {
	snapshot, err := s.repository.ReadLiquiditySnapshot(ctx)
	if err != nil {
		return nil, err
	}
	accounts := map[domain.AccountID]bool{}
	for _, record := range snapshot.Portfolio.Accounts {
		accounts[record.Account.ID] = record.Account.ArchivedAt == nil
	}
	holdings := map[domain.HoldingID]bool{}
	for _, holding := range snapshot.Portfolio.Holdings {
		holdings[holding.ID] = holding.ArchivedAt == nil && !holding.Quantity.IsZero()
	}
	instruments := map[domain.InstrumentID]bool{}
	for _, instrument := range snapshot.Portfolio.Instruments {
		instruments[instrument.ID] = instrument.ArchivedAt == nil
	}
	policies := map[string]domain.LiquidityPolicy{}
	for _, policy := range snapshot.Policies {
		policies[policy.Source.Key()] = policy
	}
	eligible := map[string]domain.ProductContract{}
	for _, product := range snapshot.Contracts {
		if product.State != domain.ProductStateOpen || product.Revision < 1 || product.StartOn > today ||
			(product.Kind == domain.ProductTermDeposit && product.MaturityOn != nil && *product.MaturityOn <= today) ||
			(product.Kind != domain.ProductTermDeposit && product.Kind != domain.ProductLockedProduct) ||
			!accounts[product.AccountID] || !holdings[product.HoldingID] || !instruments[product.InstrumentID] {
			continue
		}
		policy, ok := policies[domain.HoldingSourceRef(product.AccountID, product.HoldingID).Key()]
		if !ok {
			continue
		}
		state, err := domain.ProductAvailabilityState(product, policy, today)
		if err == nil && (state == domain.ProductDisplayLocked || state == domain.ProductDisplayRedeemable) {
			eligible[product.ID.String()] = product
		}
	}
	return eligible, nil
}

func matchesQuickReconciliationProduct(item domain.ReconciliationItem, product domain.ProductContract) bool {
	return product.Revision > 0 && item.ProductID == product.ID.String() &&
		item.AccountID == product.AccountID.String() && item.HoldingID == product.HoldingID.String() &&
		item.InstrumentID == product.InstrumentID.String() && item.Currency == product.Currency.String() &&
		item.Value != "" && item.Value == product.Principal.CanonicalAmount()
}

func quickReconciliationCandidate(item domain.ReconciliationItem) bool {
	return item.Outcome == "pending" && !item.ArchivedNonzero && len(item.Attempts) < 100
}
