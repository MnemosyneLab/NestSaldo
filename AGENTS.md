# Repository guidance

Read [architecture](docs/architecture.md) before changing the boundaries between
Swift, C and Go. See [backend provenance](backend/README.md) for the source
baseline and the included synthetic fixtures.

- Keep financial rules, exact decimal amounts and persistence in Go. Preserve
  date semantics, data provenance and transaction boundaries for the native
  ledger format.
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
