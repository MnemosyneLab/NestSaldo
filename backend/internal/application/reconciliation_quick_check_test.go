package application

import (
	"errors"
	"slices"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestReconciliationQuickCheckDateOnlyAndExplicitScope(t *testing.T) {
	s, _, accountID := reconciliationFixtureInZone(t, "Asia/Tokyo")
	ctx := t.Context()
	now := time.Date(2026, 9, 1, 14, 59, 0, 0, time.UTC)
	s.SetClock(func() time.Time { return now })
	started := recAction(t, s, ReconciliationAction{Action: "start", AccountIDs: []string{accountID}})
	before, err := s.ListActivities(ctx, 100)
	if err != nil {
		t.Fatal(err)
	}
	check := ReconciliationAction{Action: "check_today", SessionID: started.ID, ExpectedRevision: started.Revision,
		AccountID: accountID, ItemID: "balance", FinancialRevision: started.Accounts[0].FinancialRevision, Outcome: "confirmed"}
	if _, err := s.PreviewReconciliationSession(ctx, check); err == nil {
		t.Fatal("quick confirmation accepted a missing date")
	}
	check.Source.AsOfDate = "2026-09-01"
	plan, err := s.PreviewReconciliationSession(ctx, check)
	if err != nil {
		t.Fatal(err)
	}
	now = now.Add(time.Minute)
	if _, err := s.CommitReconciliationSession(ctx, plan); err == nil {
		t.Fatal("quick confirmation accepted yesterday's ledger date after local midnight")
	} else {
		var conflict *domain.Error
		if !errors.As(err, &conflict) || conflict.Code != domain.ErrConflict || conflict.Field != "asOfDate" {
			t.Fatalf("wrong midnight conflict: %v", err)
		}
	}
	check.Source.AsOfDate = "2026-09-02"
	saved := recAction(t, s, check)
	read, err := s.GetReconciliationSession(ctx, saved.ID)
	if err != nil {
		t.Fatal(err)
	}
	points := read.Accounts[0].Items
	if read.Revision != started.Revision+1 || len(points) != 2 || points[0].ID != "balance" ||
		points[0].Outcome != "confirmed" || len(points[0].Attempts) != 1 ||
		points[0].Attempts[0].Source != (domain.ReconciliationSource{AsOfDate: "2026-09-02"}) ||
		points[0].Attempts[0].Value != "100" || points[0].Attempts[0].Note != "" ||
		points[1].ID != "scope" || points[1].Outcome != "pending" || len(points[1].Attempts) != 0 {
		t.Fatalf("wrong readback: %+v", points)
	}
	after, err := s.ListActivities(ctx, 100)
	if err != nil || len(after) != len(before) {
		t.Fatalf("quick confirmation changed activity count %d -> %d: %v", len(before), len(after), err)
	}
	check.ExpectedRevision = read.Revision
	check.ItemID = "scope"
	check.Action, check.Outcome = "check", "unresolved"
	check.Source = domain.ReconciliationSource{}
	if _, err = s.PreviewReconciliationSession(ctx, check); err == nil {
		t.Fatal("unresolved check accepted without an explanation")
	}
}

func TestReconciliationWorkbenchQuickChecksMatchingTermDeposits(t *testing.T) {
	now := time.Date(2026, 9, 20, 16, 0, 0, 0, time.UTC)
	s, ctx := newProductTestServiceTZ(t, now, "Asia/Tokyo")
	accountID := seedHoldingsCash(t, s, ctx, "10000")
	open := func(name, shortName, maturity string) domain.ProductContractID {
		t.Helper()
		policy := depositPolicy()
		policy.UnlockOn = &maturity
		cmd := ProductCommand{Kind: domain.ProductOpRecordExisting, RecordExisting: &RecordExistingProductCommand{
			AccountID: accountID.String(), Currency: "USD", Principal: "1000",
			TotalCostBasis: "1000", CurrentValue: "1000", CashExcludesProduct: true,
			EffectiveAt: now.Format(time.RFC3339),
			Terms: ProductTermsInput{Kind: "term_deposit", Name: name, ShortName: &shortName, StartOn: "2026-08-01",
				MaturityOn: &maturity, InterestMode: "none"},
			Policy: policy,
		}}
		plan, err := s.PreviewProductOperation(ctx, cmd)
		if err != nil {
			t.Fatal(err)
		}
		receipt, err := s.RecordProductOperation(ctx, cmd, domain.NewProductOperationID().String(), plan.ReviewedStateHash)
		if err != nil {
			t.Fatal(err)
		}
		return receipt.ProductIDs[0]
	}
	first := open("Synthetic fixed deposit A", "Deposit A", "2026-12-20")
	second := open("Synthetic fixed deposit B", "", "2026-12-21")
	due := open("Synthetic due deposit", "", "2026-09-21")
	before, err := s.ListActivities(ctx, 100)
	if err != nil {
		t.Fatal(err)
	}
	started := recAction(t, s, ReconciliationAction{Action: "start", AccountIDs: []string{accountID.String()}})
	workbench, err := s.ReconciliationWorkbench(ctx, started.ID)
	if err != nil {
		t.Fatal(err)
	}
	for _, item := range workbench.Accounts[0].Items {
		if item.ProductID == first.String() && (item.Label != "Deposit A" || workbench.InstrumentDisplayNames[item.InstrumentID] != "Deposit A") {
			t.Fatalf("expected the product's short name: %+v", item)
		}
	}
	eligible := workbench.QuickProductItemIDs
	if workbench.LedgerDate != "2026-09-21" || len(eligible) != 2 ||
		!slices.Contains(eligible, "product:"+first.String()) || !slices.Contains(eligible, "product:"+second.String()) {
		t.Fatalf("quick product eligibility on %s: %q", workbench.LedgerDate, eligible)
	}
	check := ReconciliationAction{Action: "check_today", SessionID: started.ID, ExpectedRevision: started.Revision,
		AccountID: accountID.String(), FinancialRevision: started.Accounts[0].FinancialRevision, Outcome: "confirmed",
		ItemID: "product:" + due.String(), Source: domain.ReconciliationSource{AsOfDate: "2026-09-21"}}
	if _, err = s.PreviewReconciliationSession(ctx, check); err == nil {
		t.Fatal("quick check accepted a due product with unconfirmed receipt")
	}
	check.ItemID = "product:" + first.String()
	check.FinancialRevision--
	if _, err = s.PreviewReconciliationSession(ctx, check); err == nil {
		t.Fatal("quick check accepted a stale financial revision")
	}
	check.FinancialRevision++
	for _, product := range []domain.ProductContractID{first, second} {
		check.ItemID = "product:" + product.String()
		plan, err := s.PreviewReconciliationSession(ctx, check)
		if err != nil {
			t.Fatal(err)
		}
		saved, err := s.CommitReconciliationSession(ctx, plan)
		if err != nil {
			t.Fatal(err)
		}
		replay, err := s.CommitReconciliationSession(ctx, plan)
		if err != nil || replay.Revision != saved.Revision {
			t.Fatalf("repeat confirmation: %+v, %v", replay, err)
		}
		check.ExpectedRevision = saved.Revision
		if _, err := s.PreviewReconciliationSession(ctx, check); err == nil {
			t.Fatal("an already confirmed product accepted another quick check")
		}
	}
	got, err := s.ReconciliationWorkbench(ctx, started.ID)
	if err != nil {
		t.Fatal(err)
	}
	if got.Counts.Confirmed != 2 || got.Counts.Pending != 3 || len(got.QuickProductItemIDs) != 0 {
		t.Fatalf("wrong working counts after reread: %+v", got)
	}
	for _, item := range got.Accounts[0].Items {
		if item.Outcome != "confirmed" {
			continue
		}
		if item.Kind != "product" || item.Value != "1000" || len(item.Attempts) != 1 ||
			item.Attempts[0].Source != check.Source || item.Attempts[0].Note != "" {
			t.Fatalf("wrong product evidence: %+v", item)
		}
	}
	after, err := s.ListActivities(ctx, 100)
	if err != nil || len(after) != len(before) {
		t.Fatalf("checks changed the activity count %d -> %d: %v", len(before), len(after), err)
	}
	for _, id := range []domain.ProductContractID{first, second, due} {
		product, err := s.Product(ctx, id)
		if err != nil || product.Contract.State != domain.ProductStateOpen || product.Contract.Revision != 1 {
			t.Fatalf("checks changed contract %s: %+v, %v", id, product.Contract, err)
		}
	}
	assertCash(t, s, ctx, accountID, "10000")

	product, err := s.Product(ctx, first)
	if err != nil {
		t.Fatal(err)
	}
	const renamed = "My deposit"
	input := UpdateProductTermsInput{
		ProductID: first, ExpectedRevision: product.Contract.Revision,
		Terms: ProductTermsInput{Kind: string(product.Contract.Kind), Name: product.Contract.Name, ShortName: strPtr(renamed),
			StartOn: product.Contract.StartOn, MaturityOn: product.Contract.MaturityOn, InterestMode: string(product.Contract.InterestMode)},
		Policy: depositPolicy(),
	}
	input.Policy.UnlockOn = product.Contract.MaturityOn
	if _, err := s.UpdateProductTerms(ctx, input); err != nil {
		t.Fatal(err)
	}
	updated, err := s.ReconciliationWorkbench(ctx, started.ID)
	if err != nil || updated.InstrumentDisplayNames[product.Contract.InstrumentID.String()] != renamed {
		t.Fatalf("renamed product missing from the workbench: %+v, %v", updated, err)
	}
	for _, item := range updated.Accounts[0].Items {
		if item.ProductID == first.String() && (item.Label != "Deposit A" || item.Attempts[0].Label != "Deposit A") {
			t.Fatalf("renaming changed recorded evidence: %+v", item)
		}
	}
}
