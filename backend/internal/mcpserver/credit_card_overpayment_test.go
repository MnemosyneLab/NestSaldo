package mcpserver

import (
	"reflect"
	"testing"

	"github.com/google/uuid"
)

func TestCreditCardOverpaymentThroughMCP(t *testing.T) {
	fx := newLedgerFixture(t)
	client := ledgerSession(t, fx)
	post := func(command map[string]any) map[string]any {
		t.Helper()
		preview := ledgerPreview(t, client, command)
		posted := ledgerCommit(t, client, uuid.NewString(), preview["planId"].(string))
		proposed := preview["previews"].([]any)[0].(map[string]any)
		if !reflect.DeepEqual(proposed["resulting"], posted["resulting"]) {
			t.Fatalf("preview vs commit: %v vs %v", proposed, posted)
		}
		return posted
	}
	post(map[string]any{"kind": "money_added", "accountId": fx.checking, "amount": "2000", "currency": "USD", "reason": "contribution", "effectiveAt": "2026-09-20T10:00:00Z"})
	post(map[string]any{"kind": "money_added", "accountId": fx.debt, "amount": "800", "currency": "USD", "reason": "card_purchase", "effectiveAt": "2026-09-20T11:00:00Z"})
	post(map[string]any{"kind": "debt_payment", "debtAccountId": fx.debt, "cashAccountId": fx.checking, "principal": "1000", "principalCurrency": "USD", "effectiveAt": "2026-09-21T12:00:00Z"})
	if bank, debt := ledgerCash(t, client, fx.checking), ledgerCash(t, client, fx.debt); bank != "1000" || debt != "-200" {
		t.Fatalf("readback bank/debt: %s/%s", bank, debt)
	}

	returnRequest := map[string]any{"kind": "card_overpayment_return", "debtAccountId": fx.debt, "cashAccountId": fx.checking,
		"principal": "201", "principalCurrency": "USD", "fee": "2", "feeCurrency": "USD", "effectiveAt": "2026-09-22T12:00:00Z"}
	if code := ledgerErrorCode(t, client, "preview_batch", singleLedgerInput(returnRequest)); code != "insufficient_balance" {
		t.Fatalf("over-return error: %s", code)
	}
	returnRequest["principal"] = "75"
	result := post(returnRequest)
	activityID := ledgerActivityID(t, result)
	read := call(t, client, "get_activity", map[string]any{"id": activityID}, false)["data"].(map[string]any)
	effects := read["effects"].([]any)
	if read["kind"] != "debt_draw" || effects[0].(map[string]any)["classification"] != "internal_transfer" ||
		effects[2].(map[string]any)["classification"] != "fee" {
		t.Fatalf("return receipt: %v", read)
	}
	if bank, debt := ledgerCash(t, client, fx.checking), ledgerCash(t, client, fx.debt); bank != "1073" || debt != "-125" {
		t.Fatalf("readback bank/debt: %s/%s", bank, debt)
	}

	target := reconciliationPreview(t, client, map[string]any{"accountId": fx.debt, "targetBalance": "-120.25", "currency": "USD"})
	reconciliationCommit(t, client, uuid.NewString(), target["planId"].(string))
	if debt := ledgerCash(t, client, fx.debt); debt != "-120.25" {
		t.Fatalf("readback debt: %s", debt)
	}

	start := sessionAction(t, client, map[string]any{"action": "start", "accountIds": []string{fx.debt}})
	id := start["id"].(string)
	readArgs := map[string]any{"sessionId": id, "accountId": fx.debt, "itemId": "balance"}
	point := call(t, client, "get_reconciliation_item", readArgs, false)["data"].(map[string]any)
	item := point["item"].(map[string]any)
	revision := point["sessionRevision"]
	check := map[string]any{
		"action": "check", "sessionId": id, "expectedRevision": revision, "accountId": fx.debt, "itemId": "balance",
		"financialRevision": item["financialRevision"], "outcome": "confirmed",
		"source": map[string]any{"asOfDate": "2026-09-29"}, "referenceComparable": true, "referenceValue": "-120.25",
	}
	sessionAction(t, client, check)
	point = call(t, client, "get_reconciliation_item", readArgs, false)["data"].(map[string]any)
	item = point["item"].(map[string]any)
	if item["value"] != "-120.25" || item["referenceValue"] != "-120.25" || item["outcome"] != "confirmed" {
		t.Fatalf("evidence readback: %v", item)
	}
}
