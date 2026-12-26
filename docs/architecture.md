# Architecture

The macOS window calls typed Swift clients backed by a statically linked Go archive.
Go startup holds the ledger's instance lock, reconciles pending restores, and
upgrades supported older ledgers before it checks whether onboarding is needed.
An empty session can create a household and history origin or preview and install
a native backup. The window reopens the ledger session after either operation
before showing Overview.

A ready management session attaches the Go settings store to the ledger.
Directory edits, portfolio reads, wealth reports, backup, recovery and the
optional loopback MCP listener share the application service and its write
coordinator. Startup resumes a previously enabled listener and starts the
in-process wealth report automation worker when opt-in switches are enabled
(signaling updates via `nestsaldo_wealth_reports_revision`). The automation
worker starts 1 second after opening a ledger or saving switches, polls every
5 seconds while idle (backing off to 30 seconds after transient failures),
scans a rolling 13-week nominal-end window, publishes at most one report per
step with a 250 ms yield, computes outside the write lock, re-verifies the
source revision before publishing, and retries up to 3 times on source or
snapshot conflicts. Closing the app stops background report sweeps, drains
writes and closes the listener. The C ABI also offers a read-only handle for
portfolio inspection.

## Responsibilities

- **macOS** owns presentation, interaction state, accessibility, localization
  and native integration.
- **C bridge** owns the interoperability contract, including payload lifetimes
  and error translation.
- **Go** owns use cases, validation, financial calculations and persistence. Keep exact decimal values through the boundary and apply display
  formatting in the UI.

The Go baseline lives directly in this repository and evolves here. Its
provenance and import scope are recorded in the [backend README](../backend/README.md).

## Storage and recovery

The native ledger uses SQLite schema 2 and application ID `0x4e575549`
(`NWUI`). The app stores the ledger and preferences in separate files, using
its bundle ID under Application Support when no paths are supplied.
Opening a schema-1 ledger upgrades it in a single verified transaction. Managed
product terms move to `product_access_terms`. The native restore flow verifies the
NestSaldo manifest identity and upgrades a compatible schema-1 archive's
private staging copy before installation.
Retain the original archive if you need its historical data. New backups use
schema 2 and native archive format 2.

Schema 2 records a provider or symbol change as a dated instrument preference
observation. Its `instrument.provider-selection.v1.` configuration entry links
the observation to an immutable provider binding revision and records the
selection order for edits at the same instant. Both writes are in the same
transaction. Selecting a previous provider can therefore reuse its quote
history without moving the effective date of the original binding. Existing
ledgers retain their recorded binding history. Provider live quotes carry
the binding revision used for the request.

New native backups omit the Mac's MCP listener authorization. When present,
the exporter removes it on a private SQLite snapshot and compacts that copy
again before packaging. This leaves the running listener and its credentials
unchanged. The archive still includes MCP plans and operation receipts,
other SQLite configuration, retained wealth report
archives (`wealth.report.v1.` keys storing report indexes, up to three version
bodies per period, and source checkpoints within schema 2—with no persisted
batch queue table), and provider credentials. Consecutive same-day impact
checkpoints merge (up to 512 groups); rebuilding daily snapshots does not clear
pending report verification, and manual price/FX edits check both old and new
effective dates. Non-valuation configuration writes—including report automation
toggles, MCP connections/plans/receipts, and periodic pruning of expired
`mcp.plan.*` previews and excess completed `mcp.operation.*` receipts—fold
their physical revisions into the report anchor so saved reports stay fresh.
Pruning keeps the newest 200 succeeded or failed operation receipts and
all receipts created within the last seven days. Pending and unknown
outcomes stay available. After pruning, an old operation ID alone cannot
prevent duplicate execution. See [retry guidance](../skills/nestsaldo/references/recovery.md).
Backup creation and restore verify retained report archive
integrity before installing. On restore, the native host preserves the verified
archive and safety copy.
Each new restore uses a private staging name and checks for unfinished
recovery before moving the live database and its sidecars. Earlier archives
and pre-restore safety copies may still contain an authorization. Before it
starts services against the installed ledger, the app removes any such
authorization from that ledger. Provider keys and operation
receipts follow the restored data. External MCP stays disabled after restore. Settings independently manages the
client authorization and the local listener. Ordinary restarts honor the saved
listener preference and authorization.

See [installation and maintenance](install.md) for recovery steps and the
[standalone importer](../backend/tools/import-wails-ledger/README.md) for
the Wails schema and conversion contract.
