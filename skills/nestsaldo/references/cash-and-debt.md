# Income, spending, transfers, FX and debt

Use `get_catalog.moneyInReasons` and `moneyOutReasons` for ordinary cash.
For liabilities, use `liabilityIncreaseReasons` and `liabilityDecreaseReasons`.
Inspect each preview and use `commit_plan` as described in
[Positions and trades](positions-and-trades.md).

| Intent | Record |
| --- | --- |
| Salary/other actual income | `money_added`, reason `income` |
| Spending | `money_removed`, reason `expense` |
| Interest credited | `money_added`, reason `interest` |
| Money added from outside the tracked household | `money_added` with the evidenced catalog reason, often `contribution` |
| Moving money between tracked own non-liability accounts | `cash_transfer`, not income/expense |
| Correcting a known target balance | Reconciliation, not invented income/spending |
| Updating a manual valuation of a property/other asset | Reconciliation with the actual target value; not a cash deposit |

Example income:

<!-- example: income -->
```json
{"commands":[{"kind":"money_added","accountId":"${accountId}","amount":"1000","currency":"USD","reason":"income","effectiveAt":"${effectiveAt}"}]}
```

Example expense:

<!-- example: expense -->
```json
{"commands":[{"kind":"money_removed","accountId":"${accountId}","amount":"50","currency":"USD","reason":"expense","effectiveAt":"${effectiveAt}"}]}
```

Income categories describe economic intent, not the mere presence of a cash
increase. If the source was another owned account, use a transfer. Holdings
accounts track cash per currency; reading the account's total valuation does
not establish how much cash is available to spend. Query after each commit.

## Transfers and exchange

`cash_transfer` records `fromAccountId`, `toAccountId`, `sent`, `sentCurrency`,
`received`, `receivedCurrency` and an optional separate `fee`/`feeCurrency`.
It supports same-currency and cross-currency actual transfers. Obtain the actual
amounts on both sides; an estimated current FX rate does not establish settlement.
Both endpoints must be non-liability accounts. For borrowing or repayment with
a liability endpoint, use `debt_draw` or `debt_payment`; a cash transfer cannot
represent debt principal. Same-currency principal amounts must match; separate
fees reduce source cash in addition to principal.

“账户内用 100 美元换成 90 欧元，另付 1 美元手续费”:

<!-- example: fx-conversion -->
```json
{"commands":[{"kind":"fx_conversion","accountId":"${accountId}","sold":"100","soldCurrency":"USD","bought":"90","boughtCurrency":"EUR","fee":"1","feeCurrency":"USD","effectiveAt":"${effectiveAt}"}]}
```

The example consumes 101 USD and adds 90 EUR. Clarify whether charges are
separate or already deducted. Confirm that the account supports the currencies
and sufficient balances. `set_fx_source` or importing an FX quote changes
valuation data, not currency balances. Exchange spread/fees can affect asset
changes without being a household external principal flow.

## Credit cards, loans and repayments

`debt_draw` takes `debtAccountId`, `cashAccountId`, `principal`,
`principalCurrency`: borrowing increases debt and cash; principal is not income.
`debt_payment` reduces debt principal and cash, with optional separate
`interestOrFee` / `interestOrFeeCurrency`. Repaid principal is not expense;
interest/fees have a different effect.

Example repayment:

<!-- example: debt-payment -->
```json
{"commands":[{"kind":"debt_payment","debtAccountId":"${debtAccountId}","cashAccountId":"${accountId}","principal":"100","principalCurrency":"USD","interestOrFee":"10","interestOrFeeCurrency":"USD","effectiveAt":"${effectiveAt}"}]}
```

