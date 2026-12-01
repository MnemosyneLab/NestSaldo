package history_test

import (
	"errors"
	"slices"
	"testing"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/history"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/wire"
)

func TestNativeLedgerPlansBindPreviewAndReplayOnlyTheSameMutation(t *testing.T) {
	ctx := t.Context()
	fx := newFixture(t)
	stamp := nativeLedgerStart(t, fx)
	command := history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.checkingID, Amount: "25.1234", Currency: "USD", Reason: "income", EffectiveAt: stamp,
	}
	request := history.LedgerPreviewRequest{Operation: "record", Command: &command}
	canceled := nativeLedgerPreview(t, fx, request)
	if len(canceled.Preview.Review) != 1 || canceled.Preview.Review[0].After != "25.1234" {
		t.Fatalf("preview lost exact balance: %+v", canceled.Preview.Review)
	}
	page, err := fx.service.ListActivityPage(ctx, history.ActivityQueryRequest{})
	if err != nil || len(page.Activities) != 0 {
		t.Fatalf("preview wrote to the ledger: %+v, %v", page, err)
	}
	_, err = history.NewService(fx.app).ConfirmLedgerChange(ctx, canceled.PlanID)
	assertNativeLedgerError(t, err, "stale_preview", "planId")
	fx.service.DiscardLedgerPlan(canceled.PlanID)
	_, err = fx.service.ConfirmLedgerChange(ctx, canceled.PlanID)
	assertNativeLedgerError(t, err, "stale_preview", "planId")
	stale := nativeLedgerPreview(t, fx, request)
	current := nativeLedgerPreview(t, fx, request)
	// The exact command is frozen on the Go side even if the caller edits its draft.
	command.Amount = "999"
	first := nativeLedgerConfirm(t, fx, current.PlanID)
	again := nativeLedgerConfirm(t, fx, current.PlanID)
	if first.Activity.ID != again.Activity.ID || first.Resulting[0].Amount != "25.1234" || first.Activity.EffectiveAt != stamp {
		t.Fatalf("confirmation failed to bind the same command and receipt: %+v, %+v", first, again)
	}
	_, err = fx.service.ConfirmLedgerChange(ctx, stale.PlanID)
	assertNativeLedgerError(t, err, "stale_preview", "previewToken")
	page, err = fx.service.ListActivityPage(ctx, history.ActivityQueryRequest{AccountID: &fx.checkingID})
	if err != nil || len(page.Activities) != 1 || page.Activities[0].ID != first.Activity.ID {
		t.Fatalf("guarded operations recorded unexpected activities: %+v, %v", page, err)
	}
	command.AccountID, command.Reason = fx.cardID, " card_purchase "
	_, err = fx.service.PreviewLedgerChange(ctx, request)
	assertNativeLedgerError(t, err, "validation", "reason")
}

