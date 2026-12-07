package application

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/google/uuid"
)

const MaxReconciliationAttestations = 20

type ReconciliationAttestationBatch struct {
	SessionID        string                          `json:"sessionId" jsonschema:"In-progress reconciliation session UUID"`
	ExpectedRevision int64                           `json:"expectedRevision" jsonschema:"Current session revision shared by all selected checks"`
	AsOfDate         string                          `json:"asOfDate" jsonschema:"Reviewed evidence date, YYYY-MM-DD on or before the current day in the ledger timezone"`
	Items            []ReconciliationAttestationItem `json:"items" jsonschema:"Explicit reviewed points including scope only if separately reviewed"`
}

type ReconciliationAttestationItem struct {
	AccountID         string `json:"accountId" jsonschema:"Selected account UUID"`
	ItemID            string `json:"itemId" jsonschema:"Exact item ID from the account's item page"`
	FinancialRevision int64  `json:"financialRevision" jsonschema:"Current account financial revision from the reviewed evidence"`
	ReferenceValue    string `json:"referenceValue,omitempty" jsonschema:"Optional comparable exact decimal for a current-day balance, cash or quantity. A mismatch blocks the batch."`
}

type ReconciliationAttestationProblem struct {
	Cause *domain.Error
	Items []ReconciliationAttestationProposal
}

func (p *ReconciliationAttestationProblem) Error() string { return p.Cause.Error() }
func (p *ReconciliationAttestationProblem) Unwrap() error { return p.Cause }

type ReconciliationAttestationProposal struct {
	domain.ReconciliationAttestation
	Error *domain.Error
}

func (s *Service) PreviewReconciliationAttestations(ctx context.Context, batch ReconciliationAttestationBatch) (ReconciliationSessionPlan, error) {
	action := ReconciliationAction{Action: "attest_batch", SessionID: batch.SessionID, ExpectedRevision: batch.ExpectedRevision}
	return s.previewReconciliationSession(ctx, action, &batch)
}

func validateAttestationBatch(batch *ReconciliationAttestationBatch) error {
	if batch == nil || len(batch.Items) == 0 || len(batch.Items) > MaxReconciliationAttestations {
		return reconciliationError("items", fmt.Sprintf("select 1 to %d reviewed items", MaxReconciliationAttestations))
	}
	if len(batch.SessionID) != 36 || uuid.Validate(batch.SessionID) != nil {
		return reconciliationError("sessionId", "provide the session UUID")
	}
	if batch.ExpectedRevision < 1 {
		return reconciliationError("expectedRevision", "provide the current session revision")
	}
	if _, err := time.Parse(time.DateOnly, batch.AsOfDate); err != nil {
		return reconciliationError("asOfDate", "provide a valid civil date")
	}
	return nil
}

