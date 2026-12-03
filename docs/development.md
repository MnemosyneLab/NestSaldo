# Local development

Install Go as pinned in [backend/go.mod](../backend/go.mod) and select Xcode
27.2 or a compatible full Xcode installation. The native App and Go archive
target Apple silicon (arm64) and macOS 27.0 or later. Native acceptance
currently covers macOS 27.2.1. Use `GO_EXECUTABLE` to point the Xcode build
phase to Go when it is installed outside the standard Homebrew or Go paths.

## Package a local Release app

From the repository root, run:

```sh
scripts/build/macos-build package
scripts/build/macos-build package --qa
```

By default, `package` builds `dist/Nestworth.app` with the bundle ID
`com.mnemosynelab.nestworth`. Use `--qa` to build `dist/Nestworth QA.app` with
the bundle ID `com.mnemosynelab.nestworth.qa`. Each app uses its own bundle ID
as its default Application Support directory name.

Both variants use the shared Xcode scheme in Release mode with ad hoc signing.
The script verifies the bundle and its signature before replacing the selected
app. Each run cleans up its temporary Xcode build directory and reuses the Go
build and module caches in `.build/` by default.

## Clean local build outputs

```sh
scripts/build/macos-build clean               # Preview
scripts/build/macos-build clean --apply       # Remove build outputs and keep Go caches
scripts/build/macos-build clean --all --apply # Also remove the repo-local Go caches
```

The cleanup scope is the repository's `.build/` directory. Package the app
again after a full cleanup to regenerate the build caches. Finish any manual
Xcode or test builds before running cleanup. Keep packaged apps in `dist/`
and QA data in `.local/`.

## Native overview QA

Run the following from the repository root. Start each run with a fresh,
isolated directory. The seed command refuses to open an existing directory.

```sh
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
mkdir -p .local/native-overview
qa_run="$(mktemp -d "$PWD/.local/native-overview/run.XXXXXX")"

for scenario in complete partial empty; do
  (cd backend && GOWORK=off go run -mod=readonly ./cmd/native-overview-qa-seed \
    -dir "$qa_run/$scenario" -scenario "$scenario") > "$qa_run/$scenario.json"
done

xcodebuild -project macOS/Nestworth.xcodeproj -scheme 'Nestworth QA' \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$PWD/.build/native-overview" build

scripts/qa/launch-native-overview-qa \
  "$PWD/.build/native-overview/Build/Products/Debug/Nestworth QA.app" \
  "$qa_run/complete" light normal
```

The launcher checks the QA bundle ID and the synthetic fixture marker. It
sets `NESTWORTHUI_DATABASE_PATH` and `NESTWORTHUI_SETTINGS_PATH` to the
verified files. Pass `dark narrow` for the compact dark window, or use
`"$qa_run/partial"` for the incomplete ledger. A direct launch with neither
override uses the bundle-specific Application Support directory. Always
supply both overrides in QA so each scenario uses its own synthetic paths.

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
(cd backend && GOWORK=off go test -mod=readonly ./...)
(cd backend && GOWORK=off go vet -mod=readonly ./...)
scripts/tests/test-native-bridge "$qa_run"

scripts/tests/test-native-overview "$qa_run" "$PWD/.build/native-overview"
```

The C test compares actual ABI reads with the decoded Go DTOs and checks that
the database and preferences bytes remain unchanged. It also exercises
invalid arguments, response ownership and concurrent session shutdown.
The macOS tests compare accessible amounts, coverage, dates, and account
identity with Go, exercise empty/error/retry states, check routing from both sidebar widths,
and verify the three original PNGs in
`"$qa_run/screenshots"`. The Debug QA app captures its own visible window at
backing resolution. The test launcher supplies the isolated file paths through Launch Services
and the UI tests attach to the running QA bundle. A logged-in graphical macOS
session is needed. The QA app now supports directory writes, preference changes and local maintenance on the isolated ledger.

Keep QA files under `.local/` and generated build output under `.build/`.
Format changed Go files with `gofmt`.


## Isolated component tests

The native UI runner selects one synthetic fixture per test in Debug QA builds.
Use **Open test fixture** during a configured run. The account confirmation simulates its first retry and saves
only to view state. The ledger table samples contain 500 and 5,000 entries.

Run the standalone model checks with or without Go QA readbacks:

```sh
scripts/tests/test-native-catalog
scripts/tests/test-native-catalog "$qa_run"
```

Use the Xcode overview test command above for the native account and ledger
UI scenarios. Use the same signed QA build and window size when comparing
table sizes. Record the sample size, filter, native scroll, and sampled peak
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
Simplified Chinese, Traditional Chinese and Japanese:

```sh
scripts/tests/test-native-overview "$qa_run" "$PWD/.build/native-overview" charts
```

For a targeted run, replace `charts` with `hover`, `waterfall`, `calendar` or `sankey`.
The English `hover` cases cover bars, trend gaps, the donut center and the
selected date in Wealth History.
An optional fourth argument selects `en`, `zh-Hans`, `zh-Hant` or `ja`.
Window captures are written to the run’s `screenshots/` directory. If the
host fails to capture WindowServer screenshots in XCTest, set
`NESTWORTHUI_QA_SKIP_SCREENSHOTS=1`. The hover assertions then still run and
the isolated QA app writes view-cache captures. Such captures do not
represent all compositor effects.

Investment Assets and Market Data Maintenance will use an
import review when their file inputs and validation results are available.
Transactions and Tasks & Checks will use the evidence and review components
when those routes expose detail, confirmation and retry.

## Native Directory and Settings QA

The [capability comparison](native/native-directory-settings.md) covers the two pages.
Use a freshly seeded complete ledger for each UI suite. Directory and Settings
each have a write case and a separate process that verifies the saved state.

```sh
scripts/tests/test-native-overview "$qa_run" "$PWD/.build/native-overview" directory
scripts/tests/test-native-overview "$qa_run" "$PWD/.build/native-overview" settings
```

Run the `appearance` scope on a fresh fixture to check immediate appearance
and accent changes while a date format edit is pending. Its second launch
verifies the saved choices in a narrow window.

Use `NESTWORTHUI_QA_ONLY_CASE` to repeat one UI method and retain earlier logs
and result bundles. The QA launcher uses the saved appearance by default. An explicit `system`,
`light` or `dark` argument provides a per-launch override. Set `NESTWORTHUI_QA_LANGUAGE`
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
  "$PWD/.build/native-accounts/Build/Products/Debug/Nestworth QA.app" \
  "$qa_run" empty complete reopen partial zh-Hans zh-Hant ja
```