func TestNativeLedgerAmendmentsShowExactDraftsAndLinks(t *testing.T) {
	ctx := t.Context()
	fx := newFixture(t)
	stamp := nativeLedgerStart(t, fx)
	command := history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.checkingID, Amount: "25.1234", Currency: "USD", Reason: "income", EffectiveAt: stamp,
	}
	initial := nativeLedgerPreview(t, fx, history.LedgerPreviewRequest{Operation: "record", Command: &command})
	receipt := nativeLedgerConfirm(t, fx, initial.PlanID)
	id := receipt.Activity.ID
	detail, err := fx.service.LedgerDetail(ctx, id)
	if err != nil || !detail.UndoEligible || !detail.FixEligible || !detail.RepeatEligible || detail.FixDraft == nil || detail.RepeatDraft == nil ||
		detail.FixDraft.Amount != command.Amount || detail.RepeatDraft.EffectiveAt != "" {
		t.Fatalf("missing editable facts or activity eligibility: %+v, %v", detail, err)
	}
	repeatCommand := *detail.RepeatDraft
	repeatCommand.EffectiveAt, repeatCommand.Amount = stamp, "3.1234"
	repeat := nativeLedgerPreview(t, fx, history.LedgerPreviewRequest{Operation: "repeat", ActivityID: id, Command: &repeatCommand})
	repeated := nativeLedgerConfirm(t, fx, repeat.PlanID)
	if repeated.Activity.ID == id || repeated.Activity.ReversesActivityID != nil || repeated.Activity.CorrectionGroupID != nil {
		t.Fatalf("repeat copied the existing activity identity: %+v", repeated.Activity)
	}
	correctedCommand := *detail.FixDraft
	correctedCommand.Amount = "32.0123"
	fix := nativeLedgerPreview(t, fx, history.LedgerPreviewRequest{Operation: "fix", ActivityID: id, Command: &correctedCommand})
	if fix.Preview.Activity.EffectiveAt != stamp || len(fix.Preview.Review) != 1 || fix.Preview.Review[0].After != "32.0123" {
		t.Fatalf("fix preview did not replay at the original instant: %+v", fix.Preview)
	}
	fixed := nativeLedgerConfirm(t, fx, fix.PlanID)
	if retry := nativeLedgerConfirm(t, fx, fix.PlanID); retry.Activity.ID != fixed.Activity.ID || fixed.Activity.CorrectionGroupID == nil {
		t.Fatalf("fix was recorded more than once or missing its audit group: %+v, %+v", fixed, retry)
	}
	detail, err = fx.service.LedgerDetail(ctx, id)
	if err != nil || detail.ReversedByID == nil || detail.UndoEligible || detail.FixEligible || detail.RepeatEligible {
		t.Fatalf("replaced original does not reference its reversal: %+v, %v", detail, err)
	}
	undo := nativeLedgerPreview(t, fx, history.LedgerPreviewRequest{Operation: "undo", ActivityID: repeated.Activity.ID})
	if len(undo.Preview.Review) != 1 || undo.Preview.Review[0].Delta != "-3.1234" {
		t.Fatalf("undo preview lost reviewed change: %+v", undo.Preview)
	}
	undone := nativeLedgerConfirm(t, fx, undo.PlanID)
	if undone.Activity.EffectiveAt != undo.Preview.Activity.EffectiveAt || undone.Activity.ReversesActivityID == nil ||
		*undone.Activity.ReversesActivityID != repeated.Activity.ID || nativeLedgerConfirm(t, fx, undo.PlanID).Activity.ID != undone.Activity.ID {
		t.Fatalf("undo receipt did not retain the preview time and link: %+v", undone)
	}
	page, err := fx.service.ListActivityPage(ctx, history.ActivityQueryRequest{AccountID: &fx.checkingID, Limit: 2})
	if err != nil || len(page.Activities) != 2 || !page.HasMore || page.Next == nil {
		t.Fatalf("first page did not expose an exact keyset cursor: %+v, %v", page, err)
	}
	more, err := fx.service.ListActivityPage(ctx, history.ActivityQueryRequest{AccountID: &fx.checkingID,
		AfterID: page.Next.ID, AfterCreatedAt: page.Next.CreatedAt, AfterEffectiveAt: page.Next.EffectiveAt, Limit: 2})
	if err != nil || len(more.Activities) != 2 || slices.ContainsFunc(more.Activities, func(item wire.ActivityDTO) bool {
		return item.ID == page.Activities[0].ID || item.ID == page.Activities[1].ID
	}) {
		t.Fatalf("next page duplicated or lost an activity: %+v, %v", more, err)
	}
}

func TestNativeLedgerCashTargetAndFXUseExactNativeAmounts(t *testing.T) {
	ctx := t.Context()
	fx := newFixture(t)
	opts, err := fx.service.LedgerOptions(ctx)
	if err != nil || len(opts.Accounts) != 5 || len(opts.Instruments) != 1 || opts.Instruments[0].Name != "NVIDIA · USD" ||
		!slices.Contains(opts.CommandKinds, "cash_balance") || slices.Contains(opts.LiabilityIncreaseReasons, "card_purchase") {
		t.Fatalf("unexpected Ledger form choices: %+v, %v", opts, err)
	}
	balance := nativeLedgerPreview(t, fx, history.LedgerPreviewRequest{Operation: "record", Command: &history.ChangeCommandRequest{
		Kind: "cash_balance", AccountID: fx.brokerageID, Amount: "10.4979", Currency: "USD",
	}})
	if len(balance.Preview.Review) != 1 || balance.Preview.Review[0].Before != "0" || balance.Preview.Review[0].After != "10.4979" {
		t.Fatalf("expected authoritative cash target review: %+v", balance.Preview)
	}
	posted := nativeLedgerConfirm(t, fx, balance.PlanID)
	if retry := nativeLedgerConfirm(t, fx, balance.PlanID); retry.Activity.ID != posted.Activity.ID || posted.Resulting[0].Amount != "10.4979" {
		t.Fatalf("cash target returned an inconsistent receipt: %+v, %+v", posted, retry)
	}
	conversion := nativeLedgerPreview(t, fx, history.LedgerPreviewRequest{Operation: "record", Command: &history.ChangeCommandRequest{
		Kind: history.ChangeFXConversion, AccountID: fx.brokerageID, Sold: "2.0123", SoldCurrency: "USD",
		Bought: "1.8765", BoughtCurrency: "EUR", Fee: "0.001", FeeCurrency: "USD", EffectiveAt: posted.Activity.EffectiveAt,
	}})
	if conversion.Preview.DerivedRate == nil || len(conversion.Preview.Review) != 2 || !slices.ContainsFunc(conversion.Preview.Review, func(item wire.EndpointChangeDTO) bool {
		return item.Currency == "USD" && item.Before == "10.4979" && item.After == "8.4846"
	}) || !slices.ContainsFunc(conversion.Preview.Review, func(item wire.EndpointChangeDTO) bool {
		return item.Currency == "EUR" && item.Before == "0" && item.After == "1.8765"
	}) {
		t.Fatalf("conversion collapsed the currency legs or fee: %+v", conversion.Preview)
	}
	checkEndpoints := func(endpoints []wire.EndpointViewDTO) {
		t.Helper()
		if len(endpoints) != 2 || !slices.ContainsFunc(endpoints, func(item wire.EndpointViewDTO) bool {
			return item.AccountID != nil && *item.AccountID == fx.brokerageID && item.Currency == "USD" && item.Amount == "8.4846"
		}) || !slices.ContainsFunc(endpoints, func(item wire.EndpointViewDTO) bool {
			return item.AccountID != nil && *item.AccountID == fx.brokerageID && item.Currency == "EUR" && item.Amount == "1.8765"
		}) {
			t.Fatalf("expected each currency only once after fees: %+v", endpoints)
		}
	}
	checkEndpoints(conversion.Preview.Resulting)
	converted := nativeLedgerConfirm(t, fx, conversion.PlanID)
	checkEndpoints(converted.Resulting)
	retry := nativeLedgerConfirm(t, fx, conversion.PlanID)
	checkEndpoints(retry.Resulting)
	detail, err := fx.service.LedgerDetail(ctx, converted.Activity.ID)
	if err != nil || len(detail.Effects) != 3 || detail.Effects[2].Role != "fee" {
		t.Fatalf("FX conversion lost its distinct fee effect: %+v, %v", detail, err)
	}
	checkEndpoints(detail.Resulting)
}

