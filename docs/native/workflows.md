# Native workflows

NestSaldo keeps financial state in the local ledger. Dates use the ledger's
time zone, amounts retain exact decimal values, and valuation views identify
missing inputs and known subtotals.

Screenshots use a synthetic household in the macOS development build
(`main` at [`1124891`](https://github.com/MnemosyneLab/NestSaldo/commit/11248917a233f9dfe79a5a8393aa4d504a1ac8c6d26aecaa76609a1c5eed71eb)).
The [2.1.0 release](../install.md) predates some of these features.

## Overview and Wealth History

**Overview** shows the current balance sheet, net-worth trend, asset and
liability composition and recent ledger activity. Breakdowns can open Accounts
filtered by institution, type, member or group. The trend and data table use
the same date selection. An incomplete valuation can show a known subtotal or
a chart gap. The empty overview opens the first account form directly.
For shared accounts, review the percentages and opening amounts before
saving. Selecting a member in Overview opens the account list with both the
member’s share in the base currency and the full account balance. Use the
whole account balance when reconciling a bank statement.

**Wealth History** opens a dated balance sheet and compares two closed days,
or a closed day and the current valuation. Expand accounts to inspect cash,
balances and holdings. The valuation inspector shows the amounts, source dates,
price and FX evidence. Links can open the matching activity or valuation input.
When comparing two closing balances, the Asset Changes links cover the day
after the earlier close through the later close, regardless of selection order.
The menu displays the exact range and stops at the last closed ledger day.
Saved snapshot status and revision are available separately from replayed history.
The Asset Concentration treemap follows the displayed date and can group by
asset category or by individual assets, including cash.

![November closing balance sheet with a treemap of six asset classes](../assets/screenshots/wealth-history.webp)

## Wealth reports

![November household report comparing opening and closing assets, liabilities and net worth in CNY](../assets/screenshots/monthly-summary.webp)

Open **Insights → Wealth reports** for weekly, monthly, quarterly and annual
periods. Periods are inclusive civil date ranges in the ledger time zone: each
opening balance uses the previous closed ledger day's closing valuation (or the
ledger starting point for the first period, never fabricated as zero; full
periods before the ledger origin cannot be generated). Cross-year weeks are
filed under the year of their ending date, and period-over-period comparisons
stay within the same week-start rule. Closed periods with missing end
valuations keep their nominal end date with explicit gaps rather than
truncating to the last complete day. If the system clock rolls back into a
published period, it appears as an in-progress preview and later archives stay
hidden until the period closes again. When the ledger covers last month,
Overview can open its saved report or generate a missing one. Selecting a
missing report from the list also creates it. Moving between periods in the
reader preserves the currency and chart metric without creating missing
reports. A preview covers closed days in the ledger time zone and saves no
version. Choose **Generate report** for a finished period. You can generate a
year before generating any of its months. Missing weeks use the current first
day of the week. Previously saved weeks keep their original boundaries when you
view or regenerate them. Version numbers increase monotonically and are never
reused when the three-version retention limit trims older versions.

**Unreleased MCP support.** With External MCP enabled, authorized clients can list periods
(`list_wealth_reports`), read saved versions or in-progress previews
(`get_wealth_report`), compare retained versions
(`compare_wealth_report_versions`), and—in `read_write` mode—generate or
refresh closed reports (`generate_wealth_report`).

Under **Settings → General → Wealth reports**, choose either or both options
and click **Save**. Both are off by default and saved with the ledger.

- **Generate closed-period reports automatically** fills in closed weeks, months,
  quarters and years back to the ledger start, including periods before you
  enabled it. The app catches up when you reopen the ledger.
- **Update reports after ledger changes** rechecks saved reports flagged
  for review. It keeps the version number when the contents are unchanged.

Both options work while the app is running, even with the reports page
closed. Manual generation and review remain available with either setting.

**Household total** translates balances to the base currency. Line items are
grouped by each item's valuation currency—for example, one brokerage account's
SGD cash and USD holdings split into separate currency series, each converted
once for household totals. Currencies with only debt, mid-period liquidation or
zero closing balance remain listed for the period. Choose a
currency under **Net worth by currency** to see balances and holdings
in that currency, including their changes, recorded cash flows
and investment returns. Exchange records show both legs. Exchanging money
does not count as income or spending. A missing rate can leave the household
total incomplete while the original currency amount remains available.
Check **Valuation sources** for missing prices, rates and estimates. A partial
change covers only comparable items.

![Original CNY and USD balances above the waterfall from opening to closing household net worth](../assets/screenshots/wealth-reports.webp)

Expand **Largest entries and totals by account** to trace up to three large
income or spending entries. Entries show their signed contribution. Account
totals show spending as a cost and deduct refunds. The recorded savings rate
requires positive income, traceable cash flows and a reconciled breakdown.
Links open the current ledger. Asset Changes and Return Analysis may omit
amounts with missing rates.

If an account was archived or its inclusion in net worth changed, the
transactions and the balances used for analysis can cover different accounts.
When the report flags this mismatch, use the verified balances. Cash flows,
attribution and investment performance are unavailable for the affected
scope. Other currencies and earlier periods are checked separately.

Below the chart, expand the topics available for the selected scope.

- **Asset allocation changes** groups positive assets by class or institution.
  Household totals also group them by original currency. Both dates use the
  directory captured when the report was generated. Each date has its own
  denominator. Missing or estimated valuations can hide shares and changes
  in percentage points.
- **Debt and repayments** lists balances owed, borrowing, principal repaid
  and interest or fees. Expand **Account totals and entries** to inspect
  the records. A card payment in excess of the amount owed can create an
  asset; splitting repayment principal from overpayment inflow requires
  reconciled opening, closing and same-day balances, otherwise the activity
  link is kept with unknown principal. A dash indicates insufficient evidence
  to verify an amount.
- **Notable transactions** ranks up to three transfers, conversions, buys,
  sells or cash dividends by size. Amounts exclude fees and are not additive
  with net worth change. A transfer has one entry with both legs.
  The household ranking uses the outgoing amount at the transaction rate.
  Up to three recent entries with missing rates appear separately.
- **Annual milestones** in the household view links to the days around a
  verified change to positive net worth, a new threshold or zero debt.
  Thresholds start at 10,000 in the household currency and increase tenfold.
  Zero-debt milestones verify every original currency independently so tiny
  foreign liabilities cannot round to zero in base currency.
  The report shows the first crossing of the highest new threshold in the
  observed period. Missing daily evidence suppresses the affected milestone.

Household highlights rank daily changes for weeks and months. Quarterly
reports show monthly contributions and can show the largest decline from a
peak, including cash flows. Annual reports show contributions by month and
quarter and rank complete, comparable months. A monthly report can show up to
12 preceding months. Each average needs six consecutive comparable months.

**Compare with earlier periods** uses the ledger facts captured with the
report. It shows the previous period when available. Monthly and quarterly
reports can also compare the same period a year earlier. Preview comparisons
use the same number of closed days where possible. A shorter reference shows
the values side by side without a calculated difference.

After an upgrade, earlier reports can be marked for review. Regenerate them
to include the new analysis. Each version keeps its original comparisons.
A backdated entry can change last year's figures and create a new version
even if this year's closing net worth stays the same.

After backdating a record, choose **Review reports…** to see the saved
periods that need verification. A dated change flags the period containing
that ledger day and later periods, including any later opening balances.
The list, detail and batch preview show the earliest possible day and the
reason when known. A correction follows the original transaction date.
An ordinary reversal uses the day it takes effect.

Changes to the portfolio directory or market coverage can affect earlier
reports. If the history is incomplete or the scope is unknown, review the
whole pending set. To choose a date yourself, use **Generate reports… →
Regenerate from a date**. You can adjust the periods before recalculating.

Each report is saved separately. **Stop after this report** keeps completed
work. Rechecking an unchanged report updates its verification time. When
the contents change, use **Compare versions** to inspect revisions to the
same period's opening net worth, closing net worth and net change for the
household or a single currency. When the analysis policies match, changed
cash flows, attribution and returns appear first. Unavailable amounts have
no calculated difference. **Verify and update** stays visible while you
read a flagged report. The ledger keeps the latest three versions
of each report and includes them in backups.

Reading a report follows the latest saved version after a batch finishes.
Selecting an older version keeps it open until you switch versions. If that
version has since been removed, return to the latest version. After quitting
the app, reopen the batch sheet to select any remaining manual work. Automatic
checks resume from the saved reports and the current ledger settings.

## Accounts, Ledger Activity and Investment Assets

| Page | Actions |
| --- | --- |
| Accounts | Search and filter by ownership, type, institution, group or archive state. Create, edit, archive and restore accounts. The Go account catalog determines permitted tracking modes. Record offers actions for the selected account. |
| Ledger Activity | Filter by date, account and type. Record cash, transfers, liabilities, valuation changes and investment activity. Review the effects before confirming. Eligible records can be reversed, corrected or repeated. |
| Investment Assets | Browse holdings, the instrument catalog and the portfolio. Inspect instrument history, cost and recorded activity. Record buys, sells, dividends, existing positions, transfers and adjustments through reviewed forms. |

![Accounts grouped by institution with the credit card balance shown in USD and CNY](../assets/screenshots/accounts.webp)

Record uses the same eligibility rules in Accounts and Ledger Activity.
**Record Income** and **Record Expense** preselect the corresponding reason.
Review how the entry will affect recorded cash flows before posting. Choosing
another reason preserves that classification. For transfers and repayments,
select both accounts. Adjusting a debt alone leaves cash unchanged.
Find less common actions under **Investment Transactions** and
**Other Money Changes and Adjustments**. An
account-scoped transfer lets you choose **Into This Account** or **Out of This
Account**. Manual-value assets support Money In, Money Out, and internal
transfers alongside valuation updates. Eligible cash accounts support
borrowing and repayment, with debt principal shown separately from any
repayment fee.

![Ledger entries grouped by day with income and expenses for the savings account](../assets/screenshots/ledger-activity.webp)

Use **Credit card purchase** or **Credit card refund** for an ordinary card
transaction. Enter a positive amount. The preview shows the signed change to
the card balance. **Credit Card Cash Advance** requires a compatible receiving
cash account. Card purchases and refunds can be corrected on the original card
when eligible. For reconciliation, use the balance correction workflow.
Eligible legacy card reconciliations recorded as Money In or Money Out can
be reversed from Ledger Activity.

For eligible conversions and trades, a saved quote can fill a blank amount
and shows its reference date and source. The normal preview and confirmation
still apply, including fees. Account opening days start at the ledger history
origin. The established tracking mode, role and default currency continue
to govern later account edits.

![Portfolio allocation by investment category with market values and percentage weights](../assets/screenshots/investment-portfolio.webp)

## Tasks & checks

The first sidebar visit follows outstanding review or upcoming alerts.
Start or reopen an account reconciliation from Tasks or an account detail.
History defaults to completed sessions. Choose All to include open sessions.
Previewing, pausing and resuming a reconciliation preserve a verified report’s
status. Posting an adjustment can trigger verification.
Review and confirm the items for each account. Use the account picker to see
which accounts are complete and switch to the next one. End the session
from the reconciliation summary once you have reviewed all accounts.

![Savings balance and account scope confirmed before finishing reconciliation](../assets/screenshots/reconciliation.webp)

Investment Review shows alerts, coverage, rules and episode history, with
acknowledgement and suppression where available. Upcoming Actions shows
scheduled actions and data checks. A supported product receipt asks for
actual settlement amounts before confirmation.

## Asset Changes and Return Analysis

Open **Insights → In-depth analysis**. Switch between **Asset Changes** and
**Return analysis** to carry over the date range and applicable filters.
The sidebar remembers the last tab for this window. Direct links from
reports and individual accounts still open the relevant tab.

**Asset Changes** starts with one summary for the closed date range. Scroll
through attribution and categories to the trend and daily asset structure.
Inspect contributions, valuation gaps and
residuals. Linked activity carries the account, instrument or date available
from the source view.

![Asset Changes waterfall separating cash flows from price changes over 30 closed days](../assets/screenshots/asset-changes.webp)

**Return analysis** shows the interval summary, trend and contributions.
Scroll down to the calendar to browse a full month or year under the same
filters. Browsing leaves the toolbar range unchanged. Choose **Analyze this
month** or **Analyze this year** to apply the displayed period's closed days
and return to the interval summary.
Rate coverage and return amounts are shown separately. Contribution views link
back to available ledger activity and keep the analysis selection on return.

Moving a holding between two accounts in the selected scope preserves the
investment's price and currency movements. When only one account is in scope,
the transfer crosses its boundary and the transferred value is a capital flow.
Dividends and associated fees follow the holding even when cash is excluded.
If the payment needs an exchange rate that was missing at the time, the day
shows the known portion and has no complete return rate. Open the day in
the return calendar to see which currency pair is missing. Enter an
applicable rate at or before the payment to fill the gap.

![Return Calendar showing the monthly summary and daily gains and losses](../assets/screenshots/return-analysis.webp)

Both tabs can scope analysis to the household, an account or an instrument,
with additional filters. New trend ranges use up to 30 closed ledger days
ending at the most recent confirmed complete day when available. Go can fall
back to the base currency for mixed units. A range read can materialize
derived snapshots. The source facts still come from the ledger.

## Data Maintenance

Scan valuation health for missing account values, prices and exchange rates,
or out-of-date snapshots. Inspect source history, enter supported manual quotes
and FX, or review provider retrieval and rebuild plans. Completed batches are
retained when a job is cancelled. A new scan checks the remaining coverage.
A blocked plan links to manual input for matching gaps. The More menu also
offers a separately confirmed rebuild of all historical snapshots. Backups
and restores remain in Settings.
Provider configuration is in Settings.

After changing a provider or symbol, refresh the price if no matching quote
is available. Older quotes stay in source history. A legacy live quote with
no symbol revision can be used only for the matching provider's first
binding. Selecting a previous provider again records a new effective time
while keeping earlier prices and their original source.

If the current provider differs from the last one recorded in an older
ledger, Data Maintenance shows a warning. Check the provider and symbol
before saving the instrument. Saving the full form confirms that choice
going forward, even when you only changed the name. Earlier valuations
keep the last recorded provider because the switch date is unknown.

![Instrument quotes grouped by type with the latest manual price and date for each holding](../assets/screenshots/data-maintenance.webp)

## Directory and Settings

Use **Directory** to manage household members, institutions and groups.
The account form can create and select any of these while preserving the
draft. New directory entries are saved independently and remain available
if you cancel the account form.
Archiving preserves references from existing records. Go enforces the active
ownership rules.

**Settings** covers general preferences, market data, external MCP, local data,
diagnostics and About. The app offers English, Simplified Chinese, Traditional
Chinese and Japanese. Choose a locale or follow the system. Market data and
loopback MCP are optional. MCP has separate service and client authorization
controls, with read-only and read/write grants, client configuration formats
(Standard JSON, Claude Code JSON and Codex TOML), standardized MCP prompts
and read-only JSON resources, and one-click export of the app's bundled
matching Skill ZIP. For storage and archive steps, see
[installation and maintenance](../install.md#back-up-and-restore).

![External MCP settings with the service off, no authorized clients and the Export Skill Package button](../assets/screenshots/external-mcp.webp)

## Menu bar commands and keyboard shortcuts

NestSaldo exposes native **File**, **Edit**, **View** and **Go** menu commands
alongside toolbar controls. Navigation and ledger commands are disabled during
onboarding, busy operations and modal sheets. Search (`⌘F`) can still focus
a registered search field in an active sheet.

| Shortcut | Action |
| --- | --- |
| `⌘1` – `⌘5` | Overview, Ledger Activity, Accounts, Investment Assets, Tasks & checks |
| `⌘6` – `⌘7` | Wealth reports, Wealth History |
| `⌘8` / `⌥⌘8` | Asset Changes / Return analysis |
| `⌘9` / `⌘0` | Directory / Data Maintenance |
| `⌘,` | Settings |
| `⌘[` / `⌘]` | Navigate back / forward |
| `⌘N` | Record a new transaction in Ledger Activity |
| `⇧⌘R` | Open Account Reconciliation |
| `⇧⌘B` | Open Settings → Local Data for local backup |
| `⌘F` | Focus the search field on the active screen |
| `⌘R` | Refresh the active workspace |
| `⌃⌘S` | Expand or collapse the sidebar |
