package mcpserver

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/application"
	"github.com/google/uuid"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

const attestPreviewTool = "preview_reconciliation_attestations"

func attestationPreview(t *testing.T, c *mcp.ClientSession, batch application.ReconciliationAttestationBatch) map[string]any {
	t.Helper()
	return call(t, c, attestPreviewTool, batch, false)["data"].(map[string]any)
}

func TestReconciliationAttestationBatchAtomicRevisionAndReadback(t *testing.T) {
	fx := newLedgerFixture(t)
	c := ledgerSession(t, fx)
	funding := reconciliationPreview(t, c, map[string]any{"accountId": fx.brokerage, "targetBalance": "32.125", "currency": "USD"})
	reconciliationCommit(t, c, uuid.NewString(), funding["planId"].(string))
	started := sessionAction(t, c, map[string]any{"action": "start", "accountIds": []string{fx.checking, fx.brokerage}})
	id := started["id"].(string)
	readBatch := func() application.ReconciliationAttestationBatch {
		session, err := fx.app.GetReconciliationSession(t.Context(), id)
		if err != nil {
			t.Fatal(err)
		}
		bank := application.ReconciliationAttestationItem{AccountID: fx.checking, ItemID: "balance", ReferenceValue: "0.0000"}
		broker := application.ReconciliationAttestationItem{AccountID: fx.brokerage, ItemID: "cash:USD", ReferenceValue: "32.1250"}
		for _, account := range session.Accounts {
			if account.AccountID == bank.AccountID {
				bank.FinancialRevision = account.FinancialRevision
				for _, point := range account.Items {
					if point.ID == bank.ItemID {
						bank.ReferenceValue = point.Value
					}
				}
			} else if account.AccountID == broker.AccountID {
				broker.FinancialRevision = account.FinancialRevision
			}
		}
		return application.ReconciliationAttestationBatch{SessionID: id, ExpectedRevision: session.Revision, AsOfDate: "2026-09-29",
			Items: []application.ReconciliationAttestationItem{bank, broker}}
	}
	assertCounts := func(confirmed, pending int) {
		t.Helper()
		header := sessionHeader(t, c, id)
		counts := header["counts"].(map[string]any)
		if counts["confirmed"] != float64(confirmed) || counts["pending"] != float64(pending) {
			t.Fatalf("readback counts: %v", counts)
		}
	}
	assertItemError := func(batch application.ReconciliationAttestationBatch, index int, field, code string) {
		t.Helper()
		got := attestationPreview(t, c, batch)
		if got["ready"] != false || got["planId"] != nil {
			t.Fatalf("invalid batch became committable: %v", got)
		}
		row := got["items"].([]any)[index].(map[string]any)
		err := row["error"].(map[string]any)
		if err["field"] != field || err["code"] != code {
			t.Fatalf("wrong per-item error: %v", row)
		}
	}
	commit := func(plan map[string]any, op string) map[string]any {
		t.Helper()
		return reconciliationCommit(t, c, op, plan["planId"].(string))
	}
	staleCommit := func(plan map[string]any) {
		t.Helper()
		if plan["ready"] != true {
			t.Fatalf("expected a committable preview: %v", plan)
		}
		code := ledgerErrorCode(t, c, "commit_plan", map[string]any{"input": map[string]any{"planId": plan["planId"]}})
		if code != "conflict" {
			t.Fatalf("stale commit code = %s", code)
		}
		assertCounts(0, 4)
	}

	batch := readBatch()
	batch.Items[1].ReferenceValue = "32.1250000000000001"
	assertItemError(batch, 1, "referenceValue", "validation")
	batch = readBatch()
	batch.Items[1].FinancialRevision++
	assertItemError(batch, 1, "financialRevision", "conflict")
	batch = readBatch()
	batch.Items = append(batch.Items, batch.Items[0])
	assertItemError(batch, 0, "itemId", "validation")
	assertCounts(0, 4)

	staleSession := attestationPreview(t, c, readBatch())
	paused := sessionAction(t, c, map[string]any{"action": "pause", "sessionId": id, "expectedRevision": started["revision"]})
	staleCommit(staleSession)
	sessionAction(t, c, map[string]any{"action": "resume", "sessionId": id, "expectedRevision": paused["revision"]})
	batch = readBatch()
	batch.ExpectedRevision--
	if code := ledgerErrorCode(t, c, attestPreviewTool, batch); code != "conflict" {
		t.Fatalf("stale preview session code = %s", code)
	}
	staleFinancial := attestationPreview(t, c, readBatch())
	change := reconciliationPreview(t, c, map[string]any{"accountId": fx.checking, "targetBalance": "11.125", "currency": "USD"})
	reconciliationCommit(t, c, uuid.NewString(), change["planId"].(string))
	staleCommit(staleFinancial)

	before := ledgerActivityCount(t, fx.app)
	batch = readBatch()
	good := attestationPreview(t, c, batch)
	assertCounts(0, 4)
	op := uuid.NewString()
	first := commit(good, op)
	if first["revision"] != float64(batch.ExpectedRevision+1) || first["accounts"] != nil ||
		!reflect.DeepEqual(good["items"], first["attestations"]) || len(first["attestations"].([]any)) != 2 {
		t.Fatalf("compact receipt: %v", first)
	}
	for _, row := range first["attestations"].([]any) {
		check := row.(map[string]any)
		if check["outcome"] != "confirmed" || check["asOfDate"] != batch.AsOfDate || check["attemptCount"] != float64(1) {
			t.Fatalf("bad audit row: %v", check)
		}
	}
	assertCounts(2, 2)
	if err := os.Remove(filepath.Join(fx.service.dir, "plans", good["planId"].(string)+".json")); err != nil {
		t.Fatal(err)
	}
	for _, retry := range []string{op, uuid.NewString()} {
		if replay := commit(good, retry); !reflect.DeepEqual(first, replay) {
			t.Fatalf("recovery lost selection: %v", replay)
		}
	}
	// Same scope ID is valid on two different accounts, and neither was
	// confirmed by the preceding balance/cash batch.
	batch = readBatch()
	for i := range batch.Items {
		batch.Items[i].ItemID = "scope"
		batch.Items[i].ReferenceValue = ""
	}
	commit(attestationPreview(t, c, batch), uuid.NewString())
	assertCounts(4, 0)
	if got := ledgerActivityCount(t, fx.app); got != before {
		t.Fatalf("attestations changed activity count %d -> %d", before, got)
	}

	change = reconciliationPreview(t, c, map[string]any{"accountId": fx.checking, "targetBalance": "12.125", "currency": "USD"})
	reconciliationCommit(t, c, uuid.NewString(), change["planId"].(string))
	assertCounts(3, 1)
	batch = readBatch()
	batch.Items = batch.Items[:1]
	rechecked := commit(attestationPreview(t, c, batch), uuid.NewString())
	if row := rechecked["attestations"].([]any)[0].(map[string]any); row["attemptCount"] != float64(2) || row["value"] != "12.125" {
		t.Fatalf("recheck lost prior attempt or captured the wrong value: %v", row)
	}
}