func TestNativeLedgerReviewsIdentifyBothSameNamedAccounts(t *testing.T) {
	fx := newFixture(t)
	name := "Savings"
	if _, err := account.NewService(fx.app).UpdateAccount(t.Context(), fx.checkingID, account.UpdateAccountRequest{Name: &name}); err != nil {
		t.Fatal(err)
	}
	stamp := nativeLedgerStart(t, fx)
	funding := nativeLedgerPreview(t, fx, history.LedgerPreviewRequest{Operation: "record", Command: &history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.checkingID, Amount: "10.1234", Currency: "USD", EffectiveAt: stamp,
	}})
	nativeLedgerConfirm(t, fx, funding.PlanID)
	transfer := nativeLedgerPreview(t, fx, history.LedgerPreviewRequest{Operation: "record", Command: &history.ChangeCommandRequest{
		Kind: history.ChangeCashTransfer, FromAccountID: fx.checkingID, ToAccountID: fx.savingsID,
		Sent: "4.0321", SentCurrency: "USD", Received: "4.0321", ReceivedCurrency: "USD", EffectiveAt: stamp,
	}})
	check := func(review []wire.EndpointChangeDTO, debit, credit string) {
		t.Helper()
		if len(review) != 2 || !slices.ContainsFunc(review, func(endpoint wire.EndpointChangeDTO) bool {
			return endpoint.AccountName == name && endpoint.AccountID == debit && endpoint.Delta == "-4.0321"
		}) || !slices.ContainsFunc(review, func(endpoint wire.EndpointChangeDTO) bool {
			return endpoint.AccountName == name && endpoint.AccountID == credit && endpoint.Delta == "4.0321"
		}) {
			t.Fatalf("same-named accounts were not distinguished by their endpoint identities: %+v", review)
		}
	}
	check(transfer.Preview.Review, fx.checkingID, fx.savingsID)
	posted := nativeLedgerConfirm(t, fx, transfer.PlanID)
	reversal := nativeLedgerPreview(t, fx, history.LedgerPreviewRequest{Operation: "undo", ActivityID: posted.Activity.ID})
	check(reversal.Preview.Review, fx.savingsID, fx.checkingID)
}

func nativeLedgerStart(t *testing.T, fx fixture) string {
	t.Helper()
	origin, err := fx.service.HistoryOrigin(t.Context())
	if err != nil || origin == nil {
		t.Fatalf("history origin unavailable: %+v, %v", origin, err)
	}
	return origin.StartedAt
}

func nativeLedgerPreview(t *testing.T, fx fixture, request history.LedgerPreviewRequest) history.LedgerPreviewDTO {
	t.Helper()
	result, err := fx.service.PreviewLedgerChange(t.Context(), request)
	if err != nil || result.PlanID == "" {
		t.Fatalf("preview(%+v): %+v, %v", request, result, err)
	}
	return result
}

func nativeLedgerConfirm(t *testing.T, fx fixture, id string) wire.ChangePreviewDTO {
	t.Helper()
	result, err := fx.service.ConfirmLedgerChange(t.Context(), id)
	if err != nil || result.Activity.ID == "" {
		t.Fatalf("confirm: %+v, %v", result, err)
	}
	return result
}

func assertNativeLedgerError(t *testing.T, err error, code, field string) {
	t.Helper()
	var problem *apierror.WireError
	if !errors.As(err, &problem) || problem.Code != code || problem.Field != field {
		t.Fatalf("got %v, want %s for field %s", err, code, field)
	}
}
