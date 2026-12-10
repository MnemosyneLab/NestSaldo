package mcpserver

import (
	"reflect"
	"testing"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/desktopapi/apierror"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/jsoncodec"
	"github.com/google/uuid"
	"github.com/modelcontextprotocol/go-sdk/mcp"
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
	reject := func(command map[string]any, code, field string) {
		t.Helper()
		result, err := client.CallTool(t.Context(), &mcp.CallToolParams{Name: "preview_batch", Arguments: singleLedgerInput(command)})
		if err != nil || !result.IsError || len(result.Content) != 1 {
			t.Fatalf("expected preview refusal: %+v, %v", result, err)
		}
		content, ok := result.Content[0].(*mcp.TextContent)
		if !ok {
			t.Fatalf("missing text error: %+v", result.Content)
		}
		failure, ok := apierror.Parse(content.Text)
		if !ok || failure.Code != code || failure.Field != "commands[0]."+field {
			t.Fatalf("preview diagnostic: %s", content.Text)
		}
		raw, err := jsoncodec.Marshal(result.Meta[recoveryMeta])
		if err != nil {
			t.Fatal(err)
		}
		var diagnostic ErrorRecoveryResult
		if err := jsoncodec.Unmarshal(raw, &diagnostic); err != nil || diagnostic.Error != *failure ||
			diagnostic.Recovery.Action != "inspect_current_state" || diagnostic.Recovery.AutomaticRetry {
			t.Fatalf("preview recovery: %s (%v)", raw, err)
		}
	}
	reject(returnRequest, "card_overpayment_exceeded", "principal")
	repayment := map[string]any{"kind": "debt_payment", "debtAccountId": fx.debt, "cashAccountId": fx.checking,
		"principal": "1001", "principalCurrency": "USD", "effectiveAt": "2026-09-22T12:00:00Z"}
	reject(repayment, "insufficient_balance", "amount")
	repayment["principal"], repayment["interestOrFee"], repayment["interestOrFeeCurrency"] = "1000", "1", "USD"
	reject(repayment, "insufficient_balance", "interestOrFee")
	returnRequest["principal"], returnRequest["fee"] = "200", "1201"
	reject(returnRequest, "insufficient_balance", "fee")
	returnRequest["principal"], returnRequest["fee"] = "75", "2"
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
