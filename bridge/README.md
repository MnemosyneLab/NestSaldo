# Native C bridge

The public interface is [NestSaldoBridge.h](include/NestSaldoBridge.h). The
implementation is in [backend/cmd/nestsaldo-bridge](../backend/cmd/nestsaldo-bridge/).

## ABI version 1

- Check `NESTSALDO_ABI_VERSION` against `nestsaldo_abi_version()` when diagnosing a build
  mismatch. `nestsaldo_open` also validates the caller's expected version.
- Inputs are length-delimited UTF-8. The caller supplies readable storage for
  the duration of each call. No trailing NUL is required. Pass absolute
  database and preferences paths as absolute paths.
- Initialize each `nestsaldo_buffer` to zero before passing it as an output. On
  `NESTSALDO_OK`, reads return UTF-8 JSON encoded from the desktop portfolio DTOs.
  `nestsaldo_open`, `nestsaldo_open_management` and `nestsaldo_close` succeed with an empty
  response. On `NESTSALDO_ERROR`, decode the
  bytes as a `WireError` object with `code`, `message`, and optional `field`
  and `maxLength`. `NESTSALDO_NO_RESPONSE` means the output could not be written,
  for example because the buffer was missing or already held a response.
- Go allocates returned bytes in C memory. The caller owns them until
  `nestsaldo_release` and must release successful and failed responses. Releasing a
  zeroed buffer or releasing the same buffer again is safe. Do not copy
  owning buffers or access their bytes after release. Buffers outlive
  their session and may be released after it closes.
- Successful open returns a nonzero opaque session ID. The first close
  removes it from the registry and waits for any active read on that session
  before closing SQLite. Further closes are no-ops. Calls racing with close
  either finish or return `session_closed`. Reads on one session are
  serialized. Independent sessions can read concurrently. Use a separate
  response buffer for each concurrent call.
- The original `nestsaldo_open` opens SQLite in read-only mode, validates the
  presentation settings file and reads the ledger's FX provider and quote TTL.
  The handle keeps the valuation settings from the time it opened. Reopen it
  to pick up later preference changes. Ledgers without saved valuation settings
  use the management defaults. Trend reads use
  published closed-day snapshots and leave dirty or unpublished days as
  gaps. No network server or market refresh starts when opening a session.
- Amounts are canonical decimal strings. Parse them as strings for display,
  and use floating-point conversions only for geometry. Dates are civil
  labels. The valuation read date and the reference date ranges for market
  prices and FX are separate fields.

## Startup and onboarding

`nestsaldo_open_startup` checks the native ledger under its instance lock and returns
a handle with a JSON startup state. `ready` opens the management session below.
`empty` returns the supported currencies, default currency, resolved ledger time
zone and default civil date. The empty handle can complete onboarding or inspect,
discard and confirm a native recovery preview. Invalid files return an error.

`nestsaldo_complete_onboarding` takes a UTF-8 JSON request with a household name, base
currency and ordered member names. Optional `timezone` defaults to the resolved
startup zone. Optional `historyStartDate` (YYYY-MM-DD) defaults to the current
day in that zone. Unknown fields are rejected. The operation creates the initial history
and directory records together with the household. After creating or restoring,
close the session and call `nestsaldo_open_startup` again. Portfolio and regular
management operations return `onboarding_required` on the empty setup handle and
`restart_required` after successful creation or a terminal restore.

## Management sessions

`nestsaldo_open_management` opens one existing native ledger for the lifetime of the
window. Directory, preference, local data and external MCP calls require this
handle. Portfolio reads accept either handle. Close both with `nestsaldo_close`.
See the public headers included by `NestSaldoBridge.h` for arguments and
response ownership. Keep credential-bearing return buffers out of diagnostic logs.

Closing a management session drains accepted external MCP requests before
closing SQLite. `nestsaldo_account_recent_cash_history` accepts a positive row
limit and returns the newest observations in the same order as
`nestsaldo_account_cash_history`, including activity and product references.

`nestsaldo_account_preview_ownership` accepts the account creation request and
returns ordered ownership shares with optional pro rata opening balances in
the account currency. It does not write data. With a member filter, account list
rows include `memberBaseValue`, the signed share in household currency. It is
omitted for unavailable valuations and is a known subtotal when `complete` is
false. Account balances and institution totals retain their full values.

