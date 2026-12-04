<p align="center">
  <img src="macOS/Nestworth/Assets.xcassets/BrandMark.imageset/logo-mark.png" width="88" alt="Nestworth logo">
</p>

<h1 align="center">Nestworth</h1>

<p align="center">
  A local-first household finance app for Mac.<br>
  Track what you own and owe, and see how your net worth changes over time.
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="#move-from-nestworthgo">Move from NestworthGo</a> ·
  <a href="docs/README.md">Documentation</a>
</p>

<p align="center">
  <img src="docs/assets/screenshots/overview.webp" width="100%" alt="Nestworth Overview showing household net worth, assets, liabilities, valuation coverage and a net worth trend with a provisional estimate">
</p>
<p align="center">
  <sub>Captured in the native macOS app with a synthetic household ledger.</sub>
</p>

## What you can do

- **See the household balance sheet.** View assets, liabilities and net worth
  across accounts, currencies and household members. Inspect how prices and
  exchange rates contributed to a current or historical value.
- **Keep a ledger and track investments.** Record cash movements, transfers,
  debt payments, trades and dividends. Inspect linked effects, reconcile
  accounts and review investment alerts and upcoming actions.
- **Understand what changed.** Compare dates in Wealth History and explore
  Asset Changes and Return Analysis. Data Maintenance helps you find missing
  prices and FX rates and review repairs.
- **Keep control of your data.** Core ledger work uses local SQLite and runs
  without an account. Create and restore local backups, configure market data
  sources and optionally connect a local MCP client.

<table>
  <tr>
    <th>Accounts</th>
    <th>Ledger activity</th>
  </tr>
  <tr>
    <td width="50%"><img src="docs/assets/screenshots/account-detail.webp" width="100%" alt="Accounts grouped by institution, with the selected brokerage account's valuation, cash balance and investment positions"></td>
    <td width="50%"><img src="docs/assets/screenshots/ledger-activity.webp" width="100%" alt="Ledger activity grouped by date, showing a grocery withdrawal and a savings deposit for the same account"></td>
  </tr>
</table>

## Install

Nestworth targets **Apple silicon (arm64) and macOS 27.0 or later**. The first
public native release is in preparation. Build locally to try the app, and
see the [installation guide](docs/install.md) for first launch, backup and
upgrade instructions.

## Build from source

Install full Xcode 27.2, Python 3 and the Go version pinned in
[`backend/go.mod`](backend/go.mod). On an Apple silicon Mac, run:

```sh
git clone https://github.com/MnemosyneLab/NestworthUI.git
cd NestworthUI
export GO_EXECUTABLE="$(command -v go)"
scripts/build/macos-build package
open dist/Nestworth.app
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
- [Changelog](CHANGELOG.md) tracks unreleased native changes.
- [Contributing](CONTRIBUTING.md) describes how to make changes and report issues.
- [MIT license](LICENSE).
