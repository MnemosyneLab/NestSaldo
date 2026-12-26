# Changelog

## Unreleased

- Reject mismatched Yahoo quote units, including pence quoted for a
  pound-denominated investment. Check the symbol before requesting data.
  Previously saved prices are unchanged. Verify suspect quotes against the
  provider's original unit before correcting them.
- Isolate restore staging from leftover SQLite files and preserve recovery
  progress across interrupted file moves. Preserve damaged local preferences
  until you explicitly repair them.
- Exclude this Mac's MCP authorization from new backups. Backups remain
  unencrypted and may contain market data keys. Keep earlier backups private.
  An MCP write refused during backup can retry with the same operation ID.
- Accept valid transactions on days when clocks skip midnight. Aggregate
  converted income and fees before rounding daily returns and align historical
  reconciliation with valuation for inverse exchange rates.
- Refresh visible balances after market updates even with MCP disabled.
  Keep ledger details on the selected transaction, show matching review
  priorities and require an explicit action to confirm rule archival.

- Preserve the household's price and currency gains when moving investments
  between accounts, including partial transfers. Exclude days with missing
  exchange rates for dividends or associated fees from return-rate coverage.
  Show the missing currency pairs in daily return details and MCP.
  Saved Wealth Reports from earlier policies are marked for verification.
- Match current prices to the selected provider and symbol revision. Remember
  when a provider is selected again so historical valuations use its prices
  from that point forward.
- Preserve exact sale proceeds when allocating a trade across holdings. Treat
  a confirmed zero price as a full loss. Show the unexplained difference on
  cross-currency transfers separately from investment income. Reuse historical
  exchange rates when tracing transfers back through multiple accounts.
- Apply the latest correction when a provider restores an earlier price or
  exchange rate. Mark converted metal prices unavailable when their last
  applicable exchange rate is withdrawn.
- Hide saved Wealth Reports while their period is open after a clock change.
  Let MCP clients page through large debt histories and omit saved-report
  links from period previews.
- Return Agent prices under the same `latest` filter used to import them.
  Recover interrupted imports using the original operation UUID. Reject
  oversized MCP batch previews before saving a plan.
- Add Wealth Reports to External MCP and NestSaldo Skill 3.0.29. Clients can
  list periods, read reports, compare versions and, with write access, generate
  or refresh closed periods.
- Prune expired MCP previews and older operation receipts without changing
  saved report freshness. Keep the newest 200 completed receipts and all
  receipts created in the last seven days for retries.
- Compute account history net changes and asset flow shares in Go. Remove
  floating-point estimates of waterfall closing balances in Swift.
- Align the Reconciliation and Data Maintenance scrollbars on wide windows.
- Apply the same path and symlink checks to read-only bridge opens and
  centralize Go JSON compaction in `internal/jsoncodec`.
- Harden External MCP schemas, middleware ordering and ergonomics: publish
  object-only `outputSchema` across all tools, increase `tools/list` page size
  to 22, preserve explicit command properties in `preview_batch` and
  `preview_correction`, add pre-execution validation and `Allowed fields`
  diagnostics without consuming `operationId`, expose `appVersion` in
  `get_context`, make inner `mutationId` optional on investment-review v2
  writes, add searchable visual descriptions for member avatars, complete
  NestSaldo Skill routing/tool-map coverage, and add client format switching
  (Standard JSON, Claude Code JSON, Codex TOML) plus live status polling to
  Settings → External MCP.
- Expose standardized MCP prompts (`net_worth_briefing`,
  `monthly_close_review`, `data_health_triage`, `investment_return_review`, and
  `reconcile_balances` in `read_write` mode) and read-only `nestsaldo://` JSON
  resources and templates (`context`, `catalog`, `overview/current`,
  `data-health/summary`, `wealth-reports/index`, `wealth-reports/{+id}`, and
  `accounts/{id}`).
- Bundle the matching NestSaldo Skill ZIP into `NestSaldo.app` during Xcode
  builds and add one-click **Export Skill Package…** in **Settings → External
  MCP**.
- Add native macOS **File**, **Edit**, **View** and **Go** menu commands and
  global keyboard shortcuts (`⌘1`–`⌘0`, `⌥⌘8`, `⌘[`/`⌘]`, `⌘N`, `⇧⌘R`,
  `⇧⌘B`, `⌘F`, `⌘R`, `⌃⌘S`), and split oversized Swift view files into focused
  modules.

## [2.1.0](https://github.com/MnemosyneLab/NestSaldo/releases/tag/v2.1.0) · 2026-12-24

Build 3 for Apple silicon, with the standalone NestSaldo Skill 3.0.28.
The DMG is ad hoc signed and unnotarized. See the
[release notes](docs/release-notes.md) for downloads and migration guidance.

### Added