Go validates directory changes inside the existing application transactions.
Preference saves patch only editable fields and Go validates the merged result.
CoinGecko key calls return configuration status. External MCP connection details
require a separate request. The recovery preview token is bound to the staged
archive. A terminal recovery result requires closing the session and restarting
before any further management or portfolio operation on that handle.

### Closed valuation reports

`nestsaldo_asset_changes_summary` includes a `summaryCoverage` object with
`beginningValue`, `endingValue` and `change` fields. Each uses `ok` for a
complete amount, `partial` for a known subtotal, and `unavailable` when the
amount is absent. A partial change compares the components valued at both
ends. Period status describes attribution coverage. The bridge omits
`attributionGap` when either coverage or change is incomplete. A zero gap
is meaningful when `waterfallReconciles` is true.

Return Analysis reports a recorded zero amount with `nonpositive_capital`
when the selected cash balance is known to be zero at both closes and has
no capital flows. A day with a positive capital base and no return has a
zero rate. When there is no supported return amount, the amount is absent
and the cumulative trend has a gap. Periods can retain a linked rate on
the eligible days when the existing rate-coverage threshold is met.

When a dividend or associated fee lacks a usable exchange rate at payment
time, the return day has no rate. Its dated `issues` include an optional
`missingPaymentFxPair` (for example, `USD/CNY`) for each distinct missing
payment currency pair. The calendar and MCP `returnDays` detail retain
the same evidence. A later rate cannot fill an earlier payment gap.

### Wealth reports

The preferences snapshot exposes `autoGenerateReports` and `autoUpdateReports`
as independent booleans, both false by default. Send the strings `"true"` or
`"false"` in the existing `nestsaldo_preferences_save` patch. Reset disables
both. An enabled management session checks missing closed periods and/or
stale reports in bounded steps. Automatic publications advance only
`nestsaldo_wealth_reports_revision`, a session counter observed by the
report page independently of the ledger-wide `nestsaldo_mcp_revision`.
Close and restore drain the worker. Native generation requests stay bound
to the handle that supplied the selected periods.

A management session can call `nestsaldo_wealth_reports_list` with `weekStart`
(`monday` or `sunday`) to discover periods, including earlier saved week rules.
Pass the opaque `id` and an explicit `preview` boolean to
`nestsaldo_wealth_report_generate`. A preview uses only closed ledger days
and never creates a version. A mismatched preview flag, including a preview
that crossed its closing midnight, requires refreshing the list.

For a published period, `nestsaldo_wealth_report_read` takes `id` and `version`.
Zero reads the current version. To compare two published versions, call
`nestsaldo_wealth_report_compare` with `id`, a positive `fromVersion` and
`toVersion` (zero selects the latest). The response identifies the versions
used and omits deltas between incomparable amounts. Each comparison series
can include `analysisChanges` for matching analysis policies. These rows
use the period comparison metric fields, with `reference` from the old
version and `current` from the new one. A `driver.` prefix identifies an
attribution bucket. Omitted measurements stay unknown. A bucket absent
from a fully reconciled breakdown contributes zero when comparing it
with another fully reconciled breakdown.

A detail contains one household balance sheet,
separate native-currency series, price and FX references, attribution, paired
exchanges and independently calculated investment returns including cash.
Amounts use decimal strings and carry their own currency. A partial change
is a comparable subtotal. An empty amount with unavailable status is unknown.
The caller can repeat generation for each selected period, refreshing the
index afterwards to check for remaining stale versions.

Reports generated under `household-closed-days/3` or later can include the following
fields. Treat missing fields as unavailable, including on earlier versions.

- `analysis` describes the household. Each `nativeAnalysis` entry has a
  `currency` and its own `analysis`. Select it by code, even when that code
  matches the household base currency. A missing conversion rate can leave
  the household partial while a native amount is known. Native drivers
  `fx_in` and `fx_out` separate exchange principal from other flows.
- Each analysis can carry ordered `summary` facts for localization, a
  `savingsRate` ratio and `activity` containing account totals and up to three
  ranked entries. Entry amounts are signed contributions. Account expenses
  are costs net of refunds. Omit the rate when the evidence is insufficient
  or recorded income is nonpositive.
