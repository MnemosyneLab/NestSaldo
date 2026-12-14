package history_test

import (
	"errors"
	"slices"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/history"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/household"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/wire"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestNativeLedgerOrdinaryCashFlowReasons(t *testing.T) {
	fx := newFixture(t)
	opts, err := fx.service.LedgerOptions(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(opts.RecordedIncomeReasons, []string{"income", "gift"}) ||
		!slices.Equal(opts.RecordedSpendingReasons, []string{"expense", "interest"}) {
		t.Fatalf("unexpected report categories: income %v, spending %v", opts.RecordedIncomeReasons, opts.RecordedSpendingReasons)
	}
	for _, reasons := range [][]string{opts.MoneyInReasons, opts.MoneyOutReasons} {
		if !slices.Contains(reasons, "other") || !slices.Contains(reasons, "reconciliation") {
			t.Fatalf("missing ordinary change options: %v", reasons)
		}
	}
}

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
}

func TestNativeLedgerCardPurchaseRefundAndAmendment(t *testing.T) {
	ctx := t.Context()
	fx := newFixture(t)
	stamp := nativeLedgerStart(t, fx)
	purchase := history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.cardID, Amount: "25.1234",
		Currency: "USD", Reason: " card_purchase ", EffectiveAt: stamp,
	}
	preview := nativeLedgerPreview(t, fx, history.LedgerPreviewRequest{Operation: "record", Command: &purchase})
	if got := preview.Preview.Review; len(got) != 1 || got[0].AccountID != fx.cardID ||
		got[0].Before != "0" || got[0].Delta != "-25.1234" || got[0].After != "-25.1234" {
		t.Fatalf("purchase review: %+v", got)
	}
	posted := nativeLedgerConfirm(t, fx, preview.PlanID)
	read := history.NewService(fx.app)
	detail, err := read.LedgerDetail(ctx, posted.Activity.ID)
	if err != nil || detail.Kind != "cash_in" || detail.Reason != "card_purchase" ||
		len(detail.Effects) != 1 || detail.Effects[0].Target != "account_value" ||
		detail.Effects[0].Direction != "added" || detail.Effects[0].Classification != "external_outflow" ||
		len(detail.Resulting) != 1 || detail.Resulting[0].Amount != "25.1234" ||
		!detail.UndoEligible || !detail.FixEligible || detail.FixDraft == nil ||
		detail.RepeatEligible || detail.RepeatDraft != nil {
		t.Fatalf("purchase detail: %+v, %v", detail, err)
	}

	replacement := *detail.FixDraft
	replacement.Reason = "other"
	_, err = read.PreviewLedgerChange(ctx, history.LedgerPreviewRequest{
		Operation: "fix", ActivityID: posted.Activity.ID, Command: &replacement,
	})
	assertNativeLedgerError(t, err, "validation", "reason")
	replacement = *detail.FixDraft
	replacement.Amount = "26.1234"
	fx.service = read
	corrected := nativeLedgerPreview(t, fx, history.LedgerPreviewRequest{
		Operation: "fix", ActivityID: posted.Activity.ID, Command: &replacement,
	})
	nativeLedgerConfirm(t, fx, corrected.PlanID)

	refund := purchase
	refund.Kind, refund.Reason, refund.Amount = history.ChangeMoneyRemoved, "card_refund", "5.0001"
	preview = nativeLedgerPreview(t, fx, history.LedgerPreviewRequest{Operation: "record", Command: &refund})
	if got := preview.Preview.Review; len(got) != 1 || got[0].Before != "-26.1234" ||
		got[0].Delta != "5.0001" || got[0].After != "-21.1233" {
		t.Fatalf("refund review: %+v", got)
	}
	posted = nativeLedgerConfirm(t, fx, preview.PlanID)
	detail, err = read.LedgerDetail(ctx, posted.Activity.ID)
	if err != nil || detail.Kind != "cash_out" || detail.Reason != "card_refund" ||
		len(detail.Effects) != 1 || detail.Effects[0].Direction != "removed" ||
		detail.Effects[0].Classification != "external_inflow" ||
		len(detail.Resulting) != 1 || detail.Resulting[0].Amount != "21.1233" {
		t.Fatalf("refund detail: %+v, %v", detail, err)
	}
}

func TestNativeLedgerReadsExistingCardPurchaseFromTheLegacyEntryPath(t *testing.T) {
	ctx := t.Context()
	fx := newFixture(t)
	legacy, err := fx.service.RecordChange(ctx, history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.cardID, Amount: "3.4567", Currency: "USD",
		Reason: "card_purchase", EffectiveAt: nativeLedgerStart(t, fx),
	})
	if err != nil {
		t.Fatal(err)
	}
	detail, err := history.NewService(fx.app).LedgerDetail(ctx, legacy.Activity.ID)
	if err != nil || detail.Reason != "card_purchase" || detail.Kind != "cash_in" ||
		len(detail.Resulting) != 1 || detail.Resulting[0].Amount != "3.4567" ||
		detail.FixDraft == nil || detail.FixDraft.Amount != "3.4567" || detail.RepeatDraft != nil {
		t.Fatalf("legacy card detail: %+v, %v", detail, err)
	}
}

