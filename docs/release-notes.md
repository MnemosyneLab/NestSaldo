# NestSaldo 2.1.0

[Download NestSaldo 2.1.0](https://github.com/MnemosyneLab/NestSaldo/releases/tag/v2.1.0) on GitHub.

Published on December 24, 2026, this release includes NestSaldo 2.1.0 (build 3)
and the standalone Skill 3.0.28.
It targets Apple silicon and macOS 27.0 or later. The DMG is ad hoc signed and
unnotarized, so Gatekeeper may block the downloaded app.

## Highlights

- **Wealth reports with optional automation.** Generate and read weekly,
  monthly, quarterly and annual household wealth reports with original-currency
  views, waterfall attribution, allocation changes, debt repayments, major
  events, annual milestones and retained version comparisons. Enable per-ledger
  background generation or refresh in Settings → General → Wealth reports.
- **Simplified household workflows.** Open the first account from Overview,
  create members, institutions or groups inline while adding or editing an
  account, record income and expenses directly with report-impact previews, and
  view per-member shares alongside full balances on shared accounts.
- **Unified In-depth analysis and aligned wide workspaces.** Switch between
  Asset Changes and Return analysis in single-scroll layouts with preserved
  ranges and filters, and aligned toolbars and split panes up to wide desktop
  displays.
- **Core balance sheet, ledger, maintenance and backups.** Inspect dated
  valuations in Wealth History, reconcile accounts, review investment alerts
  and quote repairs in Data Maintenance, keep verified local backups (including
  retained wealth reports), and optionally connect a local MCP client. Supports
  English, Simplified Chinese, Traditional Chinese and Japanese.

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

Wealth Reports are available in the native app. External MCP access to these
reports and Skill 3.0.29 are [unreleased](../CHANGELOG.md#unreleased).