For this bundle path, build the shared **Nestworth QA** scheme with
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

## Native Ledger Activity QA

The bridge check runs the production Swift client against the linked Go
archive. It uses a fresh synthetic ledger and a second process for
persistence verification.

```sh
scripts/tests/test-native-ledger-activity
```

For real-window checks, reuse the fixed QA bundle and the Accounts runner
with a fresh run label:

```sh
qa_run="$(scripts/qa/native-accounts-qa prepare activity activity-page activity-funding)"
scripts/qa/native-accounts-qa run \
  "$PWD/.build/native-accounts/Build/Products/Debug/Nestworth QA.app" \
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

## Native Investment Assets QA

The focused bridge check uses the production Swift clients and Go activity
plans with separate complete, partial, empty, and trading ledgers:

```sh
scripts/tests/test-native-investments
```

For real-window evidence, build the fixed Nestworth QA bundle. Prepare a fresh
run and select the cases required for this change:

```sh
qa_run="$(scripts/qa/native-accounts-qa prepare investments investment-trades)"
scripts/qa/native-accounts-qa run \
  "$PWD/.build/native-accounts/Build/Products/Debug/Nestworth QA.app" \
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
  "$PWD/.build/native-accounts/Build/Products/Debug/Nestworth QA.app" \
  "$qa_run" maintenance-manual maintenance-manual-reopen maintenance-blocked maintenance-snapshot
```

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

## Native Wealth History QA

Run the production Swift/C/Go checks with the small synthetic ledgers:

```sh
scripts/tests/test-native-wealth-history
```

For real-window evidence, use the fixed Nestworth QA bundle:

```sh
qa_run="$(scripts/qa/native-accounts-qa prepare wealth-history wealth-boundary maintenance-snapshot)"
scripts/qa/native-accounts-qa run \
  "$PWD/.build/native-accounts/Build/Products/Debug/Nestworth QA.app" \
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
separate reasons. Zero balance has an actual zero. Check the net-worth line
gap and the unchanged known liability series.

Wealth Boundary places CNY cash additions either side of a midnight in
Pacific/Kiritimati while both timestamps share the same UTC date. Its four
closed-day totals are CNY 0, 12.3456, 12.3457 and 12.3457. The separate live
total is CNY 17.3458. Check the closed-day comparison, comparison with Current,
and narrow date selection on the same ledger.

Maintenance Snapshot has an outdated stored CNY 115 revision 1 and corrected
quote facts that replay to CNY 115.25. Inspect the closed day, its series point,
and the stored snapshot status. Compare labeled readbacks before and after
the visits. The bridge check also compares digests of source facts, snapshot
rows and dirty state and verifies SQLite integrity.

## Native first-launch QA

Generate a native backup from the isolated Local Data fixture, then use its
reported run directory to run the focused onboarding scenarios:

```sh
scripts/tests/test-native-local-data
scripts/tests/test-native-onboarding "$PWD/.build/native-onboarding" all \
  "$PWD/.local/native-local-data/<reported-run>/complete/Verified.nestworthui-backup"
```

The launcher uses the fixed QA bundle and a new synthetic directory for each
case. It verifies the backup's fixture identity before starting the app.
The suite exercises creation, invalid input, reopening, recovery preview
and cancellation, and installing the verified backup. It records the four
languages, light and dark appearance, narrow-window screenshots, SQLite
readbacks and QA process cleanup. Select `create`, `startup-error`,
`recovery`, or `localization` to rerun only that group.
