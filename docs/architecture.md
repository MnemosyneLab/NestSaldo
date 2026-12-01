# Architecture

The planned call path is SwiftUI and AppKit → Swift bridge client → C ABI →
Go application services → Go repositories and providers. The native adapter
sits alongside the imported Go adapters.

## Responsibilities

- **macOS** owns presentation, interaction state, accessibility, localization
  and native integration.
- **C bridge** owns the interoperability contract, including payload lifetimes
  and error translation.
- **Go** owns use cases, validation, financial calculations, migrations and
  persistence. Keep exact decimal values through the boundary and apply display
  formatting in the UI.

The Go baseline lives directly in this repository and evolves here. Its
provenance and import scope are recorded in the [backend README](../backend/README.md).
Use isolated synthetic data for native development. The native ledger starts at SQLite schema 1 with its own application ID.
Local backup and restore require the native database identity and archive format.