func TestReconciliationAttestationBatchPayloadBounds(t *testing.T) {
	fx := newLedgerFixture(t)
	c := ledgerSession(t, fx)
	started := sessionAction(t, c, map[string]any{"action": "start", "accountIds": []string{fx.checking}})
	makeBatch := func(items []application.ReconciliationAttestationItem) application.ReconciliationAttestationBatch {
		return application.ReconciliationAttestationBatch{SessionID: started["id"].(string), ExpectedRevision: int64(started["revision"].(float64)),
			AsOfDate: "2026-09-29", Items: items}
	}
	oversize := make([]application.ReconciliationAttestationItem, application.MaxReconciliationAttestations+1)
	for i := range oversize {
		oversize[i] = application.ReconciliationAttestationItem{AccountID: fx.checking, ItemID: "balance"}
	}
	for _, items := range [][]application.ReconciliationAttestationItem{
		{}, oversize, {{AccountID: fx.checking, ItemID: strings.Repeat("x", 129)}},
		{{AccountID: fx.checking, ItemID: "balance", ReferenceValue: strings.Repeat("1", 37)}},
	} {
		if code := ledgerErrorCode(t, c, attestPreviewTool, makeBatch(items)); code != "validation" {
			t.Fatalf("expected validation for out-of-bound input, got %s", code)
		}
	}
}
