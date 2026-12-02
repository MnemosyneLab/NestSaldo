package application

import (
	"context"
	"path/filepath"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/testfixture/repos"
	"github.com/shopspring/decimal"
)

func TestFixtureBOpeningReceiptUndoAndIdempotency(t *testing.T) {
	t.Parallel()
	service, ctx := newProductTestService(t, time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC))
	account := seedHoldingsCash(t, service, ctx, "150000")
	openID := domain.NewProductOperationID()
	openCmd := ProductCommand{Kind: domain.ProductOpOpen, Open: &OpenProductCommand{
		AccountID: account.String(), Currency: "USD", Principal: "100000", EffectiveAt: "2026-09-20T04:00:00Z",
		Terms:  ProductTermsInput{Kind: "term_deposit", Name: "Deposit D1", StartOn: "2026-09-20", MaturityOn: strPtr("2026-12-20"), InterestMode: "manual_maturity_amount", MaturityInterest: strPtr("1000")},
		Policy: depositPolicy(),
	}}
	preview, err := service.PreviewProductOperation(ctx, openCmd)
	if err != nil {
		t.Fatalf("preview open: %v", err)
	}
	openReceipt, err := service.RecordProductOperation(ctx, openCmd, openID.String(), preview.ReviewedStateHash)
	if err != nil {
		t.Fatalf("record open: %v", err)
	}
	if len(openReceipt.ProductIDs) != 1 {
		t.Fatalf("open products = %v", openReceipt.ProductIDs)
	}
	assertCash(t, service, ctx, account, "50000")
	product, err := service.Product(ctx, openReceipt.ProductIDs[0])
	if err != nil {
		t.Fatal(err)
	}
	if product.CurrentValue == nil || product.CurrentValue.CanonicalAmount() != "100000" {
		t.Fatalf("product value = %+v", product.CurrentValue)
	}
	replay, err := service.RecordProductOperation(ctx, openCmd, openID.String(), preview.ReviewedStateHash)
	if err != nil || !replay.Replayed || replay.OperationID != openReceipt.OperationID {
		t.Fatalf("idempotent replay = %+v err=%v", replay, err)
	}
	changed := openCmd
	changed.Open.Principal = "90000"
	if _, err := service.RecordProductOperation(ctx, changed, openID.String(), preview.ReviewedStateHash); err == nil || err.(*domain.Error).Code != domain.ErrConflict {
		t.Fatalf("changed mutation error = %v", err)
	}
	settleID := domain.NewProductOperationID()
	settleCmd := ProductCommand{Kind: domain.ProductOpSettle, Settle: &SettleProductCommand{
		ProductID: product.Contract.ID.String(), ReturnedPrincipal: strPtr("100000"), Interest: strPtr("1000"), Fee: strPtr("10"), EffectiveAt: "2026-09-20T04:00:00Z",
	}}
	settlePreview, err := service.PreviewProductOperation(ctx, settleCmd)
	if err != nil {
		t.Fatalf("preview settle: %v", err)
	}
	if _, err := service.RecordProductOperation(ctx, settleCmd, settleID.String(), settlePreview.ReviewedStateHash); err != nil {
		t.Fatalf("record settle: %v", err)
	}
	assertCash(t, service, ctx, account, "150990")
	settled, err := service.Product(ctx, product.Contract.ID)
	if err != nil {
		t.Fatal(err)
	}
	if settled.Contract.State != domain.ProductStateSettled {
		t.Fatalf("state = %s", settled.Contract.State)
	}
	undoID := domain.NewProductOperationID()
	undoCmd := ProductCommand{Kind: domain.ProductOpUndo, Undo: &UndoProductCommand{OperationID: settleID.String()}}
	undoPreview, err := service.PreviewProductOperation(ctx, undoCmd)
	if err != nil {
		t.Fatalf("preview undo: %v", err)
	}
	if _, err := service.RecordProductOperation(ctx, undoCmd, undoID.String(), undoPreview.ReviewedStateHash); err != nil {
		t.Fatalf("undo settle: %v", err)
	}
	assertCash(t, service, ctx, account, "50000")
	reopened, err := service.Product(ctx, product.Contract.ID)
	if err != nil {
		t.Fatal(err)
	}
	if reopened.Contract.State != domain.ProductStateOpen {
		t.Fatalf("reopened state = %s", reopened.Contract.State)
	}
}

