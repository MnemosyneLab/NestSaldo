package mcpserver

import (
	"github.com/modelcontextprotocol/go-sdk/mcp"
	"testing"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
)

// Keep discovery and prose bounded for both public permission modes. Read-write
// includes review management. The explicit finite review spec adds 4,628 bytes
// per preview/create/update definition. Ledger enums and variant exclusions
// add about 3.7 KiB across preview_batch/correction. Product enums, conditional
// policy fields and local-time rules add about 5 KiB across three previews.
// Interest-mode dependencies add another ~4 KiB across two product previews.
// Value-based ledger time/charge dependencies bring the measured read-write
// total to 144107 bytes. Unrelated budgets stay bounded.
// Wealth report discovery tools (list_wealth_reports, get_wealth_report,
// compare_wealth_report_versions, generate_wealth_report) add ~3.5 KiB in
// read_only. Explicit compact object outputSchema on non-envelope tools,
// explicit string properties in preview_batch/correction, and pre-execution
// schemas for wealth/reconciliation/directory/market tools bring measured
// totals to ~67,650 (read_only) and ~147,481 (read_write).
const (
	maxToolDescriptionBytes = 1500
	maxInstructionsBytes    = 2400
)

var discoveryBudgetBytes = map[string]int{
	ReadOnly:  68500,
	ReadWrite: 148500,
}

func TestDiscoveryBudget(t *testing.T) {
	for _, mode := range []string{ReadOnly, ReadWrite} {
		t.Run(mode, func(t *testing.T) {
			t.Parallel()
			s, _, _ := fixture(t)
			if _, err := s.Enable(mode); err != nil {
				t.Fatal(err)
			}
			client := connect(t, s)
			listed, err := listAllTools(t.Context(), client)
			if err != nil {
				t.Fatal(err)
			}
			raw, err := jsoncodec.Marshal(listed.Tools)
			if err != nil {
				t.Fatal(err)
			}
			t.Logf("%s: tools=%d tools/list bytes=%d instructions=%d", mode, len(listed.Tools), len(raw), len(client.InitializeResult().Instructions))
			if len(raw) > discoveryBudgetBytes[mode] {
				t.Errorf("tools/list is %d bytes, budget %d", len(raw), discoveryBudgetBytes[mode])
			}
			if n := len(client.InitializeResult().Instructions); n > maxInstructionsBytes {
				t.Errorf("instructions are %d bytes, budget %d", n, maxInstructionsBytes)
			}
			// The measured increase belongs only to the three explicit rule
			// and ledger schemas. Unrelated discovery must still fit its previous ceiling.
			other := []*mcp.Tool{}
			for _, tool := range listed.Tools {
				switch tool.Name {
				case "preview_batch", "preview_correction", "preview_investment_review_rule", "create_investment_review_rule", "update_investment_review_rule":
					schema, err := jsoncodec.Marshal(tool.InputSchema)
					if err != nil || len(schema) > 6500 {
						t.Errorf("%s finite spec exceeds 6500 bytes (got %d)", tool.Name, len(schema))
					}
				default:
					other = append(other, tool)
				}
				if len(tool.Description) > maxToolDescriptionBytes {
					t.Errorf("%s description is %d bytes, budget %d", tool.Name, len(tool.Description), maxToolDescriptionBytes)
				}
			}
			remainder, err := jsoncodec.Marshal(other)
			oldBudget := map[string]int{ReadOnly: 68500, ReadWrite: 121500}[mode]
			if err != nil || len(remainder) > oldBudget {
				t.Errorf("unrelated discovery exceeded its existing budget: got %d > %d", len(remainder), oldBudget)
			}
		})
	}
}
