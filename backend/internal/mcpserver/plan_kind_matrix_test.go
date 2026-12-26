package mcpserver

import (
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"testing"
	"time"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/infrastructure/sqlite"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/settings"

	"github.com/google/uuid"
)

// commit_plan derives the family from the stored plan. The receipt keeps the
// historical per-kind tool name, so hashes, replay rules and host review
// bindings written before the unified tool stay valid.
func TestCommitPlanRoutesByStoredPlanKind(t *testing.T) {
	fx := newLedgerFixture(t)
	c := ledgerSession(t, fx)
	values := map[string]string{"accountId": fx.checking, "effectiveAt": "2026-09-29T12:00:00Z"}
	income := skillExample(t, "cash-and-debt", "income", values)["commands"].([]any)[0].(map[string]any)
	ledger := ledgerPreview(t, c, income)["planId"].(string)
	plans := map[string]string{
		"commit_batch":          ledger,
		"commit_reconciliation": call(t, c, "preview_reconciliation", skillExample(t, "reconciliation-and-corrections", "balance-target", values), false)["data"].(map[string]any)["planId"].(string),
	}
	// Plans are version-bound, so committing one makes the others stale; the
	// route is checked per plan without committing it.
	for want, planID := range plans {
		route, err := fx.service.resolveCommitPlanRoute(t.Context(), uuid.NewString(), planID)
		if err != nil || route.receiptTool != want || !route.recoverable {
			t.Fatalf("%s plan routed to %+v, %v", want, route, err)
		}
	}
	before := ledgerActivityCount(t, fx.app)
	operationID := uuid.NewString()
	args := map[string]any{"operationId": operationID, "input": map[string]any{"planId": ledger}}
	receipt := call(t, c, "commit_plan", args, false)["data"].(map[string]any)
	if receipt["tool"] != "commit_batch" || ledgerActivityCount(t, fx.app) == before {
		t.Fatalf("matching commit receipt = %v", receipt)
	}
	if retry := call(t, c, "commit_plan", args, false)["data"].(map[string]any); retry["id"] != receipt["id"] || retry["tool"] != "commit_batch" {
		t.Fatalf("retry did not replay the receipt: %v", retry)
	}
	// The other previews are now stale and must not write.
	for _, kind := range []string{"commit_reconciliation"} {
		if code := ledgerErrorCode(t, c, "commit_plan", map[string]any{"operationId": uuid.NewString(), "input": map[string]any{"planId": plans[kind]}}); code != "stale_preview" {
			t.Fatalf("%s plan code = %q", kind, code)
		}
	}
}

func TestCommitPlanRejectsUnusablePlanReferences(t *testing.T) {
	fx := newLedgerFixture(t)
	c := ledgerSession(t, fx)
	if code := ledgerErrorCode(t, c, "commit_plan", map[string]any{"operationId": uuid.NewString(), "input": map[string]any{"planId": "not-a-uuid"}}); code != "validation" {
		t.Fatalf("invalid plan id code = %q", code)
	}
	if code := ledgerErrorCode(t, c, "commit_plan", map[string]any{"operationId": uuid.NewString(), "input": map[string]any{"planId": uuid.NewString()}}); code != "operation_outcome_unknown" {
		t.Fatalf("missing plan code = %q", code)
	}
	unknown := uuid.NewString()
	var err error
	if err = fx.service.writePrivate(filepath.Join(fx.service.dir, "plans", unknown+".json"), map[string]any{"id": unknown, "type": "forged_kind"}); err != nil {
		t.Fatal(err)
	}
	if code := ledgerErrorCode(t, c, "commit_plan", map[string]any{"operationId": uuid.NewString(), "input": map[string]any{"planId": unknown}}); code != "validation" {
		t.Fatalf("unknown plan kind code = %q", code)
	}
}

