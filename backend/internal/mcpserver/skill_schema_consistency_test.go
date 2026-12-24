package mcpserver

import (
	"encoding/json"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/google/jsonschema-go/jsonschema"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// Independent routing: shipped examples must validate against their actual
// registered tool, not a duplicated/schema-inferred approximation. State/ID/
// permission/cursor validity is tested separately by real workflow regressions.
var skillSchemaExamples = map[string]map[string][]string{
	"accounts-and-instruments": {"get_account_valuations": {"account-summary", "account-holdings"}, "get_read_item": {"account-evidence"}, "create_account": {"create-brokerage"}, "create_instrument": {"create-fund"}, "update_institution": {"institution-icon"}, "update_account": {"account-clear-note"}},
	"positions-and-trades":     {"preview_batch": {"import-position", "buy", "sell"}, "commit_plan": {"commit"}},
	"cash-and-debt": {
		"preview_batch":      {"income", "expense", "fx-conversion", "debt-payment", "card-overpayment", "card-overpayment-return", "card-purchase", "card-refund"},
		"preview_correction": {"card-purchase-fix"},
	},
	"market-data": {"import_market_data": {"fund-nav", "fx-reference", "withdraw-quote"}, "set_fx_source": {"fx-source"}},
	"data-health": {"get_data_repair_job": {"repair-progress", "repair-evidence"}},
	"products": {
		"get_products": {"product-list", "product-detail"}, "get_upcoming_actions": {"upcoming-actions"}, "list_product_operations": {"product-history"},
	},
	"product-lifecycle": {
		"preview_product_operation": {"product-open", "product-existing", "product-interest", "product-settle", "product-undo"}, "commit_plan": {"product-commit"},
	},
	"product-terms":     {"preview_product_terms": {"product-terms"}, "commit_plan": {"product-terms-commit"}},
	"product-valuation": {"preview_product_valuation": {"product-valuation"}, "commit_plan": {"product-valuation-commit"}},
	"product-pages": {
		"get_products": {"scale-products"}, "get_read_item": {"scale-product-item"},
	},
	"reconciliation-and-corrections": {
		"list_reconciliation_sessions":        {"session-list"},
		"get_reconciliation_item":             {"session-item"},
		"preview_reconciliation":              {"balance-target", "card-overpayment-target", "cost-target", "session-linked-target", "two-account-correction"},
		"preview_batch":                       {"session-linked-income"},
		"preview_reconciliation_session":      {"session-start", "session-explicit-check", "session-partial-finish"},
		"preview_reconciliation_attestations": {"session-batch-attestation"},
		"commit_plan":                         {"session-commit"},
		"get_reconciliation_session_page":     {"session-items"},
	},
	"analysis": {
		"get_historical_overview":               {"historical-overview", "historical-overview-series", "historical-pending"},
		"analyze_period":                        {"analyze-period"},
		"list_activities":                       {"list-activities"},
		"preview_investment_review_rule":        {"review-rule-preview"},
		"list_investment_review_daily_evidence": {"review-daily-evidence"},
	},
	"wealth-reports": {
		"list_wealth_reports":            {"wealth-reports-list"},
		"get_wealth_report":              {"wealth-report-read", "wealth-report-preview"},
		"compare_wealth_report_versions": {"wealth-report-compare"},
		"generate_wealth_report":         {"wealth-report-generate", "wealth-report-generate-batch"},
	},
	"financial-context": {
		"get_financial_context": {"financial-context", "financial-context-named"}, "get_read_page": {"financial-context-positions-page", "financial-context-gaps-page", "financial-context-evidence-page"},
	},
	"financial-context-item": {"get_financial_context_item": {"financial-context-item"}, "get_read_page": {"financial-context-item-page"}},
	"financial-comparison": {
		"compare_financial_context": {"financial-comparison"}, "get_read_page": {"financial-comparison-positions-page", "financial-comparison-gaps-page", "financial-comparison-evidence-page"},
	},
	"financial-attribution": {"compare_financial_attribution": {"financial-attribution", "financial-attribution-account"}},
	"paging-and-batches":    {"get_read_page": {"scale-page"}},
	"directory-batches":     {"list_instruments": {"scale-instruments"}, "update_instruments_batch": {"scale-metadata"}},
	"market-read-pages": {
		"get_market_data": {"scale-market-current", "scale-market-coverage", "scale-market-history", "scale-market-records"}, "list_agent_market_data": {"scale-agent-retractions", "scale-agent-closures"}, "get_read_item": {"compare-import-item"}, "compare_market_data_import": {"compare-import-summary"},
	},
}

func TestSkillExamplesMatchRegisteredSchemas(t *testing.T) {
	s, _, _ := fixture(t)
	registry := s.toolRegistry(ReadWrite)
	placeholder := regexp.MustCompile(`\$\{([^}]+)\}`)
	values := map[string]string{
		"effectiveAt": "2026-09-28T12:00:00Z", "actualRFC3339Time": "2026-09-28T12:00:00Z",
		"leftDate": "2026-09-01", "rightDate": "2026-09-28", "actualSourceCivilDate": "2026-09-28",
		"section": "positions", "ref": "account-1", "cursor": "synthetic-cursor", "metadataVersion": strings.Repeat("0", 64), "fundCode": "000001", "userProvidedValue": "1250",
	}
	routed := map[string]bool{}
	for reference, tools := range skillSchemaExamples {
		for _, names := range tools {
			for _, name := range names {
				key := reference + "/" + name
				if _, exists := routed[key]; exists {
					t.Fatal("duplicate routing", key)
				}
				routed[key] = false
			}
		}
	}
	checked := 0
	for reference, requests := range skillRequests(t) {
		for name, raw := range requests {
			key := reference + "/" + name
			tool := ""
			for candidate, names := range skillSchemaExamples[reference] {
				for _, n := range names {
					if n == name {
						tool = candidate
					}
				}
			}
			if tool == "" {
				t.Errorf("unrouted example: %s", key)
				continue
			}
			routed[key] = true
			t.Run(key, func(t *testing.T) {
				text := placeholder.ReplaceAllStringFunc(string(raw), func(p string) string {
					k := placeholder.FindStringSubmatch(p)[1]
					if v, ok := values[k]; ok {
						return v
					}
					return "00000000-0000-4000-8000-000000000001"
				})
				var input map[string]any
				if err := jsoncodec.Unmarshal([]byte(text), &input); err != nil {
					t.Fatal(err)
				}
				definition, err := registry.Definition(tool)
				if err != nil {
					t.Fatal(err)
				}
				encoded, _ := jsoncodec.Marshal(definition.InputSchema)
				var schema jsonschema.Schema
				if err := jsoncodec.Unmarshal(encoded, &schema); err != nil {
					t.Fatal(err)
				}
				resolved, err := schema.Resolve(nil)
				if err != nil {
					t.Fatal(err)
				}
				if err := resolved.Validate(&input); err != nil {
					t.Fatalf("%s schema rejects request fixture: %v", tool, err)
				}
			})
			checked++
		}
	}
	for key, seen := range routed {
		if !seen {
			t.Errorf("mapped example disappeared: %s", key)
		}
	}
	if checked == 0 {
		t.Fatal("no tool examples were validated")
	}
	t.Logf("registered-schema validation: %d tool examples", checked)
}

func TestSkillSharedReadPageDefaultsAndShape(t *testing.T) {
	s, _, _ := fixture(t)
	if _, err := s.Enable(ReadWrite); err != nil {
		t.Fatal(err)
	}
	client := connect(t, s)
	marketDefinition, err := s.toolRegistry(ReadWrite).Definition("compare_market_data_import")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(marketDefinition.Description, "Comparison pages default to 25 rows, maximum 100") || !strings.Contains(marketDefinition.Description, "get_read_page({cursor,limit?})") {
		t.Error("market comparison discovery differs from its schema/runtime default and continuation")
	}
	definition, err := s.toolRegistry(ReadWrite).Definition("compare_financial_attribution")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(definition.Description, "get_read_page({cursor,limit?})") || strings.Contains(definition.Description, "get_financial_comparison_page") {
		t.Error("financial attribution discovery must direct continuation through get_read_page")
	}
	if readRetainedCaptureLimit != 8<<20 || readDrillEntryLimit != 32768 || readTTL != 5*time.Minute || contextTTL != readTTL || readCaptureLimit != 4<<20 || contextPackageLimit != readCaptureLimit || readCacheLimit != 16<<20 || contextCacheLimit != readCacheLimit || readCacheCount != 8 || contextCacheCount != readCacheCount || readBuildConcurrency != 2 || readBuildTimeout != 10*time.Second || contextWireLimit != 65536 {
		t.Fatal("runtime budgets changed; review skill contract table")
	}
	rows, err := readRows(make([]string, 151))
	if err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct {
		kind  string
		count int
	}{{"synthetic_contract", 25}, {"market_import_comparison", 25}} {
		captured, err := s.reads.store(s.contextGeneration, readCapture{Kind: c.kind, Query: map[string]any{"view": "full"}, Summary: map[string]any{"source": "synthetic"}, Sections: map[string][]json.RawMessage{"rows": rows}}, 1)
		if err != nil {
			t.Fatal(err)
		}
		page := call(t, client, "get_read_page", ReadPageInput{Cursor: *captured.Sections["rows"].Page.NextCursor}, false)["data"].(map[string]any)
		if len(page["items"].([]any)) != c.count || page["section"] != "rows" || page["captureId"] != captured.CaptureID {
			t.Fatalf("%s default/identity differs: %v", c.kind, page)
		}
		for _, field := range []string{"summary", "sections", "query"} {
			if _, ok := page[field]; ok {
				t.Fatal("continuation repeats initial field", field)
			}
		}
	}
	params := &mcp.ListToolsParams{}
	total, pages := 0, 0
	for {
		page, err := client.ListTools(t.Context(), params)
		if err != nil {
			t.Fatal(err)
		}
		pages++
		total += len(page.Tools)
		if len(page.Tools) > discoveryPageSize || (page.NextCursor != "" && len(page.Tools) != discoveryPageSize) {
			t.Fatal("discovery differs from skill page size", len(page.Tools))
		}
		if page.NextCursor == "" {
			break
		}
		params.Cursor = page.NextCursor
	}
	if total != len(s.toolRegistry(ReadWrite).Definitions()) || pages < 2 {
		t.Fatal("incomplete tool discovery", total, pages)
	}
}

func TestSkillOptionalBooleanFiltersRejectNull(t *testing.T) {
	s, _, _ := fixture(t)
	registry := s.toolRegistry(ReadOnly)
	for _, tc := range []struct{ tool, field string }{
		{"list_agent_market_data", "active"},
	} {
		t.Run(tc.tool+"/"+tc.field, func(t *testing.T) {
			definition, err := registry.Definition(tc.tool)
			if err != nil {
				t.Fatal(err)
			}
			encoded, err := jsoncodec.Marshal(definition.InputSchema)
			if err != nil {
				t.Fatal(err)
			}
			var schema jsonschema.Schema
			if err := jsoncodec.Unmarshal(encoded, &schema); err != nil {
				t.Fatal(err)
			}
			resolved, err := schema.Resolve(nil)
			if err != nil {
				t.Fatal(err)
			}
			for _, value := range []any{true, false, nil} {
				input := map[string]any{"filter": map[string]any{tc.field: value}}
				err := resolved.Validate(&input)
				if (err == nil) != (value != nil) {
					t.Errorf("%v validation: %v", value, err)
				}
			}
			input := map[string]any{"filter": map[string]any{}}
			if err := resolved.Validate(&input); err != nil {
				t.Fatalf("omitted boolean: %v", err)
			}
		})
	}
}

func TestSkillCoversAllRegisteredToolsAndLinks(t *testing.T) {
	s, _, _ := fixture(t)
	skillDir := filepath.Join("..", "..", "..", "skills", "nestsaldo")
	connRaw, err := os.ReadFile(filepath.Join(skillDir, "references", "connection.md"))
	if err != nil {
		t.Fatal(err)
	}
	connText := string(connRaw)
	for _, def := range s.toolRegistry(ReadWrite).Definitions() {
		if !strings.Contains(connText, "`"+def.Name+"`") {
			t.Errorf("registered tool %q is missing from skills/nestsaldo/references/connection.md", def.Name)
		}
	}

	docs := []string{filepath.Join(skillDir, "SKILL.md")}
	refs, err := filepath.Glob(filepath.Join(skillDir, "references", "*.md"))
	if err != nil {
		t.Fatal(err)
	}
	docs = append(docs, refs...)

	headingSlugs := map[string]map[string]bool{}
	headingRe := regexp.MustCompile(`(?m)^#{1,6}\s+(.+?)\s*$`)
	slugKeep := regexp.MustCompile(`[^a-z0-9\-\s]`)
	slugify := func(heading string) string {
		s := strings.ToLower(strings.TrimSpace(heading))
		s = strings.ReplaceAll(s, "`", "")
		s = slugKeep.ReplaceAllString(s, "")
		s = strings.ReplaceAll(s, " ", "-")
		return s
	}
	for _, doc := range docs {
		raw, err := os.ReadFile(doc)
		if err != nil {
			t.Fatal(err)
		}
		text := string(raw)
		if strings.Contains(text, "internal/agentguidance/recipes.json") {
			t.Errorf("%s contains stale internal/agentguidance/recipes.json comment", doc)
		}
		abs, err := filepath.Abs(doc)
		if err != nil {
			t.Fatal(err)
		}
		slugs := map[string]bool{}
		for _, m := range headingRe.FindAllStringSubmatch(text, -1) {
			slugs[slugify(m[1])] = true
		}
		headingSlugs[abs] = slugs
	}

	linkRe := regexp.MustCompile(`\[[^\]]+\]\(([^)]+)\)`)
	for _, doc := range docs {
		raw, err := os.ReadFile(doc)
		if err != nil {
			t.Fatal(err)
		}
		baseDir := filepath.Dir(doc)
		for _, m := range linkRe.FindAllStringSubmatch(string(raw), -1) {
			target := strings.TrimSpace(m[1])
			if strings.HasPrefix(target, "http://") || strings.HasPrefix(target, "https://") || strings.HasPrefix(target, "mailto:") {
				continue
			}
			relPath, anchor, hasAnchor := strings.Cut(target, "#")
			var targetPath string
			if relPath == "" {
				targetPath = doc
			} else {
				targetPath = filepath.Join(baseDir, filepath.FromSlash(relPath))
			}
			absTarget, err := filepath.Abs(targetPath)
			if err != nil {
				t.Fatal(err)
			}
			if _, err := os.Stat(absTarget); err != nil {
				t.Errorf("%s links to missing file %q (%v)", doc, target, err)
				continue
			}
			if hasAnchor && anchor != "" {
				slugs, ok := headingSlugs[absTarget]
				if !ok || !slugs[anchor] {
					t.Errorf("%s links to missing anchor #%s in %s", doc, anchor, relPath)
				}
			}
		}
	}
}
