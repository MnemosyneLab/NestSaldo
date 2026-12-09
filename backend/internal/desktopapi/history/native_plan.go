package history

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"slices"
	"strings"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/google/uuid"
)

type ledgerOperation string

const (
	ledgerRecord    ledgerOperation = "record"
	ledgerReconcile ledgerOperation = "record_reconciliation"
	ledgerUndo      ledgerOperation = "undo"
	ledgerFix       ledgerOperation = "fix"
	ledgerRepeat    ledgerOperation = "repeat"
)

type LedgerPreviewRequest struct {
	Operation  ledgerOperation       `json:"operation"`
	ActivityID string                `json:"activityId,omitempty"`
	Command    *ChangeCommandRequest `json:"command,omitempty"`
}

type LedgerPreviewDTO struct {
	PlanID  string                `json:"planId"`
	Preview wire.ChangePreviewDTO `json:"preview"`
}

type ledgerPlan struct {
	operation             ledgerOperation
	activityID            domain.ActivityID
	command               any
	cashBalance           *application.CashBalancePlan
	link                  *domain.ReconciliationLink
	undoTime              time.Time
	token, mutation, hash string
	expires               time.Time
}

func invalidLedgerPlan(field, message string) error {
	return apierror.Wrap(&domain.Error{Code: domain.ErrValidation, Field: field, Message: message})
}

func (s *Service) PreviewLedgerChange(ctx context.Context, request LedgerPreviewRequest) (LedgerPreviewDTO, error) {
	var id domain.ActivityID
	var err error
	switch request.Operation {
	case ledgerRecord, ledgerReconcile:
		if request.ActivityID != "" {
			return LedgerPreviewDTO{}, invalidLedgerPlan("activityId", "a new activity has no source")
		}
	case ledgerUndo, ledgerFix, ledgerRepeat:
		id, err = domain.ParseActivityID(request.ActivityID)
		if err != nil {
			return LedgerPreviewDTO{}, apierror.Wrap(err)
		}
	default:
		return LedgerPreviewDTO{}, invalidLedgerPlan("operation", "unsupported activity operation")
	}
	if request.Operation == ledgerUndo {
		if request.Command != nil {
			return LedgerPreviewDTO{}, invalidLedgerPlan("command", "a reversal uses the original activity")
		}
		return s.previewLedgerUndo(ctx, id)
	}
	if request.Command == nil {
		return LedgerPreviewDTO{}, invalidLedgerPlan("command", "choose an activity command")
	}
	command := *request.Command
	if command.Note != nil {
		note := *command.Note
		command.Note = &note
	}
	if !slices.Contains(nativeCommandKinds, command.Kind) {
		return LedgerPreviewDTO{}, invalidLedgerPlan("kind", "this activity kind is unavailable for recording")
	}
	linked := request.Operation == ledgerReconcile
	if linked != (command.ReconciliationLink != nil) || command.MutationID != "" || !nativeInvestmentIdentitiesAllowed(command) {
		return LedgerPreviewDTO{}, invalidLedgerPlan("command", "the activity uses an unsupported link or identity")
	}
	if linked && !slices.Contains([]ChangeCommandKind{ChangeMoneyAdded, ChangeMoneyRemoved, ChangeValueUpdate, ChangePositionImport}, command.Kind) {
		return LedgerPreviewDTO{}, invalidLedgerPlan("kind", "this activity kind is unavailable for linked reconciliation")
	}
	command.Reason = strings.TrimSpace(command.Reason)
	if isCardReason(command.Reason) {
		matchingKind := command.Reason == string(domain.ReasonCardPurchase) && command.Kind == ChangeMoneyAdded ||
			command.Reason == string(domain.ReasonCardRefund) && command.Kind == ChangeMoneyRemoved
		if !matchingKind || (request.Operation != ledgerRecord && request.Operation != ledgerFix) {
			return LedgerPreviewDTO{}, invalidLedgerPlan("reason", "choose the matching credit card purchase or refund action")
		}
		if command.FromAccountID != "" || command.ToAccountID != "" || command.SettlementAccountID != "" ||
			command.DebtAccountID != "" || command.CashAccountID != "" {
			return LedgerPreviewDTO{}, invalidLedgerPlan("accountId", "a purchase or refund changes only the credit card")
		}
	}
	if command.Kind == changeCashBalance {
		if request.Operation != ledgerRecord {
			return LedgerPreviewDTO{}, invalidLedgerPlan("kind", "a cash balance adjustment records a current observation")
		}
		return s.previewLedgerCashBalance(ctx, command)
	}
	if request.Operation == ledgerFix {
		// Corrections keep the original activity instant, as enforced by replay.
		command.EffectiveAt, command.EffectiveLocalDate, command.EffectiveLocalTime = "", "", ""
	} else if strings.TrimSpace(command.EffectiveAt) == "" &&
		(strings.TrimSpace(command.EffectiveLocalDate) == "" || strings.TrimSpace(command.EffectiveLocalTime) == "") {
		return LedgerPreviewDTO{}, invalidLedgerPlan("effectiveAt", "choose an effective date and time")
	}
	if request.Operation == ledgerRepeat && !((command.Kind == ChangeMoneyAdded && repeatCashReason(command.Reason, true)) ||
		(command.Kind == ChangeMoneyRemoved && repeatCashReason(command.Reason, false))) {
		return LedgerPreviewDTO{}, invalidLedgerPlan("reason", "choose an ordinary cash reason")
	}
	plan := ledgerPlan{operation: request.Operation, activityID: id}
	if linked {
		link := *command.ReconciliationLink
		plan.link = &link
	}
	build := func(ctx context.Context) (any, error) {
		household, timezone, err := s.resolveHistoryContext(ctx)
		if err != nil {
			return nil, err
		}
		plan.command, err = command.ToCommand(household, timezone)
		if err != nil {
			return nil, err
		}
		if request.Operation == ledgerRepeat {
			err = s.app.ValidateRepeatSource(ctx, id, plan.command)
		} else if request.Operation == ledgerFix {
			err = s.ensureNativeSource(ctx, id, &command)
		}
		return plan.command, err
	}
	var result domain.ChangePreview
	if request.Operation == ledgerFix {
		result, plan.token, err = s.app.PreviewFixChangeGuardedWith(ctx, id, build)
	} else {
		result, plan.token, err = s.app.PreviewChangeGuardedWith(ctx, build)
	}
	if err != nil {
		return LedgerPreviewDTO{}, apierror.Wrap(err)
	}
	if err := s.app.ValidateReconciliationCommandLink(ctx, plan.link, plan.command, result); err != nil {
		return LedgerPreviewDTO{}, apierror.Wrap(err)
	}
	return s.saveLedgerPlan(plan, &command, result)
}

