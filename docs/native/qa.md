# Native QA recipes

Start with the [development guide](../development.md#build-the-debug-qa-app).
Use a fixed signed Debug QA app for the commit under test, a fresh synthetic
ledger for each independent case and the shared QA process lock. Keep raw
captures, logs and ledger readbacks in your local run directory. The release
candidate has a separate [packaged-app smoke checklist](../release.md#required-smoke).

Follow the [shared Go cache policy](../development.md#shared-go-caches).
Use the workflow's fixed DerivedData path and keep disposable runs in its
ignored `.local/` directory. Never create scratch directories directly under
`$HOME`. After the QA process exits and verification is complete, retain
required evidence and remove only your run's disposable files. Leave other
runs, reusable builds and shared caches intact.

For multiple bridge suites on the same source revision and build settings,
reuse the matching seed and archive via `NESTSALDO_BRIDGE_SEED` and
`NESTSALDO_BRIDGE_ARCHIVE` (absolute paths). Rebuild when inputs change.
During edits, run focused regressions and keep the full checks at integration.

## Native overview QA

Run the following from the repository root. Start each run with a fresh,
isolated directory. The seed command refuses to open an existing directory.

```sh
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
mkdir -p .local/native-overview
qa_run="$(mktemp -d "$PWD/.local/native-overview/run.XXXXXX")"

for scenario in complete partial empty; do
  (cd backend && GOWORK=off "${GO_EXECUTABLE:-go}" run -mod=readonly ./cmd/native-overview-qa-seed \
    -dir "$qa_run/$scenario" -scenario "$scenario") > "$qa_run/$scenario.json"
done
```

The seed emits the Go desktop DTOs used as the verification reference.
On the partial ledger, assets are known to total CNY 120, liabilities
are CNY 5, and the known net worth is CNY 115. There are two missing
asset values and one true zero. The 60/40/20 rows represent stocks and cash,
and the two Savings accounts retain different IDs. The seed publishes
closed-day snapshots for charts, including verified days before the
partial ledger's recent gaps.

## Validation

With the same fresh fixture paths, run:

```sh
scripts/tests/test-native-bridge "$qa_run"

scripts/tests/test-native-overview "$qa_run" "$PWD/.build/native-overview" overview-presets
```

The C test compares actual ABI reads with the decoded Go DTOs and checks that
the database and preferences bytes remain unchanged. It also exercises
invalid arguments, response ownership and concurrent session shutdown.
The `overview-presets` scope checks trend date shortcuts, scrolling through the
expanded trend table, and keyboard navigation in the return trend table. It
also checks that account composition and wealth concentration show data on the
first expansion and that account composition fits within the detail pane.
The wider `all`
scope also compares accessible amounts, coverage and dates with Go, and
exercises empty and retry states and navigation at both sidebar widths. It
checks the vertical alignment of the two net-worth amounts and opens Data
Health using the button beside Data completeness after visiting another
maintenance tab. With an `accounts-empty` fixture, it checks that the
upcoming-actions empty state is centered like the filtered empty state.
The sidebar cases check that the vertical scrollbar stays
hidden when toggling the sidebar and that short windows can still scroll to
Settings. They also check that the toolbar title follows the sidebar in a
regular window and stays in place when a narrow window opens the overlay.
XCTest uses a logged-in graphical macOS session. The launcher supplies
isolated file paths and writes enabled case captures to `"$qa_run/screenshots"`.

Keep QA files under `.local/` and generated build output under `.build/`.

Use the following focused scopes with a fixed QA build and a fresh run
directory on a logged-in Mac. See each case log under `results/`.

| Scope | Seed directories | UI assertions |
| --- | --- | --- |
| `ledger-pointer` | `activity-scroll-regular` and `activity-scroll-compact`, both seeded with `-scenario activity-scroll` | At 1050 and 480 points, click the first rows under date headings, close the details, scroll, and switch away and back. Verify the exact record opened each time. |
| `directory-restore` | `complete` | Restore an archived member in the current detail, turn off Show Archived, then reopen the same isolated ledger in a new process. |
| `return-trend-scroll` | `return-trend-scroll` | At 1050 and 480 points, select visible rows in a table with more than 30 days, then navigate with arrows and Home/End. Verify both scroll positions, the fixed header, and the day opened by Return. |

For the ledger activity type filter, use the complete fixture. Open Filters,
choose two types, click Done, then Apply and check both names on the filter
chip. Reopen the picker and choose All activity types. Cancel the filter
edit and check that the chip remains. Repeat and Apply to clear the chip.

The `ledger-entry` scope also opens and reopens a transaction in a 1442-point
window. It compares the actual accessibility frames of the four-column
header, transaction row and detail pane. This case requires a graphical
session with at least 1450 points of usable display width.

To check that hovering over the sidebar leaves a scrolled Ledger Activity
list in place, seed 240 transactions with notes of varying length.
Run this from a terminal with Accessibility permission in a graphical macOS
session that fits the 1442 × 867 point test window.

```sh
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
mkdir -p .local/ledger-scroll
qa_run="$(mktemp -d "$PWD/.local/ledger-scroll/run.XXXXXX")"
(cd backend && GOWORK=off go run -mod=readonly ./cmd/native-overview-qa-seed \
  -dir "$qa_run/activity-scroll" -scenario activity-scroll) > "$qa_run/fixture.json"
scripts/tests/test-native-ledger-scroll "$qa_run/activity-scroll"
```

The check loads older pages, scrolls to an earlier date, opens a transaction
and moves the pointer over sidebar buttons without clicking or scrolling.
It checks the first visible row, measured row position and scroll bar value
after each move and verifies the columns stay inside the list pane. For deep
restoration, load through the fourth page and scroll to the entry with note
`Synthetic scroll deposit 211` (225th among the 240 scroll deposits).
Switch to Accounts and return, then refresh via a synthetic ledger mutation
while the window is open. Check that the deep row remains visible. Apply a
different account filter and verify that its first rows load without seeking
the prior account's anchor.

## Isolated component tests

The native UI runner selects one synthetic fixture per test in Debug QA builds.
Use **Open test fixture** during a configured run. The account confirmation simulates its first retry and saves
only to view state. The ledger table samples contain 500 and 5,000 entries.

Run the standalone model checks with or without Go QA readbacks:

```sh
scripts/tests/test-native-catalog
scripts/tests/test-native-catalog "$qa_run"
```

Use the `all` scope of `test-native-overview` if you need the account and
ledger UI fixtures as part of the wider suite. Use the same signed QA build
and window size when comparing table sizes. Record the sample size, filter, native scroll, and sampled peak
and idle RSS. Include whether the figures are for a Debug or Release build.

The chart fixtures exercise financial charts with hover readouts and
independent, copyable data tables. Clicks still select a date or open
the corresponding detail when the chart supports drill-down.

- **Asset change waterfall** preserves the supplied opening, ordered changes,
  group subtotals and closing balance. Its partial sample includes a real zero
  and a change with an unavailable value.
- **Return calendar** presents separate amount and rate observations, coverage
  counts and independently supplied month and year summaries.
- **Asset Sankey** traces a flow from the total through its asset class and
  institution to the account. The crowded and partial samples exercise
  scrolling, duplicate account names, known subtotals and unpriced accounts.

To check the charts against a newly seeded run, use the fixed QA app path.
The chart suite checks localization and the three previews in English,
Simplified Chinese, Traditional Chinese and Japanese. The English long-table
fixture also checks that the rightmost values align with the fixed header and
have room beside the vertical scroller:

```sh
scripts/tests/test-native-overview "$qa_run" "$PWD/.build/native-overview" charts
```

For a targeted run, replace `charts` with `hover`, `waterfall`, `calendar` or `sankey`.
The English `hover` cases cover bars, trend gaps, the donut center and the
selected date in Wealth History.
An optional fourth argument selects `en`, `zh-Hans`, `zh-Hant` or `ja`.
Window captures are written to the run’s `screenshots/` directory. If the
host fails to capture WindowServer screenshots in XCTest, set
`NESTSALDO_QA_SKIP_SCREENSHOTS=1`. The hover assertions then still run and
the isolated QA app writes view-cache captures. Such captures do not
represent all compositor effects.

## Native Directory and Settings QA

The [workflow guide](workflows.md#directory-and-settings) covers the two pages.
Use a freshly seeded complete ledger for each UI suite. Directory and Settings
each have a write case and a separate process that verifies the saved state.

```sh
scripts/tests/test-native-overview "$qa_run" "$PWD/.build/native-overview" directory
scripts/tests/test-native-overview "$qa_run" "$PWD/.build/native-overview" settings
```

Run the `appearance` scope on a fresh fixture to check immediate appearance
and accent changes while a date format edit is pending. Its second launch
verifies the saved choices in a narrow window.

Use `NESTSALDO_QA_ONLY_CASE` to repeat one UI method and retain earlier logs
and result bundles. The QA launcher uses the saved appearance by default. An explicit `system`,
`light` or `dark` argument provides a per-launch override. Set `NESTSALDO_QA_LANGUAGE`
only when the scenario calls for a language override. Keep screenshots of
credentials outside the evidence set. Standalone checks generate their own
synthetic ledgers and do not launch a window.

```sh
scripts/tests/test-native-directory
scripts/tests/test-native-preferences
scripts/tests/test-native-local-data
scripts/tests/test-native-external-mcp
```

## Native Accounts QA

Use the Accounts bridge check to exercise the production Swift client against
the Go archive without starting an app. In a separate terminal, prepare an
interactive native run and start the fixed Debug QA bundle built from the
commit under test:

```sh
scripts/tests/test-native-accounts

qa_run="$(scripts/qa/native-accounts-qa prepare)"
scripts/qa/native-accounts-qa run \
  "$PWD/.build/native-accounts/Build/Products/Debug/NestSaldo QA.app" \
  "$qa_run" empty complete reopen partial zh-Hans zh-Hant ja
```

Build the shared **NestSaldo QA** scheme using the locked
[development command](../development.md#build-the-debug-qa-app), with
`-derivedDataPath "$PWD/.build/native-accounts"`. The runner keeps the
single-instance lock while you drive the app. Use the normal application
routes and enter `pass`, `fail`, or `skip` at each case prompt to close the
owned process. The next case begins after teardown. The `reopen` case uses
the same ledger as `complete`. The other cases use independently seeded
ledgers. **Empty** has a household and history origin with zero accounts.
**Partial** opens in a dark compact window and provides a missing FX rate,
a missing stock quote, and a true zero balance. The remaining compact and
normal presets cover the four app languages.

Before a write, after cancelling, and after confirmation, take readbacks from
a second terminal with distinct evidence labels:

```sh
scripts/qa/native-accounts-qa readback "$qa_run" complete archive-cancelled
scripts/qa/native-accounts-qa readback "$qa_run" complete archived
scripts/qa/native-accounts-qa readback "$qa_run" reopen reopened
```

The readbacks record native account IDs, civil dates, exact stored amounts,
account ownership, archive observations, and activity effects. Collect native
screenshots and UI traces in the run directory. Its process log records
verified launch and teardown. The bridge log covers the Swift/C/Go contract.

## Native reconciliation QA

Build the **NestSaldo QA** scheme from the PR head with the shared process lock.
The Accounts runner can seed two independent reconciliation ledgers and reopen
the first one in a narrow, dark Simplified Chinese window.

```sh
qa_run="$(scripts/qa/native-accounts-qa prepare workbench reconciliation reconciliation-partial)"
scripts/qa/native-accounts-qa run \
  "$PWD/.build/native-accounts/Build/Products/Debug/NestSaldo QA.app" \
  "$qa_run" reconciliation reconciliation-reopen reconciliation-partial
```

The fixture uses `Asia/Tokyo` as its ledger timezone. **QA Deposits** contains
CNY 30,000 cash and two open term deposits with recorded principals of CNY
60,000 and 10,000. **QA Everyday Card** owes CNY 250 and **QA Reserve** has
CNY 150. Files in `"$qa_run/results"` include the baseline activities,
products and account balances. Take additional readbacks from a second terminal.

```sh
scripts/qa/native-accounts-qa readback "$qa_run" reconciliation deposits-checked
scripts/qa/native-accounts-qa readback "$qa_run" reconciliation-reopen full-finish
scripts/qa/native-accounts-qa readback "$qa_run" reconciliation-partial partial-finish
```

1. Open **Tasks & Checks → Account Reconciliation → Start**, search for the
   synthetic accounts and select all three. Check that clearing search retains
   selections, no amounts appear in the start picker, and the icons match
   Accounts. Check that the preview names all three accounts and offers
   **Start Reconciliation**. At the normal 1050-point window size, verify the
   app sidebar remains available and the session opens with its own account rail
   and full-width session header. The Back button returns to the session list and
   history. Resize to a compact window, open the account selector and press Escape.
   The selector closes and the workbench stays open. On both sizes, verify
   account icons, names, status labels and confirmed totals. Use Tab, arrow keys,
   Return and VoiceOver to navigate the checklist.
2. On **QA Deposits**, check both term deposits using **Confirm as correct**.
   Verify the date and `Asia/Tokyo` are visible, the check needs no evidence form,
   and Earlier checks records the correct date and exact principal once per
   deposit. Confirm cash and the account scope separately. The completed account
   stays selected and offers **Next unfinished account**. After a quick check,
   use Space to activate the next focused check. When the account is complete,
   use Space on **Next unfinished account** and verify that focus moves into the
   next checklist. Switch back and check that the completed account remains available.
   Compare activity IDs, product states/revisions, and cash to the baseline.
   Close the app at the end of the first case.
3. On **reconciliation-reopen**, open the same session from the list. Verify the
   saved counts, attempts and completed badge. Confirm the remaining checks.
   Cross-check the card's positive **Ledger card debt** against the signed
   balance in Accounts. Verify Finish stays reachable when scrolled, becomes
   prominent once every account is checked, and opens an operation-specific
   **Confirm Finish** review with the names, results and confirmed totals of
   all accounts. Back out once and re-read the in-progress session. Then finish,
   open Reconciliation History and verify each completed account shows the
   session's finish date as its last successful reconciliation. Use **Close**
   in the Accounts detail sheet and check the full finish readback.
4. On **reconciliation-partial**, leave a bank item pending, mark a card check
   unresolved and a reserve item skipped. Check that those states need notes and
   never earn a completed badge. Open the scoped workbench from Accounts and
   verify Finish previews all three accounts. Return from the preview to a
   listed item. Check that publishing a partial result requires explicitly
   selecting the partial option and entering an explanation. Check that both
   the final preview and history label the result **Partially completed**.
   Compare the stored counts and explanation after confirming.
5. On an isolated rerun, use Details to confirm by date only, then check optional
   reference and ledger-local time on another item. An unequal current-day
   statement value needs an explanation. For the card, review a negative
   overpayment reference and preview a negative target. Confirm the adjustment,
   verify that the negative reference now matches exactly, and confirm the check.
   Preview a zero target, inspect its delta and cancel. Verify that the
   confirmed adjustment added exactly one activity and left the
   corrected item open for review. Pause and resume and inspect earlier attempts
   after the recheck. For history recheck state, make a bookkeeping change after
   a full finish and reopen that session. Its frozen checks remain readable and
   the affected account indicates that another check is needed.

On a logged-in Mac, the focused UI regression drives a full finish through the
production workbench. Give it a freshly prepared fixture independent of the
manual run.

```sh
qa_ui_run="$(scripts/qa/native-accounts-qa prepare workbench-ui reconciliation)"
scripts/tests/test-native-overview "$qa_ui_run" "$PWD/.build/native-accounts" reconciliation
```

The existing runner locales `complete`, `zh-Hans`, `zh-Hant` and `ja` can
also be used for label and layout checks. Use
`-only-testing:NestSaldoTests/InputModelTests` with the **NestSaldo QA** scheme
to run the reconciliation selection and quick-product model tests.

For loopback MCP, use a separate synthetic runner ledger in read-write mode.
Follow the [batch attestation recipe](../../skills/nestsaldo/references/reconciliation-and-corrections.md#attest-several-reviewed-points).
Submit one reviewed item each from a bank and a brokerage, verify the two results
in the single receipt and that scope is still pending. Retry that receipt and
check that attempts do not increase. Preview again, change a selected account's
financial revision, and verify the stale commit leaves every selected check
unwritten. On two pending bank balances, preview date-only confirmations using
tomorrow in the ledger timezone. The batch returns an as-of date error for each
item and no plan. An individual check with the same date returns a validation
error. Compare the session revision, check counts and activity count before and
after both previews. Repeat with a historical date and with the current ledger
date to verify that both remain valid.

## Native Ledger Activity QA

The bridge check runs the production Swift client against the linked Go
archive. It uses a fresh synthetic ledger and a second process for
persistence verification.

```sh
scripts/tests/test-native-ledger-activity
```

For the focused credit card error check, run
`scripts/tests/test-native-management-client activity-errors`. It uses a
synthetic USD bank balance of 1,038 and card overpayment of 100. The check
asserts the error field decoded by the production Swift bridge client and
the corresponding ledger editor route for each rejected preview.

For real-window checks, reuse the fixed QA bundle and the Accounts runner
with a fresh run label:

```sh
qa_run="$(scripts/qa/native-accounts-qa prepare activity activity-page activity-funding)"
scripts/qa/native-accounts-qa run \
  "$PWD/.build/native-accounts/Build/Products/Debug/NestSaldo QA.app" \
  "$qa_run" empty complete reopen partial zh-Hans zh-Hant ja activity-page activity-funding
```

The `activity-page` ledger has 61 cash additions to Bank B on
one civil day. Its newest item ends in `61`. Filter by that account, day and
cash-addition type, select an entry, and load more to reach `01`. Check
that the filters and selection persist.

Complete has distinct Savings accounts at Bank B and Broker A, Zero
balance, and a USD Credit card. Add CNY 12.3456 to Bank B and transfer CNY 2
to Zero balance. Exercise Cancel and invalid input, reverse the transfer,
and correct the original cash-in. In Reopen, verify the balances and links
persist. Check date, account and type filters, selection, and Back in the
compact detail.

Run the cross-currency and repayment sequence in `activity-funding`. Send
CNY 5 with a CNY 0.2501 source fee from Bank B to receive USD 1 in
QA USD Cash. Review the effects before confirmation. Then pay the Credit
card USD 0.5001 principal and USD 0.0101 fee from QA USD Cash. The remaining
debt is USD 0.4999.

Take readbacks with distinct labels before entering a preview, after
cancelling, and after confirming, as in the Accounts workflow. Compare the
activity, effect, correction group, mutation receipt and balance rows.
The bridge check also covers stale preview rejection, fresh preview retry,
duplicate confirmation and keyset paging with the same filter. Record
observed UI coverage separately from the bridge log.

### Record entry parity on the Mac mini

Use a fresh synthetic run and the fixed QA bundle. The focused runner checks
the Swift account matrix and balance-row geometry, records a purchase from
Accounts and a refund from Ledger Activity, and saves a position transfer
and quantity increase from Ledger Activity. It checks the saved quantities,
quantity-only previews, and the decrease preview without a unit cost field.

```sh
qa_run="$(scripts/qa/native-accounts-qa prepare \
  record-parity activity-page investment-trades activity-funding)"
scripts/tests/test-native-overview "$qa_run" "$PWD/.build/native-overview" ledger-entry
```

For interactive coverage, launch fresh `activity-funding` and
`investment-trades` paths with the Accounts runner. Check the Record menus on
both Accounts and Ledger Activity, including Ledger filtered to a single
account. Use the readback command around consequential previews and saves.
Run the following cases with synthetic data.

1. **Credit card** — Starting with USD 1 owed, record a USD 0.5001 purchase
   from Accounts and a USD 0.1001 refund from Ledger. Check the respective
   signed changes of USD −0.5001 and +0.1001, the USD −1.40 resulting
   balance, and the matching signed net-worth movement. Close and reopen
   Ledger Activity and inspect both saved records. Check that Fix retains
   the action and card, Repeat is unavailable, and reconciliation offers
   a balance correction. Advance USD 0.25 into QA USD Cash, then make a
   compatible repayment with a separate fee. Check principal legs, fee,
   purchase and refund icons, and the signed balance after each save.
2. **Loan and other balance liabilities** — Create a synthetic USD loan
   and an Other liability. Check Increase Debt, Decrease Debt, Correct Debt
   Balance, draw and repayment on each. Switch between USD and CNY cash
   accounts when choosing a peer. Verify that only a distinct compatible
   account can be used and that the active account remains on its debt
   or cash endpoint. Review debt principal, fee, and signed debt balance.
3. **Manual-value asset** — Create a synthetic CNY pension with Manual Value
   tracking. Record direct Money In with the contribution reason, then
   Money Out and an independent value update. From the pension, transfer
   CNY 5 in from Bank B and then back out to Bank B. Each transfer should
   produce two equal and opposite internal-transfer effects. Check the
   signs, locked endpoint, and both same-currency previews.
4. **Balance and holdings cash** — Start a transfer from each kind of cash
   account. Switch its direction, verify which endpoint stays fixed, and
   confirm the picker excludes the same account and liabilities. Use the
   CNY → USD example above to inspect the separate received amount and
   source-currency fee. Open borrow and repayment from eligible cash
   accounts. Verify cash balance adjustment and FX remain available on
   holdings-mode cash, including Cash on Hand.
5. **Investments** — With the `investment-trades` ledger, check that Record
   offers buy, sell, dividend, opening holdings, transfer, and adjustment
   when their instruments, positions, and peers are available. From an
   account with Synthetic Equity A, transfer 0.25 units to Synthetic
   reserve brokerage. Using Ledger Activity, add or remove 0.125 units.
   Check the source holding, distinct destination, unchanged cash, and
   quantity-only resulting endpoints. Confirm that Cash on Hand, archived
   instruments or accounts, and managed positions are excluded from
   inappropriate actions.
6. **Repayment detail layout** — On `activity-funding`, rename QA USD Cash to
   `合成测试备用金账户 Synthetic Reserve Funding Account 北区` and Credit card
   to `合成卡 QA Card`. Add USD 123456789012.3456 to the cash account and make
   the repayment described above. Check that both account links start
   on the label's line, show the account name, wrap within the right
   column, and navigate from a continuation line and the keyboard. In
   Resulting Balances verify the labels, shared trailing edge, exact
   tooltip and selectable value for both accounts in compact and split
   detail views. Check the instrument and labeled quantity after a
   position transfer. The geometry test forces widths at and below the
   balance layout boundary.

A separate window test resizes an open record from the full-page detail to
the split pane and checks the card insets in both. It also checks the wide
list headers and the signed amount and short account name in both list
layouts. The Swift model tests check both sides of a currency exchange,
positive and negative monetary tones, and the default color for transfers
and holding quantities.

## Native Investment Assets QA

The focused bridge check uses the production Swift clients and Go activity
plans with separate complete, partial, empty, and trading ledgers:

```sh
scripts/tests/test-native-investments
```

For real-window evidence, build the fixed NestSaldo QA bundle. Prepare a fresh
run and select the cases required for this change:

```sh
qa_run="$(scripts/qa/native-accounts-qa prepare investments investment-trades)"
scripts/qa/native-accounts-qa run \
  "$PWD/.build/native-accounts/Build/Products/Debug/NestSaldo QA.app" \
  "$qa_run" complete partial investment-trades empty zh-Hans zh-Hant ja
```

Complete has CNY 60 of known instrument value, CNY 40 brokerage cash and
two priced positions. Use Partial to verify the known subtotal and the
unpriced position. The priced instruments have twelve manual observations
each. Open a holding by instrument ID from its account and verify the links
between the instrument, account and related ledger activity. Check the
compact list and detail navigation as well as the wide table.

Investment Trades adds an empty Synthetic reserve brokerage to the complete
ledger. For Synthetic Equity A in Savings at Broker A, review a buy of
0.5 units for CNY 12.3456 plus CNY 0.6543 fee. Cancel once and compare the
readbacks. Confirm the buy, then sell 0.25 for CNY 6.4321 with a CNY 0.4321
fee and record a CNY 1.2345 dividend. This leaves CNY 34.2346 cash and
1.25 units in Savings. Import 0.75 units of the same instrument in the
reserve account at original unit cost CNY 7.5001, transfer 0.25 units from
Savings to the reserve, and add 0.125 units at CNY 8.125 cost there. The
positions end with 1 unit in Savings and 1.125 in the reserve. The three
position operations do not move cash.

Run `scripts/qa/native-accounts-qa readback` with distinct labels around preview
and confirmation. It records holdings, quantity observations, quote source
and timestamp, exact trade effects, cash values and activity receipts.
Keep native screenshots and the bridge results with the run evidence.

## Native Data Maintenance QA

The focused checks use the production Swift/C/Go paths and isolated
synthetic data. No provider credentials are needed for these cases.

```sh
scripts/tests/test-native-maintenance

qa_run="$(scripts/qa/native-accounts-qa prepare maintenance maintenance-manual maintenance-blocked maintenance-snapshot)"
scripts/qa/native-accounts-qa run \
  "$PWD/.build/native-accounts/Build/Products/Debug/NestSaldo QA.app" \
  "$qa_run" maintenance-manual maintenance-manual-reopen maintenance-blocked maintenance-snapshot

scroll_run="$(scripts/qa/native-accounts-qa prepare maintenance-scroll maintenance-scroll maintenance-snapshot)"
scripts/tests/test-native-overview "$scroll_run" "$PWD/.build/native-overview" maintenance-scroll
```

The `maintenance-scroll` cases require a macOS GUI session. They verify the
single Data Health, Instrument Quotes, and FX Rates switcher, page scrolling,
and the repair progress shown in Data Health. They also check that task detail
rows stay adjacent when scrolling across the section boundary. Use a fresh
`maintenance-snapshot` fixture for the repair progress case, which confirms a
local repair.

Use the health scan to find the exact target IDs and civil dates in each
run's `*-go.json` evidence. The manual ledger has a missing CNY instrument
price and a missing EUR-to-CNY rate. Review and cancel before submitting
any work. Save the instrument as CNY 7.1256 on the missing price date.
Recheck and verify the EUR gap remains. For a partial local repair, confirm
only a reviewed plan that shows zero provider requests. Then record EUR
to CNY 8.1234 at the opening anchor date given by the scan. Verify the
direction before saving. Recalculate the outdated closed dates, check
the complete CNY 284.5936 net worth, then reopen the same ledger.

The blocked ledger holds one unpriced Agent-only instrument. Verify that
the health detail keeps the gap visible without offering an automatic
repair or manual substitute. The snapshot ledger has one outdated,
fully priced date after correcting Equity A from CNY 20 to CNY 20.25.
Review that date and cancel, then create a fresh review and confirm
exactly that day. Recheck its health and verify the new snapshot revision
changes the net worth from CNY 115 to CNY 115.25.

Use `scripts/qa/native-accounts-qa readback` around preview, cancellation,
writes and reopening. It records quote IDs and sources, retained FX
direction, snapshot state and revisions, and ledger rows for comparison.
The focused Go tests use deterministic fake providers for bounded partial
outcomes. Provider behavior on the network has separate acceptance.

## Native Wealth Reports QA

Run the report checks on isolated ledgers with the pinned Go toolchain.

```sh
(cd backend && go test -mod=readonly -count=1 -run '^Test(WealthReport|AnalysisOriginAfterSkippedDate|StartReportsStopsExistingWorker|ReconciliationPreviewsPreserveWealthReportFreshness)' ./internal/application ./internal/infrastructure/sqlite ./cmd/nestsaldo-bridge ./internal/desktopapi/reconciliation)
scripts/tests/test-native-wealth-reports
```

The automation checks cover both switches, ledger midnight, ten years of
calendar windows, cancellation, retry, overlapping requests, source conflicts,
switching ledgers and same-path restore. The Swift checks use the preference
patch, reopen the session, post CNY 7.89 and verify V1 and V2. They also
reject a generation request selected before reopening the same path.

For the real settings and reports pages, seed a fresh `return-trend-scroll`
fixture under `"$qa_run"` (via `native-overview-qa-seed -dir "$qa_run/return-trend-scroll" -scenario return-trend-scroll`,
or via `launch-native-overview-qa`) and run the following on a logged-in Mac.

```sh
scripts/tests/test-native-overview "$qa_run" "$PWD/.build/native-overview" wealth-reports
```

The test checks both switches, discards an update edit, saves automatic
creation and waits for a monthly V1 without clicking a report row.

The Go tests cover attribution by currency, incomplete data, comparisons,
archive rollback and backup restore. They also exercise a same-day account
archive with offsetting cash flows, a clock rollback into a published period,
a skipped civil date and a damaged retained version inside a valid backup.
The latter must fail before a restore replaces the existing ledger.
The hosted `OverviewTests` suite checks the week filter after a preference
change, which weeks a batch selects, following the latest version and the
account-scope warning. The [Swift bridge checks](../../macOS/Checks/WealthReportsBridgeChecks.swift)
run without a window. The runner compares financial facts before and after
each case except fixture setup and the explicit backfill.

- The 2024 case generates the year first. Posting CNY 12.3456 on 29 February
  leaves January at V1 and flags the affected week, February, March, Q1 and
  the year from that date. Updating one report leaves the others pending.
  Repeating an unchanged report keeps its version. After reopening, March V2
  has CNY 12.3456 more at both boundaries and zero net change. Each version
  retains its own February comparison. Neither claims a six-month average.
- Assertions cover recorded savings rates, income by account, weekly rankings,
  monthly contributions to Q1 and an annual trend with 366 days, 12 monthly
  contributions and four quarterly contributions.
  Switching to Sunday weeks keeps the saved Monday week readable.
- A separate `report-topics` ledger records a CNY 1,250 loan, full repayment,
  CNY 2.50 of interest or fees and an internal transfer of CNY 350.0156.
  Check the generated and archived annual report for CNY 10,097.50 in
  positive assets, one paired transfer, independent household and native
  debt totals, and three milestone dates. Only the setup case writes
  transactions in this ledger.
- Weekly previews save no version. `asset-changes-balanced` checks CNY 270
  for the household, CNY 84 and USD 31 in original currencies, both legs of
  the USD 3 to CNY 15 exchange, its single appearance in each currency
  ranking and quote IDs. It also checks USD 31 against its CNY 186
  allocation. `partial` checks the known
  CNY 115 subtotal, EUR 20 without a rate, USD −1 debt and a missing price
  alongside a genuine zero. Other cases check household attribution gaps,
  local midnight, exclusion of today and the first ledger day.

Run the following window checks separately on a logged-in Mac. Follow the
[QA process and isolation instructions](../development.md#build-the-debug-qa-app)
and use a fresh synthetic ledger for each case.

1. Open **Wealth reports** for the week containing yesterday on
   `asset-changes-balanced`. Switch between **Household total** and USD,
   inspect both exchange legs and check **Valuation sources**. On `partial`,
   verify that EUR remains visible and the household total is marked partial.
   On `accounts-empty`, verify that generation is unavailable.
2. On `return-trend-scroll`, save a closed week. Under **Generate reports…**,
   select missing weeks, stop after a report and resume. Check the saved
   count against the selection and repeat generation to verify that versions
   stay unchanged. Check the monthly, quarterly and annual tabs, trend
   tables, comparison dates and VoiceOver labels in a narrow window.
3. On a fresh `return-trend-scroll`, save three consecutive closed weeks.
   Record income on **Zero balance** in the middle week. Check the posting
   date and reason in the list, detail and **Review reports…** preview.
   Only the middle and last weeks should be pending. Recalculate and reopen
   the ledger. Expect V1, V2 and V2 with no pending reports. Use **Compare
   versions** to check the later week's opening balance. Trace the middle
   week's new income to the current ledger.
4. On another `return-trend-scroll` fixture, use the zero-balance account
   for a CNY 10,320.10 deposit. Add a CNY loan, draw and repay CNY 1,250
   with CNY 2.50 of costs, and transfer CNY 350.0156 to a savings account.
   Use distinct closed days in the same year. In the annual household
   report, switch between class, institution and currency. Inspect the
   loan entries, transfer legs and threshold date. The USD view should
   retain the credit card and omit CNY transfers and household milestones.
   The native CNY view should retain the transfer and omit USD debt.
   Repeat with a fresh ledger in a second window size and appearance.

### Household workflow regression checks

Use a fresh synthetic ledger for each case and close the QA process between runs.

- Create two members and open the first account directly from Overview. With an
  opening balance of CNY 100,000 split evenly, check both CNY 50,000 amounts
  before confirming. Follow a member from Overview and verify their CNY 50,000
  share and the CNY 100,000 account total. Check a custom split and a sole
  owner. A first-day ledger has no previous month link.
- In `return-trend-scroll`, use Bank B to record CNY 8,000 of income five days
  before the previous month ends. Confirm the preview classification and the
  saved monthly income. Compare the last day with the day four days earlier
  in both orders. Asset Changes should exclude the income and show zero
  change. Switch to Return analysis and check the same range.
- Repeat with Other selected, save the report and correct the reason to Income.
  Return to the middle of the report and update from its verification banner.
  Check CNY 8,000 more income and unchanged closing net worth. Choose USD and
  a different chart metric, then step to the next period and back.
- Save a report, preview reconciliation for Bank B and cancel. Refresh and
  check that the version remains verified. Start a session, return to the
  list and check one open row. Select All to include it in history.
- On `partial`, open the repair plan and follow a manual input action. Check
  the instrument and date before cancelling. Confirm that full rebuilding
  has a separate review step.

## Native Wealth History QA

Run the production Swift/C/Go checks with the small synthetic ledgers:

```sh
scripts/tests/test-native-wealth-history
```

For real-window evidence, use the fixed NestSaldo QA bundle:

```sh
qa_run="$(scripts/qa/native-accounts-qa prepare wealth-history wealth-boundary maintenance-snapshot)"
scripts/qa/native-accounts-qa run \
  "$PWD/.build/native-accounts/Build/Products/Debug/NestSaldo QA.app" \
  "$qa_run" complete partial wealth-boundary wealth-boundary-narrow maintenance-snapshot empty
```

Use the actual civil labels in `results/*-before.json`. The last two stored
days in Complete are CNY 114 and 115. Compare them, select each day on the
chart, then change the date directly and check the chart selection. Inspect
the manual Equity A price and its reference date. Changing a supported
category or row filter should preserve the date selection and household
totals.

The last stored day in Partial has CNY 115 known net worth and two missing
inputs. The Equity without a quote and EUR 20 without FX must retain their
separate reasons. The unchanged Zero balance row is hidden in Wealth History.
Open it in Accounts to verify the recorded zero. Compare the earlier and
later partial-fixture dates and check that Foreign cash has no earlier
observation. Check the net-worth line gap and the uninterrupted liability
series.

Wealth Boundary places CNY cash additions either side of a midnight in
Pacific/Kiritimati while both timestamps share the same UTC date. Its four
closed-day totals are CNY 0, 12.3456, 12.3457 and 12.3457. Compare the first
two closes to see the recorded zero on the opening cash row. The separate live
total is CNY 17.3458. Check the closed-day comparison, comparison with Current,
and narrow date selection on the same ledger.

Maintenance Snapshot has an outdated stored CNY 115 revision 1 and corrected
quote facts that replay to CNY 115.25. Inspect the closed day, its series point,
and the stored snapshot status. Compare labeled readbacks before and after
the visits. The bridge check also compares digests of source facts, snapshot
rows and dirty state and verifies SQLite integrity.

## Native asset chart smoke checks

Prepare the synthetic layout and analysis ledgers for the fixed QA bundle:

```sh
qa_run="$(scripts/qa/native-accounts-qa prepare asset-charts asset-chart-layout asset-changes)"
scripts/qa/native-accounts-qa run \
  "$PWD/.build/native-accounts/Build/Products/Debug/NestSaldo QA.app" \
  "$qa_run" asset-chart-layout asset-chart-layout-narrow asset-changes
```

- **Accounts**. Open Savings at Broker A. The fixture has eleven valued
  positions and one cash sleeve. In each grouping, check seven slices plus
  Other. The full data table has twelve detail rows and nine type rows.
  The account total is CNY 1,795.25 in both views. Other is CNY 126.25 by
  holding or cash and CNY 66.00 by type. Hover Other and select it with the
  legend. Select a folded position in the table and check the Other highlight.
- **Wealth History**. Select the latest closed date and open Asset
  Concentration by individual asset. The largest tile is CNY 720 and the
  smallest is CNY 0.25. Compare wide light and narrow dark windows. Check
  wrapping for the long CJK and Latin names, percentages on tiles with room,
  name-only short tiles, and hover and data-table access to tiny tiles. At
  400–600 points of content width, open a data row’s details using the keyboard
  and VoiceOver and verify the share is read with its label. In a chart with an
  original-currency column, check the same interaction for the original value.
  Drill down and select the prior day to check the date and positive-asset subtotal.
- **480 pt Wealth History window**. With `asset-chart-layout-narrow`, resize
  the outer window to 480 pt, keep the sidebar collapsed, and open Wealth
  History → Asset concentration → By asset class → Data Table. Click a row
  name such as Cash or Stocks to select it. Confirm the name, full amount and adjacent
  details button are all visible before and after selection. Repeat on the
  other row without panning horizontally. Press Return with the selected row
  focused. The detail opens and shows the Share label and percentage for that
  row. Check that VoiceOver names the adjacent button "View details · Cash"
  or "View details · Stocks" (or the localized equivalent). Press Escape,
  then choose Copy Data and paste into a scratch document. The header and
  selected row include Share and Quality. Widen the window until the native
  table returns and check its headings, row order, and selected-row export.
- **Asset Changes**. On the asset-changes ledger, choose a range with several
  closes. Scroll past the summary, attribution and categories, set Trend to
  Monthly and continue to Asset Structure. Inspect daily dates and coverage
  in the structure data table. Switch
  amount and share, check the asset currency filter and cash toggle, then
  return to Trend and check that Monthly is still selected.
- **Return analysis**. Use return-trend-scroll and apply a one-week range.
  Scroll past the trend and contributions. Open a closed day in the calendar
  outside that week. Dismiss the detail, browse to the previous month and
  switch to year and back. Check the toolbar range after each step. Analyze
  the displayed month and check the summary, closed dates and retained filters.
- **Workspace alignment**. In a graphical session check 480, 1050, 1600 and
  1920 pt widths. Toggle the sidebar, compare the toolbar and filter edges
  with the content, and check the rightmost scrollbar on Overview, reports,
  history, both analysis pages, Maintenance and all six Settings sections.
  Check list and detail scrolling independently in split layouts. Compare
  the Ledger header and row edges with a short reconciliation list and
  activity-scroll, using both legacy and overlay scrollbars. Repeat after
  resizing, closing details and returning from another page.

## Native first-launch QA

Generate a native backup from the isolated Local Data fixture, then use its
reported run directory to run the focused onboarding scenarios:

```sh
scripts/tests/test-native-local-data
scripts/tests/test-native-onboarding "$PWD/.build/native-onboarding" all \
  "$PWD/.local/native-local-data/<reported-run>/complete/Verified.nestsaldo-backup"
```

The launcher uses the fixed QA bundle and a new synthetic directory for each
case. It verifies the backup's fixture identity before starting the app.
The suite exercises creation, invalid input, reopening, recovery preview
and cancellation, and installing the verified backup. It records the four
languages, light and dark appearance, narrow-window screenshots, SQLite
readbacks and QA process cleanup. Select `create`, `startup-error`,
`recovery`, or `localization` to rerun only that group.

## Native analysis checks

The focused Swift clients compare Overview, Asset Changes and Return Analysis
with the linked Go service. Run from the repository root:

```sh
scripts/tests/test-native-overview-parity
scripts/tests/test-native-asset-changes
scripts/tests/test-native-return-analysis
```

On the synthetic analysis ledgers, compare the exact values and coverage.
Exercise a complete range, missing and true-zero values, and a mixed-currency
scope. Follow a contribution to the filtered ledger and return to the same
analysis. Treat materialized closed-day snapshots separately from source
activity and quote facts when comparing the ledger before and after a read.

On Partial, select its last two closed days in Asset Changes. The opening
card shows CNY 112. The closing and net change cards use the existing empty
amount style. The closing chart point and driver details retain their known
amounts, with a CNY 115 closing subtotal. The waterfall has no reconciliation
gap. On the balanced asset-change ledger, the complete flat day shows an
actual CNY 0 change.

On the same partial range, Return Analysis reports CNY 3 of supported
return with one rated day out of two. The later day has a rate gap. On
the balanced ledger's flat day, select the USD cash account in original
currency and check USD 0 return with an unavailable rate. Select the funded
USD brokerage with cash excluded and verify its USD 0 return and 0% rate.
The previous porting notes and acceptance examples remain available in the
[pre-consolidation documentation](https://github.com/MnemosyneLab/NestSaldo/tree/3f0d0d565916ed628dcf6a08222213cf440256f85cbf2a4c30b8192fb887c06a/docs/native).

### Compact analysis amounts

On the Mac QA host, run the formatter checks and the two window sizes from the
repository root. The fixture supplies the same synthetic transactions to both pages.

```sh
scripts/tests/test-native-catalog
qa_run="$(scripts/qa/native-accounts-qa prepare compact-amounts asset-changes-compact)"
scripts/tests/test-native-overview "$qa_run" "$PWD/.build/native-overview" analysis-amounts
```

For interactive checks with the same QA app and fixture:

```sh
scripts/qa/native-accounts-qa run \
  "$PWD/.build/native-overview/Build/Products/Debug/NestSaldo QA.app" \
  "$qa_run" asset-changes-compact asset-changes-compact-narrow
```

- **Asset Changes**. On the default range, the total change is `+CN¥ 24.40B`
  and the ending value is `CN¥ 24,401,229,284.46`. In Drivers, check fees
  (`−CN¥ 1.23K`), external flows (`+CN¥ 1.23M`), and price change (`+CN¥ 2.00B`).
  Check the waterfall hover card and Data. Hover a value in Data or use Copy
  Data to read the exact fee (`-1234.56 CNY`) or flow (`1230512.02 CNY`).
  In Trend, compare Net worth with External flows. Check the selected period,
  available category totals, and a driver detail.
- **Return Analysis**. Switch from Asset Changes to Return analysis in In-depth analysis to
  carry over the range. Expect `+CN¥ 4.40B` for the return amount and
  `CN¥ 24,401,229,284.46` under Opening and closing invested value. Hover the
  return amount for `4400000007 CNY`. Check the cumulative and daily trend
  hover cards, Calendar cells and Data, and the Contribution amounts and drill-downs.
  Hover the amount column or use the chart's Copy Data to read full precision.
  VoiceOver also reads exact monetary values on the trend marks and calendar cells.
- In the narrow window, check that the prefix, sign and suffix remain readable
  in headers, the calendar and tables. Repeat with Chinese or Japanese and
  with a decimal comma. Verify the Overview net worth still shows the full
  ending value and that rates and shares retain their existing displays.

## Credit card overpayment

In the QA app, create a new USD household in an isolated run. Use a bank
account with 3,000 USD, a credit card with 800 USD owed, and a loan with
zero owed. Choose posting dates after the Starting point. Use separate
closed days for the two rows around the first overpayment so they can be
compared in Wealth History. The Go test uses September 25, 2026 as its
Starting point and advances the synthetic clock after each posted row.

| Record | Bank | Signed card balance | Assets | Liabilities | Net worth |
| --- | ---: | ---: | ---: | ---: | ---: |
| Starting balances | 3,000 | −800 | 3,000 | 800 | 2,200 |
| Pay 100 | 2,900 | −700 | 2,900 | 700 | 2,200 |
| Pay 700 | 2,200 | 0 | 2,200 | 0 | 2,200 |
| Card purchase 800 | 2,200 | −800 | 2,200 | 800 | 1,400 |
| Pay 1,000 | 1,200 | +200 | 1,400 | 0 | 1,400 |
| Pay 100 with a fee of 5 | 1,095 | +300 | 1,395 | 0 | 1,395 |
| Card purchase 300 | 1,095 | 0 | 1,095 | 0 | 1,095 |
| Pay 200 | 895 | +200 | 1,095 | 0 | 1,095 |
| Card purchase 250 | 895 | −50 | 895 | 50 | 845 |
| Merchant refund 150 | 895 | +100 | 995 | 0 | 995 |
| Return 40 with a fee of 2 | 933 | +60 | 993 | 0 | 993 |
| Return 60 | 993 | 0 | 993 | 0 | 993 |

1. Open Ledger → Record and repeat representative records from Accounts →
   the card → Record. When paying 1,000, check the full payment and the
   separate card and bank changes in the review. Verify **Debt paid off**
   and **Overpayment**. Confirm, then open the recorded item and check the
   source → destination direction, both resulting balances and the card
   state. On a zero balance look for **Settled** in account and ledger
   details. Repeat the menu, preview, and detail checks in Simplified Chinese.
2. With 100 in overpayment, attempt to return 101 and inspect the error.
   Verify all balances and the activity count before retrying with 40.
   At bank balance 1,200, try a card payment of 1,200 plus a fee of 1.
   Also try paying the zero-balance loan and selecting a different-currency
   bank. Verify that each rejected action leaves balances and history intact.
3. In Wealth History compare the last debt day with the first overpayment
   day. The card moves from the liability category into the asset category
   and concentration without changing household net worth. Under Asset
   Changes, repayments and returns leave principal out of income and
   investment return. Merchant refunds offset spending and fees remain separate.
4. In a card reconciliation, with 60 overpaid, try **Confirm as matched**.
   In Details, verify that entering a statement debt of `-60` matches
   without an explanation. Enter a negative target as a direct adjustment,
   verify the signed account preview, then check the refreshed item and
   preserved earlier attempts. Restore the target to zero and quick-confirm
   it. Finish the session and verify its saved evidence and edit protection.
5. After the full return, try adding a card purchase dated between the
   two returns. The purchase must be rejected if it leaves the second return
   underfunded. Use a separate fresh run to verify ordinary cash advances:
   a 250 draw against a 200 overpayment creates 50 owed and deposits 250.
   Reverse it and verify both balances. Close the QA instance and verify exit.

The focused Linux checks use separate synthetic fixtures. The closed-day
trend regression starts with assets of ¥2,000 and debt of ¥800. Paying ¥1,000
with no fee closes at assets of ¥1,200, debt of ¥0 and unchanged net worth of
¥1,200. Buying ¥250 on the following day closes at ¥1,000 of assets and ¥50
of debt, for net worth of ¥950.

```sh
(cd backend && go test -short -run 'TestCreditCardOverpayment|TestCardPurchaseAndRefund|TestDesktopReconciliationLiability' ./internal/...)
(cd backend && go build -buildmode=c-shared -o /tmp/libnestsaldo-card.so ./cmd/nestsaldo-bridge)
python3 scripts/tests/test-credit-card-overpayment-bridge.py /tmp/libnestsaldo-card.so
```

On the Mini, the `ledger-entry` scope of `scripts/tests/test-native-overview`
also runs the Swift presentation and picker tests. Use the existing
[native QA setup](../development.md#build-the-debug-qa-app).

## Documentation screenshots

Repository screenshots under `docs/assets/screenshots/` must be captured on
macOS from an isolated synthetic ledger (never real household data and never
synthetic mockups):

1. Build the Debug QA app and launch against a freshly seeded `complete` (or
   `report-history`) synthetic fixture at the standard `1050×790` window size
   in English Light mode.
2. Capture WindowServer PNGs (or set `NESTSALDO_QA_CAPTURE_PATH` for automated
   QA checks) for:
   - `overview.webp`: Overview balance sheet and net-worth trend (`⌘1`).
   - `asset-flow.webp`: Overview asset flow Sankey diagram (`⌘1`, scrolled to
     asset composition).
   - `wealth-reports.webp`: Insights → Wealth reports (`⌘6`) showing a closed
     monthly report with household and original-currency summaries and waterfall
     attribution.
   - `return-analysis.webp`: Insights → In-depth analysis → Return analysis
     (`⌥⌘8`) scrolled to the Return Calendar.
3. Convert captures to lossless or high-quality WebP (`cwebp -q 90`) and update
   the version captions in `README.md` and `docs/native/workflows.md` in the
   same commit. Close the QA process and verify exit before finishing.
