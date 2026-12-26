package mcpserver

import (
	"context"
	"net/url"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture"
	"github.com/google/uuid"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func TestMCPPromptsDiscoveryAndModeGating(t *testing.T) {
	t.Parallel()

	t.Run("read_only", func(t *testing.T) {
		t.Parallel()
		s, _, _ := initializedFixture(t)
		if _, err := s.Enable(ReadOnly); err != nil {
			t.Fatal(err)
		}
		c := connect(t, s)

		listed, err := c.ListPrompts(context.Background(), &mcp.ListPromptsParams{})
		if err != nil {
			t.Fatalf("ListPrompts: %v", err)
		}
		names := make([]string, 0, len(listed.Prompts))
		for _, p := range listed.Prompts {
			names = append(names, p.Name)
		}
		for _, want := range []string{"net_worth_briefing", "monthly_close_review", "data_health_triage", "investment_return_review"} {
			if !slices.Contains(names, want) {
				t.Fatalf("read_only missing prompt %q; got %v", want, names)
			}
		}
		if slices.Contains(names, "reconcile_balances") {
			t.Fatalf("read_only should not expose reconcile_balances prompt; got %v", names)
		}

		res, err := c.GetPrompt(context.Background(), &mcp.GetPromptParams{
			Name:      "monthly_close_review",
			Arguments: map[string]string{"period": "2026-11"},
		})
		if err != nil {
			t.Fatalf("GetPrompt monthly_close_review: %v", err)
		}
		if len(res.Messages) != 1 {
			t.Fatalf("expected 1 prompt message, got %d", len(res.Messages))
		}
		text := res.Messages[0].Content.(*mcp.TextContent).Text
		if !strings.Contains(text, "2026-11") || !strings.Contains(text, "read_only") {
			t.Fatalf("unexpected read_only monthly_close_review text: %s", text)
		}

		if _, err := c.GetPrompt(context.Background(), &mcp.GetPromptParams{
			Name:      "net_worth_briefing",
			Arguments: map[string]string{"asOfDate": "2026/11/01"},
		}); err == nil {
			t.Fatal("expected validation error for malformed asOfDate")
		}
		if _, err := c.GetPrompt(context.Background(), &mcp.GetPromptParams{
			Name:      "net_worth_briefing",
			Arguments: map[string]string{"currency": "US1"},
		}); err == nil {
			t.Fatal("expected validation error for malformed currency")
		}
		if _, err := c.GetPrompt(context.Background(), &mcp.GetPromptParams{
			Name: "reconcile_balances",
		}); err == nil {
			t.Fatal("read_only should reject reconcile_balances prompt")
		}
	})

	t.Run("read_write", func(t *testing.T) {
		t.Parallel()
		s, _, _ := initializedFixture(t)
		if _, err := s.Enable(ReadWrite); err != nil {
			t.Fatal(err)
		}
		c := connect(t, s)

		listed, err := c.ListPrompts(context.Background(), &mcp.ListPromptsParams{})
		if err != nil {
			t.Fatalf("ListPrompts: %v", err)
		}
		names := make([]string, 0, len(listed.Prompts))
		for _, p := range listed.Prompts {
			names = append(names, p.Name)
		}
		if !slices.Contains(names, "reconcile_balances") {
			t.Fatalf("read_write missing reconcile_balances prompt; got %v", names)
		}

		res, err := c.GetPrompt(context.Background(), &mcp.GetPromptParams{
			Name:      "reconcile_balances",
			Arguments: map[string]string{"asOfDate": "2026-12-01"},
		})
		if err != nil {
			t.Fatalf("GetPrompt reconcile_balances: %v", err)
		}
		text := res.Messages[0].Content.(*mcp.TextContent).Text
		if !strings.Contains(text, "2026-12-01") || !strings.Contains(text, "commit_plan") {
			t.Fatalf("unexpected reconcile_balances prompt text: %s", text)
		}

		if _, err := c.GetPrompt(context.Background(), &mcp.GetPromptParams{
			Name:      "reconcile_balances",
			Arguments: map[string]string{"accountId": "not-a-uuid"},
		}); err == nil {
			t.Fatal("expected validation error for invalid accountId")
		}
	})
}

func TestMCPResourcesAndTemplates(t *testing.T) {
	t.Parallel()
	s, app, _ := initializedFixture(t)
	members, err := app.ListMembers(context.Background(), false)
	if err != nil || len(members) == 0 {
		t.Fatalf("ListMembers: %v", err)
	}
	created, err := app.CreateAccount(context.Background(), application.AccountInput{
		Name:              "Checking Resource Account",
		AccountType:       "bank_account",
		BalanceSheetRole:  "asset",
		TrackingMode:      "balance",
		DefaultCurrency:   "USD",
		InitialAmount:     "100",
		IncludeInNetWorth: true,
		Ownership:         []domain.OwnershipShare{{MemberID: members[0].ID, ShareBPS: domain.TotalOwnershipBPS}},
	})
	if err != nil {
		t.Fatalf("CreateAccount: %v", err)
	}

	if _, err := s.Enable(ReadOnly); err != nil {
		t.Fatal(err)
	}
	c := connect(t, s)

	listed, err := c.ListResources(context.Background(), &mcp.ListResourcesParams{})
	if err != nil {
		t.Fatalf("ListResources: %v", err)
	}
	uris := make([]string, 0, len(listed.Resources))
	for _, r := range listed.Resources {
		uris = append(uris, r.URI)
	}
	for _, want := range []string{
		resourceURIContext,
		resourceURICatalog,
		resourceURIOverviewCurrent,
		resourceURIDataHealth,
		resourceURIWealthReportsIdx,
	} {
		if !slices.Contains(uris, want) {
			t.Fatalf("ListResources missing %q; got %v", want, uris)
		}
	}

	templates, err := c.ListResourceTemplates(context.Background(), &mcp.ListResourceTemplatesParams{})
	if err != nil {
		t.Fatalf("ListResourceTemplates: %v", err)
	}
	templateURIs := make([]string, 0, len(templates.ResourceTemplates))
	for _, tmpl := range templates.ResourceTemplates {
		templateURIs = append(templateURIs, tmpl.URITemplate)
	}
	for _, want := range []string{resourceTemplateWealthRep, resourceTemplateAccount} {
		if !slices.Contains(templateURIs, want) {
			t.Fatalf("ListResourceTemplates missing %q; got %v", want, templateURIs)
		}
	}

	readJSON := func(uri string) map[string]any {
		t.Helper()
		res, err := c.ReadResource(context.Background(), &mcp.ReadResourceParams{URI: uri})
		if err != nil {
			t.Fatalf("ReadResource(%s): %v", uri, err)
		}
		if len(res.Contents) != 1 || res.Contents[0].MIMEType != resourceJSONMIME {
			t.Fatalf("unexpected resource contents for %s: %+v", uri, res.Contents)
		}
		cfg, _ := s.Connection()
		if cfg.Token != "" && strings.Contains(res.Contents[0].Text, cfg.Token) {
			t.Fatalf("resource %s leaked auth token", uri)
		}
		var out map[string]any
		if err := jsoncodec.Unmarshal([]byte(res.Contents[0].Text), &out); err != nil {
			t.Fatalf("unmarshal resource %s: %v", uri, err)
		}
		return out
	}

	ctxObj := readJSON(resourceURIContext)
	if ctxObj["mode"] != ReadOnly || ctxObj["appVersion"] == "" {
		t.Fatalf("unexpected context resource: %+v", ctxObj)
	}
	catObj := readJSON(resourceURICatalog)
	if _, ok := catObj["accountTypes"]; !ok {
		t.Fatalf("unexpected catalog resource keys: %+v", catObj)
	}
	ovObj := readJSON(resourceURIOverviewCurrent)
	if ovObj["currency"] != "USD" || ovObj["totalsScope"] != "household_default" {
		t.Fatalf("unexpected overview resource: %+v", ovObj)
	}
	healthObj := readJSON(resourceURIDataHealth)
	if healthObj["detailTool"] != "scan_data_health" {
		t.Fatalf("unexpected data health resource: %+v", healthObj)
	}
	reportsObj := readJSON(resourceURIWealthReportsIdx)
	if reportsObj["detailTool"] != "list_wealth_reports" {
		t.Fatalf("unexpected wealth reports index resource: %+v", reportsObj)
	}

	acctURI := "nestsaldo://accounts/" + created.Account.ID.String()
	acctObj := readJSON(acctURI)
	acctMeta := acctObj["account"].(map[string]any)
	if acctMeta["name"] != "Checking Resource Account" {
		t.Fatalf("unexpected account resource: %+v", acctObj)
	}

	for _, missingURI := range []string{
		"nestsaldo://accounts/" + uuid.NewString(),
		"nestsaldo://accounts/not-a-uuid",
		"nestsaldo://wealth-reports/nonexistent-period",
		"nestsaldo://wealth-reports/bad/slash",
		"nestsaldo://wealth-reports/month/2026-01-01/2026-01-31/extra",
		"nestsaldo://wealth-reports/../context",
	} {
		if _, err := c.ReadResource(context.Background(), &mcp.ReadResourceParams{URI: missingURI}); err == nil {
			t.Fatalf("expected error reading missing resource %s", missingURI)
		}
	}
}

func TestMCPWealthReportResourceEndToEnd(t *testing.T) {
	t.Parallel()
	s, app, _, _ := wealthReportMCPFixture(t)
	if _, err := s.Enable(ReadWrite); err != nil {
		t.Fatal(err)
	}
	c := connect(t, s)

	const julyID = "month/2026-07-01/2026-07-31/"
	const week1ID = "week/2026-07-27/2026-08-02/monday"
	const ungeneratedWeekID = "week/2026-08-03/2026-08-09/monday"

	// Generate real closed reports for both a trailing-slash month ID and a 4-segment week ID.
	mutate(t, c, "generate_wealth_report", map[string]any{"ids": []string{julyID, week1ID}})

	readJSON := func(uri string) map[string]any {
		t.Helper()
		res, err := c.ReadResource(context.Background(), &mcp.ReadResourceParams{URI: uri})
		if err != nil {
			t.Fatalf("ReadResource(%s): %v", uri, err)
		}
		if len(res.Contents) != 1 || res.Contents[0].MIMEType != resourceJSONMIME {
			t.Fatalf("unexpected resource contents for %s: %+v", uri, res.Contents)
		}
		var out map[string]any
		if err := jsoncodec.Unmarshal([]byte(res.Contents[0].Text), &out); err != nil {
			t.Fatalf("unmarshal resource %s: %v", uri, err)
		}
		return out
	}

	// Obtain period IDs and resource URIs from the wealth-reports index resource.
	index := readJSON(resourceURIWealthReportsIdx)
	rawPeriods, ok := index["periods"].([]any)
	if !ok || len(rawPeriods) == 0 {
		t.Fatalf("expected non-empty periods in index, got %+v", index)
	}

	foundByID := map[string]string{}
	for _, entry := range rawPeriods {
		row := entry.(map[string]any)
		period := row["period"].(map[string]any)
		id := period["id"].(string)
		uri, _ := row["resourceUri"].(string)
		if _, linked := row["resourceUri"]; linked != (id == julyID || id == week1ID) {
			t.Errorf("only saved periods should have a resource: %s linked=%v", id, linked)
		}
		foundByID[id] = uri
	}

	for _, wantID := range []string{julyID, week1ID} {
		indexURI, ok := foundByID[wantID]
		if !ok || indexURI == "" {
			t.Fatalf("wealth-reports index missing %q (got keys %v)", wantID, foundByID)
		}
		if indexURI != "nestsaldo://wealth-reports/"+wantID {
			t.Fatalf("unexpected resourceUri for %q: %q", wantID, indexURI)
		}

		// Both direct raw ID URI (from index) and percent-encoded ID URI must resolve.
		for _, candidateURI := range []string{
			indexURI,
			"nestsaldo://wealth-reports/" + url.PathEscape(wantID),
		} {
			report := readJSON(candidateURI)
			period := report["period"].(map[string]any)
			if period["id"] != wantID {
				t.Fatalf("%s returned period.id=%v, want %q", candidateURI, period["id"], wantID)
			}
			if gotVersion := int(report["version"].(float64)); gotVersion != 1 {
				t.Fatalf("%s returned version=%d, want 1", candidateURI, gotVersion)
			}
			hh := report["household"].(map[string]any)
			if hh["currency"] != "CNY" {
				t.Fatalf("%s returned household.currency=%v, want CNY", candidateURI, hh["currency"])
			}
			for _, field := range []string{"opening", "closing", "change"} {
				bal, ok := hh[field].(map[string]any)
				if !ok || bal["netWorth"] == nil {
					t.Fatalf("%s missing household.%s.netWorth: %+v", candidateURI, field, hh)
				}
			}
		}
	}

	// The archive remains intact when the ledger clock crosses back into July.
	testfixture.SetClock(app, func() time.Time { return time.Date(2026, 7, 31, 23, 59, 59, 0, time.UTC) })
	if _, err := c.ReadResource(t.Context(), &mcp.ReadResourceParams{URI: foundByID[julyID]}); err == nil {
		t.Error("saved URI returned the future close of a reopened month")
	}
	for _, entry := range readJSON(resourceURIWealthReportsIdx)["periods"].([]any) {
		if _, linked := entry.(map[string]any)["resourceUri"]; linked {
			t.Error("reopened periods cannot be linked to closed reports")
		}
	}
	testfixture.SetClock(app, func() time.Time { return time.Date(2026, 8, 10, 12, 0, 0, 0, time.UTC) })
	if restored := readJSON(foundByID[julyID]); restored["version"] != float64(1) {
		t.Fatalf("reclosed period lost its archive: %+v", restored)
	}
	// Ungenerated valid period IDs and malformed IDs must still fail cleanly.
	for _, badURI := range []string{
		"nestsaldo://wealth-reports/" + ungeneratedWeekID,
		"nestsaldo://wealth-reports/" + url.PathEscape(ungeneratedWeekID),
		"nestsaldo://wealth-reports/month/2025-01-01/2025-01-31/",
		"nestsaldo://wealth-reports/week/2026-07-27/2026-08-02/tuesday",
		"nestsaldo://wealth-reports/month/not-a-date/2026-07-31/",
		"nestsaldo://wealth-reports/bad/slash",
	} {
		if _, err := c.ReadResource(context.Background(), &mcp.ReadResourceParams{URI: badURI}); err == nil {
			t.Fatalf("expected error reading %s", badURI)
		}
	}
}

func TestMCPAccountResourceMultiAccountAndArchived(t *testing.T) {
	t.Parallel()
	s, app, _ := initializedFixture(t)
	ctx := context.Background()
	members, err := app.ListMembers(ctx, false)
	if err != nil || len(members) == 0 {
		t.Fatalf("ListMembers: %v", err)
	}
	owner := []domain.OwnershipShare{{MemberID: members[0].ID, ShareBPS: domain.TotalOwnershipBPS}}

	acctA, err := app.CreateAccount(ctx, application.AccountInput{
		Name: "Alpha Checking", AccountType: "bank_account", BalanceSheetRole: "asset",
		TrackingMode: "balance", DefaultCurrency: "USD", InitialAmount: "100",
		IncludeInNetWorth: true, Ownership: owner,
	})
	if err != nil {
		t.Fatalf("CreateAccount A: %v", err)
	}
	acctB, err := app.CreateAccount(ctx, application.AccountInput{
		Name: "Beta Vault", AccountType: "bank_account", BalanceSheetRole: "asset",
		TrackingMode: "balance", DefaultCurrency: "USD", InitialAmount: "250",
		IncludeInNetWorth: true, Ownership: owner,
	})
	if err != nil {
		t.Fatalf("CreateAccount B: %v", err)
	}
	acctArchived, err := app.CreateAccount(ctx, application.AccountInput{
		Name: "Gamma Archived", AccountType: "bank_account", BalanceSheetRole: "asset",
		TrackingMode: "balance", DefaultCurrency: "USD", InitialAmount: "50",
		IncludeInNetWorth: true, Ownership: owner,
	})
	if err != nil {
		t.Fatalf("CreateAccount Archived: %v", err)
	}
	if err := app.ArchiveAccount(ctx, acctArchived.Account.ID, true); err != nil {
		t.Fatalf("ArchiveAccount: %v", err)
	}

	if _, err := s.Enable(ReadOnly); err != nil {
		t.Fatal(err)
	}
	c := connect(t, s)

	assertSingleAccount := func(target domain.AccountRecord, archived bool, wantAmount string, others ...domain.AccountRecord) {
		t.Helper()
		uri := "nestsaldo://accounts/" + target.Account.ID.String()
		res, err := c.ReadResource(ctx, &mcp.ReadResourceParams{URI: uri})
		if err != nil {
			t.Fatalf("ReadResource(%s): %v", uri, err)
		}
		if len(res.Contents) != 1 || res.Contents[0].MIMEType != resourceJSONMIME {
			t.Fatalf("unexpected resource contents: %+v", res.Contents)
		}
		raw := res.Contents[0].Text
		for _, other := range others {
			if strings.Contains(raw, other.Account.ID.String()) || strings.Contains(raw, other.Account.Name) {
				t.Fatalf("resource %s leaked other account %s (%s): %s", uri, other.Account.Name, other.Account.ID, raw)
			}
		}
		var out map[string]any
		if err := jsoncodec.Unmarshal([]byte(raw), &out); err != nil {
			t.Fatalf("unmarshal %s: %v", uri, err)
		}
		acct := out["account"].(map[string]any)
		if acct["id"] != target.Account.ID.String() || acct["name"] != target.Account.Name {
			t.Fatalf("unexpected account metadata: %+v", acct)
		}
		if archived {
			if out["archived"] != true || acct["archivedAt"] == nil {
				t.Fatalf("expected archived account payload for %s: %+v", target.Account.Name, out)
			}
			if out["baseValue"] != nil || out["displayValue"] != nil {
				t.Fatalf("archived account should not report active valuation: %+v", out)
			}
			latestValue, ok := out["latestValue"].(map[string]any)
			if !ok {
				t.Fatalf("archived account missing latestValue: %+v", out)
			}
			amount, ok := latestValue["amount"].(map[string]any)
			if !ok || amount["amount"] != wantAmount || amount["currency"] != "USD" {
				t.Fatalf("unexpected archived latestValue for %s: %+v", target.Account.Name, latestValue)
			}
			return
		}
		if out["complete"] != true {
			t.Fatalf("expected complete valuation for %s: %+v", target.Account.Name, out)
		}
		baseValue := out["baseValue"].(map[string]any)
		if baseValue["amount"] != wantAmount || baseValue["currency"] != "USD" {
			t.Fatalf("unexpected baseValue for %s: %+v", target.Account.Name, baseValue)
		}
	}

	assertSingleAccount(acctA, false, "100", acctB, acctArchived)
	assertSingleAccount(acctB, false, "250", acctA, acctArchived)
	assertSingleAccount(acctArchived, true, "50", acctA, acctB)

	if _, err := c.ReadResource(ctx, &mcp.ReadResourceParams{URI: "nestsaldo://accounts/" + uuid.NewString()}); err == nil {
		t.Fatal("expected error for nonexistent account UUID")
	}
	if _, err := c.ReadResource(ctx, &mcp.ReadResourceParams{URI: "nestsaldo://accounts/not-a-uuid"}); err == nil {
		t.Fatal("expected error for malformed account UUID")
	}
}
