# Changelog

## Unreleased

### Added

- Repository layout for the native macOS app, C bridge and Go backend.
- Independent Go backend snapshot with backend tests and synthetic fixtures.
- Nestworth Skill for the native app’s local MCP tools.
- Native macOS QA app with a read-only ledger overview, net worth trend,
  and asset composition through a statically linked Go bridge.

### Changed

- Make disclosure headers clickable across the row in pages and popovers.
  Align compact chart date controls with their titles, with a trailing-aligned
  second line on narrow layouts.

- Open Asset Changes and Return Analysis on a rolling 30-day period ending at
  the latest closed day with a confirmed complete valuation, when available.
- Put repair first in Data Maintenance and show outstanding valuation inputs
  separately from quote activity in the job details.
- Improve the ledger's day groups and record details, match Directory selection
  to the active theme, and add a light mint theme. Refine sidebar spacing,
  glass control hover and date selector insets, and use the full width of the
  instrument catalog.

- Show both loan endpoints and the recorded effects of reversals in native
  activity summaries. Draw composition table stripes across each full row and
  open the Wealth History date calendar on the selected ledger day.
- Add asset breakdown bars and glass grouping controls to Overview. Space and
  round donut sectors, order Sankey branches by amount, and refresh chart and
  theme colors.
- Group ledger records by day and describe transactions in plain language in
  both the ledger and Overview.
- Compact the asset history range control, align expanded content to the
  leading edge, and give reconciliation sessions a stable layout with
  account-specific links and changes.

- Expand chart data tables to the available card width on Overview, in investment
  details and portfolios, and on the market history page.

- Restore the main window size on relaunch and keep page controls usable while
  resizing to minimum width. Segmented controls support dragging, and quote
  updates open directly from Data Maintenance for review.

- Start the native lineage at v2.0.0-dev.1 with isolated application storage
  and a baseline SQLite schema.
- Keep local backups and market-price retrieval for configured instruments.
- Adopt a Liquid Glass navigation sidebar and improve trend date labels
  in compact macOS windows.
- Choose the ledger time zone when creating a ledger. Settings displays it
  as read-only and the separate display time zone preference has been removed.
- Separate external MCP authorization from the local service switch. Changing
  permissions or stopping the service keeps existing client credentials.
- Align native pages to a shared width on large windows, keep the empty ledger
  state below its toolbar, and put MCP configuration copying in the card header.
- Fetch exchange rates directly from a currency-pair detail and show separate
  results for the current estimate, opening reference, and historical coverage.

### Removed

- Remove the Component Preview page from the macOS app.

- Built-in assistant, mobile interface, automatic cloud replication, and
  provider discovery of instrument candidates.
- Historical database upgrades and imported process documentation.
- Whole-ledger JSON data export.
