package history_test

import (
	"context"
	"reflect"
	"testing"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/history"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

func TestHistoricalChangesRefuseReconciliationLinkedOriginal(t *testing.T) {
	for _, action := range []string{"preview fix", "fix", "undo"} {
		t.Run(action, func(t *testing.T) {
			ctx := context.Background()
			fx := newFixture(t)
			if _, err := fx.service.RecordChange(ctx, history.ChangeCommandRequest{
				Kind: history.ChangeMoneyAdded, AccountID: fx.checkingID, Amount: "100", Currency: "USD", Reason: "contribution",
			}); err != nil {
				t.Fatal(err)
			}
			start, err := fx.app.PreviewReconciliationSession(ctx, application.ReconciliationAction{Action: "start", AccountIDs: []string{fx.savingsID}})
			if err != nil {
				t.Fatal(err)
			}
			session, err := fx.app.CommitReconciliationSession(ctx, start)
			if err != nil {
				t.Fatal(err)
			}
			link := func(session domain.ReconciliationSession) *domain.ReconciliationLink {
				return &domain.ReconciliationLink{
					SessionID: session.ID, AccountID: fx.savingsID, ItemID: "balance",
					ExpectedRevision: session.Revision, FinancialRevision: session.Accounts[0].FinancialRevision,
				}
			}
			original := history.ChangeCommandRequest{
				Kind: history.ChangeCashTransfer, MutationID: domain.NewMutationID().String(),
				FromAccountID: fx.checkingID, ToAccountID: fx.savingsID,
				Sent: "10", SentCurrency: "USD", Received: "10", ReceivedCurrency: "USD",
				ReconciliationLink: link(session),
			}
			posted, err := fx.service.RecordChange(ctx, original)
			if err != nil {
				t.Fatal(err)
			}
			activityBefore, err := fx.service.ListActivityPage(ctx, history.ActivityQueryRequest{})
			if err != nil {
				t.Fatal(err)
			}
			sessionBefore, err := fx.app.GetReconciliationSession(ctx, session.ID)
			if err != nil {
				t.Fatal(err)
			}
			linksBefore, err := fx.app.ReconciliationLinkedChanges(ctx, session.ID)
			if err != nil || len(linksBefore) != 1 || linksBefore[0].OperationID != posted.Activity.ID || linksBefore[0].AccountID != fx.savingsID {
				t.Fatalf("expected exactly the destination account's reconciliation link: %v, %v", linksBefore, err)
			}
			replacement := original
			replacement.MutationID = domain.NewMutationID().String()
			replacement.Sent, replacement.Received = "12", "12"
			replacement.ReconciliationLink = nil
			switch action {
			case "preview fix":
				_, err = fx.service.PreviewFixChange(ctx, posted.Activity.ID, replacement)
			case "fix":
				_, err = fx.service.FixChange(ctx, posted.Activity.ID, replacement)
			case "undo":
				_, err = fx.service.UndoChange(ctx, posted.Activity.ID)
			}
			if err == nil {
				t.Fatalf("ordinary %s accepted a reconciliation-linked transfer", action)
			}
			if got, ok := apierror.Parse(err.Error()); !ok || got.Code != string(domain.ErrReconciliationLinkedActivity) {
				t.Fatalf("ordinary %s returned the wrong refusal: %v", action, err)
			}
			activityAfter, err := fx.service.ListActivityPage(ctx, history.ActivityQueryRequest{})
			if err != nil || !reflect.DeepEqual(activityBefore, activityAfter) {
				t.Fatalf("rejected %s changed ledger: %v", action, err)
			}
			sessionAfter, err := fx.app.GetReconciliationSession(ctx, session.ID)
			if err != nil || !reflect.DeepEqual(sessionBefore, sessionAfter) {
				t.Fatalf("rejected %s changed reconciliation: %v", action, err)
			}
			linksAfter, err := fx.app.ReconciliationLinkedChanges(ctx, session.ID)
			if err != nil || !reflect.DeepEqual(linksBefore, linksAfter) {
				t.Fatalf("rejected %s changed links: %v", action, err)
			}
			followup := history.ChangeCommandRequest{
				Kind: history.ChangeMoneyAdded, AccountID: fx.savingsID, Amount: "2", Currency: "USD", Reason: "contribution",
				MutationID: domain.NewMutationID().String(), ReconciliationLink: link(sessionAfter),
			}
			preview, err := fx.service.PreviewChange(ctx, followup)
			if err != nil || len(preview.Resulting) != 1 || preview.Resulting[0].Amount != "12" {
				t.Fatalf("owning reconciliation should see the unaltered balance and preview the new adjustment: %+v, %v", preview.Resulting, err)
			}
			committed, err := fx.service.RecordChange(ctx, followup)
			if err != nil {
				t.Fatal(err)
			}
			retried, err := fx.service.RecordChange(ctx, followup)
			if err != nil || retried.Activity.ID != committed.Activity.ID {
				t.Fatalf("linked follow-up did not replay its original receipt: %+v, %v", retried.Activity, err)
			}
			final, err := fx.app.ReconciliationLinkedChanges(ctx, session.ID)
			if err != nil || len(final) != 2 || !reflect.DeepEqual(linksBefore[0], final[0]) || final[1].OperationID != committed.Activity.ID {
				t.Fatalf("expected preserved source link and exactly one follow-up link: %+v, %v", final, err)
			}
		})
	}
}

func TestNativeReconciliationPlanRetainsLinkAndReplaysReceipt(t *testing.T) {
	ctx := t.Context()
	fx := newFixture(t)
	start, err := fx.app.PreviewReconciliationSession(ctx, application.ReconciliationAction{
		Action: "start", AccountIDs: []string{fx.savingsID},
	})
	if err != nil {
		t.Fatal(err)
	}
	session, err := fx.app.CommitReconciliationSession(ctx, start)
	if err != nil {
		t.Fatal(err)
	}
	command := history.ChangeCommandRequest{
		Kind: history.ChangeMoneyAdded, AccountID: fx.savingsID, Amount: "12.34",
		Currency: "USD", Reason: "reconciliation", EffectiveAt: nativeLedgerStart(t, fx),
		ReconciliationLink: &domain.ReconciliationLink{
			SessionID: session.ID, AccountID: fx.savingsID, ItemID: "balance", ExpectedRevision: session.Revision,
			FinancialRevision: session.Accounts[0].FinancialRevision,
		},
	}
	if _, err := fx.service.PreviewLedgerChange(ctx, history.LedgerPreviewRequest{Operation: "record", Command: &command}); err == nil {
		t.Fatal("ordinary recording accepted a linked request")
	}
	plan, err := fx.service.PreviewLedgerChange(ctx, history.LedgerPreviewRequest{Operation: "record_reconciliation", Command: &command})
	if err != nil {
		t.Fatal(err)
	}
	links, err := fx.app.ReconciliationLinkedChanges(ctx, session.ID)
	if err != nil || len(links) != 0 {
		t.Fatalf("preview posted reconciliation effects: %+v %v", links, err)
	}
	first, err := fx.service.ConfirmLedgerChange(ctx, plan.PlanID)
	if err != nil {
		t.Fatal(err)
	}
	retry, err := fx.service.ConfirmLedgerChange(ctx, plan.PlanID)
	if err != nil || retry.Activity.ID != first.Activity.ID {
		t.Fatalf("retry: %+v %v", retry, err)
	}
	links, err = fx.app.ReconciliationLinkedChanges(ctx, session.ID)
	if err != nil || len(links) != 1 || links[0].OperationID != first.Activity.ID {
		t.Fatalf("linked correction: %+v %v", links, err)
	}
}
