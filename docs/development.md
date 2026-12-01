# Local development

The macOS source directory is intended for SwiftUI and AppKit development in
Xcode. See [backend/go.mod](../backend/go.mod) for the Go version and
[architecture](architecture.md) for the boundaries between layers. The native
Xcode target and C bridge build are pending.

## Workspace data

Keep local development and QA files under `.local/` at the repository root.
For a workflow that opens a ledger or settings, set
`NESTWORTH_DATABASE_PATH` and `NESTWORTH_SETTINGS_PATH` to explicit paths in a
dedicated synthetic run directory before launching. Use separate files for
each run that needs isolation.

## Go checks

Run affected packages first. Run broader checks when the change affects shared
backend behavior. The backend and Eino provider are separate modules. Run these
commands from the repository root for each module you need to check.

```sh
(cd backend && GOWORK=off go test -mod=readonly ./...)
(cd backend && GOWORK=off go vet -mod=readonly ./...)
(cd backend/providers/einoopenai && GOWORK=off go test -mod=readonly ./...)
(cd backend/providers/einoopenai && GOWORK=off go vet -mod=readonly ./...)
```

Format changed Go files with `gofmt`. Record which checks ran and which need
a later native verification pass in the pull request.
