# Native workflows

Nestworth keeps financial state in the local ledger. Dates use the ledger's
time zone, amounts retain exact decimal values, and valuation views identify
missing inputs and known subtotals.

## Overview and Wealth History

**Overview** shows the current balance sheet, net-worth trend, asset and
liability composition and recent ledger activity. Breakdowns can open Accounts
filtered by institution, type, member or group. The trend and data table use
the same date selection. An incomplete valuation can show a known subtotal or
a chart gap.

**Wealth History** opens a dated balance sheet and compares two closed days,
or a closed day and the current valuation. Expand accounts to inspect cash,
balances and holdings. The valuation inspector shows the amounts, source dates,
price and FX evidence. Links can open the matching activity or valuation input.
Saved snapshot status and revision are available separately from replayed history.

## Accounts, Ledger Activity and Investment Assets

| Page | Actions |
| --- | --- |
| Accounts | Search and filter by ownership, type, institution, group or archive state. Create, edit, archive and restore accounts. The Go account catalog determines the permitted tracking modes and actions. |
| Ledger Activity | Filter by date, account and type. Review the balance effects before recording cash, transfer, liability and value changes. Eligible records can be reversed, corrected or repeated. Investment entries and their linked effects are also visible here. |
| Investment Assets | Browse holdings, the instrument catalog and the portfolio. Inspect instrument history, cost and recorded activity. Record buys, sells, dividends, existing positions, transfers and adjustments through reviewed forms. |

For eligible conversions and trades, a saved quote can fill a blank amount
and shows its reference date and source. The normal preview and confirmation
still apply, including fees. Account opening days start at the ledger history
origin. The established tracking mode, role and default currency continue
to govern later account edits.

## Tasks & checks

Start or reopen an account reconciliation from Tasks or an account detail.
Review the checkpoint evidence and linked activity before confirming changes.
Investment Review shows alerts, coverage, rules and episode history, with
acknowledgement and suppression where available. Upcoming Actions shows
scheduled actions and data checks. A supported product receipt asks for
actual settlement amounts before confirmation.

## Asset Changes and Return Analysis

**Asset Changes** reports attribution, trends and categories for a closed
date range. Inspect named contributions, valuation gaps and residuals. Linked
activity carries the account, instrument or date available from the source view.

**Return Analysis** offers a calendar, trend and contribution views for
investment return. Rate coverage and return amounts are shown separately.
Contribution views link back to available ledger activity and keep the
analysis selection on return.

Both pages can scope analysis to the household, an account or an instrument,
with additional filters. New trend ranges use up to 30 closed ledger days
ending at the most recent confirmed complete day when available. Go can fall
back to the base currency for mixed units. A range read can materialize
derived snapshots. The source facts still come from the ledger.

## Data Maintenance

Scan valuation health for missing account values, prices and exchange rates,
or out-of-date snapshots. Inspect source history, enter supported manual quotes
and FX, or review provider retrieval and rebuild plans. Completed batches are
retained when a job is cancelled; a new scan checks the remaining coverage.
Provider configuration is in Settings.

## Directory and Settings

Use **Directory** to manage household members, institutions and groups.
Archiving preserves references from existing records. Go enforces the active
ownership rules.

**Settings** covers general preferences, market data, external MCP, local data,
diagnostics and About. The app offers English, Simplified Chinese, Traditional
Chinese and Japanese. Choose a locale or follow the system. Market data and
loopback MCP are optional. MCP has separate service and client authorization
controls, with read-only and read/write grants. For storage and archive steps,
see [installation and maintenance](../install.md#back-up-and-restore).