func TestNativeLedgerLegacyCardReconciliationCanUndoWithoutOfferingFix(t *testing.T) {
	for _, kind := range []history.ChangeCommandKind{history.ChangeMoneyAdded, history.ChangeMoneyRemoved} {
		t.Run(string(kind), func(t *testing.T) {
			ctx := t.Context()
			fx := newFixture(t)
			stamp := nativeLedgerStart(t, fx)
			if kind == history.ChangeMoneyRemoved {
				if _, err := fx.service.RecordChange(ctx, history.ChangeCommandRequest{
					Kind: history.ChangeValueUpdate, AccountID: fx.cardID, NewValue: "10",
					NewValueCurrency: "USD", Reason: "reconciliation", EffectiveAt: stamp,
				}); err != nil {
					t.Fatal(err)
				}
			}
			command := history.ChangeCommandRequest{Kind: kind, AccountID: fx.cardID, Amount: "3.4567",
				Currency: "USD", Reason: "reconciliation", EffectiveAt: stamp}
			legacy, err := fx.service.RecordChange(ctx, command)
			if err != nil {
				t.Fatal(err)
			}
			detail, err := fx.service.LedgerDetail(ctx, legacy.Activity.ID)
			if err != nil || detail.Reason != "reconciliation" || !detail.UndoEligible ||
				detail.FixEligible || detail.FixDraft != nil || detail.RepeatEligible || detail.RepeatDraft != nil {
				t.Fatalf("legacy card reconciliation detail: %+v, %v", detail, err)
			}
			_, err = fx.service.PreviewLedgerChange(ctx, history.LedgerPreviewRequest{
				Operation: "fix", ActivityID: legacy.Activity.ID, Command: &command,
			})
			assertNativeLedgerError(t, err, "cannot_fix_change", "activityId")
			undo := nativeLedgerPreview(t, fx, history.LedgerPreviewRequest{Operation: "undo", ActivityID: legacy.Activity.ID})
			reversed := nativeLedgerConfirm(t, fx, undo.PlanID)
			if reversed.Activity.ReversesActivityID == nil || *reversed.Activity.ReversesActivityID != legacy.Activity.ID {
				t.Fatalf("legacy reconciliation reversal: %+v", reversed.Activity)
			}
		})
	}
}

