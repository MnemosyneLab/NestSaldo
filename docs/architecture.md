# Architecture

The macOS window calls typed Swift clients backed by a statically linked Go archive.
Go startup holds the ledger's instance lock and reconciles pending restores
before it returns a ready or verified empty state. An empty session can create
a household and history origin or preview and install a native backup. The
window reopens the ledger session after either operation before showing Overview.

A ready management session attaches the Go settings store to the ledger.
Directory edits, portfolio reads, backup, recovery and the optional loopback
MCP listener share the application service and its write coordinator. Startup
resumes a previously enabled listener. Closing the app drains writes and closes
the listener. The C ABI also offers a read-only handle for portfolio inspection.

## Responsibilities

- **macOS** owns presentation, interaction state, accessibility, localization
  and native integration.
- **C bridge** owns the interoperability contract, including payload lifetimes
  and error translation.
- **Go** owns use cases, validation, financial calculations and persistence. Keep exact decimal values through the boundary and apply display
  formatting in the UI.

The Go baseline lives directly in this repository and evolves here. Its
provenance and import scope are recorded in the [backend README](../backend/README.md).
Use isolated synthetic data for native development. The native ledger starts at
SQLite schema 1 with its own application ID.
Local backup and restore require the native database identity and archive format.

A native backup includes the SQLite configuration and its provider credentials.
On restore, the native host preserves the verified archive and safety copy.
Before it starts services against the installed ledger, it removes the archived
MCP listener authorization from that ledger. Provider keys and operation
receipts follow the restored data. External MCP stays disabled until a user
enables access in Settings, which creates a new connection identity and bearer.
Ordinary restarts without a restore still honor the current host authorization.