func nativeInvestmentIdentitiesAllowed(command ChangeCommandRequest) bool {
	if command.FromHoldingID != "" || command.ToHoldingID != "" {
		return command.Kind == ChangePositionTransfer && command.HoldingID == "" && command.InstrumentID == ""
	}
	if command.InstrumentID != "" && command.Kind != ChangeTrade && command.Kind != ChangePositionImport {
		return false
	}
	return command.HoldingID == "" || command.Kind == ChangeTrade || command.Kind == ChangeCashDividend || command.Kind == ChangePositionAdjustment
}

func (s *Service) ensureNativeSource(ctx context.Context, id domain.ActivityID, replacement *ChangeCommandRequest) error {
	activity, err := s.app.Activity(ctx, id)
	if err != nil {
		return err
	}
	draft, undoOnly, err := s.nativeAmendmentDraft(ctx, activity)
	if err != nil {
		return err
	}
	if draft == nil {
		return &domain.Error{Code: domain.ErrValidation, Field: "activityId", Message: "this activity is unavailable for amendment"}
	}
	if replacement != nil && undoOnly {
		return &domain.Error{Code: domain.ErrCannotFixChange, Field: "activityId", Message: "use a balance correction to reconcile the card again"}
	}
	if replacement != nil && (draft.Kind == ChangeCardOverpaymentReturn || replacement.Kind == ChangeCardOverpaymentReturn) && replacement.Kind != draft.Kind {
		return &domain.Error{Code: domain.ErrInvalidChange, Field: "kind", Message: "an overpayment return must be corrected as an overpayment return"}
	}
	if replacement != nil && (isCardReason(draft.Reason) || isCardReason(replacement.Reason)) &&
		(replacement.Kind != draft.Kind || replacement.Reason != draft.Reason || replacement.AccountID != draft.AccountID) {
		return &domain.Error{Code: domain.ErrValidation, Field: "reason", Message: "a card correction must keep the original action and card"}
	}
	return nil
}

