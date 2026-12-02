# Native data maintenance

Data Maintenance opens a local health scan. The summary shows severity counts,
the latest finalized market day, the earliest gap and the time of the last
successful scan. Data Health and Quotes & FX preserve their filters and scroll
positions when an inspection sheet closes.

| Wails workflow | Native workflow and Go contract | Acceptance case |
| --- | --- | --- |
| Data Health / Recheck | The Go scan reads local valuation coverage, price and FX gaps, provider prerequisites, and stored snapshot findings. Native rows are searchable and grouped by severity. Dependent findings can be revealed. Pending coverage, a failed scan and verified health have separate states. | Load missing price and FX, check actionable rows and dates, complete repair, then reopen and rescan. |
| Inspect an issue | Account-value issues link to the matching ledger action by ID. Quote and source issues open the matching instrument or FX pair. Provider configuration opens Settings. Agent-only and unsupported coverage explain the prerequisite. | The Agent-only fixture permits inspection, has no provider requests, and keeps the price unavailable. |
| Quotes / Instruments and FX | Bulk catalog includes current configured-source quotes, book-owned instruments, saved FX preferences and missing pairs relevant to valuation. The inspector has exact quote values, market or recorded time, provenance, range and source filters, and directional FX history. | Read current and historical observations, swap FX direction, and reopen the same ledger. |
| Manual quote / Source configuration | Go validates exact decimals, dates, source rules and the FX direction. A recorded observation keeps its configured source. A completed FX write can return a separate repricing warning. | Reject a negative price, then enter CNY 7.1256 and EUR to CNY 8.1234 on their affected dates. Compare the stored rows and latest valuation. |
| Latest and forced refresh / History repair | Latest-only and full repair use an expiring Go review bound to the chosen request and ledger state. Progress reports planned and completed requests, target status, rebuilt days and blockers. Cloud providers run only after confirmation. Cancel stops a running provider job and preserves committed work. | Cancel a preview. Repair with only the price available and observe partial completion with no network requests. Enter the FX rate, run a fresh plan, then verify with a separate scan. Backend tests use deterministic providers for refresh, rate limits and cancellation. |
| Rebuild a focused snapshot range | The preview contains the closed civil dates and Go-generated batches of up to 31 days. The ledger fences stale inputs, preserves completed batches and allows stopping between batches. Rebuild progress and health verification are independent. | Cancel a single-date preview and compare the ledger. Reconfirm a fresh plan and check exactly one revised snapshot from CNY 115 to CNY 115.25. |
| Provider setup, account value and backup | Source setup and account valuation retain their existing destinations. Local backup and recovery stay in Settings. General instrument management and instrument closure facts belong to instrument management. | Inspect a routed issue by actual ledger ID. The data maintenance suite avoids backup and instrument management. |

Wails references are DataHealthPage, SnapshotRepair, MarketDataPage,
QuoteHistorySheet, FocusedRepair, and ManualQuoteEntry. Gio corroborates
reviewed repair, explicit cancellation and partial completion. Native and
Wails QA use separate synthetic ledgers because their database formats and
application identities differ. See [Native Data Maintenance QA](../development.md#native-data-maintenance-qa)
for the reusable local checks.
