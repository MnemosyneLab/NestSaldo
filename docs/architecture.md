# Architecture

The native overview follows SwiftUI and AppKit → Swift bridge client → C ABI →
Go portfolio services → SQLite. The native QA app uses a statically linked
Go archive and opens the ledger read-only. The standalone MCP server is a
separate adapter.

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
