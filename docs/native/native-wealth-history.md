# Native wealth history

The reference paths are the Wails Historical Overview page and Gio Wealth History. Both use the Go historical overview and bounded series read models. The native page keeps the same civil dates, comparison endpoints and valuation evidence.

| Reference capability | Native path | Verification |
| --- | --- | --- |
| Closed day, exact date, previous and next day, latest day, today's capture | Date control and Today shortcut. Go supplies the timezone, origin and last closed date. The selected day's net worth, assets, liabilities and coverage sit together. | Native complete/current and Go local-midnight boundary |
| Compare closed days or a closed day and the current capture | Optional comparison, including swap for two closed dates. Exact differences, category comparisons and the Go endpoint explanation accompany the two values. | Native comparison, Go exact arithmetic |
| Asset class and currency drilldown, account expansion and changed rows | A composition filter narrows children while account totals retain their original scope. Click the disclosure arrow, account name or row space to show balances, cash and positions. Use the separate info button for valuation evidence. | Native comparison, row expansion and named account detail |
| Scoped activity and valuation evidence | On-demand sheet with original and converted amounts, dates, price and FX evidence. Ledger links carry actual account and, where applicable, instrument IDs. Market links select the missing quote or currency pair. | Native drilldown and read-only bridge |
| Closed-day trend and day table | Up to 31 inclusive days, with net worth, assets and liabilities. The exact-date control, plot and day table share a selection. Go continuity flags and valuation status control the plot. | Native chart and table selection, Go gaps and true zero |
| Historical replay and separately saved snapshots | The default day view reads historical facts without writes. Where present, saved snapshot metadata and amounts are available separately, including revision and rebuild status. | Compare read model and snapshot table before and after reads |

Asset Changes and Return Analysis have separate entry points. Their calculations and workflows are outside this page.
