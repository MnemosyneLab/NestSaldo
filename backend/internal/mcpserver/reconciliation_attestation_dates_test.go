package mcpserver

import (
	"os"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apitest"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/testfixture"
	"github.com/google/uuid"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func reviewedBankBalances(t *testing.T, c *mcp.ClientSession, fx ledgerFixture) application.ReconciliationAttestationBatch {
	t.Helper()
	started := sessionAction(t, c, map[string]any{"action": "start", "accountIds": []string{fx.checking, fx.savings}})
	id := started["id"].(string)
	session, err := fx.app.GetReconciliationSession(t.Context(), id)
	if err != nil {
		t.Fatal(err)
	}
	items := make([]application.ReconciliationAttestationItem, 0, len(session.Accounts))
	for _, account := range session.Accounts {
		items = append(items, application.ReconciliationAttestationItem{
			AccountID: account.AccountID, ItemID: "balance", FinancialRevision: account.FinancialRevision,
		})
	}
	if len(items) != 2 {
		t.Fatalf("expected two reviewed bank balances: %+v", session.Accounts)
	}
	return application.ReconciliationAttestationBatch{SessionID: id, ExpectedRevision: session.Revision, Items: items}
}

func verifyReconciliationDateBatchRefused(t *testing.T, c *mcp.ClientSession, batch application.ReconciliationAttestationBatch) {
	t.Helper()
	preview := attestationPreview(t, c, batch)
	if preview["ready"] != false || preview["planId"] != nil {
		t.Fatalf("future date returned a plan: %+v", preview)
	}
	rows := preview["items"].([]any)
	if len(rows) != len(batch.Items) {
		t.Fatalf("missing per-item diagnostics: %+v", rows)
	}
	for _, row := range rows {
		problem := row.(map[string]any)["error"].(map[string]any)
		if problem["field"] != "asOfDate" || problem["code"] != "validation" ||
			!strings.Contains(problem["message"].(string), "ledger date") {
			t.Fatalf("wrong date diagnostic: %+v", problem)
		}
	}
}

func TestReconciliationMCPDateOnlyRejectsTomorrowOnBothRoutes(t *testing.T) {
	fx := newLedgerFixture(t)
	c := ledgerSession(t, fx)
	batch := reviewedBankBalances(t, c, fx)
	id := batch.SessionID
	before := sessionHeader(t, c, id)
	activities := ledgerActivityCount(t, fx.app)
	batch.AsOfDate = "2026-09-30"
	verifyReconciliationDateBatchRefused(t, c, batch)

	item := batch.Items[0]
	source := map[string]any{"asOfDate": batch.AsOfDate}
	check := map[string]any{
		"action": "check", "sessionId": id, "expectedRevision": batch.ExpectedRevision,
		"accountId": item.AccountID, "itemId": item.ItemID, "financialRevision": item.FinancialRevision,
		"source": source, "outcome": "confirmed",
	}
	if code := ledgerErrorCode(t, c, "preview_reconciliation_session", check); code != "validation" {
		t.Fatalf("wrong single-check date error: %s", code)
	}
	if after := sessionHeader(t, c, id); !reflect.DeepEqual(before, after) {
		t.Fatalf("rejected date changed the session: %+v", after)
	}

	batch.AsOfDate = "2026-09-28"
	plan := attestationPreview(t, c, batch)
	if plan["ready"] != true {
		t.Fatalf("historical date-only batch refused: %+v", plan)
	}
	receipt := reconciliationCommit(t, c, uuid.NewString(), plan["planId"].(string))
	for _, row := range receipt["attestations"].([]any) {
		got := row.(map[string]any)
		if got["asOfDate"] != batch.AsOfDate || got["attemptCount"] != float64(1) {
			t.Fatalf("historical evidence was not preserved: %+v", got)
		}
	}

	check["expectedRevision"] = receipt["revision"]
	source["asOfDate"] = "2026-09-29"
	today := sessionAction(t, c, check)
	if counts := today["counts"].(map[string]any); counts["confirmed"] != float64(2) || counts["pending"] != float64(2) {
		t.Fatalf("date-only confirmation changed scope: %+v", counts)
	}
	point := call(t, c, "get_reconciliation_item", map[string]any{"sessionId": id, "accountId": item.AccountID, "itemId": item.ItemID}, false)["data"].(map[string]any)
	got := point["item"].(map[string]any)["source"].(map[string]any)
	if got["asOfDate"] != source["asOfDate"] || got["reference"] != "" || got["asOfTime"] != nil ||
		point["attemptCount"] != float64(2) || ledgerActivityCount(t, fx.app) != activities {
		t.Fatalf("same-day date-only evidence or activity changed: %+v", point)
	}
}

func TestReconciliationMCPRevalidatesDateAtLedgerMidnightAndRecoversReceipt(t *testing.T) {
	// UTC remains on September 29 on both sides of the ledger's midnight.
	beforeMidnight := time.Date(2026, 9, 29, 14, 59, 59, 0, time.UTC)
	afterMidnight := beforeMidnight.Add(time.Second)
	clock := func() time.Time { return beforeMidnight }
	fx := newLedgerFixtureInZone(t, apitest.NewService(t), clock, "Asia/Tokyo")
	c := ledgerSession(t, fx)
	batch := reviewedBankBalances(t, c, fx)
	before := sessionHeader(t, c, batch.SessionID)
	batch.AsOfDate = "2026-09-30"
	verifyReconciliationDateBatchRefused(t, c, batch)
	testfixture.SetClock(fx.app, func() time.Time { return afterMidnight })
	plan := attestationPreview(t, c, batch)
	if plan["ready"] != true {
		t.Fatalf("ledger-local same-day batch refused: %+v", plan)
	}
	planID := plan["planId"].(string)

	testfixture.SetClock(fx.app, clock)
	input := map[string]any{"planId": planID}
	if code := ledgerErrorCode(t, c, "commit_plan", map[string]any{"input": input}); code != "validation" {
		t.Fatalf("future date after clock rollback: %s", code)
	}
	if after := sessionHeader(t, c, batch.SessionID); !reflect.DeepEqual(before, after) {
		t.Fatalf("stale date commit changed the session: %+v", after)
	}

	testfixture.SetClock(fx.app, func() time.Time { return afterMidnight })
	valid := attestationPreview(t, c, batch)
	id := valid["planId"].(string)
	op := uuid.NewString()
	receipt := reconciliationCommit(t, c, op, id)
	testfixture.SetClock(fx.app, clock)
	if replay := reconciliationCommit(t, c, op, id); !reflect.DeepEqual(receipt, replay) {
		t.Fatalf("exact operation replay changed: %+v", replay)
	}
	// The durable ledger receipt can still recover the same operation when
	// the MCP receipt is missing and its old preview date is now in the future.
	path, err := fx.service.operationPath(op)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if replay := reconciliationCommit(t, c, op, id); !reflect.DeepEqual(receipt, replay) {
		t.Fatalf("ledger receipt replay changed: %+v", replay)
	}
	read := sessionHeader(t, c, batch.SessionID)
	if read["revision"] != receipt["revision"] || !reflect.DeepEqual(read["counts"], receipt["counts"]) {
		t.Fatalf("receipt recovery rewrote the session: %+v", read)
	}
}
