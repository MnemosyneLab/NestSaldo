package reconciliation

import (
	"testing"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestDesktopWorkbenchFinishAcrossAccounts(t *testing.T) {
	app, owner := reconciliationPresentationFixture(t)
	ctx := t.Context()
	accounts := account.NewService(app)
	makeAccount := func(name, kind, role string) string {
		t.Helper()
		record, err := accounts.CreateAccount(ctx, account.CreateAccountRequest{
			Name: name, AccountType: kind, BalanceSheetRole: role, TrackingMode: "balance",
			DefaultCurrency: "USD", InitialAmount: "100", OwnerIDs: []string{owner},
		})
		if err != nil {
			t.Fatal(err)
		}
		return record.Account.ID
	}
	bank := makeAccount("Synthetic bank", "bank_account", "asset")
	card := makeAccount("Synthetic card", "credit_card", "liability")
	api := NewService(app)
	commit := func(action application.ReconciliationAction) domain.ReconciliationSession {
		t.Helper()
		preview, err := api.Preview(ctx, action)
		if err != nil {
			t.Fatal(err)
		}
		result, err := api.Commit(ctx, preview.PlanID)
		if err != nil {
			t.Fatal(err)
		}
		return result
	}
	start := func() domain.ReconciliationSession {
		return commit(application.ReconciliationAction{Action: "start", AccountIDs: []string{bank, card}})
	}
	check := func(current domain.ReconciliationSession, target, item, outcome, note string) domain.ReconciliationSession {
		t.Helper()
		for _, account := range current.Accounts {
			if account.AccountID == target {
				return commit(application.ReconciliationAction{
					Action: "check", SessionID: current.ID, ExpectedRevision: current.Revision,
					AccountID: target, ItemID: item, FinancialRevision: account.FinancialRevision,
					Outcome: outcome, Note: note, Source: domain.ReconciliationSource{AsOfDate: "2026-09-29"},
				})
			}
		}
		t.Fatal("account not in the session")
		return domain.ReconciliationSession{}
	}

	current := start()
	current = check(current, bank, "balance", "confirmed", "")
	current = check(current, bank, "scope", "confirmed", "")
	current = check(current, card, "balance", "unresolved", "Statement differs")
	current = check(current, card, "scope", "skipped", "Statement missing")
	partial := application.ReconciliationAction{Action: "finish", SessionID: current.ID, ExpectedRevision: current.Revision}
	if _, err := api.Preview(ctx, partial); err == nil {
		t.Fatal("a partial finish accepted without explicit intent")
	}
	partial.AllowPartial = true
	if _, err := api.Preview(ctx, partial); err == nil {
		t.Fatal("a partial finish accepted without an explanation")
	}
	partial.Note = "Waiting for the card statement"
	review, err := api.Preview(ctx, partial)
	if err != nil || !review.Result.Partial || review.Result.Counts.Confirmed != 2 ||
		review.Result.Counts.Unresolved != 1 || review.Result.Counts.Skipped != 1 {
		t.Fatalf("wrong partial finish preview: %+v, %v", review, err)
	}
	if _, err := app.LoadReconciliationPlan(ctx, "session", review.PlanID); err == nil {
		t.Fatal("finish preview wrote a durable plan")
	}
	working, err := api.Workbench(ctx, current.ID)
	if err != nil || working.Revision != current.Revision || working.Status != "in_progress" {
		t.Fatalf("preview changed the working session: %+v, %v", working, err)
	}
	saved, err := api.Commit(ctx, review.PlanID)
	if err != nil {
		t.Fatal(err)
	}
	read, err := api.Workbench(ctx, saved.ID)
	if err != nil || read.Status != "completed" || !read.Partial || read.ClosingNote != partial.Note {
		t.Fatalf("wrong saved partial finish: %+v, %v", read, err)
	}
	replay, err := NewService(app).Commit(ctx, review.PlanID)
	if err != nil || replay.Revision != saved.Revision || replay.ID != saved.ID || !replay.Partial {
		t.Fatalf("finish receipt was not recoverable: %+v, %v", replay, err)
	}

	current = start()
	for _, id := range []string{bank, card} {
		current = check(current, id, "balance", "confirmed", "")
		current = check(current, id, "scope", "confirmed", "")
	}
	saved = commit(application.ReconciliationAction{Action: "finish", SessionID: current.ID, ExpectedRevision: current.Revision})
	if saved.Partial || saved.Status != "completed" || saved.Counts.Confirmed != 4 {
		t.Fatalf("wrong full finish: %+v", saved)
	}
}