For an active reconciliation session, choose a direct target adjustment or a
missing real income/expense/transfer using the user's intent. Attach the current
reconciliationLink to the existing preview; inspect committed links, reread and
explicitly check again. See [session workflow](reconciliation-and-corrections.md#account-by-account-sessions-discover-support-first).


### Pay a credit card or return its overpayment

Credit cards use a debt basis in stored balances, `nativeAmount`,
`resulting[].amount`, and reconciliation. Positive is owed, zero is settled,
and negative is an overpayment. The signed balance shown to the account holder
is the opposite of the debt basis, as in `review[].before` and `review[].after`.
The household counts the overpayment magnitude as an asset and the amount
owed as a liability.

Submit the full amount paid with `debt_payment`. A same-currency payment of
1,000 USD against 800 USD owed leaves −200 USD of debt (+200 USD on the account
balance). The bank falls by 1,000 USD. An already settled or overpaid card can
receive another payment. Keep any separately charged fee in
`interestOrFee` and `interestOrFeeCurrency`. Ordinary loan payments remain
limited to debt owed.

<!-- example: card-overpayment -->
```json
{"commands":[{"kind":"debt_payment","debtAccountId":"${debtAccountId}","cashAccountId":"${accountId}","principal":"1000","principalCurrency":"USD","effectiveAt":"${effectiveAt}"}]}
```

For an actual return to cash, use `card_overpayment_return` with the card as
`debtAccountId` and the receiving same-currency asset account as
`cashAccountId`. Return up to the available overpayment at the effective
time. A separate fee reduces the cash account's net receipt. For example,
returning 75 USD with a 2 USD fee from a 200 USD overpayment adds 73 USD to
the bank and leaves 125 USD of card overpayment.

<!-- example: card-overpayment-return -->
```json
{"commands":[{"kind":"card_overpayment_return","debtAccountId":"${debtAccountId}","cashAccountId":"${accountId}","principal":"75","principalCurrency":"USD","fee":"2","feeCurrency":"USD","effectiveAt":"${effectiveAt}"}]}
```

Use `debt_draw` for an actual cash advance. The advance uses any existing
overpayment first and increases debt for the remaining principal. After
`preview_batch`, verify the signed card balance and both effects, then use
`commit_plan`. Read the receipt's activity with `get_activity`, then reread
the two accounts with `get_account_valuations`. A recorded return has kind
`debt_draw` and a debt leg classified as `internal_transfer`. It has its own
command in a `preview_correction` replacement. Principal is internal. The
fee is a separate expense.

### Record a completed credit-card purchase or refund

Use `preview_batch` with the existing credit-card `accountId`, exact positive
`amount`, `currency` and actual effective time. A purchase uses `money_added`
with `reason:"card_purchase"`. It consumes overpayment before creating debt and classifies the
purchase as spending (`external_outflow`). A refund uses `money_removed` with
`reason:"card_refund"`. It reduces debt owed, can create an overpayment, and offsets spending
(`external_inflow`). Both affect the card only. Omit `reconciliationLink`.

<!-- example: card-purchase -->
```json
{"commands":[{"kind":"money_added","accountId":"${accountId}","amount":"125.4321","currency":"USD","reason":"card_purchase","effectiveAt":"${effectiveAt}"}]}
```

<!-- example: card-refund -->
```json
{"commands":[{"kind":"money_removed","accountId":"${accountId}","amount":"5.0001","currency":"USD","reason":"card_refund","effectiveAt":"${effectiveAt}"}]}
```

### Fix a previously recorded credit-card purchase

Read the original with `get_activity` and verify the card, original time and
the intended purchase. Use `preview_correction` with `action:"fix"` and the
original `activityId`. The replacement uses `money_added`, `card_purchase`
and a positive amount. Omit timestamps and `reconciliationLink`. The App
preserves the original effective time and validates replay of later records.
Use this correction instead of posting a second purchase.

<!-- example: card-purchase-fix -->
```json
{"action":"fix","activityId":"${activityId}","replacement":{"kind":"money_added","accountId":"${accountId}","amount":"125.4321","currency":"USD","reason":"card_purchase"}}
```

An old `reason:"reconciliation"` can still be eligible. A real session
link blocks the correction. If the preview returns
`reconciliation_linked_activity`, stop and report that the original belongs to
a reconciliation session. Do not post a substitute transaction, undo the
reconciliation or try to remove the link.

For an eligible preview, verify the original effective time, the amount owed
and the `external_outflow` effect. Follow the normal approval and
`commit_plan` flow, then read back the correction links and current card
balance. The preview balance is for the historical point.

## Exact tool arguments

Use `preview_batch` followed by `commit_plan` for both one and many ordinary
ledger records. Do not use a separate direct cash-write tool. An authorized
intent does not need an extra user confirmation merely because there are two
tool calls; inspect the preview before committing.

`reason` is a machine enum, not a free-text category: salary uses `income` and
its description belongs in `note`. Trade `side` is `buy` or `sell`. Supply only
fields for the selected `kind`. Use either `effectiveAt` or the paired
`effectiveLocalDate`/`effectiveLocalTime`, never both. Optional fees require both
amount and currency; omit both when no fee is being recorded.

For `preview_correction`, `action=fix` requires a complete replacement without
timestamps; `action=undo` forbids replacement. A correction trade requires an
existing holding ID; importing a position is not a correction replacement.
