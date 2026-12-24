package mcpserver

import (
	"context"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/domain"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture"
	"github.com/google/uuid"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func wealthReportMCPFixture(t *testing.T) (*Service, *application.Service, *atomic.Int32, domain.AccountID) {
	t.Helper()
	db, err := sqlite.Open(filepath.Join(t.TempDir(), "wealth-reports.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	now := time.Date(2026, 7, 27, 12, 0, 0, 0, time.UTC)
	app := application.NewService(sqlite.NewRepository(db))
	testfixture.SetClock(app, func() time.Time { return now })
	ctx := t.Context()
	if err := app.CompleteOnboarding(ctx, application.OnboardingInput{
		HouseholdName: "Reports Home", BaseCurrency: "CNY", MemberNames: []string{"Alice"},
		Timezone: "UTC", HistoryStartDate: "2026-07-27",
	}); err != nil {
		t.Fatal(err)
	}
	boot, err := app.Bootstrap(ctx)
	if err != nil {
		t.Fatal(err)
	}
	bank, err := app.CreateAccount(ctx, application.AccountInput{
		Name: "Main Bank", AccountType: "bank_account",
		BalanceSheetRole: "asset", TrackingMode: "balance", DefaultCurrency: "CNY",
		IncludeInNetWorth: true, OwnerIDs: []domain.MemberID{boot.Members[0].ID}, InitialAmount: "1000",
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := app.CreateAccount(ctx, application.AccountInput{
		Name: "USD Savings", AccountType: "bank_account",
		BalanceSheetRole: "asset", TrackingMode: "balance", DefaultCurrency: "USD",
		IncludeInNetWorth: true, OwnerIDs: []domain.MemberID{boot.Members[0].ID}, InitialAmount: "100",
	}); err != nil {
		t.Fatal(err)
	}
	now = time.Date(2026, 8, 10, 12, 0, 0, 0, time.UTC)
	changes := &atomic.Int32{}
	svc := New(app, t.TempDir(), func() { changes.Add(1) }, sqlite.NewConfigurationRepository(db))
	t.Cleanup(svc.Close)
	return svc, app, changes, bank.Account.ID
}

func TestWealthReportsMCPReadOnlyPreviewAndCapabilities(t *testing.T) {
	t.Parallel()
	s, _, _, _ := wealthReportMCPFixture(t)
	if _, err := s.Enable(ReadOnly); err != nil {
		t.Fatal(err)
	}
	c := connect(t, s)

	ctxData := call(t, c, "get_context", Empty{}, false)["data"].(map[string]any)
	rawCaps := ctxData["capabilities"].([]any)
	caps := make([]string, 0, len(rawCaps))
	for _, item := range rawCaps {
		caps = append(caps, item.(string))
	}
	if !slices.Contains(caps, "wealth_reports_read") || slices.Contains(caps, "wealth_reports_write") {
		t.Fatalf("read_only capabilities = %v", caps)
	}

	// Write tool must not exist in read_only mode.
	_, err := c.CallTool(context.Background(), &mcp.CallToolParams{
		Name: "generate_wealth_report", Arguments: map[string]any{"operationId": uuid.NewString(), "input": map[string]any{"id": "week/2026-07-27/2026-08-02/monday"}},
	})
	if err == nil || !strings.Contains(err.Error(), "unknown tool") {
		t.Fatalf("expected unknown tool in read_only mode, got %v", err)
	}

	call(t, c, "list_wealth_reports", map[string]any{"year": "2x26"}, true)

	// list_wealth_reports with kind=month and status=preview returns the in-progress August month.
	list := call(t, c, "list_wealth_reports", map[string]any{"kind": "month", "year": "2026", "status": "preview", "limit": 5}, false)["data"].(map[string]any)
	summary := list["summary"].(map[string]any)
	if summary["baseCurrency"] != "CNY" || int(summary["matchedCount"].(float64)) != 1 {
		t.Fatalf("unexpected list summary: %+v", summary)
	}
	rows := list["sections"].(map[string]any)["rows"].(map[string]any)["items"].([]any)
	previewID := rows[0].(map[string]any)["period"].(map[string]any)["id"].(string)

	// In-progress preview works in read_only mode without saving a version.
	preview := call(t, c, "get_wealth_report", map[string]any{
		"id": previewID, "preview": true, "sections": []string{"currencies", "trend", "sources"}, "limit": 10,
	}, false)["data"].(map[string]any)
	pSummary := preview["summary"].(map[string]any)
	if int(pSummary["version"].(float64)) != 0 || pSummary["scope"] != "household" {
		t.Fatalf("unexpected preview summary: %+v", pSummary)
	}
	// Original-currency USD view works for preview as well.
	usdPreview := call(t, c, "get_wealth_report", map[string]any{
		"id": previewID, "preview": true, "currency": "USD", "sections": []string{"trend"}, "limit": 5,
	}, false)["data"].(map[string]any)
	if usdPreview["summary"].(map[string]any)["scope"] != "USD" {
		t.Fatalf("expected USD scope, got %+v", usdPreview["summary"])
	}
}

func TestWealthReportsMCPGenerateReadCompareAndBatch(t *testing.T) {
	t.Parallel()
	s, app, changes, bankID := wealthReportMCPFixture(t)
	if _, err := s.Enable(ReadWrite); err != nil {
		t.Fatal(err)
	}
	c := connect(t, s)

	const week1 = "week/2026-07-27/2026-08-02/monday"
	const week2 = "week/2026-08-03/2026-08-09/monday"
	const july = "month/2026-07-01/2026-07-31/"

	// Single generation creates V1 and notifies the UI.
	op1 := uuid.NewString()
	gen1 := call(t, c, "generate_wealth_report", map[string]any{
		"operationId": op1, "input": map[string]any{"id": week1},
	}, false)["data"].(map[string]any)["result"].(map[string]any)
	if int(gen1["createdCount"].(float64)) != 1 || changes.Load() != 1 {
		t.Fatalf("unexpected first generate receipt: %+v changes=%d", gen1, changes.Load())
	}

	// Idempotent replay with same operationId returns the stored receipt.
	replay := call(t, c, "generate_wealth_report", map[string]any{
		"operationId": op1, "input": map[string]any{"id": week1},
	}, false)["data"].(map[string]any)["result"].(map[string]any)
	if int(replay["createdCount"].(float64)) != 1 || changes.Load() != 1 {
		t.Fatalf("idempotent replay changed receipt: %+v", replay)
	}

	// New operationId on unchanged ledger keeps V1 (unchangedCount == 1).
	genUnchanged := call(t, c, "generate_wealth_report", map[string]any{
		"operationId": uuid.NewString(), "input": map[string]any{"id": week1},
	}, false)["data"].(map[string]any)["result"].(map[string]any)
	if int(genUnchanged["unchangedCount"].(float64)) != 1 {
		t.Fatalf("expected unchangedCount=1, got %+v", genUnchanged)
	}

	// Backdate CNY 50 income into week1 so week1 becomes stale.
	boot, err := app.Bootstrap(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	income, err := domain.ParseMoney("50", "CNY")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := app.RecordChange(t.Context(), domain.MoneyAddedInput{
		HouseholdID: boot.Household.ID, AccountID: bankID, Amount: income,
		Reason: domain.ReasonIncome, EffectiveAt: time.Date(2026, 7, 30, 10, 0, 0, 0, time.UTC),
	}); err != nil {
		t.Fatal(err)
	}

	// list_wealth_reports with status=stale finds week1.
	staleList := call(t, c, "list_wealth_reports", map[string]any{"status": "stale"}, false)["data"].(map[string]any)
	if int(staleList["summary"].(map[string]any)["matchedCount"].(float64)) != 1 {
		t.Fatalf("expected 1 stale report, got %+v", staleList["summary"])
	}

	// Batch generation refreshes week1 (V1 -> V2) and creates week2 and july (V1).
	beforeBatch := changes.Load()
	batch := call(t, c, "generate_wealth_report", map[string]any{
		"operationId": uuid.NewString(), "input": map[string]any{"ids": []string{week1, week2, july}},
	}, false)["data"].(map[string]any)["result"].(map[string]any)
	if changes.Load() != beforeBatch+1 {
		t.Fatalf("batch sent %d notifications, want one", changes.Load()-beforeBatch)
	}
	if int(batch["updatedCount"].(float64)) != 1 || int(batch["createdCount"].(float64)) != 2 {
		t.Fatalf("unexpected batch receipt: %+v", batch)
	}

	// Read saved week1 V2 in native CNY scope with multiple sections and verify bounded paging.
	detail := call(t, c, "get_wealth_report", map[string]any{
		"id": week1, "currency": "CNY",
		"sections": []string{"currencies", "trend", "drivers", "activityAccounts", "allocations"},
		"limit":    2,
	}, false)["data"].(map[string]any)
	dSummary := detail["summary"].(map[string]any)
	if int(dSummary["version"].(float64)) != 2 || dSummary["scope"] != "CNY" {
		t.Fatalf("unexpected detail summary: %+v", dSummary)
	}
	trendSection := detail["sections"].(map[string]any)["trend"].(map[string]any)
	pageInfo := trendSection["page"].(map[string]any)
	if cursor, ok := pageInfo["nextCursor"].(string); !ok || cursor == "" {
		t.Fatalf("expected paged trend cursor with limit=2, got %+v", trendSection)
	} else {
		page2 := call(t, c, "get_read_page", map[string]any{"cursor": cursor, "limit": 5}, false)["data"].(map[string]any)
		if len(page2["items"].([]any)) == 0 {
			t.Fatalf("expected next page of trend points, got %+v", page2)
		}
	}

	// Compare week1 V1 -> V2 across household and original currencies.
	cmp := call(t, c, "compare_wealth_report_versions", map[string]any{
		"id": week1, "fromVersion": 1, "toVersion": 2, "currency": "CNY",
	}, false)["data"].(map[string]any)
	cSummary := cmp["summary"].(map[string]any)
	if int(cSummary["fromVersion"].(float64)) != 1 || int(cSummary["toVersion"].(float64)) != 2 {
		t.Fatalf("unexpected comparison summary: %+v", cSummary)
	}
	currencies := cmp["sections"].(map[string]any)["currencies"].(map[string]any)["items"].([]any)
	if len(currencies) != 1 || currencies[0].(map[string]any)["currency"] != "CNY" {
		t.Fatalf("unexpected comparison currencies: %+v", currencies)
	}
	closingDelta := currencies[0].(map[string]any)["closing"].(map[string]any)["delta"]
	if closingDelta != "50" {
		t.Fatalf("expected CNY closing delta 50 between V1 and V2, got %v", closingDelta)
	}

	// Missing currency returns not_found error.
	call(t, c, "get_wealth_report", map[string]any{"id": week1, "currency": "EUR"}, true)
}