func (s *Service) applyReconciliationAttestations(ctx context.Context, session *domain.ReconciliationSession, at string, dates func() (reconciliationCheckDates, error), batch *ReconciliationAttestationBatch) error {
	if session.Status != "in_progress" {
		return reconciliationError("status", "resume the session before checking")
	}
	type key struct{ account, item string }
	selected := make(map[key]int, len(batch.Items))
	for _, input := range batch.Items {
		selected[key{input.AccountID, input.ItemID}]++
	}
	points := make(map[key]*domain.ReconciliationItem, len(batch.Items))
	for i := range session.Accounts {
		a := &session.Accounts[i]
		for j := range a.Items {
			item := &a.Items[j]
			k := key{a.AccountID, item.ID}
			if selected[k] != 0 {
				points[k] = item
			}
		}
	}
	proposals := make([]ReconciliationAttestationProposal, 0, len(batch.Items))
	checked := make(map[key]domain.ReconciliationItem, len(batch.Items))
	var first *domain.Error
	for i, input := range batch.Items {
		k := key{input.AccountID, input.ItemID}
		proposal := ReconciliationAttestationProposal{ReconciliationAttestation: domain.ReconciliationAttestation{
			FinancialRevision: input.FinancialRevision,
		}}
		if len(input.AccountID) <= 36 {
			proposal.AccountID = input.AccountID
		}
		if len(input.ItemID) <= 128 {
			proposal.ItemID = input.ItemID
		}
		item, err := s.prepareSelectedAttestation(ctx, input, points[k], selected[k], batch.AsOfDate, at, dates)
		if err != nil {
			var problem *domain.Error
			if !errors.As(err, &problem) {
				return err
			}
			proposal.Error = problem
			if first == nil || (problem.Code == domain.ErrConflict && first.Code != domain.ErrConflict) {
				indexed := *problem
				indexed.Field = fmt.Sprintf("items[%d].%s", i, problem.Field)
				first = &indexed
			}
		} else {
			proposal.Kind, proposal.Currency = item.Kind, item.Currency
			proposal.Value, proposal.Cost, proposal.ReferenceValue = item.Value, item.Cost, item.ReferenceValue
			if item.Kind == "scope" {
				proposal.Value = ""
			}
			proposal.Outcome = item.Outcome
			proposal.AsOfDate, proposal.CheckedAt = item.Source.AsOfDate, item.CheckedAt
			proposal.AttemptCount = len(item.Attempts)
			checked[k] = item
		}
		proposals = append(proposals, proposal)
	}
	if first != nil {
		return &ReconciliationAttestationProblem{Cause: first, Items: proposals}
	}
	for _, proposal := range proposals {
		k := key{proposal.AccountID, proposal.ItemID}
		*points[k] = checked[k]
		session.Attestations = append(session.Attestations, proposal.ReconciliationAttestation)
	}
	return nil
}

func (s *Service) prepareSelectedAttestation(ctx context.Context, input ReconciliationAttestationItem, item *domain.ReconciliationItem, occurrences int, date, at string, dates func() (reconciliationCheckDates, error)) (domain.ReconciliationItem, error) {
	var reviewed domain.ReconciliationItem
	switch {
	case len(input.AccountID) != 36 || uuid.Validate(input.AccountID) != nil:
		return reviewed, reconciliationError("accountId", "provide the selected account UUID")
	case len(input.ItemID) == 0 || len(input.ItemID) > 128:
		return reviewed, reconciliationError("itemId", "provide the selected item ID (1 to 128 bytes)")
	case occurrences != 1:
		return reviewed, reconciliationError("itemId", "select each account and item pair once")
	case item == nil:
		return reviewed, reconciliationError("itemId", "item is outside the selected account or session")
	case input.FinancialRevision < 0:
		return reviewed, reconciliationError("financialRevision", "provide the current financial revision")
	case input.FinancialRevision != item.FinancialRevision:
		return reviewed, reconciliationStale("financialRevision")
	case item.Kind == "removed" || item.ArchivedNonzero:
		return reviewed, reconciliationError("itemId", "review removed or archived evidence individually")
	case item.Outcome == "skipped" || item.Outcome == "unresolved":
		return reviewed, reconciliationError("itemId", "review the existing exception through an individual check")
	case item.Outcome == "confirmed" && !item.RecheckRequired:
		return reviewed, reconciliationError("itemId", "already confirmed; use the existing receipt or review a new attempt individually")
	}
	comparable := input.ReferenceValue != ""
	if comparable && ((item.Kind != "balance" && item.Kind != "cash" && item.Kind != "holding") ||
		!reconciliationReferenceNumber.MatchString(input.ReferenceValue)) {
		return reviewed, reconciliationError("referenceValue", "provide a bounded exact decimal for a balance, cash or quantity")
	}
	reviewed = *item
	err := s.applyReconciliationCheck(ctx, ReconciliationAction{
		Outcome: "confirmed", Source: domain.ReconciliationSource{AsOfDate: date},
		ReferenceValue: input.ReferenceValue, ReferenceComparable: comparable,
	}, &reviewed, at, dates)
	return reviewed, err
}
