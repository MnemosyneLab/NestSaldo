# Repository guidance

Read [architecture](docs/architecture.md) before changing the boundaries between
Swift, C and Go. See [backend provenance](backend/README.md) for the source
baseline and the included synthetic fixtures.

- Keep financial rules, exact decimal amounts and persistence in Go. Preserve
  date semantics, data provenance and transaction boundaries for the native
  ledger format.
- Use `ResponsiveFormRows` for multi-field native forms on pages, sheets and
  popovers. Use `LabeledContent` for field rows and `FormPickerRow` for ordinary
  dropdowns so inputs share a label column and fill the available width.
  Left-align labels, including wrapped labels, and stack them at narrow widths.
  Forms with one or two inputs can stay compact.
- In fixed-height or resizable sheets, keep the title and body top-aligned
  and keep the action row outside scrollable content.
- For a user-editable date, date range, wall time or combined instant, reuse
  `LedgerDateField`, `LedgerDateRangePicker`, `LedgerLocalTimeField` or
  `LedgerDateTimeField`, respectively. Keep native picker controls, input parsing
  and AppKit/SwiftUI interop inside those shared components. Read-only dates,
  calendar charts, fixed presets, time zone preferences and use-now actions are
  distinct from date and time inputs. See [native date and time fields](docs/native/native-date-time-pickers.md).
- Use the backend's `internal/jsoncodec` for maintained Go JSON encoding and
  decoding.
- Use synthetic ledgers and explicitly isolated settings and database paths
  for development and QA. Keep user data and generated artifacts out of Git.
- On every Mac, run one Nestworth QA instance at a time. Verify the QA bundle
  ID, path and process ownership before launch or cleanup. After each case,
  including a failure, retry or interruption, close the run's QA process and
  verify it has exited before the next launch. Preserve unrelated instances.
- Preserve imported assertions when porting a feature. Document test coverage
  that depends on a desktop host or native macOS behavior.
- Use Conventional Commits and keep substantive backend changes separate from
  repository and dependency maintenance.
