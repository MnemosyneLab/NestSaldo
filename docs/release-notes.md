# NestSaldo 2.0.1 preview

[Download the GitHub pre-release](https://github.com/MnemosyneLab/NestSaldo/releases/tag/v2.0.1), published on December 11, 2026.

The preview contains NestSaldo 2.0.1 (build 2) and the standalone Skill 3.0.28.
It targets Apple silicon and macOS 27.0 or later; the packaged app was tested
locally on macOS 27.2.1. The DMG is ad hoc signed and unnotarized, so Gatekeeper
may block the downloaded app.

## Highlights

- View net worth, account balances, assets and liabilities by household,
  currency and date. Inspect valuation coverage, including missing prices
  and exchange rates.
- Record cash movements, transfers, debt payments, trades and dividends.
  Review account reconciliations, investment alerts and upcoming actions.
- Compare dated valuations and view asset concentration in Wealth History.
  Browse the full returns calendar while keeping the analysis date range.
  Open Asset Changes to see how the asset mix evolved over time.
- Reconcile accounts one at a time or use batch confirmations through MCP.
  Record credit card overpayments and refunds of excess balances.
- Review price, FX and history repair plans in Data Maintenance.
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
