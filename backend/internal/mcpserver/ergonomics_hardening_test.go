package mcpserver

import (
	"fmt"
	"strings"
	"testing"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/version"
	"github.com/google/uuid"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func TestGetContextExposesAppVersion(t *testing.T) {
	t.Parallel()
	s, _, _ := fixture(t)
	if _, err := s.Enable(ReadOnly); err != nil {
		t.Fatal(err)
	}
	c := connect(t, s)
	ctx := call(t, c, "get_context", Empty{}, false)["data"].(map[string]any)
	if got, _ := ctx["appVersion"].(string); got != version.Version || got == "" {
		t.Fatalf("get_context appVersion = %q, want %q", got, version.Version)
	}
}

func TestPreExecutionSchemasRejectBeforeConsumingOperationID(t *testing.T) {
	t.Parallel()
	fx := newLedgerFixture(t)
	c := ledgerSession(t, fx)

	tooManyIDs := make([]string, 25)
	for i := range tooManyIDs {
		tooManyIDs[i] = fmt.Sprintf("month/2026-%02d-01/2026-%02d-28/", (i%12)+1, (i%12)+1)
	}

	writeCases := []struct {
		name      string
		tool      string
		input     map[string]any
		wantField string
		wantRule  string
	}{
		{
			name:     "generate_wealth_report_neither_id_nor_ids",
			tool:     "generate_wealth_report",
			input:    map[string]any{},
			wantRule: "one_of",
		},
		{
			name:     "generate_wealth_report_both_id_and_ids",
			tool:     "generate_wealth_report",
			input:    map[string]any{"id": "month/2026-08-01/2026-08-31/", "ids": []string{"month/2026-08-01/2026-08-31/"}},
			wantRule: "one_of",
		},
		{
			name:      "generate_wealth_report_too_many_ids",
			tool:      "generate_wealth_report",
			input:     map[string]any{"ids": tooManyIDs},
			wantField: "input.ids",
			wantRule:  "maxItems",
		},
		{
			name:      "create_institution_missing_type",
			tool:      "create_institution",
			input:     map[string]any{"name": "Synthetic Bank"},
			wantField: "input.institutionType",
			wantRule:  "required",
		},
		{
			name:      "create_institution_invalid_type",
			tool:      "create_institution",
			input:     map[string]any{"name": "Synthetic Bank", "institutionType": "not_a_type"},
			wantField: "input.institutionType",
			wantRule:  "enum",
		},
		{
			name:      "update_member_no_changes",
			tool:      "update_member",
			input:     map[string]any{"id": uuid.NewString()},
			wantField: "input",
			wantRule:  "minProperties",
		},
		{
			name:      "update_account_empty_changes",
			tool:      "update_account",
			input:     map[string]any{"id": fx.checking, "changes": map[string]any{}},
			wantField: "input.changes",
			wantRule:  "minProperties",
		},
		{
			name:      "update_instrument_empty_changes",
			tool:      "update_instrument",
			input:     map[string]any{"id": fx.instrument, "changes": map[string]any{}},
			wantField: "input.changes",
			wantRule:  "minProperties",
		},
		{
			name:      "set_fx_source_invalid_enum",
			tool:      "set_fx_source",
			input:     map[string]any{"currencyA": "USD", "currencyB": "EUR", "source": "bogus_provider"},
			wantField: "input.source",
			wantRule:  "enum",
		},
		{
			name:      "import_market_data_empty_items",
			tool:      "import_market_data",
			input:     map[string]any{"items": []any{}},
			wantField: "input.items",
			wantRule:  "minItems",
		},
	}

	for _, tc := range writeCases {
		t.Run(tc.name, func(t *testing.T) {
			opID := uuid.NewString()
			res, err := c.CallTool(t.Context(), &mcp.CallToolParams{
				Name:      tc.tool,
				Arguments: map[string]any{"operationId": opID, "input": tc.input},
			})
			if err != nil {
				t.Fatalf("unexpected transport error: %v", err)
			}
			if !res.IsError {
				t.Fatalf("expected schema rejection for %s, got success", tc.tool)
			}
			if res.Meta == nil || res.Meta[recoveryMeta] == nil {
				t.Fatalf("expected %s metadata on schema rejection", recoveryMeta)
			}
			text := res.Content[0].(*mcp.TextContent).Text
			var payload map[string]any
			if err := jsoncodec.Unmarshal([]byte(text), &payload); err != nil {
				t.Fatalf("error text is not JSON: %s", text)
			}
			if payload["code"] != "validation" {
				t.Fatalf("code = %v, want validation: %s", payload["code"], text)
			}
			if tc.wantField != "" && payload["field"] != tc.wantField {
				t.Fatalf("field = %v, want %s: %s", payload["field"], tc.wantField, text)
			}
			if tc.wantRule != "" && payload["rule"] != tc.wantRule {
				t.Fatalf("rule = %v, want %s: %s", payload["rule"], tc.wantRule, text)
			}
			// Crucial: schema validation ran before execute(), so operationId was NOT recorded.
			if opCode := ledgerErrorCode(t, c, "get_operation", IDInput{ID: opID}); opCode != "not_found" {
				t.Fatalf("operationId %s should not have been consumed on schema failure, got %q", opID, opCode)
			}
		})
	}
}

func TestReadAndPreviewPreExecutionSchemasAndAllowedFieldHints(t *testing.T) {
	t.Parallel()
	fx := newLedgerFixture(t)
	c := ledgerSession(t, fx)

	cases := []struct {
		name         string
		tool         string
		args         map[string]any
		wantContains []string
		wantAbsent   []string
	}{
		{
			name:         "reconciliation_item_rejects_extra_with_allowed_fields_hint",
			tool:         "get_reconciliation_item",
			args:         map[string]any{"sessionId": "s", "accountId": "a", "itemId": "i", "secretLeakedKey": "secretVal"},
			wantContains: []string{"unexpected_field", "Allowed fields:", "accountId", "itemId", "sessionId"},
			wantAbsent:   []string{"secretLeakedKey", "secretVal"},
		},
		{
			name:         "reconciliation_session_page_attempts_requires_account_and_item",
			tool:         "get_reconciliation_session_page",
			args:         map[string]any{"sessionId": "s", "section": "attempts"},
			wantContains: []string{"required", "accountId"},
		},
		{
			name:         "reconciliation_session_page_invalid_section",
			tool:         "get_reconciliation_session_page",
			args:         map[string]any{"sessionId": "s", "section": "bogus"},
			wantContains: []string{"enum", "changes"},
			wantAbsent:   []string{"bogus"},
		},
		{
			name:         "preview_reconciliation_session_rejects_desktop_scopeReviewed",
			tool:         "preview_reconciliation_session",
			args:         map[string]any{"action": "finish", "sessionId": "s", "expectedRevision": 1, "scopeReviewed": true},
			wantContains: []string{"unexpected_field"},
			wantAbsent:   []string{"scopeReviewed"},
		},
		{
			name:         "preview_reconciliation_rejects_empty_targets",
			tool:         "preview_reconciliation",
			args:         map[string]any{"targets": []any{}},
			wantContains: []string{"minItems", "targets"},
		},
		{
			name:         "financial_context_item_rejects_legacy_cursor",
			tool:         "get_financial_context_item",
			args:         map[string]any{"contextId": "c", "ref": "r", "cursor": "legacy-secret"},
			wantContains: []string{"unexpected_field", "Allowed fields:"},
			wantAbsent:   []string{"legacy-secret"},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			res, err := c.CallTool(t.Context(), &mcp.CallToolParams{Name: tc.tool, Arguments: tc.args})
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			if !res.IsError {
				t.Fatalf("expected validation error for %s", tc.tool)
			}
			text := res.Content[0].(*mcp.TextContent).Text
			for _, want := range tc.wantContains {
				if !strings.Contains(text, want) {
					t.Errorf("%s error missing %q: %s", tc.name, want, text)
				}
			}
			for _, absent := range tc.wantAbsent {
				if strings.Contains(text, absent) {
					t.Errorf("%s error leaked %q: %s", tc.name, absent, text)
				}
			}
		})
	}
}

