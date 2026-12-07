# Draft notes for the first native macOS release

Version, build and publication date are pending release approval.

NestSaldo brings a local household balance sheet and ledger to a native
macOS app. It targets Apple silicon. The project deployment target is
macOS 27.0. The published support statement will follow
[release verification](release.md#required-smoke).

## Highlights

- View net worth, account balances, assets and liabilities by household,
  currency and date. Inspect valuation coverage, including missing prices
  and exchange rates.
- Record cash movements, transfers, debt payments, trades and dividends.
  Review account reconciliations, investment alerts and upcoming actions.
- Compare dated valuations and explore Asset Changes and Return Analysis.
  Inspect local data health and review price, FX and history repair plans.
- Keep a local backup, restore it through a verified preview, and connect a
  local MCP client if needed. The app supports English, Simplified Chinese,
  Traditional Chinese and Japanese.

## Installation and existing ledgers

Follow [installation and maintenance](install.md) for the DMG checksum, first
launch and recovery. Keep the older native app with its data and verified backup.
NestSaldo starts in a dedicated support directory and restores NestSaldo
archives. The current native ledger schema is 2 and backups use format 2.

For NestworthGo Wails, retain the original ledger or backup and run the
[standalone importer](../backend/tools/import-wails-ledger/README.md) on an
audited schema-23 SQLite file. Read the migration report and restore the
native backup from onboarding. The importer guide lists preserved records,
removed data and rejected formats.

The native app focuses on a local household ledger. Available Funds and
Reservations, the built-in assistant, the mobile interface, continuous cloud
backup, provider instrument discovery and whole-ledger JSON export are
outside this release's scope.

See the [changelog](../CHANGELOG.md) for development history.
