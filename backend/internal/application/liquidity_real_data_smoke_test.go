package application

import (
	"context"
	"errors"
	"path/filepath"
	"reflect"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/testfixture/repos"
	"github.com/shopspring/decimal"
)

func TestSyntheticProductSmoke(t *testing.T) {
	t.Parallel()
	copyPath := filepath.Join(t.TempDir(), "smoke.db")
	db, err := sqlite.Open(copyPath)
	productSmokeRequire(t, "open synthetic database", err)
	t.Cleanup(func() { productSmokeRequire(t, "close synthetic database", db.Close()) })
	ctx := context.Background()
	repository := repos.New(db)
	service := NewService(repository)
	now := time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC)
	service.setClock(func() time.Time { return now })
	productSmokeRequire(t, "create synthetic household", service.completeBaselineFixture(ctx, OnboardingInput{HouseholdName: "Synthetic", BaseCurrency: "USD", MemberNames: []string{"Owner"}}))
	_, err = service.CaptureSyntheticOrigin(ctx, "UTC")
	productSmokeRequire(t, "create synthetic starting point", err)
	account := seedHoldingsCash(t, service, ctx, "1000")
	maturity := "2026-12-20"
	recordRegressionProduct(t, service, ctx, ProductCommand{Kind: domain.ProductOpOpen, Open: &OpenProductCommand{
		AccountID: account.String(), Currency: "USD", Principal: "100",
		Terms:  ProductTermsInput{Kind: "term_deposit", Name: "Initial synthetic product", StartOn: "2026-09-20", MaturityOn: &maturity, InterestMode: "none"},
		Policy: depositPolicyForMaturity(maturity),
	}})
	snapshot := func(t *testing.T) domain.LiquiditySnapshot {
		t.Helper()
		value, err := repository.ReadLiquiditySnapshot(ctx)
		productSmokeRequire(t, "read consistent snapshot", err)
		return value
	}
	readOverview := func(t *testing.T) domain.OverviewResult {
		t.Helper()
		value, err := service.Overview(ctx, domain.AccountFilter{})
		productSmokeRequire(t, "read net worth", err)
		if !value.NetWorth.Equal(value.Assets.Sub(value.Liabilities)) {
			t.Fatal("net worth does not equal assets less liabilities")
		}
		return value
	}
	initialSnapshot := snapshot(t)
	initialOverview := readOverview(t)
	t.Run("existing_deposit_preview_is_read_only", func(t *testing.T) {
		for _, contract := range initialSnapshot.Contracts {
			if contract.Kind != domain.ProductTermDeposit || contract.State != domain.ProductStateOpen {
				continue
			}
			before := snapshot(t)
			var beforeChanges, afterChanges int
			productSmokeRequire(t, "read SQLite change counter", db.SQL.QueryRowContext(ctx, "SELECT total_changes()").Scan(&beforeChanges))
			principal := contract.Principal.CanonicalAmount()
			command := ProductCommand{Kind: domain.ProductOpSettle, Settle: &SettleProductCommand{ProductID: contract.ID.String(), ReturnedPrincipal: &principal}}
			preview, err := service.PreviewProductOperation(ctx, command)
			productSmokeRequire(t, "preview existing deposit receipt", err)
			if preview.ReviewedStateHash == "" || len(preview.Activities) == 0 {
				t.Fatal("existing deposit preview is incomplete")
			}
			productSmokeRequire(t, "recheck SQLite change counter", db.SQL.QueryRowContext(ctx, "SELECT total_changes()").Scan(&afterChanges))
			if beforeChanges != afterChanges || !reflect.DeepEqual(before, snapshot(t)) {
				t.Fatal("preview changed synthetic financial data")
			}
			return
		}
		t.Fatal("synthetic fixture lost its existing deposit")
	})

	assertCash := func(t *testing.T, expected decimal.Decimal) {
		t.Helper()
		for _, value := range latestCashValues(snapshot(t).Portfolio.CashValues) {
			if value.AccountID == account && value.Amount.Currency() == "USD" {
				if !value.Amount.Amount().Equal(expected) {
					t.Fatal("cash movement does not match recorded principal, interest and fees")
				}
				return
			}
		}
		t.Fatal("selected account cash is missing")
	}
	baselineCash := decimal.NewFromInt(900)
	baselineNetWorth := initialOverview.NetWorth
	assertNetWorth := func(t *testing.T, nativeDelta decimal.Decimal) {
		t.Helper()
		current := readOverview(t)
		if current.Complete != initialOverview.Complete || len(current.MissingInputs) != len(initialOverview.MissingInputs) {
			t.Fatal("a local product operation changed valuation completeness")
		}
		// Inverse FX division is finite-precision decimal arithmetic. The 1e-12
		// tolerance is far below the smallest supported monetary precision.
		if current.NetWorth.Sub(baselineNetWorth).Sub(nativeDelta).Abs().GreaterThan(decimal.RequireFromString("0.000000000001")) {
			t.Fatal("net worth change does not match actual interest less fees")
		}
	}

	t.Run("deposit_open_receipt_and_grouped_undo", func(t *testing.T) {
		record := func(command ProductCommand) ProductOperationReceipt {
			t.Helper()
			now = now.Add(time.Second)
			preview, err := service.PreviewProductOperation(ctx, command)
			productSmokeRequire(t, "preview product operation", err)
			id := domain.NewProductOperationID().String()
			receipt, err := service.RecordProductOperation(ctx, command, id, preview.ReviewedStateHash)
			productSmokeRequire(t, "record product operation", err)
			beforeReplay := snapshot(t)
			replayed, err := service.RecordProductOperation(ctx, command, id, preview.ReviewedStateHash)
			productSmokeRequire(t, "replay product operation", err)
			if !replayed.Replayed || replayed.OperationID != receipt.OperationID || !reflect.DeepEqual(beforeReplay, snapshot(t)) {
				t.Fatal("retry duplicated a product operation")
			}
			return receipt
		}
		start, _, err := domain.LocalCivilDate(now, initialSnapshot.Portfolio.Origin.Timezone)
		productSmokeRequire(t, "resolve household date", err)
		startDate, err := time.Parse("2006-01-02", start)
		productSmokeRequire(t, "parse household date", err)
		maturity := startDate.AddDate(0, 0, 1).Format("2006-01-02")
		opening := record(ProductCommand{Kind: domain.ProductOpOpen, Open: &OpenProductCommand{
			AccountID: account.String(), Currency: "USD", Principal: "10", OpeningFee: strPtr("1"),
			Terms:  ProductTermsInput{Kind: "term_deposit", Name: "Local smoke deposit", StartOn: start, MaturityOn: &maturity, InterestMode: "none"},
			Policy: depositPolicyForMaturity(maturity),
		}})
		assertProduct := func(state domain.ProductContractState, quantity string) {
			t.Helper()
			detail, err := service.Product(ctx, opening.ProductIDs[0])
			productSmokeRequire(t, "read product state", err)
			holding, err := repository.Holding(ctx, detail.Contract.HoldingID)
			productSmokeRequire(t, "read managed holding", err)
			if detail.Contract.State != state || holding.Quantity.Canonical() != quantity {
				t.Fatal("product lifecycle and holding quantity disagree")
			}
		}
		assertCash(t, baselineCash.Sub(decimal.NewFromInt(11)))
		assertNetWorth(t, decimal.NewFromInt(-1))
		assertProduct(domain.ProductStateOpen, "1")
		now = now.Add(48 * time.Hour)
		settled := record(ProductCommand{Kind: domain.ProductOpSettle, Settle: &SettleProductCommand{
			ProductID: opening.ProductIDs[0].String(), ReturnedPrincipal: strPtr("10"), Interest: strPtr("3"), Fee: strPtr("1"),
		}})
		assertCash(t, baselineCash.Add(decimal.NewFromInt(1)))
		assertNetWorth(t, decimal.NewFromInt(1))
		assertProduct(domain.ProductStateSettled, "0")
		record(ProductCommand{Kind: domain.ProductOpUndo, Undo: &UndoProductCommand{OperationID: settled.OperationID.String()}})
		assertCash(t, baselineCash.Sub(decimal.NewFromInt(11)))
		assertNetWorth(t, decimal.NewFromInt(-1))
		assertProduct(domain.ProductStateOpen, "1")
		record(ProductCommand{Kind: domain.ProductOpUndo, Undo: &UndoProductCommand{OperationID: opening.OperationID.String()}})
		assertCash(t, baselineCash)
		assertNetWorth(t, decimal.Zero)
		assertProduct(domain.ProductStateCancelled, "0")
	})
	finalSnapshot := snapshot(t)
	for _, original := range initialSnapshot.Portfolio.Holdings {
		found := false
		for _, current := range finalSnapshot.Portfolio.Holdings {
			if current.ID == original.ID {
				found = true
				if !reflect.DeepEqual(current, original) {
					t.Fatal("product round trip changed a pre-existing holding")
				}
			}
		}
		if !found {
			t.Fatal("product round trip removed a pre-existing holding")
		}
	}

	verified, err := sqlite.OpenReadOnlyForVerify(copyPath)
	productSmokeRequire(t, "verify synthetic database after round trip", err)
	productSmokeRequire(t, "close synthetic database verification", verified.Close())
}

func productSmokeRequire(t *testing.T, stage string, err error) {
	t.Helper()
	if err == nil {
		return
	}
	var domainError *domain.Error
	if errors.As(err, &domainError) {
		t.Fatalf("%s failed: code=%s field=%s", stage, domainError.Code, domainError.Field)
	}
	t.Fatalf("%s failed (%T)", stage, err)
}