func TestFixtureCRenewalAtomicAndRetry(t *testing.T) {
	t.Parallel()
	service, ctx := newProductTestService(t, time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC))
	account := seedHoldingsCash(t, service, ctx, "150000")
	openID := domain.NewProductOperationID()
	openCmd := ProductCommand{Kind: domain.ProductOpOpen, Open: &OpenProductCommand{
		AccountID: account.String(), Currency: "USD", Principal: "100000", EffectiveAt: "2026-09-20T04:00:00Z",
		Terms:  ProductTermsInput{Kind: "term_deposit", Name: "Deposit D1", StartOn: "2026-09-20", MaturityOn: strPtr("2026-12-20"), InterestMode: "none"},
		Policy: depositPolicy(),
	}}
	preview, err := service.PreviewProductOperation(ctx, openCmd)
	if err != nil {
		t.Fatal(err)
	}
	openReceipt, err := service.RecordProductOperation(ctx, openCmd, openID.String(), preview.ReviewedStateHash)
	if err != nil {
		t.Fatal(err)
	}
	renewID := domain.NewProductOperationID()
	renewCmd := ProductCommand{Kind: domain.ProductOpRenew, Renew: &RenewProductCommand{
		Settle:    SettleProductCommand{ProductID: openReceipt.ProductIDs[0].String(), ReturnedPrincipal: strPtr("100000"), Interest: strPtr("1000"), EffectiveAt: "2026-09-20T04:00:00Z"},
		Principal: "100500",
		Terms:     ProductTermsInput{Kind: "term_deposit", Name: "Deposit D2", StartOn: "2026-09-20", MaturityOn: strPtr("2027-03-20"), InterestMode: "none"},
		Policy:    depositPolicyForMaturity("2027-03-20"),
	}}
	renewPreview, err := service.PreviewProductOperation(ctx, renewCmd)
	if err != nil {
		t.Fatalf("preview renew: %v", err)
	}
	receipt, err := service.RecordProductOperation(ctx, renewCmd, renewID.String(), renewPreview.ReviewedStateHash)
	if err != nil {
		t.Fatalf("record renew: %v", err)
	}
	if len(receipt.ProductIDs) != 2 {
		t.Fatalf("renew products = %v", receipt.ProductIDs)
	}
	assertCash(t, service, ctx, account, "50500")
	oldProduct, _ := service.Product(ctx, receipt.ProductIDs[0])
	newProduct, _ := service.Product(ctx, receipt.ProductIDs[1])
	if oldProduct.Contract.State != domain.ProductStateSettled || newProduct.Contract.State != domain.ProductStateOpen {
		t.Fatalf("old=%s new=%s", oldProduct.Contract.State, newProduct.Contract.State)
	}
	if newProduct.Contract.RenewedFromID == nil || *newProduct.Contract.RenewedFromID != oldProduct.Contract.ID {
		t.Fatalf("renewed_from = %+v", newProduct.Contract.RenewedFromID)
	}
	if newProduct.CurrentValue == nil || newProduct.CurrentValue.CanonicalAmount() != "100500" {
		t.Fatalf("new value = %+v", newProduct.CurrentValue)
	}
	replay, err := service.RecordProductOperation(ctx, renewCmd, renewID.String(), renewPreview.ReviewedStateHash)
	if err != nil || !replay.Replayed {
		t.Fatalf("renew replay = %+v %v", replay, err)
	}
}

