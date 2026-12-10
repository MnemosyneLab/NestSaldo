# Native architecture review acceptance

The review starts at `c62f67b` (#56). The branch merges `caec265` (#58) from `main` and retains the earlier commits. The four commits cover state, shared presentation, feature boundaries, and native layout and scale. Review evidence below distinguishes executable checks from desktop cases.

| Item | Implementation and evidence | Acceptance |
| --- | --- | --- |
| 01 | `WindowRouter` owns the visit stack and delegates capture to each feature. `NestSaldoApp` already keyed the sidebar by `LedgerPaths` at the baseline. | `testWindowRouterRestoresSamePageVisitsAndKeepsSeparateWindowState`. On the QA app, open two accounts, go back and forward, and reopen a different synthetic ledger. Expect separate visits and an empty history in the new ledger. |
| 02 | `MainPage` resolves `ListDetailPresentation` from its current width. The toolbar, inspector, list controls, and accessibility visibility consume the same mode. | `testWidthBoundaryAndScopedScrollBookmark`. Drag through the split threshold with a detail open. Expect one usable close action and immediate agreement with inspector placement. |
| 03 | Ledger Activity has a filter-scoped bookmark and a separate one-shot command. Overview and Maintenance share pixel observation while preserving their different restoration behavior. | `testWidthBoundaryAndScopedScrollBookmark` and the deep-ledger QA run below. Account and report section anchors still use each feature’s IDs. |
| 04 | `WindowToolbarBridge` owns the AppKit origin probe and names the distinct title and sidebar width rules. | At 480, 1050, and 1442 pt, toggle the sidebar and Dark appearance. Drag the title and exercise the overflow menu. Expect one title and reachable actions. |
| 05 | `KeyedRead` rejects stale tickets and scopes failures and retained results. Holdings and directory clear on read. Accounts and report summaries retain matching results on refresh. | `testKeyedReadKeepsOnlySameScopeValuesAndRejectsLateResults` and the #56 holdings regression. Switch from an available range to a failing range. Expect no values labelled with the old range. |
| 06 | Ledger and Investment editors use `LedgerPlanLifecycle`. Reconciliation retains its own receipt readback and version verification. | `testPlanRetriesOnlyTheOriginalTicketAfterAnUncertainReceipt` and `testDefinitivelyExpiredPlanReturnsToDraft`. With a synthetic ledger, retry after a simulated lost receipt and verify exactly one activity for the original ticket. |
| 07 | Setup and Settings share `LocalRestoreSession` for file access and token cleanup, with their respective reopen and relaunch handlers. | `scripts/tests/test-native-local-data` plus Setup and Settings desktop cases. Cancel before confirming, inspect an invalid copy, then install a valid synthetic backup. Expect token cleanup, release of source access, and the appropriate host action. |
| 08 | The window publishes `LedgerInvalidation` with ledger identity, version, and affected scopes. The external bridge reports a ledger-wide version. Feature subscribers retain their existing edit and refresh decisions. | `testInvalidationMatchesOnlyItsLedgerAndReadScope` and `scripts/tests/test-native-external-mcp`. Expect a refresh for the affected ledger and a write receipt even if its originating view disappears. |
| 09 | Accounts, Ledger Activity, Holdings, and Checks share the filter popover layout and fixed action row. The Ledger date editor stays mounted through wide and compact calendar layouts. | `testLedgerFilterDateDraftSurvivesResizeAndEscape` exercises the production Ledger filter. Check short popovers separately. Range Apply updates the outer draft, and filter Apply commits it. |
| 10 | `EditorSheet`, `ReviewFooter`, and `FormIssueBanner` share the Ledger and Investment review layout and keyboard actions. | At 480 pt, Tab to an invalid field, press Return, and check Escape while idle, busy, and uncertain. Expect the issue to be visible, the action row to stay in view, and pending confirmation to stay open. |
| 11 | `SearchMatcher` provides phrase, AND-term, entity suffix, and system matching across search entry points. Locale and width policies are explicit. | `testSearchKeepsPageMatchingPolicies` covers accents, full width, and no automatic Simplified/Traditional conversion. Existing entity tests exercise highlight and confirmation. |
| 12 | The Ledger and Investment pickers use an account adapter with institution, group, archive state, and artwork. The shared picker consumes prepared options. | Search a synthetic pair with the same account name in different institutions. Expect both entries, readable context, and a stable selection by account ID. |
| 13 | `ClosedLedgerPeriodControl` adapts the shared closed-period context for Return Analysis and Asset Changes. Each host defines clear behavior and preset labels. | Change presets, select a custom range, then clear on both reports. Expect Return Analysis to apply its range rule and Asset Changes to return to its report default. Exercise market dates separately. |
| 14 | Chart and Sankey table descriptors drive display and copy. Percentage wins when it is the visible quantity. Cash amounts retain exact currency strings where configured. | `testChartDisplayAndExportUseTheSameQuantityAndKeepQuality` and existing TSV escaping checks. Select a row with both fields, then copy. Compare the same column across exports, including a Tab or newline in the name. |
| 15 | Chart tables and hover use the row’s quality adapter. Overview and concentration share amount/coverage mapping. | The dual-value test exercises partial plus provisional, a negative exact amount, missing, and true zero. Native QA should also check signed credit-card values and each report’s drawable policy. |
| 16 | The chart table supplies named compact title/value columns and uses `LedgerCompactRows`. The native table continues to use its normal column order. | Resize a chart table with extra columns. Expect the same compact title and amount, a working details disclosure, and unchanged wide column order. |
| 17 | `AppKitTableHost` isolates measurement, scroll policy, and its KVO lifecycle. The native first-cell probe and height fallback are retained. | macOS desktop only. Expand and collapse synthetic tables of 20, 240, and 365 rows with scrollbars always visible. Expect the page to own vertical scrolling and the final row to remain reachable. |
| 18 | `ChartCivilDay` owns shared civil-day geometry. Generic `DailyChartConnection` accepts prepared points. Net-worth valuation mapping stays in Overview, and common Money moves to financial presentation. | Existing chart geometry checks and `testChartHitTestingKeepsGapsAndDeterministicTies`. Compare Overview, portfolio, and the two analysis trends across date boundaries. |
| 19 | Trend and structure share a deterministic date index. Hover readout and persistent selection remain separate. Plot exit clears transient hover, and chart data retains its keyboard-accessible disclosure. | The date hit test covers a gap and ties. In QA, hover then click, leave the plot, and reach the data table by keyboard. Expect persistent selection and the existing treemap/Sankey drill behavior. |
| 20 | Binary lookup replaces the per-event full date scan only in date plots. Investment text measurement and native table render time require Mac profiling. | The synthetic lookup benchmark below exercises 365 and 1,460 dates. It does not measure frame time or AppKit layout. |
| 21 | `DraftDecimalCodec` separates localized drafts from exact wire values. Product and reconciliation actions return form errors when parsing fails. | `testDraftDecimalCodecSeparatesLocalizedDraftFromWirePrecision` and existing amount tests. Check Japanese yen, Korean won, French decimal input, a small rate, and malformed input. |
| 22 | `LedgerCalendarGrid`, `LedgerPickerTrigger`, `LedgerPopoverFocus`, and the range editor have separate files. #58 adds the Money In dial and independent endpoint calendars through the existing controls and IDs. | Run InputModelTests and the date/time UI methods below. Verify Escape, prior responder restoration, DST, and seconds. |
| 23 | Common review, filters, and details use shared localization keys. Concentration has singular and plural resource variants in all four languages. | `LocalizationTests` compares resource keys and placeholder arity. In English, compare count 1 and 2 in the concentration quality notes. |

## Reproducing the lookup benchmark

Run from the repository root using Swift 6.3 or Xcode’s `swiftc`.

```sh
swiftc -O macOS/NestSaldo/Components/Inputs/InputModels.swift \
  macOS/NestSaldo/Components/Charts/ChartCivilDay.swift \
  macOS/Checks/ChartHitBenchmark.swift -o /tmp/nestsaldo-chart-hit-benchmark
/tmp/nestsaldo-chart-hit-benchmark
```

Linux x86_64, Swift 6.3, optimized build, seven runs per case. The benchmark checks identical results for 50,000 lookups before timing.

| Dates | Linear median | Prepared index median | Median for 2,000 builds and lookups |
| --- | --- | --- | --- |
| 365 | 98.4 ms | 27.0 ms | 307.3 ms |
| 1,460 | 437.3 ms | 25.9 ms | 1,130.5 ms |

Build the index when plot inputs arrive and reuse it across mouse events. Use Instruments on the Mac mini to profile Holdings width measurement, 20/240/365-row disclosures, and a one-year trend. Compare CPU, allocations, and rendered interaction latency with `c62f67b` using the same fixture, language, and window dimensions.

## Native QA and remaining desktop evidence

The isolated [QA recipes](qa.md) cover seeding, process cleanup, and Accessibility permission. Use the QA bundle and synthetic database and settings. For Ledger Activity, run `scripts/tests/test-native-ledger-scroll` with the `activity-scroll` seed, then open the item with note `Synthetic scroll deposit 211` after loading 225 entries. Hover over the sidebar and navigate away and back in wide and narrow layouts. Expect the same anchor and paging state, and no scroll command on hover alone.

Use the `NestSaldo QA` scheme on Xcode 27.2 and run `NestSaldoTests` on Apple silicon. Then run `OverviewUITests/testDateTimePopoversPresentContentOnFirstOpen`, `testDatePopoverKeyboardFocusCannotReachBackgroundClock`, `testSimplifiedChineseTimeEditorsUseTwelveHourDial`, and `testReconciliationWorkbenchLayoutEscapeAndKeyboardProgress` on a graphical desktop. Exercise the layouts above with Dark appearance, Reduce Motion, keyboard navigation, and VoiceOver. Watch for duplicate accessible controls during transitions and verify the original focus returns after a popover closes.

Maintenance navigation owns visit state. Data health, market polling and snapshot execution have separate owners with window lifetime. The tests `testMarketMonitorKeepsReceiptWhenAnOlderSameJobReadReturnsNoJob` and `testSnapshotRetryResumesAtFirstUnconfirmedChunk` exercise stale reads and retry from the first unconfirmed chunk. On Mac, leave Maintenance while a synthetic snapshot is running and return. Expect progress to persist. Request stop, let the current chunk finish, then retry. Expect counts to resume without replaying committed chunks.

Seed a fresh complete fixture as described in [Native overview QA](qa.md#native-overview-qa). Run the following from the repo root on the Mac mini with that seed directory in `qa_run`. Run one isolated QA app at a time.

```sh
scripts/tests/test-native-overview "$qa_run" "$PWD/.build/native-overview" date-time
```

The date-time scope launches Ledger Activity to test Money In and the transaction date filter. Verify 12-hour and 24-hour settings on the same synthetic fixture. Use the dial and keyboard navigation, including seconds, then confirm the preview timestamp. Open Ledger Activity → Filters → Date. Set different start and end years and months, then choose dates and check the range highlight. Drag through 600 pt with the editor open, switch compact endpoints, widen again, and expect both calendars and typed dates to retain their state. Press Escape and verify the applied chip is unchanged. Apply the date draft, verify the outer filter is still pending, then apply the filter and verify the chip matches both dates.

## Searchable picker audit

Single-choice entity pickers commit on click or Return and close. Arrow keys
move the highlighted result. Escape closes the picker and restores trigger
focus on explicit dismissal. The multi-choice picker keeps its selected IDs
while search results change. Apply commits the draft to its enclosing form,
and Clear empties the draft. Cancel and Escape discard it.

| Migrated entry | Business behavior |
| --- | --- |
| Ledger Activity → Filters → Activity type | An empty selection means all types. The picker Apply updates the filter draft, and only filter Apply changes the query. |
| Accounts → Create or Edit → Owners | Ownership still requires at least one member. Custom percentages remain independent editable fields keyed by member ID. |
| Tasks & Checks → Start Reconciliation → Accounts | The picker keeps the 100-account limit. Preview and confirmation still control session creation. |
| Tasks & Checks → Investment Review → Rules → Selected investments | The rule target remains the existing list of investment IDs. |
| Investment Review → Rules → Conditions → Investment or Type | Each condition retains its existing membership operator and ID list. Previously selected unavailable investments can be removed. |

Table row selection in the Ledger catalog, account and reconciliation detail
navigation, and chart inspection keep their native selection controls. Boolean
settings, optional sections, and ownership percentage fields keep their
individual controls. Fields with a single business value, such as a transaction
account, instrument, currency, time zone or history filter, keep their
single-choice bindings.

On macOS run the `ledger-entry`, `review-filters` and `reconciliation` scopes of
`scripts/tests/test-native-overview`, using the seed each scope expects. The
`date-time` scope also runs the Money In account-picker click and keyboard
regression. With VoiceOver, verify spoken selection counts, disabled reasons,
keyboard highlight announcements, and the focus return after closing.
