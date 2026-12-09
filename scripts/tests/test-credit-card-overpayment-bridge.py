"""Exercise the exported C bridge against a temporary synthetic ledger."""
import ctypes as c
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory


class Text(c.Structure):
    _fields_ = [("data", c.c_char_p), ("length", c.c_size_t)]


class Buffer(c.Structure):
    _fields_ = [("data", c.c_void_p), ("length", c.c_size_t)]


def text(value):
    raw = (value if isinstance(value, str) else json.dumps(value)).encode()
    return Text(raw, len(raw))


def run(lib, run_dir):
    def invoke(name, *args, expect=0):
        function = getattr(lib, "nestsaldo_" + name)
        function.restype = c.c_int32
        response = Buffer()
        status = function(*args, c.byref(response))
        try:
            body = json.loads(c.string_at(response.data, response.length)) if response.length else None
        finally:
            lib.nestsaldo_release(c.byref(response))
        assert status == expect, (name, status, body)
        return body

    abi = c.c_uint32(lib.nestsaldo_abi_version())
    db, settings = text(str(run_dir / "ledger.sqlite3")), text(str(run_dir / "preferences.json"))
    session = c.c_uint64()
    started = (datetime.now(timezone.utc).date() - timedelta(days=2)).isoformat()
    invoke("open_startup", abi, db, settings, text("UTC"), c.byref(session))
    try:
        invoke("complete_onboarding", session, text({
            "householdName": "Synthetic Card", "baseCurrency": "USD",
            "memberNames": ["Synthetic Owner"], "timezone": "UTC", "historyStartDate": started,
        }))
    finally:
        invoke("close", session)

    invoke("open_startup", abi, db, settings, text("UTC"), c.byref(session))
    try:
        owner = invoke("account_options", session)["members"][0]["id"]

        def create(name, kind, role, initial):
            result = invoke("account_create", session, text({
                "name": name, "accountType": kind, "balanceSheetRole": role, "trackingMode": "balance",
                "defaultCurrency": "USD", "includeInNetWorth": True, "ownerIds": [owner], "initialAmount": initial,
            }))
            return result["account"]["id"]

        bank = create("Synthetic Bank", "bank_account", "asset", "2000")
        card = create("Synthetic Card", "credit_card", "liability", "800")

        def balances(bank_amount, debt, assets, liabilities, net_worth):
            for account, expected in ((bank, bank_amount), (card, debt)):
                detail = invoke("account_detail", session, text(account))
                assert detail["record"]["latestValue"]["amount"]["amount"] == expected, detail
                assert detail["valuation"]["displayValue"]["value"]["amount"] == expected, detail
            overview = invoke("overview", session)
            assert (overview["assets"], overview["liabilities"], overview["netWorth"]) == (assets, liabilities, net_worth), overview

        def preview(kind, principal, expect=0, **extra):
            return invoke("ledger_preview", session, text({
                "operation": "record",
                "command": {"kind": kind, "debtAccountId": card, "cashAccountId": bank,
                            "principal": principal, "principalCurrency": "USD",
                            "effectiveAt": datetime.now(timezone.utc).isoformat(), **extra},
            }), expect=expect)

        balances("2000", "800", "2000", "800", "1200")
        payment = preview("debt_payment", "1000")
        card_review = next(row for row in payment["preview"]["review"] if row["accountId"] == card)
        assert (card_review["before"], card_review["after"]) == ("-800", "200"), card_review
        committed = invoke("ledger_confirm", session, text(payment["planId"]))
        assert committed["resulting"] == payment["preview"]["resulting"], committed
        balances("1000", "-200", "1200", "0", "1200")

        for kind, principal, extra, code, field in (
            ("card_overpayment_return", "201", {}, "card_overpayment_exceeded", "principal"),
            ("debt_payment", "1001", {}, "insufficient_balance", "amount"),
            ("debt_payment", "1000", {"interestOrFee": "1", "interestOrFeeCurrency": "USD"},
             "insufficient_balance", "interestOrFee"),
            ("card_overpayment_return", "200", {"fee": "1201", "feeCurrency": "USD"},
             "insufficient_balance", "fee"),
        ):
            failure = preview(kind, principal, expect=1, **extra)
            assert (failure["code"], failure["field"]) == (code, field), failure
        balances("1000", "-200", "1200", "0", "1200")
        returned = preview("card_overpayment_return", "200", fee="2", feeCurrency="USD")
        saved = invoke("ledger_confirm", session, text(returned["planId"]))
        detail = invoke("ledger_detail", session, text(saved["activity"]["id"]))
        assert detail["kind"] == "debt_draw", detail
        assert detail["fixDraft"]["kind"] == "card_overpayment_return", detail
        assert detail["fixDraft"]["fee"] == "2", detail
        balances("1198", "0", "1198", "0", "1198")
        opening_card = create("Synthetic Opening Overpayment", "credit_card", "liability", "-11.125")
        opening = invoke("account_detail", session, text(opening_card))
        assert opening["record"]["latestValue"]["amount"]["amount"] == "-11.125", opening
        balances("1198", "0", "1209.125", "0", "1209.125")
    finally:
        invoke("close", session)

    invoke("open_management", abi, db, settings, c.byref(session))
    try:
        assert invoke("account_detail", session, text(card))["record"]["latestValue"]["amount"]["amount"] == "0"
    finally:
        invoke("close", session)


if __name__ == "__main__":
    with TemporaryDirectory(prefix="nestsaldo-card-bridge-") as directory:
        run(c.CDLL(str(Path(sys.argv[1]).resolve())), Path(directory))
    print("C bridge startup, preview, commit, detail, overview and reopen passed")
