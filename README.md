<p align="center">
  <img src="macOS/NestSaldo/Assets.xcassets/BrandMark.imageset/mark.svg" width="88" alt="NestSaldo logo">
</p>

<h1 align="center">NestSaldo</h1>

<p align="center">
  A local-first household finance app for Mac.<br>
  Track what you own and owe, and see how your net worth changes over time.
</p>

<p align="center">
  <a href="https://github.com/MnemosyneLab/NestSaldo/releases/tag/v2.1.0">Download 2.1.0</a> ·
  <a href="#install">Install</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="#move-from-nestworthgo">Move from NestworthGo</a> ·
  <a href="docs/README.md">Documentation</a>
</p>

<p align="center">
  <img src="docs/assets/screenshots/overview.webp" width="100%" alt="NestSaldo Overview showing the household balance sheet and net worth trend">
</p>
<p align="center">
  <sub>Screenshots show the macOS development build (<code>main</code> at <code>1124891</code>) with synthetic data. The current release is 2.1.0.</sub>
</p>

## What you can do

- **See the household balance sheet.** View assets, liabilities and net worth
  across accounts, currencies and household members. Follow assets from each
  category through institutions to individual accounts, and open the trend
  data table for daily balances and valuation quality.
- **Keep a ledger and track investments.** Record cash movements, transfers,
  debt payments, trades and dividends. Filter activity by account, investment,
  date or several activity types. Reconcile accounts and review investment
  alerts and upcoming actions.
- **Read household wealth reports.** Generate weekly, monthly, quarterly and
  annual reports with household and original-currency views, waterfall
  attribution, allocation changes, debt repayments, major events and retained
  version comparisons—or opt in to automatic background generation and updates.
- **Understand what changed.** Compare dates in Wealth History and explore
  Asset Changes and Return analysis together under In-depth analysis. Data
  Maintenance helps you find missing prices and FX rates and review repairs.
- **Organize your directory.** Manage household members, institutions and
  account groups. Search institution icons by name or alias.
- **Keep control of your data.** Core ledger work uses local SQLite and runs
  without an account. Create and restore local backups, navigate workspaces with
  native macOS menu commands and keyboard shortcuts (`⌘1`–`⌘0`, `⌘[`/`⌘]`,
  `⌘N`, `⌘F`), configure market data sources and optionally connect a local MCP
  client with standardized tools, prompts and read-only resources.

## A closer look

| Where are the assets held? | What changed this month? |
| --- | --- |
| [![Asset flows from six asset classes through institutions to accounts](docs/assets/screenshots/asset-flow.webp)](docs/assets/screenshots/asset-flow.webp) | [![November wealth report showing balances by currency and the effects of income, spending and price changes](docs/assets/screenshots/wealth-reports.webp)](docs/assets/screenshots/wealth-reports.webp) |
| Follow each asset class to its bank or brokerage account. | See how CNY 2,500 in savings and CNY 3,220 in price gains raised net worth by CNY 5,720. |

Explore the [portfolio](docs/native/workflows.md#accounts-ledger-activity-and-investment-assets),
[reconciliation](docs/native/workflows.md#tasks--checks) and
[return calendar](docs/native/workflows.md#asset-changes-and-return-analysis)
in the native workflow guide.

## Install

Download [NestSaldo 2.1.0](https://github.com/MnemosyneLab/NestSaldo/releases/tag/v2.1.0) for **Apple silicon (arm64)**.
It targets macOS 27.0 or later.
The DMG is ad hoc signed and unnotarized. Gatekeeper may block the downloaded app.

The release also includes the standalone NestSaldo Skill 3.0.28. See the
[installation guide](docs/install.md) for checksum verification, first launch,
and moving an existing ledger. You can also build from source below.

Skill 3.0.29, in-app Skill ZIP export (**Settings → External MCP**), Wealth
Reports MCP tools, and standardized MCP prompts and resources are
[unreleased](CHANGELOG.md#unreleased).

## Build from source

Install full Xcode 27.2, Python 3 and the Go version pinned in
[`backend/go.mod`](backend/go.mod). Use the following commands on an Apple
silicon Mac:

```sh
git clone https://github.com/MnemosyneLab/NestSaldo.git
cd NestSaldo
export GO_EXECUTABLE="$(command -v go)"
scripts/build/macos-build package
open dist/NestSaldo.app
```

The packager builds a local ad hoc signed Release app. Use the
[development guide](docs/development.md) to run the separate QA app with
synthetic data.

## Move from NestworthGo

Use the [standalone Wails ledger importer](backend/tools/import-wails-ledger/README.md)
to convert a supported NestworthGo SQLite ledger into a native backup. Keep
your original Wails backup and review the migration report before restoring
the new archive.

## Project resources

- [Documentation](docs/README.md) covers installation, development, architecture and release readiness.
- [Changelog](CHANGELOG.md) lists release history and changes.
- [Contributing](CONTRIBUTING.md) describes how to make changes and report issues.
- [MIT license](LICENSE).