- [Wealth reports](docs/native/workflows.md#wealth-reports) for weeks, months,
  quarters and years. Review household and original-currency balances, cash
  flows, investment returns, allocation changes, repayments, major events and
  annual milestones, with waterfall and bar charts.
- Generate or refresh reports individually or in batches after backdating an
  entry. Compare retained versions and include them in local ledger backups.
- Opt-in per-ledger background automation under **Settings → General → Wealth
  reports** to automatically generate newly closed periods and refresh reports
  after ledger changes.

### Changed

- Record income and expenses directly and review how each entry will count
  in reports. Shared accounts show each member’s share alongside the full
  account balance.
- Open the first account from Overview and add members, institutions or
  groups while filling in the account form.
- Unify **Asset Changes** and **Return analysis** under **Insights → In-depth
  analysis** with single-scroll layouts, carrying over the date range and
  filters across tabs. Report navigation keeps the selected currency and chart
  metric, and version comparisons highlight changes to cash flows, attribution
  and returns.
- Align wide workspaces, toolbars, filter rows and split panes across native
  screens from narrow to 1920 pt widths.
- Reconciliation history defaults to completed sessions. Data Maintenance
  now offers manual entry from blocked repair plans and a separate review
  before rebuilding all historical snapshots.

### Fixed

- Opening Asset Changes from Wealth History uses the dates between the
  selected closing balances, even when the dates are reversed.
- Previewing, pausing or resuming reconciliation, writing MCP previews or
  receipts, or toggling non-valuation preferences no longer flags saved
  reports for verification. A report affected by a ledger change keeps its
  verification prompt visible as you scroll.
- Bound geometric return-rate precision across multi-year periods, retry
  background report sweeps after concurrent writes, verify WAL checkpoint
  completion, harden backup ZIP member limits, and roll back SQLite
  transactions on panic.
- Fix comma-decimal locale parsing in macOS attribution and credit-card
  summaries, narrow-width Return analysis calendar metrics, split collapse
  thresholds, empty toolbar action capsules, duplicate localization keys and
  background task cancellation on ledger switch.

## [2.0.1 Preview](https://github.com/MnemosyneLab/NestSaldo/releases/tag/v2.0.1) · 2026-12-11

Build 2 for Apple silicon, with the standalone NestSaldo Skill 3.0.28.
Distributed as an unnotarized GitHub pre-release. See the
[2.0.1 preview notes](https://github.com/MnemosyneLab/NestSaldo/releases/tag/v2.0.1) for downloads and migration guidance.

### Added

- Native SwiftUI and AppKit shell over Go and a statically linked C bridge.
  Create a household from first launch or preview and restore a local backup.
- Overview, historical balance sheet comparisons, Asset Changes and Return
  Analysis, with exact Go amounts and explicit valuation coverage.
- Accounts, ledger activity, holdings and instrument management. Record and
  review cash changes, transfers, repayments, trades and position changes.
- Tasks & checks for reconciliation, investment review and upcoming actions.
  Directory manages household members, institutions and groups.
- Local backup and verified recovery, scheduled-data inspection, reviewed
  quote retrieval and focused history repair. Use the standalone importer
  to convert an audited schema-23 Wails ledger.
- Optional external loopback MCP and the NestSaldo skill. Client permission
  and the service switch are separate, and restore clears client authorization.
- Arm64 macOS packaging for local use and an isolated QA bundle and fixtures.
- Package the NestSaldo Skill as a standalone ZIP from a selected Git revision.
- View account composition, date-specific asset concentration in Wealth
  History, and asset mix over time in Asset Changes.
- Reconcile one account at a time, track progress across a session, and
  finish the session from its summary. Batch confirmations are available to
  authorized MCP clients.
- Record credit card overpayments and transfers of excess balances back to cash.

### Changed during native development

- Browse the returns calendar independently of the analysis date range.
- Reuse loaded chart data during a refresh and narrow the historical data
  read for Return Analysis and Asset Changes.
- Refine native cards, charts, ledger details and editors, with shared status
  styling, pinned headers in long chart tables and layouts for narrow windows.
- Refresh onboarding, settings, Directory and Data Maintenance, including
  compact detail feedback and a fixed action row during ledger setup.
- Read-only portfolio inspection uses the ledger's FX provider and quote age
  limit. Data Maintenance refreshes valuations after a background repair
  saves new quotes or snapshots, and polls a smaller progress response.
- Investment columns sort exact amounts and rank market value in the household
  currency. Opening a holding from an account carries that account into trade
  entry. Institution groups calculate totals for larger account search results.
  Startup explains when another instance holds the ledger open.
- Closing or restoring a ledger waits for active external MCP requests to
  finish. External MCP settings load the latest 20 operation summaries in a
  single query.
- Account edits save only changed fields. Registering an existing simple-interest
  deposit accepts the date through which interest has already been paid.
- Wealth History opens the ledger for the dates covered by a comparison.
  Return Analysis copies rates as exact percentages across the calendar and
  contribution tables, with estimated calendar rates marked in the quality column.
- Asset reports omit known-zero balances and holdings. Period reports keep
  transactions and exposure changes, and market-data maintenance requests
  historical prices only for dates needed to value held positions.

- Overview, Wealth History, Investment Assets and Asset Changes use consistent
  valuation states. Exchange closures no longer mark complete balances as
  provisional, full estimates connect with dashed lines, and Return Analysis
  distinguishes valuations awaiting confirmation from missing inputs.

- All editable time fields offer the clock dial alongside exact keyboard
  entry, including investment, reconciliation and product transaction forms.
  The dial advances from hours to minutes to optional seconds and keeps the
  existing seconds until they are edited.
- Date range editors show common presets above the calendars, preview edits to
  either endpoint and show the inclusive number of days before Apply.
- Searchable single-choice pickers commit on click or Return. Activity types,
  account owners, reconciliation accounts and investment review rules use a
  shared searchable multi-selection draft.
- Investment holdings show results for the active account and closed-position
  filter. Related reconciliation and investment activity use Ledger Activity's
  business labels and reconciliation shows signed account changes.
- Ledger Activity restores positions beyond the first two pages. Directory
  details and unsaved Settings edits survive navigation within the window.
- Narrow chart tables offer row details for extra fields. Chart copy preserves
  embedded tabs, line breaks, and quotes. Maintenance reconnects to progress
  after transient read failures, and cancelled queued reads yield to writes.
- Ledger Activity keeps its column headings and rows aligned when opening
  transaction details beside the list, and keeps its scroll position while
  the pointer moves over sidebar navigation.
- Ledger Activity displays one instrument name for each reference, preferring
  the short name, then the full name, then the symbol.
- Account cash activity shows transaction types, signed cash changes, timestamps
  and balances after each change in one chronological list. Cash activity and
  Ledger Activity use the same labels for managed product actions.
- Account investment positions are sorted by market value in the household
  currency, with unavailable valuations at the end.
- Accounts within each institution are sorted by absolute balance in the
  household currency. Wealth History orders accounts and valuation breakdowns
  by amount, using the right-hand date for comparisons.
- Return Analysis and Asset Changes show large changes and returns with K, M or B and retain exact amounts in detail and chart data.
- NestSaldo Skill 3.0.28 and the MCP tool descriptions explain credit-card
  purchases, refunds and the protection for reconciliation-linked corrections.
- NestSaldo Skill 3.0.27 makes batch reconciliation attestations discoverable
  and distinguishes confirmations, financial adjustments and historical fixes.
- The MCP exposes selectable entity icons by kind, name and alias; the skill
  explains explicit selection and includes a numbered member avatar sheet.

- Began the native lineage with Go `v2.0.0-dev.1`, isolated app storage and a
  native SQLite identity. Native schema 2 upgrades schema 1 and preserves the
  existing native backup format.
- Net-worth trends, historical valuations and attribution keep genuine
  zeroes and valuation gaps distinct. Asset Changes and Return Analysis trend
  ranges default to a rolling period through a confirmed complete closed day
  when available.
- Ledger activity groups entries by day, shows both loan endpoints and the
  effects of reversals, and links reconciliation sessions to account-specific
  evidence. Data Maintenance leads with repair and separates outstanding
  valuation inputs from quote activity.
- The ledger time zone is chosen at setup. Shared native date and time inputs
  preserve ledger date boundaries. FX pair detail can fetch rates and report
  current, opening and historical coverage separately.
- Refined the native sidebar, Liquid Glass segmented controls, saved window
  sizing and compact layouts. Expanded chart data tables, added asset
  breakdown bars and refined donut and Sankey charts. Appearance and accent
  are independently configurable.
- The Overview composition legend fits its columns to the available width.
  Directory aligns blank stripes with data rows, and the investment instrument
  list uses alternating row backgrounds.
- The sidebar uses a more translucent backdrop and a softer wordmark.
  Appearance settings offer eight macOS-inspired accent choices. Net worth
  change appears next to the total in Overview.
- Overview aligns the net-worth amounts and opens Data Health from the Data
  completeness heading. Ledger activity separates record types, details, and
  amounts, colors signed monetary changes, and labels cash balances and
  holding quantities in the wider detail pane.
- The main sidebar hides its vertical scrollbar and remains scrollable when
  the window is too short to show every navigation item.
- The sidebar opens and closes with a slower transition, keeping the
  navigation icons aligned as the labels fade.
- Local macOS packaging reuses Xcode build caches by default and supports a
  fresh build with `--fresh`.
- Data Maintenance uses a single switcher for Data Health, Instrument Quotes
  and FX Rates. Its tabs scroll as a whole, and task detail rows stay aligned
  when scrolling between sections.

### Removed from the native product scope

- Available Funds and Reservations.
- Built-in assistant, mobile interface, continuous cloud backup and provider
  discovery of instrument candidates.
- Direct legacy Wails database upgrades and whole-ledger JSON export.
- Developer Component Preview page.
