# Native accounts, ledger activity and investment assets

The Wails account, History and Portfolio flows guide the business coverage.
Gio supplies evidence for civil dates, shared ownership and native interaction.
The SwiftUI shell keeps the existing sidebar and coordinates navigation by the
Go account, activity and instrument identifiers. Presentation uses native
controls, exact amount formatting and separate narrow-window destinations.

| Stage | Surface and actions | Boundary |
| --- | --- | --- |
| Accounts | Searchable list with ownership, institution, group, type and archive filters. Optional institution sections show signed net balances and valuation coverage for the visible accounts. Detail prioritizes the current balance or amount owed and shows conversion and valuation gaps. Create and edit metadata, ownership and applicable opening balance or valuation. Confirm archive or restore. | Wails AccountCreateWizard, AccountDetail and OwnershipFields, with Gio account maintenance and cash/credit-card evidence. Cash actions and balance corrections connect to Ledger Activity. Trades and position maintenance connect to Investment Assets. |
| Ledger Activity | Paginated table with pinned headers and date, account and type filters. Cross-currency rows identify the sent and received amounts. Activity detail uses a pane when width permits and preserves the list beneath narrower detail navigation. Record supported cash, transfer, liability and value changes with Go previews. Confirm eligible reversal, correction and repeat. | Wails HistoryPage and record-change workflows. Previously posted investment activity remains readable. Credit-card repayment and balance reconciliation stay supported. Retired card purchase/refund writes are excluded. |
| Investment Assets | Sortable positions, an instrument catalog independent of holdings, and a separate portfolio view. Instrument detail includes holdings, price/NAV performance and related activity. Buy, sell, dividend, existing position import, transfer and adjustment retain Go projections and linked cash effects. | Wails PortfolioPage, HoldingsTab, InstrumentManagement, InstrumentForm and PricePerformancePanel at `ec64bce2`. |
| Quote-assisted entry | Cross-currency transfer, currency conversion, and buy/sell can fill one blank side in either direction from a local quote. The entry shows its reference date, source and orientation or unit. | Wails RecordChangeForm, CalculateAmounts and QuoteHint at `ec64bce2`. The same Go preview and confirmation still apply, including the separate fee and resulting balances. |

## Account combinations

The native form reads the complete option set and inclusion defaults from Go.
The rows below describe the business meanings behind the account choices.

| Account | Initial setup | Follow-up actions |
| --- | --- | --- |
| Cash on hand | Single-currency balance or multi-currency cash. | Cash movement, reconciliation and transfer. |
| Bank account and digital wallet | Balance or holdings according to the catalog. | Cash and transfer operations. Holdings accounts can carry eligible positions. |
| Brokerage, investment and pension | Holdings or manual value according to the catalog. | Portfolio transaction or value adjustment appropriate to the tracking mode. |
| Crypto exchange | Holdings. | Position and cash operations. |
| Property, vehicle, insurance and collectibles | Manual value. | Value adjustment. |
| Receivable | Balance or manual value. | Applicable cash or value adjustment. |
| Credit card and loan | Positive outstanding balance and liability role. | Repayment and debt reconciliation. Loans support eligible drawdowns. |
| Other | Eligible asset or liability combinations from the catalog. | Actions follow role and tracking mode. |

Opening dates are civil days in the ledger time zone. The first allowed date
is the ledger history origin day. Create can use the current instant and a
zero opening balance. Holdings begin without an opening amount. Metadata
edits keep the established role, tracking mode and default currency. Go
validates equal and explicit ownership and protects archived references.


## Investment read and entry contracts

- The catalog includes unheld, active, archived and managed-product instruments.
  The shared instrument service owns metadata, price currency and provider
  validation. Managed products retain their existing account workflow. A
  no-quote date is a single closure fact, written through the quote service with
  an operation ID. It uses the configured market calendar where available and
  the ledger time zone otherwise.
- Prices opens at one month. The six periods use the Go performance series for
  both the figure and chart. The separate period comparison uses the Go returns
  report. Unavailable returns retain any stored daily observations and the
  reason. Price-basis changes break the line. Latest quotes and raw observations
  remain available in a disclosure.
- The Portfolio tab shows current holdings-only values by category and by
  account. Category percentages use valued investments. The date control
  selects the historical market-value series for the same investment scope.
  The backend reuses published daily snapshots and uses historical replay when
  portfolio positions can fall outside the household net-worth snapshot
  scope. Partial points can expose a known subtotal in the table.
- Quote-assisted entry is a read-only calculation. A quote newer than the entry
  time, a stale provider or Agent quote at that time, or a currency, quantity unit or provider configuration mismatch cannot
  fill an amount. Manual observations retain the ledger's standing
  reference policy. The button rechecks the quote identity and leaves populated
  draft fields intact. Go rounds the suggested money directly to currency
  precision and quantity to eight decimal places, half-even. Settlement and
  fee accounting continue through the normal ledger command.