func TestFixtureCRenewalFaultInjectionRollsBack(t *testing.T) {
	// Stays sequential: SetProductCommitFailAfter is process-global.
	clock := time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC)
	database, err := sqlite.Open(filepath.Join(t.TempDir(), "renew-fail.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()
	service := NewService(repos.New(database))
	service.setClock(func() time.Time { return clock })
	ctx := context.Background()
	if err := service.completeBaselineFixture(ctx, OnboardingInput{HouseholdName: "Funds", BaseCurrency: "USD", MemberNames: []string{"Owner"}}); err != nil {
		t.Fatal(err)
	}
	if _, err := service.CaptureSyntheticOrigin(ctx, "UTC"); err != nil {
		t.Fatal(err)
	}
	account := seedHoldingsCash(t, service, ctx, "150000")
	openID := domain.NewProductOperationID()
	openCmd := ProductCommand{Kind: domain.ProductOpOpen, Open: &OpenProductCommand{
		AccountID: account.String(), Currency: "USD", Principal: "100000", EffectiveAt: "2026-09-20T04:00:00Z",
		Terms:  ProductTermsInput{Kind: "term_deposit", Name: "Deposit D1", StartOn: "2026-09-20", MaturityOn: strPtr("2026-12-20"), InterestMode: "none"},
		Policy: depositPolicy(),
	}}
	preview, _ := service.PreviewProductOperation(ctx, openCmd)
	openReceipt, err := service.RecordProductOperation(ctx, openCmd, openID.String(), preview.ReviewedStateHash)
	if err != nil {
		t.Fatal(err)
	}
	sqlite.SetProductCommitFailAfter("activity:1")
	t.Cleanup(func() { sqlite.SetProductCommitFailAfter("") })
	renewID := domain.NewProductOperationID()
	renewCmd := ProductCommand{Kind: domain.ProductOpRenew, Renew: &RenewProductCommand{
		Settle:    SettleProductCommand{ProductID: openReceipt.ProductIDs[0].String(), ReturnedPrincipal: strPtr("100000"), Interest: strPtr("1000"), EffectiveAt: "2026-09-20T04:00:00Z"},
		Principal: "100500",
		Terms:     ProductTermsInput{Kind: "term_deposit", Name: "Deposit D2", StartOn: "2026-09-20", MaturityOn: strPtr("2027-03-20"), InterestMode: "none"},
		Policy:    depositPolicyForMaturity("2027-03-20"),
	}}
	renewPreview, err := service.PreviewProductOperation(ctx, renewCmd)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := service.RecordProductOperation(ctx, renewCmd, renewID.String(), renewPreview.ReviewedStateHash); err == nil {
		t.Fatal("expected injected failure")
	}
	assertCash(t, service, ctx, account, "50000")
	oldProduct, err := service.Product(ctx, openReceipt.ProductIDs[0])
	if err != nil {
		t.Fatal(err)
	}
	if oldProduct.Contract.State != domain.ProductStateOpen {
		t.Fatalf("partial renewal leaked state %s", oldProduct.Contract.State)
	}
}

func TestFixtureELockedProductValuationAndLoss(t *testing.T) {
	t.Parallel()
	service, ctx := newProductTestService(t, time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC))
	account := seedHoldingsCash(t, service, ctx, "20000")
	openID := domain.NewProductOperationID()
	openCmd := ProductCommand{Kind: domain.ProductOpOpen, Open: &OpenProductCommand{
		AccountID: account.String(), Currency: "USD", Principal: "10000", EffectiveAt: "2026-09-20T04:00:00Z",
		Terms:  ProductTermsInput{Kind: "locked_product", Name: "Locked L1", StartOn: "2026-09-20", InterestMode: "none"},
		Policy: ProductPolicyInput{AccessKind: "on_date", UnlockOn: strPtr("2026-10-05"), EarlyKind: "not_allowed", SettlementDays: intPtr(0), DayBasis: strPtr("calendar")},
	}}
	preview, err := service.PreviewProductOperation(ctx, openCmd)
	if err != nil {
		t.Fatalf("preview open: %v", err)
	}
	openReceipt, err := service.RecordProductOperation(ctx, openCmd, openID.String(), preview.ReviewedStateHash)
	if err != nil {
		t.Fatalf("open locked: %v", err)
	}
	productID := openReceipt.ProductIDs[0]
	if _, err := postReviewedValuation(ctx, service, ProductValuationCommand{ProductID: productID, Amount: "9800", ObservedAt: "2026-09-20T04:00:00Z"}, domain.NewProductOperationID().String()); err != nil {
		t.Fatalf("valuation: %v", err)
	}
	detail, err := service.Product(ctx, productID)
	if err != nil {
		t.Fatal(err)
	}
	if detail.CurrentValue == nil || detail.CurrentValue.CanonicalAmount() != "9800" {
		t.Fatalf("valued = %+v", detail.CurrentValue)
	}
	settleID := domain.NewProductOperationID()
	settleCmd := ProductCommand{Kind: domain.ProductOpSettle, Settle: &SettleProductCommand{
		ProductID: productID.String(), GrossProceeds: strPtr("9700"), Fee: strPtr("5"), EffectiveAt: "2026-09-20T04:00:00Z",
	}}
	settlePreview, err := service.PreviewProductOperation(ctx, settleCmd)
	if err != nil {
		t.Fatalf("preview settle: %v", err)
	}
	if _, err := service.RecordProductOperation(ctx, settleCmd, settleID.String(), settlePreview.ReviewedStateHash); err != nil {
		t.Fatalf("settle locked: %v", err)
	}
	assertCash(t, service, ctx, account, "19695")
}

func TestManagedPositionGuardsRejectGenericEdits(t *testing.T) {
	t.Parallel()
	service, ctx := newProductTestService(t, time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC))
	account := seedHoldingsCash(t, service, ctx, "150000")
	openID := domain.NewProductOperationID()
	openCmd := ProductCommand{Kind: domain.ProductOpOpen, Open: &OpenProductCommand{
		AccountID: account.String(), Currency: "USD", Principal: "100000", EffectiveAt: "2026-09-20T04:00:00Z",
		Terms:  ProductTermsInput{Kind: "term_deposit", Name: "Deposit D1", StartOn: "2026-09-20", MaturityOn: strPtr("2026-12-20"), InterestMode: "none"},
		Policy: depositPolicy(),
	}}
	preview, _ := service.PreviewProductOperation(ctx, openCmd)
	receipt, err := service.RecordProductOperation(ctx, openCmd, openID.String(), preview.ReviewedStateHash)
	if err != nil {
		t.Fatal(err)
	}
	detail, _ := service.Product(ctx, receipt.ProductIDs[0])
	quantity, _ := domain.ParseQuantity("1")
	gross, _ := domain.ParseMoney("1000", "USD")
	bootstrap, _ := service.Bootstrap(ctx)
	if _, err := service.PreviewChange(ctx, domain.TradeInput{HouseholdID: bootstrap.Household.ID, Side: domain.TradeSell, SettlementAccountID: account, HoldingID: detail.Contract.HoldingID, InstrumentID: detail.Contract.InstrumentID, Quantity: quantity, Gross: gross}); err == nil || err.(*domain.Error).Code != domain.ErrManagedPosition {
		t.Fatalf("generic trade error = %v", err)
	}
	if _, err := service.UndoChange(ctx, receipt.ActivityIDs[0]); err == nil || err.(*domain.Error).Code != domain.ErrManagedPosition {
		t.Fatalf("generic undo error = %v", err)
	}
	if _, err := service.AppendManualInstrumentQuote(ctx, detail.Contract.InstrumentID, "999", "2026-09-20T04:00:00Z", false); err == nil || err.(*domain.Error).Code != domain.ErrManagedPosition {
		t.Fatalf("generic quote error = %v", err)
	}
}

