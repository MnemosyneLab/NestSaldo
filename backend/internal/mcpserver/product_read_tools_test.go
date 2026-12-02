package mcpserver

import (
	"strings"
	"testing"

	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/desktopapi/liquidity"
	"github.com/MnemosyneLab/NestworthUI/backend/v2/internal/domain"
)

func TestPagedStandaloneProductRequiresCanonicalIdentity(t *testing.T) {
	fx := newLedgerFixture(t)
	ids := []string{}
	for range 2 {
		r := guiProductPost(t, fx, liquidity.ProductCommandRequest{Kind: "record_existing", RecordExisting: &application.RecordExistingProductCommand{AccountID: fx.brokerage, Currency: "USD", Principal: "100", TotalCostBasis: "100", CurrentValue: "100", CashExcludesProduct: true, Terms: application.ProductTermsInput{Kind: "term_deposit", Name: "Synthetic product", StartOn: "2026-09-01", MaturityOn: productString("2026-12-01"), InterestMode: "none"}, Policy: productPolicy("2026-12-01")}})
		ids = append(ids, r.ProductIDs[0])
	}
	c := ledgerSession(t, fx)
	for _, id := range []string{"", " ", "not-a-uuid"} {
		args := map[string]any{"id": id}
		before := len(fx.service.reads.entries)
		call(t, c, "get_products", args, true)
		if len(fx.service.reads.entries) != before {
			t.Fatal("invalid single-get built a list capture")
		}
	}
	for _, input := range []string{strings.ToUpper(ids[0]), "  " + strings.ToUpper(ids[0]) + "  "} {
		cap := scaleCapture(t, c, "get_products", map[string]any{"id": input, "limit": 1})
		if _, ok := cap["sections"]; ok {
			t.Fatalf("standalone detail should have no paged sections: %+v", cap["sections"])
		}
		compact := scaleCapture(t, c, "get_products", map[string]any{"id": input, "view": "summary"})
		products := scaleSection(t, c, compact, "products")
		if len(products) != 1 || products[0].(map[string]any)["id"] != ids[0] {
			t.Fatal("single-get became list")
		}
		stored := fx.service.reads.entries[cap["captureId"].(string)]
		if stored.Query.(map[string]any)["id"] != ids[0] {
			t.Fatal("query identity not canonical")
		}
		summary := cap["summary"].(map[string]any)
		detail, ok := summary["detail"].(map[string]any)
		if !ok {
			t.Fatalf("detail missing: %+v", summary)
		}
		product, ok := detail["product"].(map[string]any)
		if !ok || product["id"] != ids[0] || product["kind"] != "term_deposit" {
			t.Fatalf("wrong standalone product: %+v", detail)
		}
		actions, ok := detail["permittedActions"].([]any)
		if !ok || len(actions) == 0 {
			t.Fatalf("standalone detail omitted product actions: %+v", detail)
		}
	}
	for _, args := range []map[string]any{
		{"id": nil}, {"view": "detail"}, {"id": ids[0], "includeClosed": true}, {"id": ids[0], "filter": map[string]any{}},
	} {
		call(t, c, "get_products", args, true)
	}
	empty := domain.ProductContractID("")
	if _, err := fx.service.pagedProducts(t.Context(), fx.service.contextGeneration, ProductReadInput{}, &empty); err == nil {
		t.Fatal("internal empty single-get became list")
	}
}