func (s *Service) previewLedgerUndo(ctx context.Context, id domain.ActivityID) (LedgerPreviewDTO, error) {
	if err := s.ensureNativeSource(ctx, id, nil); err != nil {
		return LedgerPreviewDTO{}, apierror.Wrap(err)
	}
	result, token, err := s.app.PreviewUndoChangeGuarded(ctx, id)
	if err != nil {
		return LedgerPreviewDTO{}, apierror.Wrap(err)
	}
	plan := ledgerPlan{operation: ledgerUndo, activityID: id, token: token, undoTime: result.Activity.EffectiveAt}
	return s.saveLedgerPlan(plan, nil, result)
}

func (s *Service) previewLedgerCashBalance(ctx context.Context, command ChangeCommandRequest) (LedgerPreviewDTO, error) {
	if command.EffectiveAt != "" || command.EffectiveLocalDate != "" || command.EffectiveLocalTime != "" {
		return LedgerPreviewDTO{}, invalidLedgerPlan("effectiveAt", "a cash balance adjustment uses the current ledger time")
	}
	id, err := domain.ParseAccountID(command.AccountID)
	if err != nil {
		return LedgerPreviewDTO{}, apierror.Wrap(err)
	}
	plan, err := s.app.PreviewCashBalance(ctx, id, command.Amount, command.Currency, command.Note)
	if err != nil {
		return LedgerPreviewDTO{}, apierror.Wrap(err)
	}
	return LedgerPreviewDTO{
		PlanID:  s.ledgerPlans.Put(ledgerPlan{operation: ledgerRecord, cashBalance: plan}),
		Preview: wire.FromReviewedChangePreview(plan.Preview),
	}, nil
}

func (s *Service) saveLedgerPlan(plan ledgerPlan, command *ChangeCommandRequest, result domain.ChangePreview) (LedgerPreviewDTO, error) {
	payload, err := jsoncodec.Marshal(struct {
		Operation   ledgerOperation       `json:"operation"`
		ActivityID  domain.ActivityID     `json:"activityId"`
		EffectiveAt time.Time             `json:"effectiveAt"`
		Command     *ChangeCommandRequest `json:"command"`
	}{plan.operation, plan.activityID, result.Activity.EffectiveAt, command})
	if err != nil {
		return LedgerPreviewDTO{}, apierror.Wrap(err)
	}
	digest := sha256.Sum256(payload)
	plan.mutation, plan.hash = uuid.NewString(), hex.EncodeToString(digest[:])
	plan.expires = time.Now().Add(10 * time.Minute)
	return LedgerPreviewDTO{
		PlanID: s.ledgerPlans.Put(plan), Preview: wire.FromReviewedChangePreview(result),
	}, nil
}

func (s *Service) ConfirmLedgerChange(ctx context.Context, planID string) (wire.ChangePreviewDTO, error) {
	plan, err := s.ledgerPlans.Get(planID)
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	if time.Now().After(plan.expires) {
		// Guarded writers check durable receipts before rejecting an expired token.
		plan.token = "expired"
	}
	var result domain.ChangePreview
	switch {
	case plan.cashBalance != nil:
		result, err = s.app.ConfirmCashBalanceChange(ctx, plan.cashBalance)
	case plan.operation == ledgerUndo:
		result, err = s.app.RecordUndoChangeGuardedAt(ctx, plan.activityID, plan.undoTime, plan.mutation, plan.hash, plan.token)
	case plan.operation == ledgerFix:
		result, err = s.app.RecordFixChangeGuarded(ctx, plan.activityID, plan.command, plan.mutation, plan.hash, plan.token)
	case plan.operation == ledgerRepeat:
		result, err = s.app.RecordRepeatChangeGuarded(ctx, plan.activityID, plan.command, plan.mutation, plan.hash, plan.token)
	default:
		if plan.link != nil {
			ctx = domain.WithReconciliationLink(ctx, plan.link)
		}
		result, err = s.app.RecordChangeGuarded(ctx, plan.command, plan.mutation, plan.hash, plan.token)
	}
	if err != nil {
		return wire.ChangePreviewDTO{}, apierror.Wrap(err)
	}
	return wire.FromChangePreview(result), nil
}

func (s *Service) DiscardLedgerPlan(planID string) {
	s.ledgerPlans.Delete(planID)
}
