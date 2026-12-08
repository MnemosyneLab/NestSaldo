package liquidity_test

import (
	"context"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/account"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apitest"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/history"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/holding"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/household"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/liquidity"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
)

func TestDesktopProductLifecycle(t *testing.T) {
	app := apitest.NewService(t)
	clock := time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC)
	testfixture.SetClock(app, func() time.Time { return clock })
	ctx := context.Background()
	if err := household.NewService(app).CompleteOnboarding(ctx, household.CompleteOnboardingRequest{
		HouseholdName: "Funds", BaseCurrency: "USD", MemberNames: []string{"Owner"}, Timezone: "UTC",
	}); err != nil {
		t.Fatalf("onboarding: %v", err)
	}
	bootstrap, err := household.NewService(app).Bootstrap(ctx)
	if err != nil {
		t.Fatal(err)
	}
	record, err := account.NewService(app).CreateAccount(ctx, account.CreateAccountRequest{
		Name: "Bank", AccountType: "bank_account", BalanceSheetRole: "asset", TrackingMode: "holdings",
		DefaultCurrency: "USD", IncludeInNetWorth: true, OwnerIDs: []string{bootstrap.Members[0].ID},
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := holding.NewService(app).AppendAccountCashValue(ctx, record.Account.ID, "150000", "USD", ""); err != nil {
		t.Fatal(err)
	}
	seed, err := app.ListActivities(ctx, 1)
	if err != nil || len(seed) != 1 {
		t.Fatalf("initial cash activity: %+v, %v", seed, err)
	}
	service := liquidity.NewService(app)
	maturity := "2026-12-20"
	zero := 0
	calendar := "calendar"
	preview, err := service.PreviewProductOperation(ctx, liquidity.ProductCommandRequest{
		Kind: "open",
		Open: &application.OpenProductCommand{
			AccountID: record.Account.ID, Currency: "USD", Principal: "100000", EffectiveAt: "2026-09-20T04:00:00Z",
			Terms:  application.ProductTermsInput{Kind: "term_deposit", Name: "Deposit D1", StartOn: "2026-09-20", MaturityOn: &maturity, InterestMode: "none"},
			Policy: application.ProductPolicyInput{AccessKind: "on_date", UnlockOn: &maturity, EarlyKind: "not_allowed", SettlementDays: &zero, DayBasis: &calendar},
		},
	})
	if err != nil {
		t.Fatalf("preview: %v", err)
	}
	if preview.ReviewedStateHash == "" || len(preview.Activities) == 0 {
		t.Fatalf("preview incomplete: %+v", preview)
	}
	receipt, err := service.RecordProductOperation(ctx, liquidity.RecordProductOperationRequest{
		Command: liquidity.ProductCommandRequest{
			Kind: "open",
			Open: &application.OpenProductCommand{
				AccountID: record.Account.ID, Currency: "USD", Principal: "100000", EffectiveAt: "2026-09-20T04:00:00Z",
				Terms:  application.ProductTermsInput{Kind: "term_deposit", Name: "Deposit D1", StartOn: "2026-09-20", MaturityOn: &maturity, InterestMode: "none"},
				Policy: application.ProductPolicyInput{AccessKind: "on_date", UnlockOn: &maturity, EarlyKind: "not_allowed", SettlementDays: &zero, DayBasis: &calendar},
			},
		},
		MutationID:        domain.NewProductOperationID().String(),
		ReviewedStateHash: preview.ReviewedStateHash,
	})
	if err != nil {
		t.Fatalf("record: %v", err)
	}
	if len(receipt.ProductIDs) != 1 || receipt.Replayed {
		t.Fatalf("receipt = %+v", receipt)
	}
	detail, err := service.Product(ctx, receipt.ProductIDs[0])
	if err != nil {
		t.Fatal(err)
	}
	if detail.Product.CurrentValue == nil || detail.Product.CurrentValue.Amount != "100000" {
		t.Fatalf("product = %+v", detail.Product)
	}
	page, err := service.ListOperations(ctx, liquidity.ListOperationsRequest{ProductID: receipt.ProductIDs[0]})
	if err != nil {
		t.Fatal(err)
	}
	if len(page.Operations) != 1 || page.LatestRecordedOperationID == nil || *page.LatestRecordedOperationID != receipt.OperationID || !page.Undo.Allowed || page.Undo.Reason != nil || page.Undo.Operation == nil || page.Undo.Operation.ID != receipt.OperationID || page.Undo.Operation.Kind != "open" || page.Undo.Operation.CreatedAt == "" {
		t.Fatalf("page metadata=%+v", page)
	}
	exhausted, err := service.ListOperations(ctx, liquidity.ListOperationsRequest{ProductID: receipt.ProductIDs[0], Cursor: "2000-01-01T00:00:00Z|" + domain.NewProductOperationID().String()})
	if err != nil {
		t.Fatal(err)
	}
	if exhausted.Operations == nil || len(exhausted.Operations) != 0 || exhausted.Next != nil || !exhausted.Undo.Allowed || exhausted.Undo.Operation.ID != receipt.OperationID {
		t.Fatalf("exhausted metadata=%+v", exhausted)
	}

	if _, err := service.PreviewProductOperation(ctx, liquidity.ProductCommandRequest{Kind: "open"}); err == nil {
		t.Fatal("empty union accepted")
	}

	clock = clock.AddDate(0, 0, 1)
	accountID := domain.AccountID(record.Account.ID)
	householdID := domain.HouseholdID(bootstrap.Household.ID)
	post := func(input any) string {
		t.Helper()
		change, err := app.RecordChange(ctx, input)
		if err != nil {
			t.Fatal(err)
		}
		return change.Activity.ID.String()
	}
	parseMoney := func(value string) domain.Money {
		t.Helper()
		amount, err := domain.ParseMoney(value, "USD")
		if err != nil {
			t.Fatal(err)
		}
		return amount
	}
	// Ordinary cash with the same reason as a product interest receipt
	// still has no product link.
	in := post(domain.MoneyAddedInput{HouseholdID: householdID, AccountID: accountID,
		Amount: parseMoney("123.4567"), Reason: domain.ReasonInterest, EffectiveAt: clock})
	clock = clock.Add(time.Second)
	out := post(domain.MoneyRemovedInput{HouseholdID: householdID, AccountID: accountID,
		Amount: parseMoney("23.4567"), Reason: domain.ReasonExpense, EffectiveAt: clock})
	instrument, err := testfixture.CreateInstrument(app, ctx,
		application.InstrumentInput{Name: "Ordinary equity", Type: "stock", QuoteCurrency: "USD", QuoteSource: "manual"})
	if err != nil {
		t.Fatal(err)
	}
	quantity, err := domain.ParseQuantity("1")
	if err != nil {
		t.Fatal(err)
	}
	clock = clock.Add(time.Second)
	buy, err := app.RecordChange(ctx, domain.TradeInput{HouseholdID: householdID, Side: domain.TradeBuy,
		SettlementAccountID: accountID, InstrumentID: instrument.ID, Quantity: quantity, Gross: parseMoney("50"), EffectiveAt: clock})
	if err != nil || buy.Activity.TradeDetail == nil {
		t.Fatalf("ordinary buy: %v", err)
	}
	clock = clock.Add(time.Second)
	sell := post(domain.TradeInput{HouseholdID: householdID, Side: domain.TradeSell,
		SettlementAccountID: accountID, InstrumentID: instrument.ID, HoldingID: buy.Activity.TradeDetail.HoldingID,
		Quantity: quantity, Gross: parseMoney("60"), EffectiveAt: clock})

	clock = time.Date(2026, 12, 20, 4, 0, 0, 0, time.UTC)
	principal, interest := "100000", "1000"
	command := liquidity.ProductCommandRequest{Kind: "settle", Settle: &application.SettleProductCommand{
		ProductID: receipt.ProductIDs[0], ReturnedPrincipal: &principal, Interest: &interest, EffectiveAt: clock.Format(time.RFC3339),
	}}
	settlePreview, err := service.PreviewProductOperation(ctx, command)
	if err != nil {
		t.Fatal(err)
	}
	settlement, err := service.RecordProductOperation(ctx, liquidity.RecordProductOperationRequest{
		Command: command, MutationID: domain.NewProductOperationID().String(), ReviewedStateHash: settlePreview.ReviewedStateHash,
	})
	if err != nil || len(receipt.ActivityIDs) != 1 || len(settlement.ActivityIDs) != 2 {
		t.Fatalf("settlement receipts: open=%+v settle=%+v err=%v", receipt, settlement, err)
	}

	rows, err := holding.NewService(app).ListAccountCashValues(ctx, record.Account.ID)
	if err != nil {
		t.Fatal(err)
	}
	expected := map[string]struct{ kind, purpose, change, balance string }{
		seed[0].ID.String():       {"cash_in", "", "150000", "150000"},
		receipt.ActivityIDs[0]:    {"buy", "acquisition", "-100000", "50000"},
		in:                        {"cash_in", "", "123.4567", "50123.4567"},
		out:                       {"cash_out", "", "-23.4567", "50100"},
		buy.Activity.ID.String():  {"buy", "", "-50", "50050"},
		sell:                      {"sell", "", "60", "50110"},
		settlement.ActivityIDs[0]: {"sell", "redemption", "100000", "150110"},
		settlement.ActivityIDs[1]: {"cash_in", "interest", "1000", "151110"},
	}
	ledger := history.NewService(app)
	for _, row := range rows {
		if row.ActivityID == nil {
			continue
		}
		id := *row.ActivityID
		want, ok := expected[id]
		if !ok || row.ActivityKind == nil || *row.ActivityKind != want.kind || row.Change == nil ||
			row.Change.Amount != want.change || row.Change.Currency != "USD" || row.Amount.Amount != want.balance || row.Amount.Currency != "USD" {
			t.Fatalf("unexpected cash observation: %+v for %s, want %+v", row, id, want)
		}
		activity, err := ledger.Activity(ctx, id)
		if err != nil {
			t.Fatal(err)
		}
		if want.purpose == "" {
			if row.ProductContext != nil || activity.ProductContext != nil {
				t.Fatalf("ordinary activity gained a product link: %s", id)
			}
		} else if row.ProductContext == nil || activity.ProductContext == nil ||
			*row.ProductContext != *activity.ProductContext || row.ProductContext.Purpose != want.purpose ||
			row.ProductContext.ProductKind != "term_deposit" || row.ProductContext.ProductID != receipt.ProductIDs[0] {
			t.Fatalf("cash observation product context=%+v, linked activity context=%+v, want %s",
				row.ProductContext, activity.ProductContext, want.purpose)
		}
		delete(expected, id)
	}
	if len(expected) != 0 {
		t.Fatalf("missing linked cash observations: %+v", expected)
	}
}

func TestLiquidityServiceRejectsInvalidCursor(t *testing.T) {
	app := apitest.NewService(t)
	ctx := context.Background()
	if err := household.NewService(app).CompleteOnboarding(ctx, household.CompleteOnboardingRequest{
		HouseholdName: "Funds", BaseCurrency: "USD", MemberNames: []string{"Owner"}, Timezone: "UTC",
	}); err != nil {
		t.Fatal(err)
	}
	bootstrap, err := household.NewService(app).Bootstrap(ctx)
	if err != nil {
		t.Fatal(err)
	}
	record, err := account.NewService(app).CreateAccount(ctx, account.CreateAccountRequest{
		Name: "Bank", AccountType: "bank_account", BalanceSheetRole: "asset", TrackingMode: "holdings",
		DefaultCurrency: "USD", IncludeInNetWorth: true, OwnerIDs: []string{bootstrap.Members[0].ID},
	})
	if err != nil {
		t.Fatal(err)
	}
	service := liquidity.NewService(app)
	_, err = service.ListOperations(ctx, liquidity.ListOperationsRequest{ProductID: record.Account.ID, Cursor: "not-a-cursor"})
	if err == nil {
		t.Fatal("invalid product id accepted")
	}
}
