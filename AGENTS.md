# Repository guidance

Read [architecture](docs/architecture.md) before changing the boundaries between
Swift, C and Go. See [backend provenance](backend/README.md) for the source
baseline and the included synthetic fixtures.
Use the [documentation index](docs/README.md) for current native workflows
and [local development](docs/development.md) for QA setup. For packaging or
distribution changes, consult the [first-release checklist](docs/release.md).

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
  `LedgerDateTimeField`, respectively. The shared wall-time editor uses a
  unified picker button that opens the clock dial, including inside the
  combined field.
  Use the shared two-calendar editor for every custom inclusive interval,
  including filters, trends and reports. Use single-day fields for independent
  dates and snapshot comparison. Keep native picker controls, input parsing and
  AppKit/SwiftUI interop inside the shared components. Read-only dates, calendar
  browsing, fixed presets, time zone preferences and use-now actions are
  distinct from date and time inputs. See [native date and time fields](docs/native/native-date-time-pickers.md).
- Use the backend's `internal/jsoncodec` for maintained Go JSON encoding and
  decoding.
- Share Go build and module caches across local tasks, checkouts and worktrees.
  Honor `GOCACHE` and `GOMODCACHE` independently. Leave unset values to
  the selected Go toolchain. Do not create private cache copies in a checkout,
  temporary directory or home directory. Isolated CI jobs and explicit
  cache-isolation tests are exceptions.
- Reuse the fixed QA app, DerivedData path and process lock for each workflow.
  Put temporary QA runs under the project's designated ignored `.local/` paths,
  never directly under `$HOME`. After verification, remove only disposable
  artifacts owned by the run. Preserve required evidence, standard user
  caches and other runs.
- Use synthetic ledgers and explicitly isolated settings and database paths
  for development and QA. Keep user data and generated artifacts out of Git.
  Follow the [native QA recipes](docs/native/qa.md) when checking app behavior.
- On every Mac, run one NestSaldo QA instance at a time. Verify the QA bundle
  ID, path and process ownership before launch or cleanup. After each case,
  including a failure, retry or interruption, close the run's QA process and
  verify it has exited before the next launch. Preserve unrelated instances.
- Preserve imported assertions when porting a feature. Document test coverage
  that depends on a desktop host or native macOS behavior.
- Use Conventional Commits and keep substantive backend changes separate from
  repository and dependency maintenance.
