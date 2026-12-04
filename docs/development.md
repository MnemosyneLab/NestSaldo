# Local development

Use full **Xcode 27.2** on Apple silicon for the native app. The project targets
macOS 27.0+ and arm64. Install Python 3 and the Go version in
[`backend/go.mod`](../backend/go.mod). Go-only checks also run on Linux with a
C compiler. [Continuous integration](../.github/CI.md) lists the hosted checks.

## Repository layout

| Path | Contents |
| --- | --- |
| [macOS](../macOS/) | SwiftUI and AppKit app, localized resources and native tests |
| [bridge](../bridge/) | C ABI headers and contract |
| [backend](../backend/) | Go backend, tests and synthetic fixtures |
| [scripts](../scripts/) | Local packaging, QA and test entry points |
| [skills/nestworth](../skills/nestworth/) | Optional skills for local MCP clients |

## Package a local Release app

From the repository root, run:

```sh
export GO_EXECUTABLE="$(command -v go)"
scripts/build/macos-build package
scripts/build/macos-build package --qa
```

The default output is `dist/NestSaldo.app` with the bundle ID
`com.mnemosynelab.nestworth`. The QA output is `dist/Nestworth QA.app` with
`com.mnemosynelab.nestworth.qa`. Both bundles display **NestSaldo**. The wrapper builds the shared Xcode scheme
in Release mode, checks the bundle, arm64 binary and ad hoc signature, and
replaces the selected output after verification. It uses Go caches under
`.build/` unless you supply `GOCACHE` and `GOMODCACHE`. Set
`GO_EXECUTABLE` to the pinned Go binary so the Xcode phase uses it.

For a distribution image, follow the [release runbook](release.md#build-and-sign-the-candidate).

## Build the Debug QA app

Open `macOS/Nestworth.xcodeproj` for source editing. On a shared Mac, use the
same fixed DerivedData directory and the QA lock for the build and interactive
run. Use the shared Go cache locations already assigned on that host. The
following example uses the repository's default Go caches.

```sh
export GO_EXECUTABLE="$(command -v go)"
export GOCACHE="${GOCACHE:-$PWD/.build/go-cache}"
export GOMODCACHE="${GOMODCACHE:-$PWD/.build/go-mod}"
scripts/qa/native-overview-qa-process.swift lock /bin/bash -c '
  set -euo pipefail
  derived="$PWD/.build/native-overview"
  app="$derived/Build/Products/Debug/Nestworth QA.app"
  if [[ -d "$app" ]]; then
    scripts/qa/native-overview-qa-process.swift idle "$app"
  fi
  xcodebuild -project macOS/Nestworth.xcodeproj -scheme "Nestworth QA" \
    -configuration Debug -destination "platform=macOS,arch=arm64" \
    -derivedDataPath "$derived" build
  qa_run="$(scripts/qa/native-accounts-qa prepare overview)"
  scripts/qa/native-accounts-qa run "$app" "$qa_run" complete
'
```

Use a logged-in macOS GUI session. The runner verifies the QA app and synthetic
fixture, supplies both `NESTWORTHUI_DATABASE_PATH` and
`NESTWORTHUI_SETTINGS_PATH`, and closes its owned process after each case.
Use `pass`, `fail` or `skip` at the prompt. A plain app launch uses the
bundle-specific Application Support directory. Keep QA files under `.local/`
and build output under `.build/`.

## Checks

From the repository root:

```sh
(cd backend && CGO_ENABLED=1 GOWORK=off go test -mod=readonly -short -count=1 -timeout=5m ./...)
(cd backend && CGO_ENABLED=1 GOWORK=off go vet -mod=readonly ./...)
```

See the [native QA recipes](native/qa.md) for focused C bridge, Swift client,
GUI and XCTest commands and the [importer's verification guide](../backend/tools/import-wails-ledger/README.md#reproduce-verification)
for the standalone Wails fixture checks. Record the tested commit, the app
bundle and macOS/Xcode versions, and distinguish Swift/C/Go checks from
real-window coverage.

## Clean local build outputs

Finish manual Xcode builds and tests first. Preview the paths before removing
them:

```sh
scripts/build/macos-build clean
scripts/build/macos-build clean --apply
scripts/build/macos-build clean --all --apply
```

The second command keeps the repository Go caches. The last also removes those
caches. Cleanup is scoped to `.build/`. Packaged apps are in `dist/` and
QA data is in `.local/`.
