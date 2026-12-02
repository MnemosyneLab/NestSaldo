# Native Overview parity

The Wails Overview reads the whole household. Portfolio and trend calls in
`frontend/src/features/overview/{OverviewPage,NetWorthTrendCard}.tsx` consume Go
results separately. Gio's `experiments/gio/internal/desktop/overview*.go` confirms
the native range, attention, allocation and breakdown workflows. The native
page reuses its existing valuation and chart components.

| Workflow | Wails and Gio reference | Native coverage |
| --- | --- | --- |
| Current overview | Portfolio overview provides a current valuation, independent price and FX reference dates, missing inputs and known subtotals. | Lead with net worth, coverage and the valuation date. Distinguish a current estimate from a published closed day. Give missing inputs priority and link to their native account or maintenance context. |
| Net worth trend | Wails uses the ledger dates, seven shortcuts and adjacent ranges. Go supplies the period change, estimated change, daily values and gaps. The table gives date, net worth, assets, liabilities and coverage. Gio uses the same domain trend. | Native date shortcuts, adjacent and custom ranges feed the same Go trend. Chart, table and day details share selection. Weekly and monthly views select Go's last displayable closed observation from each interval. Daily gaps still split the line. Wealth History and Data Maintenance receive the actual selected date or range. |
| Composition | Assets and liabilities by type are separate. Wails and Gio use the Go allocation tree, with real institution and account paths and explicit coverage counts. | Reuse the native category chart and Sankey, with financial display values and an account path table. Retain true zero and missing counts. |
| Breakdowns | Institution, account type, member and group use Go amounts and share basis points. Wails opens Accounts with the corresponding dimension. | Use one native breakdown section and open the matching Accounts filter. Account paths can also open the investment holdings view when applicable. |
| Recent activity | Go provides the latest activities and display names. Wails and Gio group by ledger date and link to the ledger. | Retain a compact view of the latest activity and use the existing ledger destination. |
| Available funds and upcoming checks | Wails calls separate liquidity and scheduled actions endpoints. | Show Go's unreserved funds for today and 30 days out plus upcoming counts from the same liquidity capture. Missing FX leaves a known subtotal. These read-only summaries have no dedicated page actions. |

The reference implementations are used for business coverage and drill-down
behavior. Layout and interaction use the native app's existing theme and
window materials.

Go emits exact monetary strings, ledger-day bounds and snapshot status. The
native client uses currency-aware formatting for all overview amounts and
uses floating point only for plot geometry. Liability panels show debt
magnitudes consistently. Positive assets feed the flow diagram, and negative
asset values, real zero and missing components are disclosed separately.
An unassigned row describes accounts with no institution or group. Native
breakdown rows also carry Go's valuation coverage. A row can show a genuine
zero, a known subtotal, or an unavailable amount.
