package mcpserver

import (
	"testing"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/liquidity"
)

func TestPagedManagedProductKindsRemainDistinct(t *testing.T) {
	fx := newLedgerFixture(t)
	for _, kind := range []string{"term_deposit", "locked_product"} {
		terms := application.ProductTermsInput{Kind: kind, Name: kind, StartOn: "2026-09-01", InterestMode: "none"}
		policy := application.ProductPolicyInput{AccessKind: "unknown", EarlyKind: "unknown"}
		if kind == "term_deposit" {
			terms.MaturityOn = productString("2026-12-01")
			policy = productPolicy("2026-12-01")
		}
		guiProductPost(t, fx, liquidity.ProductCommandRequest{Kind: "record_existing", RecordExisting: &application.RecordExistingProductCommand{AccountID: fx.brokerage, Currency: "USD", Principal: "100", TotalCostBasis: "100", CurrentValue: "100", CashExcludesProduct: true, Terms: terms, Policy: policy}})
	}
	c := ledgerSession(t, fx)
	cap := scaleCapture(t, c, "get_products", map[string]any{"limit": 1})
	seen := map[string]bool{}
	for _, r := range scaleSection(t, c, cap, "products") {
		row := r.(map[string]any)
		seen[row["kind"].(string)] = true
	}
	if !seen["term_deposit"] || !seen["locked_product"] {
		t.Fatal(seen)
	}
}