func TestUndoOpeningCancelsContract(t *testing.T) {
	t.Parallel()
	service, ctx := newProductTestService(t, time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC))
	account := seedHoldingsCash(t, service, ctx, "150000")
	openCmd := ProductCommand{Kind: domain.ProductOpOpen, Open: &OpenProductCommand{
		AccountID: account.String(), Currency: "USD", Principal: "100000", EffectiveAt: "2026-09-20T04:00:00Z",
		Terms:  ProductTermsInput{Kind: "term_deposit", Name: "Deposit D1", StartOn: "2026-09-20", MaturityOn: strPtr("2026-12-20"), InterestMode: "none"},
		Policy: depositPolicy(),
	}}
	preview, err := service.PreviewProductOperation(ctx, openCmd)
	if err != nil {
		t.Fatal(err)
	}
	openID := domain.NewProductOperationID()
	receipt, err := service.RecordProductOperation(ctx, openCmd, openID.String(), preview.ReviewedStateHash)
	if err != nil {
		t.Fatal(err)
	}
	undoCmd := ProductCommand{Kind: domain.ProductOpUndo, Undo: &UndoProductCommand{OperationID: openID.String()}}
	undoPreview, err := service.PreviewProductOperation(ctx, undoCmd)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := service.RecordProductOperation(ctx, undoCmd, domain.NewProductOperationID().String(), undoPreview.ReviewedStateHash); err != nil {
		t.Fatalf("undo open: %v", err)
	}
	assertCash(t, service, ctx, account, "150000")
	cancelled, err := service.Product(ctx, receipt.ProductIDs[0])
	if err != nil {
		t.Fatal(err)
	}
	if cancelled.Contract.State != domain.ProductStateCancelled {
		t.Fatalf("state = %s", cancelled.Contract.State)
	}
	interest := ProductCommand{Kind: domain.ProductOpReceiveInterest, ReceiveInterest: &ReceiveInterestCommand{
		ProductID: receipt.ProductIDs[0].String(), Amount: "10", EffectiveAt: "2026-09-20T04:00:00Z",
	}}
	if _, err := service.PreviewProductOperation(ctx, interest); err == nil {
		t.Fatal("cancelled contract accepted interest")
	}
}

func TestUndoRenewalCancelsSuccessor(t *testing.T) {
	t.Parallel()
	service, ctx := newProductTestService(t, time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC))
	account := seedHoldingsCash(t, service, ctx, "150000")
	openCmd := ProductCommand{Kind: domain.ProductOpOpen, Open: &OpenProductCommand{
		AccountID: account.String(), Currency: "USD", Principal: "100000", EffectiveAt: "2026-09-20T04:00:00Z",
		Terms:  ProductTermsInput{Kind: "term_deposit", Name: "Deposit D1", StartOn: "2026-09-20", MaturityOn: strPtr("2026-12-20"), InterestMode: "none"},
		Policy: depositPolicy(),
	}}
	preview, err := service.PreviewProductOperation(ctx, openCmd)
	if err != nil {
		t.Fatal(err)
	}
	openReceipt, err := service.RecordProductOperation(ctx, openCmd, domain.NewProductOperationID().String(), preview.ReviewedStateHash)
	if err != nil {
		t.Fatal(err)
	}
	renewCmd := ProductCommand{Kind: domain.ProductOpRenew, Renew: &RenewProductCommand{
		Settle:    SettleProductCommand{ProductID: openReceipt.ProductIDs[0].String(), ReturnedPrincipal: strPtr("100000"), Interest: strPtr("1000"), EffectiveAt: "2026-09-20T04:00:00Z"},
		Principal: "100500",
		Terms:     ProductTermsInput{Kind: "term_deposit", Name: "Deposit D2", StartOn: "2026-09-20", MaturityOn: strPtr("2027-03-20"), InterestMode: "none"},
		Policy:    depositPolicyForMaturity("2027-03-20"),
	}}
	renewPreview, err := service.PreviewProductOperation(ctx, renewCmd)
	if err != nil {
		t.Fatal(err)
	}
	renewID := domain.NewProductOperationID()
	renewReceipt, err := service.RecordProductOperation(ctx, renewCmd, renewID.String(), renewPreview.ReviewedStateHash)
	if err != nil {
		t.Fatal(err)
	}
	undoCmd := ProductCommand{Kind: domain.ProductOpUndo, Undo: &UndoProductCommand{OperationID: renewID.String()}}
	undoPreview, err := service.PreviewProductOperation(ctx, undoCmd)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := service.RecordProductOperation(ctx, undoCmd, domain.NewProductOperationID().String(), undoPreview.ReviewedStateHash); err != nil {
		t.Fatalf("undo renewal: %v", err)
	}
	assertCash(t, service, ctx, account, "50000")
	predecessor, err := service.Product(ctx, renewReceipt.ProductIDs[0])
	if err != nil {
		t.Fatal(err)
	}
	successor, err := service.Product(ctx, renewReceipt.ProductIDs[1])
	if err != nil {
		t.Fatal(err)
	}
	if predecessor.Contract.State != domain.ProductStateOpen || successor.Contract.State != domain.ProductStateCancelled {
		t.Fatalf("predecessor=%s successor=%s", predecessor.Contract.State, successor.Contract.State)
	}
}