- `highlights` and `monthlyHistory` use household net worth. Daily and
  subperiod changes include cash flows. Monthly history also carries recorded
  savings and investment returns. Each average requires six consecutive
  reliable values for that metric immediately before the reported month.
- `periodComparisons` compares the current period with `previous` and, for
  months and quarters, `yearAgo` when available. Monetary metrics use the
  currency of their series. `savingsRate` and `returnRate` are ratios. A
  `delta` of `0.01` for either is one percentage point. A monetary growth
  `rate` requires a positive reference. A shorter preview reference sets
  `comparable` to false and omits differences and growth rates.

Policy `household-closed-days/4` adds three optional fields. For both
`allocations` and `debt`, match on **both** `household` and `currency`.

- `allocations` gives opening and closing positive assets and rows by
  class, institution and, for the household, original currency. The
  decimal strings `openingShare`, `closingShare` and `shareChange` are
  ratios. A change of `0.01` represents one percentage point. Unverified
  or zero denominators have no share.
- `debt` carries borrowed principal, principal paid and combined interest
  and fees. Accounts also carry balances, overpayments and ledger events.
  Events can share an activity ID when a payment has several components.
  Native evidence may survive a missing conversion. Totals are rounded
  independently from individual entries.
- `events` contains the top household transactions, recent `unpriced`
  transactions, ranked lists by currency and annual `milestones`. A paired
  transfer keeps both original amounts. Each milestone contains dated
  `before` and `after` points. Only `net_threshold` includes `threshold`.

Policy `household-closed-days/5` checks account eligibility at transaction
time against the accounts included in the analysis. A `scope` summary fact
means these differ. Attribution, recorded cash flows and investment returns
are unavailable for the affected scope, even when omitted transactions
would cancel. Verified balances and unaffected currencies remain available.
Reference periods are checked independently.

Policy `household-closed-days/6` preserves price and currency movements
when both legs of a position transfer are in scope. Returns with missing
exchange rates for associated income or fees have partial coverage.

Policy `household-closed-days/7` converts each payment at its own effective
time and sums the converted values within each day, component and return
category before rounding to four decimal places. Reports saved under an
earlier policy are marked for verification. Their stored
values remain available, and analysis differences require matching policies.

Reference values come from the ledger at generation time and are saved
with that version. No prior report needs to exist. A backfill that changes
only a reference can produce a new version. The version comparison endpoint
can compare compatible balance sheets across policies 2 through 7.

A pending row and its latest detail have `stale: true`. The optional
`staleReason` is `activity`, `valuation`, `price`, `fx` or `multiple` when the
earliest possible `staleFrom` ledger day is known. That date may precede
the period because opening balances can change. A rule change (`policy`),
uncertain scope (`unverified`) or a superseded version (`history`) has no
date. These fields describe verification status and do not change the
stored report body. Clients should still offer verification when the reason
is missing or unfamiliar.

### Backup destination and platform support

A new backup requires an unused filename. To replace an existing backup, the
native client confirms the selected file and resubmits the same path. Go checks
the identity of the displaced file before discarding it. A success response
includes the verified filename after reading the archive and recording its
status. If the directory sync or status update fails, the file may already
exist and the operation reports an error.

The macOS implementation uses exclusive rename and atomic exchange. Linux uses
the corresponding `renameat2` flags. If the destination filesystem cannot
exchange files atomically, choose a new filename. On other Go platforms,
exclusive creation requires hard links and replacement is unavailable. The
native app's minimum macOS version remains 27.0.

## Build and verify

From the repository root, run:

```sh
scripts/build/build-native-bridge "$PWD/.build/native-bridge"
```

The script targets Apple silicon and defaults to macOS 27.0. It writes
`libnestsaldo.a` and the cgo-generated `libnestsaldo.h` to the output directory.
The Xcode target runs the same script in DerivedData with its deployment
target. Swift imports the checked-in public header.
Each public header has a same-named symlink in the cgo package directory.
Keep these links when adding headers so Go tracks their contents in incremental builds.
The native [QA workflow](../docs/native/qa.md#native-overview-qa) includes
the C client tests and the Swift and macOS UI tests.
