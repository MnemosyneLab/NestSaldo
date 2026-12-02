package application

import (
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
	"testing"
	"time"
)

func TestProductPreviewAcceptsHighPrecisionHoldingValuations(t *testing.T) {
	t.Parallel()
	service, ctx := newProductTestService(t, time.Date(2026, 9, 20, 4, 0, 0, 0, time.UTC))
	account := seedHoldingsCash(t, service, ctx, "100")
	instrument, err := service.fixtureCreateInstrument(ctx, InstrumentInput{Name: "Precision holding", Type: "stock", QuoteCurrency: "USD", QuoteSource: "manual"})
	if err != nil {
		t.Fatal(err)
	}
	holding, err := service.fixtureCreateHolding(ctx, HoldingInput{AccountID: account.String(), InstrumentID: instrument.ID.String(), Quantity: "3", UnitCost: "1"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := service.AppendManualInstrumentQuote(ctx, instrument.ID, "305.26998901", "2026-09-20T04:00:00Z", false); err != nil {
		t.Fatal(err)
	}
	snapshot, err := service.repository.ReadPortfolioSnapshot(ctx, domain.AccountFilter{})
	if err != nil {
		t.Fatal(err)
	}
	before, after, err := service.productPreviewValues(snapshot, productPlan{beforeContracts: []domain.ProductContract{{HoldingID: holding.ID, Currency: "USD"}}})
	if err != nil {
		t.Fatal(err)
	}
	if before == nil || after == nil || before.CanonicalAmount() != "915.81" || after.CanonicalAmount() != "915.81" {
		t.Fatalf("preview valuations = %v, %v", before, after)
	}
}