func TestRecordExistingRejectsBackdatedObservation(t *testing.T) {
	t.Parallel()
	service, ctx := newProductTestService(t, time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC))
	account := seedHoldingsCash(t, service, ctx, "150000")
	cmd := ProductCommand{Kind: domain.ProductOpRecordExisting, RecordExisting: &RecordExistingProductCommand{
		AccountID: account.String(), Currency: "USD", Principal: "20000", CurrentValue: "20000", TotalCostBasis: "20000",
		CashExcludesProduct: true, EffectiveAt: "2026-01-01T00:00:00Z",
		Terms:  ProductTermsInput{Kind: "term_deposit", Name: "Existing", StartOn: "2025-01-01", MaturityOn: strPtr("2026-12-20"), InterestMode: "none"},
		Policy: depositPolicy(),
	}}
	if _, err := service.PreviewProductOperation(ctx, cmd); err == nil {
		t.Fatal("backdated existing-position observation accepted")
	}
}

func TestInterestPaidThroughCannotBeFuture(t *testing.T) {
	t.Parallel()
	service, ctx := newProductTestService(t, time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC))
	account := seedHoldingsCash(t, service, ctx, "150000")
	openCmd := ProductCommand{Kind: domain.ProductOpOpen, Open: &OpenProductCommand{
		AccountID: account.String(), Currency: "USD", Principal: "100000", EffectiveAt: "2026-09-20T04:00:00Z",
		Terms: ProductTermsInput{Kind: "term_deposit", Name: "Deposit D1", StartOn: "2026-09-20", MaturityOn: strPtr("2026-12-20"),
			InterestMode: "simple_act_365", AnnualRatePercent: strPtr("2.5"), InterestPaidThroughOn: strPtr("2026-09-20")},
		Policy: depositPolicy(),
	}}
	preview, err := service.PreviewProductOperation(ctx, openCmd)
	if err != nil {
		t.Fatal(err)
	}
	receipt, err := service.RecordProductOperation(ctx, openCmd, domain.NewProductOperationID().String(), preview.ReviewedStateHash)
	if err != nil {
		t.Fatal(err)
	}
	interest := ProductCommand{Kind: domain.ProductOpReceiveInterest, ReceiveInterest: &ReceiveInterestCommand{
		ProductID: receipt.ProductIDs[0].String(), Amount: "10", EffectiveAt: "2026-09-20T04:00:00Z", InterestPaidThroughOn: strPtr("2026-10-01"),
	}}
	if _, err := service.PreviewProductOperation(ctx, interest); err == nil {
		t.Fatal("future paid-through date accepted")
	}
}

func TestValuationMutationConflictsWhenAmountChanges(t *testing.T) {
	t.Parallel()
	service, ctx := newProductTestService(t, time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC))
	account := seedHoldingsCash(t, service, ctx, "20000")
	openCmd := ProductCommand{Kind: domain.ProductOpOpen, Open: &OpenProductCommand{
		AccountID: account.String(), Currency: "USD", Principal: "10000", EffectiveAt: "2026-09-20T04:00:00Z",
		Terms:  ProductTermsInput{Kind: "locked_product", Name: "Lock", StartOn: "2026-09-20", InterestMode: "none"},
		Policy: depositPolicy(),
	}}
	preview, err := service.PreviewProductOperation(ctx, openCmd)
	if err != nil {
		t.Fatal(err)
	}
	receipt, err := service.RecordProductOperation(ctx, openCmd, domain.NewProductOperationID().String(), preview.ReviewedStateHash)
	if err != nil {
		t.Fatal(err)
	}
	mutationID := domain.NewProductOperationID().String()
	if _, err := postReviewedValuation(ctx, service, ProductValuationCommand{ProductID: receipt.ProductIDs[0], Amount: "11000", ObservedAt: "2026-09-20T04:00:00Z"}, mutationID); err != nil {
		t.Fatal(err)
	}
	if _, err := postReviewedValuation(ctx, service, ProductValuationCommand{ProductID: receipt.ProductIDs[0], Amount: "12000", ObservedAt: "2026-09-20T04:00:00Z"}, mutationID); err == nil || err.(*domain.Error).Code != domain.ErrConflict {
		t.Fatalf("changed valuation mutation error = %v", err)
	}
}