func TestNativeLedgerRejectsMisleadingCardCommands(t *testing.T) {
	ctx := t.Context()
	fx := newFixture(t)
	stamp := nativeLedgerStart(t, fx)
	accounts := account.NewService(fx.app)
	bootstrap, err := household.NewService(fx.app).Bootstrap(ctx)
	if err != nil {
		t.Fatal(err)
	}
	loan, err := accounts.CreateAccount(ctx, account.CreateAccountRequest{
		Name: "Synthetic loan", AccountType: "loan", BalanceSheetRole: "liability", TrackingMode: "balance",
		DefaultCurrency: "USD", OwnerIDs: []string{bootstrap.Members[0].ID}, InitialAmount: "10",
	})
	if err != nil {
		t.Fatal(err)
	}

	purchase := history.ChangeCommandRequest{Kind: history.ChangeMoneyAdded, AccountID: fx.cardID,
		Reason: "card_purchase", Amount: "1", Currency: "USD", EffectiveAt: stamp}
	for _, test := range []struct {
		name, code, field string
		edit              func(*history.LedgerPreviewRequest, *history.ChangeCommandRequest)
	}{
		{"zero amount", "invalid_change", "amount", func(_ *history.LedgerPreviewRequest, cmd *history.ChangeCommandRequest) { cmd.Amount = "0" }},
		{"asset", "invalid_change", "reason", func(_ *history.LedgerPreviewRequest, cmd *history.ChangeCommandRequest) {
			cmd.AccountID = fx.checkingID
		}},
		{"loan", "invalid_change", "reason", func(_ *history.LedgerPreviewRequest, cmd *history.ChangeCommandRequest) {
			cmd.AccountID = loan.Account.ID
		}},
		{"wrong direction", "validation", "reason", func(_ *history.LedgerPreviewRequest, cmd *history.ChangeCommandRequest) {
			cmd.Kind = history.ChangeMoneyRemoved
		}},
		{"with cash counterpart", "validation", "accountId", func(_ *history.LedgerPreviewRequest, cmd *history.ChangeCommandRequest) {
			cmd.CashAccountID = fx.checkingID
		}},
		{"linked check", "validation", "reason", func(req *history.LedgerPreviewRequest, cmd *history.ChangeCommandRequest) {
			req.Operation = "record_reconciliation"
			cmd.ReconciliationLink = &domain.ReconciliationLink{}
		}},
		{"repeat", "validation", "reason", func(req *history.LedgerPreviewRequest, _ *history.ChangeCommandRequest) {
			req.Operation, req.ActivityID = "repeat", domain.NewActivityID().String()
		}},
	} {
		t.Run(test.name, func(t *testing.T) {
			command := purchase
			request := history.LedgerPreviewRequest{Operation: "record", Command: &command}
			test.edit(&request, &command)
			_, err := fx.service.PreviewLedgerChange(ctx, request)
			assertNativeLedgerError(t, err, test.code, test.field)
		})
	}

	if err := accounts.ArchiveAccount(ctx, fx.cardID, true); err != nil {
		t.Fatal(err)
	}
	_, err = fx.service.PreviewLedgerChange(ctx, history.LedgerPreviewRequest{Operation: "record", Command: &purchase})
	assertNativeLedgerError(t, err, "conflict", "accountId")
	page, err := fx.service.ListActivityPage(ctx, history.ActivityQueryRequest{AccountID: &fx.cardID})
	if err != nil || len(page.Activities) != 0 {
		t.Fatalf("rejected commands wrote card activity: %+v, %v", page, err)
	}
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
	if err != nil || len(opts.Accounts) != 5 || len(opts.Instruments) != 1 ||
		opts.Instruments[0].SearchLabel != "NVIDIA · USD" || opts.Instruments[0].FullName != "NVIDIA" ||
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

func TestNativeLedgerTransfersManualValueInBothDirectionsAndKeepsDebtPrincipalSeparate(t *testing.T) {
	ctx := t.Context()
	fx := newFixture(t)
	bootstrap, err := household.NewService(fx.app).Bootstrap(ctx)
	if err != nil {
		t.Fatal(err)
	}
	pension, err := account.NewService(fx.app).CreateAccount(ctx, account.CreateAccountRequest{
		Name: "Synthetic pension", AccountType: "pension", BalanceSheetRole: "asset", TrackingMode: "manual_value",
		DefaultCurrency: "USD", OwnerIDs: []string{bootstrap.Members[0].ID}, InitialAmount: "0",
	})
	if err != nil {
		t.Fatal(err)
	}
	record := func(change history.ChangeCommandRequest) wire.ChangePreviewDTO {
		t.Helper()
		change.EffectiveAt = time.Now().UTC().Format(time.RFC3339Nano)
		preview := nativeLedgerPreview(t, fx, history.LedgerPreviewRequest{Operation: "record", Command: &change})
		nativeLedgerConfirm(t, fx, preview.PlanID)
		return preview.Preview
	}
	record(history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: pension.Account.ID, Reason: "contribution", Amount: "2.125", Currency: "USD",
	})
	record(history.ChangeCommandRequest{
		Kind: history.ChangeMoneyRemoved, AccountID: pension.Account.ID, Reason: "expense", Amount: "0.125", Currency: "USD",
	})

	advance := record(history.ChangeCommandRequest{
		Kind: history.ChangeDebtDraw, DebtAccountID: fx.cardID, CashAccountID: fx.checkingID,
		Principal: "10", PrincipalCurrency: "USD",
	})
	if len(advance.Effects) != 2 || advance.Effects[0].Role != "debt" || advance.Effects[1].Role != "principal" ||
		advance.Effects[0].Classification != "debt_principal" || advance.Effects[1].Classification != "debt_principal" {
		t.Fatalf("advance: %+v", advance.Effects)
	}
	for _, pair := range [][2]string{{fx.checkingID, pension.Account.ID}, {pension.Account.ID, fx.checkingID}} {
		transfer := record(history.ChangeCommandRequest{
			Kind: history.ChangeCashTransfer, FromAccountID: pair[0], ToAccountID: pair[1],
			Sent: "1.2345", SentCurrency: "USD", Received: "1.2345", ReceivedCurrency: "USD",
		})
		if len(transfer.Effects) != 2 || transfer.Effects[0].Direction != "removed" || transfer.Effects[1].Direction != "added" ||
			transfer.Effects[0].Classification != "internal_transfer" || transfer.Effects[1].Classification != "internal_transfer" ||
			!slices.ContainsFunc(transfer.Review, func(item wire.EndpointChangeDTO) bool {
				return item.AccountID == pair[0] && item.Delta == "-1.2345"
			}) || !slices.ContainsFunc(transfer.Review, func(item wire.EndpointChangeDTO) bool {
			return item.AccountID == pair[1] && item.Delta == "1.2345"
		}) {
			t.Fatalf("transfer %+v: %+v", pair, transfer)
		}
	}
	payment := history.ChangeCommandRequest{
		Kind: history.ChangeDebtPayment, DebtAccountID: fx.cardID, CashAccountID: fx.checkingID,
		Principal: "2", PrincipalCurrency: "USD", InterestOrFee: "0.125", InterestOrFeeCurrency: "USD",
	}
	repayment := record(payment)
	if len(repayment.Effects) != 3 || repayment.Effects[2].Role != "fee" ||
		repayment.Effects[2].Classification != "fee" || repayment.Effects[1].Classification != "debt_principal" {
		t.Fatalf("payment: %+v", repayment.Effects)
	}
	payment.CashAccountID, payment.EffectiveAt = pension.Account.ID, time.Now().UTC().Format(time.RFC3339Nano)
	_, err = fx.service.PreviewLedgerChange(ctx, history.LedgerPreviewRequest{Operation: "record", Command: &payment})
	assertNativeLedgerError(t, err, "invalid_change", "cashAccountId")
}