// A used plan whose file was pruned must still replay its original receipt
// for the same operationId.
func TestCommitPlanReplaysReceiptAfterPlanFileIsPruned(t *testing.T) {
	fx := newLedgerFixture(t)
	c := ledgerSession(t, fx)
	values := map[string]string{"accountId": fx.checking, "effectiveAt": "2026-09-29T12:00:00Z"}
	planID := ledgerPreviewInput(t, c, skillExample(t, "cash-and-debt", "income", values))["planId"].(string)
	args := map[string]any{"operationId": uuid.NewString(), "input": map[string]any{"planId": planID}}
	receipt := call(t, c, "commit_plan", args, false)["data"].(map[string]any)
	path := filepath.Join(fx.service.dir, "plans", planID+".json")
	if err := fx.service.writePrivate(path, map[string]any{"id": planID}); err != nil {
		t.Fatal(err)
	}
	if retry := commitPlanData(t, c, args); retry["id"] != receipt["id"] {
		t.Fatalf("retry with obsolete plan shape = %v", retry)
	}
	wrongPlan := map[string]any{"operationId": args["operationId"], "input": map[string]any{"planId": uuid.NewString()}}
	if code := ledgerErrorCode(t, c, "commit_plan", wrongPlan); code != "conflict" {
		t.Fatalf("different plan on completed operation = %q", code)
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if retry := call(t, c, "commit_plan", args, false)["data"].(map[string]any); retry["id"] != receipt["id"] {
		t.Fatalf("retry after pruning = %v", retry)
	}
	recovered := commitPlanData(t, c, map[string]any{"operationId": uuid.NewString(), "input": map[string]any{"planId": planID}})
	if recovered["tool"] != "commit_batch" ||
		ledgerActivityID(t, recovered["result"].(map[string]any)) != ledgerActivityID(t, receipt["result"].(map[string]any)) ||
		ledgerActivityCount(t, fx.app) != 1 {
		t.Fatalf("durable batch receipt recovered under the wrong family or reposted: %v", recovered)
	}
}

// Unlike batches and reconciliation, these families need either a stored
// plan or a completed outer receipt. An unavailable outcome must not repost.
func TestCommitPlanPrunedCorrectionAndProductRecovery(t *testing.T) {
	for _, kind := range []string{"correction", "product_operation", "product_terms", "product_valuation"} {
		t.Run(kind, func(t *testing.T) {
			fx, db, _ := newPersistentProductFixture(t, func() time.Time {
				return time.Date(2026, 9, 29, 12, 0, 0, 0, time.UTC)
			})
			c := ledgerSession(t, fx)
			var plan map[string]any
			switch kind {
			case "correction":
				original := ledgerPreview(t, c, incomeRequest(fx.checking, "10"))
				posted := ledgerCommit(t, c, uuid.NewString(), original["planId"].(string))
				plan = correctionPreview(t, c, map[string]any{"action": "undo", "activityId": ledgerActivityID(t, posted)})
			case "product_operation":
				plan = productPlanHTTP(t, c, productExistingInput(fx.brokerage))
			case "product_terms":
				id, _ := productDataSeed(t, fx, c, "term_deposit")
				plan = productDataPreviewHTTP(t, c, "preview_product_terms", productTermsInput(id, 1, "term_deposit"))
			case "product_valuation":
				id, _ := productDataSeed(t, fx, c, "locked_product")
				plan = productDataPreviewHTTP(t, c, "preview_product_valuation", ProductValuationInput{ProductID: id, Amount: "1100"})
			}

			planID, opID := plan["planId"].(string), uuid.NewString()
			args := func(id string) map[string]any {
				return map[string]any{"operationId": id, "input": map[string]any{"planId": planID}}
			}
			receipt := commitPlanData(t, c, args(opID))
			repo := sqlite.NewConfigurationRepository(db)
			if _, err := repo.PruneMCPState(time.Now().Add(2*time.Hour), mcpKeepNewestOperations); err != nil {
				t.Fatal(err)
			}
			if _, found, err := repo.LoadConfiguration(settings.MCPPlanKeyPrefix + planID); err != nil || found {
				t.Fatalf("plan was not pruned: found=%v err=%v", found, err)
			}
			// This fixture has one SQLite connection. Count all writes, since
			// terms and valuation changes do not add a ledger activity.
			writes := func() int64 {
				t.Helper()
				var n int64
				if err := db.SQL.QueryRow("SELECT total_changes()").Scan(&n); err != nil {
					t.Fatal(err)
				}
				return n
			}
			before := writes()
			if replay := commitPlanData(t, c, args(opID)); !reflect.DeepEqual(replay, receipt) {
				t.Fatal("retry did not return the original completed receipt")
			}
			if code := ledgerErrorCode(t, c, "commit_plan", args(uuid.NewString())); code != "operation_outcome_unknown" || writes() != before {
				t.Fatalf("retry with a new ID: code=%q writes=%d", code, writes()-before)
			}
			if err := repo.DeleteConfiguration(settings.MCPOperationKeyPrefix + opID); err != nil {
				t.Fatal(err)
			}
			before = writes()
			if code := ledgerErrorCode(t, c, "commit_plan", args(opID)); code != "operation_outcome_unknown" || writes() != before {
				t.Fatalf("retry without either record: code=%q writes=%d", code, writes()-before)
			}
		})
	}
}

func TestCommitPlanObsoletePlanDoesNotResolvePendingOperation(t *testing.T) {
	fx := newLedgerFixture(t)
	c := ledgerSession(t, fx)
	planID := ledgerPreview(t, c, incomeRequest(fx.checking, "10"))["planId"].(string)
	operationID := uuid.NewString()
	input := CommitChangeInput{PlanID: planID}
	hash, err := operationHash("commit_batch", input)
	if err != nil {
		t.Fatal(err)
	}
	receiptPath, err := fx.service.operationPath(operationID)
	if err != nil {
		t.Fatal(err)
	}
	prior := Operation{ID: operationID, Tool: "commit_batch", Hash: hash, Status: "pending"}
	if err := fx.service.writePrivate(receiptPath, prior); err != nil {
		t.Fatal(err)
	}
	if err := fx.service.writePrivate(filepath.Join(fx.service.dir, "plans", planID+".json"), map[string]any{"id": planID}); err != nil {
		t.Fatal(err)
	}
	_, err = fx.service.resolveCommitPlanRoute(t.Context(), operationID, planID)
	var marker interface{ NotDispatched() bool }
	if err == nil || safeError(err).Code != "operation_outcome_unknown" || errors.As(err, &marker) {
		t.Fatalf("unresolved prior classified as a new unsubmitted operation: %v", err)
	}
	args := map[string]any{"operationId": operationID, "input": input}
	if code := ledgerErrorCode(t, c, "commit_plan", args); code != "operation_outcome_unknown" {
		t.Fatalf("obsolete plan with pending receipt = %q", code)
	}
	receipt, err := fx.service.GetOperation(operationID)
	if err != nil || receipt.Status != "unknown" || receipt.Hash != prior.Hash || ledgerActivityCount(t, fx.app) != 0 {
		t.Fatalf("ambiguous operation changed: %+v, %v", receipt, err)
	}
}