func TestRecordExistingRequiresAcknowledgementAndCost(t *testing.T) {
	t.Parallel()
	service, ctx := newProductTestService(t, time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC))
	account := seedHoldingsCash(t, service, ctx, "150000")
	cmd := ProductCommand{Kind: domain.ProductOpRecordExisting, RecordExisting: &RecordExistingProductCommand{
		AccountID: account.String(), Currency: "USD", Principal: "20000", CurrentValue: "20000",
		Terms:  ProductTermsInput{Kind: "term_deposit", Name: "Existing", StartOn: "2025-01-01", MaturityOn: strPtr("2026-12-20"), InterestMode: "none"},
		Policy: depositPolicy(),
	}}
	if _, err := service.PreviewProductOperation(ctx, cmd); err == nil {
		t.Fatal("missing acknowledgement accepted")
	}
	cmd.RecordExisting.CashExcludesProduct = true
	if _, err := service.PreviewProductOperation(ctx, cmd); err == nil {
		t.Fatal("missing cost basis accepted")
	}
	cmd.RecordExisting.TotalCostBasis = "20000"
	preview, err := service.PreviewProductOperation(ctx, cmd)
	if err != nil {
		t.Fatalf("preview existing: %v", err)
	}
	receipt, err := service.RecordProductOperation(ctx, cmd, domain.NewProductOperationID().String(), preview.ReviewedStateHash)
	if err != nil {
		t.Fatalf("record existing: %v", err)
	}
	assertCash(t, service, ctx, account, "150000")
	detail, _ := service.Product(ctx, receipt.ProductIDs[0])
	if detail.CurrentValue == nil || detail.CurrentValue.CanonicalAmount() != "20000" {
		t.Fatalf("existing value = %+v", detail.CurrentValue)
	}
}

func TestProductRecordingUsesOnePlanningTimeWithAdvancingClock(t *testing.T) {
	t.Parallel()
	for _, kind := range []domain.ProductOperationKind{domain.ProductOpOpen, domain.ProductOpRecordExisting} {
		t.Run(string(kind), func(t *testing.T) {
			now := time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC)
			service, ctx := newProductTestService(t, now)
			account := seedHoldingsCash(t, service, ctx, "150000")
			service.setClock(func() time.Time { now = now.Add(time.Millisecond); return now })
			terms := ProductTermsInput{Kind: "term_deposit", Name: "Advancing clock", StartOn: "2026-09-20", MaturityOn: strPtr("2026-12-20"), InterestMode: "none"}
			command := ProductCommand{Kind: kind}
			if kind == domain.ProductOpOpen {
				command.Open = &OpenProductCommand{AccountID: account.String(), Currency: "USD", Principal: "1000", Terms: terms, Policy: depositPolicy()}
			} else {
				command.RecordExisting = &RecordExistingProductCommand{AccountID: account.String(), Currency: "USD", Principal: "1000", CurrentValue: "1000", TotalCostBasis: "1000", CashExcludesProduct: true, Terms: terms, Policy: depositPolicy()}
			}
			preview, err := service.PreviewProductOperation(ctx, command)
			if err != nil {
				t.Fatalf("preview: %v", err)
			}
			if _, err := service.RecordProductOperation(ctx, command, domain.NewProductOperationID().String(), preview.ReviewedStateHash); err != nil {
				t.Fatalf("record: %v", err)
			}
			if kind == domain.ProductOpOpen {
				assertCash(t, service, ctx, account, "149000")
			} else {
				assertCash(t, service, ctx, account, "150000")
			}
		})
	}
}

func newProductTestService(t *testing.T, clock time.Time) (*Service, context.Context) {
	t.Helper()
	return newProductTestServiceTZ(t, clock, "UTC")
}