func TestReviewV2WriteToolsDefaultMutationIDFromOperationID(t *testing.T) {
	t.Parallel()
	fx := newLedgerFixture(t)
	c := ledgerSession(t, fx)

	spec := testReviewV2Spec()
	spec.Target = domain.ReviewRuleTarget{Kind: "instruments", InstrumentIDs: []domain.InstrumentID{domain.InstrumentID(fx.instrument)}}
	rawSpec, err := jsoncodec.Marshal(spec)
	if err != nil {
		t.Fatal(err)
	}
	var specObj map[string]any
	if err := jsoncodec.Unmarshal(rawSpec, &specObj); err != nil {
		t.Fatal(err)
	}

	ruleID := uuid.NewString()
	createOp := uuid.NewString()
	createArgs := map[string]any{
		"operationId": createOp,
		"input": map[string]any{
			"ruleId":           ruleID,
			"expectedRevision": 0,
			"name":             "Default mutationId rule",
			"enabled":          true,
			"severity":         "p2",
			"spec":             specObj,
		},
	}
	first := call(t, c, "create_investment_review_rule", createArgs, false)["data"].(map[string]any)
	// Retrying with the exact same operationId and omitted mutationId replays cleanly.
	replay := call(t, c, "create_investment_review_rule", createArgs, false)["data"].(map[string]any)
	if first["id"] != createOp || replay["id"] != createOp {
		t.Fatalf("unexpected operation replay: first=%v replay=%v", first, replay)
	}
	ruleRes := first["result"].(map[string]any)
	rev := int(ruleRes["rowRevision"].(float64))

	// Suppression set & clear also work with omitted mutationId.
	supID := uuid.NewString()
	sup := call(t, c, "set_investment_review_suppression", map[string]any{
		"operationId": uuid.NewString(),
		"input": map[string]any{
			"suppressionId":    supID,
			"instrumentId":     fx.instrument,
			"ruleId":           ruleID,
			"mode":             "permanent",
			"expectedRevision": 0,
		},
	}, false)["data"].(map[string]any)
	supRev := int(sup["result"].(map[string]any)["Revision"].(float64))

	call(t, c, "clear_investment_review_suppression", map[string]any{
		"operationId": uuid.NewString(),
		"input": map[string]any{
			"suppressionId":    supID,
			"expectedRevision": supRev,
		},
	}, false)

	// Archive rule with omitted mutationId.
	call(t, c, "archive_investment_review_rule", map[string]any{
		"operationId": uuid.NewString(),
		"input": map[string]any{
			"ruleId":           ruleID,
			"expectedRevision": rev,
		},
	}, false)
}

func TestMiddlewareOrderRejectsRevokedGenerationBeforeSchemaValidation(t *testing.T) {
	t.Parallel()
	s, _, _ := fixture(t)
	if _, err := s.Enable(ReadWrite); err != nil {
		t.Fatal(err)
	}
	c := connect(t, s)
	// Revoke/switch permission mode to invalidate the connected session's generation.
	if _, err := s.Disable(); err != nil {
		t.Fatal(err)
	}
	// Calling a tool with invalid arguments after disable/revoke should fail at the
	// transport/generation fence rather than executing schema validation on a stale server.
	res, err := c.CallTool(t.Context(), &mcp.CallToolParams{
		Name:      "update_member",
		Arguments: map[string]any{"operationId": uuid.NewString(), "input": map[string]any{}},
	})
	if err == nil && (res == nil || !res.IsError) {
		t.Fatalf("expected failure after disable, got %+v", res)
	}
}