func TestNativeLedgerPositionTransferAndAdjustmentKeepQuantityOnlyEffects(t *testing.T) {
	fx := newFixture(t)
	stamp := nativeLedgerStart(t, fx)
	opened := nativeLedgerPreview(t, fx, history.LedgerPreviewRequest{Operation: "record", Command: &history.ChangeCommandRequest{
		Kind: history.ChangePositionImport, AccountID: fx.brokerageID, InstrumentID: fx.instrumentID,
		Quantity: "2", UnitCost: "3.125", Currency: "USD", EffectiveAt: stamp,
	}})
	source := nativeLedgerConfirm(t, fx, opened.PlanID).Resulting[0].HoldingID
	if source == nil {
		t.Fatal("opening position has no holding")
	}

	transfer := history.ChangeCommandRequest{
		Kind: history.ChangePositionTransfer, FromHoldingID: *source, ToAccountID: fx.brokerage2ID, Quantity: "0.5", EffectiveAt: stamp,
	}
	movement := nativeLedgerPreview(t, fx, history.LedgerPreviewRequest{Operation: "record", Command: &transfer})
	if len(movement.Preview.Review) != 2 || movement.Preview.Review[0].Target != "holding_quantity" ||
		movement.Preview.Review[1].Target != "holding_quantity" {
		t.Fatalf("cash in position transfer: %+v", movement.Preview.Review)
	}
	moved := nativeLedgerConfirm(t, fx, movement.PlanID)
	if len(moved.Resulting) != 2 || moved.Resulting[0].Quantity != "1.5" || moved.Resulting[1].Quantity != "0.5" ||
		moved.Resulting[1].HoldingID == nil {
		t.Fatalf("wrong transferred quantity: %+v", moved.Resulting)
	}

	adjust := history.ChangeCommandRequest{
		Kind: history.ChangePositionAdjustment, HoldingID: *moved.Resulting[1].HoldingID, Quantity: "0.125",
		Added: true, EffectiveAt: stamp,
	}
	_, err := fx.service.PreviewLedgerChange(t.Context(), history.LedgerPreviewRequest{Operation: "record", Command: &adjust})
	assertNativeLedgerError(t, err, "cost_basis_required", "unitCost")
	adjust.UnitCost = "3.125"
	adjustment := nativeLedgerPreview(t, fx, history.LedgerPreviewRequest{Operation: "record", Command: &adjust})
	adjusted := nativeLedgerConfirm(t, fx, adjustment.PlanID)
	if len(adjusted.Effects) != 1 || adjusted.Effects[0].Target != "holding_quantity" ||
		adjusted.Resulting[0].Quantity != "0.625" {
		t.Fatalf("wrong adjustment: %+v", adjusted)
	}

	adjust.Added, adjust.Quantity, adjust.UnitCost = false, "0.125", ""
	reduction := nativeLedgerPreview(t, fx, history.LedgerPreviewRequest{Operation: "record", Command: &adjust})
	reduced := nativeLedgerConfirm(t, fx, reduction.PlanID)
	if len(reduced.Effects) != 1 || reduced.Effects[0].Target != "holding_quantity" ||
		reduced.Effects[0].CostUnitPrice != nil || reduced.Resulting[0].Quantity != "0.5" {
		t.Fatalf("wrong reduction: %+v", reduced)
	}
	adjust.Quantity = "1"
	_, err = fx.service.PreviewLedgerChange(t.Context(), history.LedgerPreviewRequest{Operation: "record", Command: &adjust})
	assertNativeLedgerError(t, err, "insufficient_quantity", "quantity")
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