func newProductTestServiceTZ(t *testing.T, clock time.Time, timezone string) (*Service, context.Context) {
	t.Helper()
	database, err := sqlite.Open(filepath.Join(t.TempDir(), "products.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = database.Close() })
	service := NewService(repos.New(database))
	service.setClock(func() time.Time { return clock })
	ctx := context.Background()
	if err := service.completeBaselineFixture(ctx, OnboardingInput{HouseholdName: "Funds", BaseCurrency: "USD", MemberNames: []string{"Owner"}}); err != nil {
		t.Fatal(err)
	}
	if _, err := service.CaptureSyntheticOrigin(ctx, timezone); err != nil {
		t.Fatal(err)
	}
	return service, ctx
}

func seedHoldingsCash(t *testing.T, service *Service, ctx context.Context, amount string) domain.AccountID {
	t.Helper()
	bootstrap, err := service.Bootstrap(ctx)
	if err != nil {
		t.Fatal(err)
	}
	account, err := service.fixtureCreateAccount(ctx, AccountInput{Name: "Bank", AccountType: "bank_account", BalanceSheetRole: "asset", TrackingMode: "holdings", DefaultCurrency: "USD", IncludeInNetWorth: true, OwnerIDs: []domain.MemberID{bootstrap.Members[0].ID}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := service.fixtureAppendAccountCashValue(ctx, account.Account.ID, amount, "USD", ""); err != nil {
		t.Fatal(err)
	}
	return account.Account.ID
}

func assertCash(t *testing.T, service *Service, ctx context.Context, accountID domain.AccountID, want string) {
	t.Helper()
	valuation, err := service.AccountValuation(ctx, accountID)
	if err != nil {
		t.Fatal(err)
	}
	for _, component := range valuation.Components {
		if component.HoldingID != nil || component.NativeCurrency.String() != "USD" {
			continue
		}
		if component.NativeAmount != want {
			t.Fatalf("cash = %s, want %s", component.NativeAmount, want)
		}
		return
	}
	t.Fatalf("USD cash component missing: %+v", valuation.Components)
}

func depositPolicy() ProductPolicyInput {
	zero := 0
	calendar := "calendar"
	maturity := "2026-12-20"
	return ProductPolicyInput{AccessKind: "on_date", UnlockOn: &maturity, EarlyKind: "not_allowed", SettlementDays: &zero, DayBasis: &calendar, NormalExitFee: strPtr("0")}
}

func strPtr(value string) *string { return &value }
func intPtr(value int) *int       { return &value }

func TestDueUnconfirmedProductDoesNotPostCash(t *testing.T) {
	t.Parallel()
	service, ctx := newProductTestService(t, time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC))
	account := seedHoldingsCash(t, service, ctx, "10000")
	maturity := "2026-09-20"
	cmd := ProductCommand{Kind: domain.ProductOpRecordExisting, RecordExisting: &RecordExistingProductCommand{
		AccountID: account.String(), Currency: "USD", Principal: "4000", TotalCostBasis: "4000", CurrentValue: "4000",
		CashExcludesProduct: true, EffectiveAt: "2026-09-20T04:00:00Z",
		Terms:  ProductTermsInput{Kind: "term_deposit", Name: "Due D1", StartOn: "2026-01-01", MaturityOn: &maturity, InterestMode: "none"},
		Policy: ProductPolicyInput{AccessKind: "on_date", UnlockOn: &maturity, EarlyKind: "not_allowed", SettlementDays: intPtr(0), DayBasis: strPtr("calendar"), NormalExitFee: strPtr("0")},
	}}
	preview, err := service.PreviewProductOperation(ctx, cmd)
	if err != nil {
		t.Fatal(err)
	}
	receipt, err := service.RecordProductOperation(ctx, cmd, domain.NewProductOperationID().String(), preview.ReviewedStateHash)
	if err != nil {
		t.Fatal(err)
	}
	actions, err := service.UpcomingActions(ctx)
	if err != nil || len(actions.Items) != 1 || actions.Items[0].ProductID == nil || *actions.Items[0].ProductID != receipt.ProductIDs[0] || actions.Items[0].Phase != "receipt_due" {
		t.Fatalf("expected due unconfirmed product: %+v, %v", actions.Items, err)
	}
	assertCash(t, service, ctx, account, "10000")
}

func TestProductInterestAttributedOnceAcrossScopes(t *testing.T) {
	t.Parallel()
	clock := time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC)
	service, ctx := newProductTestService(t, clock)
	account := seedHoldingsCash(t, service, ctx, "150000")
	openCmd := ProductCommand{Kind: domain.ProductOpOpen, Open: &OpenProductCommand{
		AccountID: account.String(), Currency: "USD", Principal: "100000", EffectiveAt: "2026-09-20T04:00:00Z",
		Terms:  ProductTermsInput{Kind: "term_deposit", Name: "Deposit D1", StartOn: "2026-09-20", MaturityOn: strPtr("2026-12-20"), InterestMode: "none"},
		Policy: depositPolicy(),
	}}
	preview, err := service.PreviewProductOperation(ctx, openCmd)
	if err != nil {
		t.Fatal(err)
	}
	openReceipt, err := service.RecordProductOperation(ctx, openCmd, domain.NewProductOperationID().String(), preview.ReviewedStateHash)
	if err != nil {
		t.Fatal(err)
	}
	settleCmd := ProductCommand{Kind: domain.ProductOpSettle, Settle: &SettleProductCommand{
		ProductID: openReceipt.ProductIDs[0].String(), ReturnedPrincipal: strPtr("100000"), Interest: strPtr("1000"), Fee: strPtr("10"), EffectiveAt: "2026-09-20T04:00:00Z",
	}}
	settlePreview, err := service.PreviewProductOperation(ctx, settleCmd)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := service.RecordProductOperation(ctx, settleCmd, domain.NewProductOperationID().String(), settlePreview.ReviewedStateHash); err != nil {
		t.Fatal(err)
	}
	product, err := service.Product(ctx, openReceipt.ProductIDs[0])
	if err != nil {
		t.Fatal(err)
	}
	service.setClock(func() time.Time { return time.Date(2026, 9, 21, 4, 0, 0, 0, time.UTC) })
	householdQuery := domain.AnalysisQuery{
		Scope: domain.AnalysisScope{Kind: domain.ScopeHousehold}, From: "2026-09-20", To: "2026-09-20",
		Valuation: domain.ValuationBase, Basis: domain.ReturnBasisInvestment, IncludeCash: true,
	}
	household, err := service.Analyze(ctx, householdQuery)
	if err != nil {
		t.Fatalf("household analysis: %v", err)
	}
	interest := sumReturnComponent(household, domain.ReturnDividendInterest)
	if !interest.Equal(decimal.NewFromInt(1000)) {
		t.Fatalf("household product interest = %s, want 1000", interest)
	}
	withoutCash := householdQuery
	withoutCash.IncludeCash = false
	investment, err := service.Analyze(ctx, withoutCash)
	if err != nil {
		t.Fatal(err)
	}
	if got := sumReturnComponent(investment, domain.ReturnDividendInterest); !got.Equal(decimal.NewFromInt(1000)) {
		t.Fatalf("includeCash=false interest = %s, want 1000", got)
	}
	instrumentQuery := householdQuery
	instrumentQuery.Scope = domain.AnalysisScope{Kind: domain.ScopeInstrument, ID: product.Contract.InstrumentID.String()}
	instrument, err := service.Analyze(ctx, instrumentQuery)
	if err != nil {
		t.Fatal(err)
	}
	if got := sumReturnComponent(instrument, domain.ReturnDividendInterest); !got.Equal(decimal.NewFromInt(1000)) {
		t.Fatalf("instrument-scope interest = %s, want 1000", got)
	}
}

func sumReturnComponent(result domain.PeriodAnalysisResult, component domain.ReturnComponent) decimal.Decimal {
	total := decimal.Zero
	for _, day := range result.Days {
		if value, ok := day.ReturnComponents[component]; ok {
			total = total.Add(value.Amount())
		}
	}
	return total
}

func TestExclusiveBackupRejectsProductWrites(t *testing.T) {
	t.Parallel()
	service, ctx := newProductTestService(t, time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC))
	account := seedHoldingsCash(t, service, ctx, "150000")
	release := holdExclusive(t, service, ExclusiveBackup)
	defer release()
	openCmd := ProductCommand{Kind: domain.ProductOpOpen, Open: &OpenProductCommand{
		AccountID: account.String(), Currency: "USD", Principal: "1000", EffectiveAt: "2026-09-20T04:00:00Z",
		Terms:  ProductTermsInput{Kind: "term_deposit", Name: "Blocked", StartOn: "2026-09-20", MaturityOn: strPtr("2026-12-20"), InterestMode: "none"},
		Policy: depositPolicy(),
	}}
	preview, err := service.PreviewProductOperation(ctx, openCmd)
	if err != nil {
		t.Fatalf("preview should remain readable: %v", err)
	}
	if _, err := service.RecordProductOperation(ctx, openCmd, domain.NewProductOperationID().String(), preview.ReviewedStateHash); !isBackupRestoreBusy(err) {
		t.Fatalf("record write = %v, want backup_restore_busy", err)
	}
}

func TestProductSnapshotRoundTripPreservesFacts(t *testing.T) {
	t.Parallel()
	service, ctx := newProductTestService(t, time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC))
	account := seedHoldingsCash(t, service, ctx, "150000")
	openCmd := ProductCommand{Kind: domain.ProductOpOpen, Open: &OpenProductCommand{
		AccountID: account.String(), Currency: "USD", Principal: "100000", EffectiveAt: "2026-09-20T04:00:00Z",
		Terms:  ProductTermsInput{Kind: "term_deposit", Name: "Deposit D1", StartOn: "2026-09-20", MaturityOn: strPtr("2026-12-20"), InterestMode: "none"},
		Policy: depositPolicy(),
	}}
	preview, err := service.PreviewProductOperation(ctx, openCmd)
	if err != nil {
		t.Fatal(err)
	}
	operationID := domain.NewProductOperationID()
	if _, err := service.RecordProductOperation(ctx, openCmd, operationID.String(), preview.ReviewedStateHash); err != nil {
		t.Fatal(err)
	}
	original, err := service.repository.ReadLiquiditySnapshot(ctx)
	if err != nil || len(original.Contracts) != 1 {
		t.Fatalf("original contracts = %+v, %v", original.Contracts, err)
	}
	path := filepath.Join(t.TempDir(), "product-backup.sqlite")
	if err := service.SnapshotTo(ctx, path); err != nil {
		t.Fatal(err)
	}
	restoredDB, err := sqlite.OpenReadOnlyForVerify(path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = restoredDB.Close() })
	restoredRepo := repos.New(restoredDB)
	snapshot, err := restoredRepo.ReadLiquiditySnapshot(ctx)
	if err != nil || len(snapshot.Contracts) != 1 || len(snapshot.Policies) != 1 {
		t.Fatalf("restored contracts and terms = %+v, %+v, %v", snapshot.Contracts, snapshot.Policies, err)
	}
	contract := snapshot.Contracts[0]
	if contract.ID != original.Contracts[0].ID {
		t.Fatalf("contract id drifted: %v vs %v", original.Contracts[0].ID, contract.ID)
	}
	operations, err := restoredRepo.ListProductOperations(ctx, contract.HouseholdID, contract.ID, 10, "")
	if err != nil || len(operations) != 1 || operations[0].ID != operationID {
		t.Fatalf("restored operations = %+v, %v", operations, err)
	}
}

func depositPolicyForMaturity(date string) ProductPolicyInput {
	policy := depositPolicy()
	policy.UnlockOn = strPtr(date)
	return policy
}

func postReviewedValuation(ctx context.Context, service *Service, command ProductValuationCommand, mutationID string) (ProductValuationReceipt, error) {
	preview, token, err := service.PreviewProductValuationGuarded(ctx, command)
	if err != nil {
		return ProductValuationReceipt{}, err
	}
	return service.CommitProductValuationGuarded(ctx, preview.Command, mutationID, preview.ReviewedStateHash, token)
}
