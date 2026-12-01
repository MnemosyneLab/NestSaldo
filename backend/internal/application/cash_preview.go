package application

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/jsoncodec"
	"github.com/google/uuid"
)

// CashBalancePlan retains the exact server-resolved command; clients only receive
// its display fields. The write token fences changes and restore/restart.
type CashBalancePlan struct {
	Current     string
	Target      string
	Delta       string
	Currency    string
	Timezone    string
	EffectiveAt time.Time
	Reason      *string
	Preview     domain.ChangePreview
	value       domain.AccountCashValue
	command     any
	token       string
	mutationID  string
	payloadHash string
	expiresAt   time.Time
}

func (s *Service) PreviewCashBalance(ctx context.Context, accountID domain.AccountID, amount, currency string, reason *string) (*CashBalancePlan, error) {
	unlock, err := s.beginPreviewRead(ctx)
	if err != nil {
		return nil, err
	}
	defer unlock()
	snapshot, household, err := s.portfolioSnapshot(ctx)
	if err != nil {
		return nil, err
	}
	if household == nil {
		return nil, onboardingRequired()
	}
	record, ok := accountFromSnapshot(snapshot, accountID)
	if !ok {
		return nil, notFound("account")
	}
	if record.Account.ArchivedAt != nil {
		return nil, &domain.Error{Code: domain.ErrConflict, Field: "accountId", Message: "account is archived"}
	}
	code, err := domain.ParseSupportedCurrency(currency)
	if err != nil {
		return nil, err
	}
	target, err := domain.ParseMoney(amount, code)
	if err != nil {
		return nil, err
	}
	if reason != nil {
		copied := *reason
		reason = &copied
	}
	now := s.clock()
	value, err := domain.NewAccountCashValue(record.Account, target, now, now)
	if err != nil {
		return nil, err
	}
	current, _ := domain.ParseMoney("0", code)
	for _, cash := range snapshot.CashValues {
		if cash.AccountID == accountID && cash.Amount.Currency() == code {
			if err := cashBalanceTimeCheck(cash, value.EffectiveAt, now); err != nil {
				return nil, err
			}
			current = cash.Amount
		}
	}
	delta := target.Amount().Sub(current.Amount())
	if delta.IsZero() {
		return nil, &domain.Error{Code: domain.ErrNoChange, Message: "the new cash value is unchanged"}
	}
	plan := &CashBalancePlan{Current: current.CanonicalAmount(), Target: target.CanonicalAmount(), Delta: delta.String(), Currency: code.String(), EffectiveAt: value.EffectiveAt, Reason: reason, value: value, token: s.writes.previewToken(), mutationID: uuid.NewString(), expiresAt: time.Now().Add(10 * time.Minute)}
	origin, err := s.repository.HistoryOrigin(ctx, household.ID)
	if err != nil {
		return nil, err
	}
	if origin == nil {
		return nil, &domain.Error{Code: domain.ErrMissingHistoryOrigin, Message: "ledger history origin is missing"}
	}
	plan.Timezone = origin.Timezone
	magnitude, err := domain.NewMoney(delta.Abs(), code)
	if err != nil {
		return nil, err
	}
	if delta.IsPositive() {
		plan.command = domain.MoneyAddedInput{HouseholdID: household.ID, AccountID: accountID, Amount: magnitude, Reason: domain.ReasonReconciliation, EffectiveAt: value.EffectiveAt, Note: reason}
	} else {
		plan.command = domain.MoneyRemovedInput{HouseholdID: household.ID, AccountID: accountID, Amount: magnitude, Reason: domain.ReasonReconciliation, EffectiveAt: value.EffectiveAt, Note: reason}
	}
	plan.Preview, err = s.PreviewChange(ctx, plan.command)
	if err != nil {
		return nil, err
	}
	payload, err := jsoncodec.Marshal(struct {
		Value  domain.AccountCashValue
		Reason *string
	}{value, reason})
	if err != nil {
		return nil, err
	}
	digest := sha256.Sum256(payload)
	plan.payloadHash = hex.EncodeToString(digest[:])
	return plan, nil
}

func (s *Service) ConfirmCashBalance(ctx context.Context, plan *CashBalancePlan) (domain.AccountCashValue, error) {
	ctx, unlock, err := s.beginLedgerWrite(ctx)
	if err != nil {
		return domain.AccountCashValue{}, err
	}
	defer unlock()
	result, err := s.confirmCashBalanceChangeLocked(ctx, plan)
	if err != nil {
		return domain.AccountCashValue{}, err
	}
	values, err := s.repository.ListAccountCashValues(ctx, plan.value.AccountID)
	if err != nil {
		return domain.AccountCashValue{}, err
	}
	for _, value := range values {
		if value.ActivityID != nil && *value.ActivityID == result.Activity.ID {
			return value, nil
		}
	}
	return domain.AccountCashValue{}, &domain.Error{Code: domain.ErrIntegrity, Message: "committed cash observation is unavailable"}
}

// ConfirmCashBalanceChange returns the immutable activity receipt used by the
// Ledger Activity page, using the same cash target plan as account adjustments.
func (s *Service) ConfirmCashBalanceChange(ctx context.Context, plan *CashBalancePlan) (domain.ChangePreview, error) {
	ctx, unlock, err := s.beginLedgerWrite(ctx)
	if err != nil {
		return domain.ChangePreview{}, err
	}
	defer unlock()
	return s.confirmCashBalanceChangeLocked(ctx, plan)
}

func (s *Service) confirmCashBalanceChangeLocked(ctx context.Context, plan *CashBalancePlan) (domain.ChangePreview, error) {
	if plan == nil {
		return domain.ChangePreview{}, &domain.Error{Code: domain.ErrStalePreview, Field: "planId", Message: "request a fresh preview"}
	}
	token := plan.token
	if time.Now().After(plan.expiresAt) {
		token = "expired"
	}
	return s.recordChangeWithMutationChecked(ctx, plan.command, plan.mutationID, plan.payloadHash, token, true, func(ctx context.Context) error {
		return s.checkCashBalancePlanTime(ctx, plan, plan.value.CreatedAt)
	})
}

// cashBalanceTimeCheck ensures a current-balance adjustment will become the
// winning observation at the reviewed time. Never move financial time to win.
func cashBalanceTimeCheck(current domain.AccountCashValue, effectiveAt, createdAt time.Time) error {
	createdAt = createdAt.UTC().Truncate(time.Millisecond)
	if current.EffectiveAt.After(effectiveAt) || (current.EffectiveAt.Equal(effectiveAt) && current.CreatedAt.After(createdAt)) {
		return &domain.Error{Code: domain.ErrCashBalanceTimeConflict, Field: "effectiveAt", Message: "a later cash observation would override this adjustment; check the system clock and cash history, then request a new preview"}
	}
	return nil
}

// The caller holds the ledger write gate; persisted receipt replay precedes
// this check so a completed confirmation remains safe to retry.
func (s *Service) checkCashBalancePlanTime(ctx context.Context, plan *CashBalancePlan, createdAt time.Time) error {
	snapshot, _, err := s.portfolioSnapshot(ctx)
	if err != nil {
		return err
	}
	for _, cash := range snapshot.CashValues {
		if cash.AccountID == plan.value.AccountID && cash.Amount.Currency() == plan.value.Amount.Currency() {
			return cashBalanceTimeCheck(cash, plan.value.EffectiveAt, createdAt)
		}
	}
	return nil
}
