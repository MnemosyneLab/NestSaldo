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
| [skills/nestsaldo](../skills/nestsaldo/) | Optional skills for local MCP clients |

## Package a local Release app

From the repository root, run:

```sh
export GO_EXECUTABLE="$(command -v go)"
scripts/build/macos-build package
scripts/build/macos-build package --qa
scripts/build/macos-build package --fast
scripts/build/macos-build package --fast --qa
scripts/build/macos-build package --fresh
```

The default output is `dist/NestSaldo.app` with the bundle ID
`com.mnemosynelab.nestsaldo`. The QA output is `dist/NestSaldo QA.app` with
`com.mnemosynelab.nestsaldo.qa`. The wrapper builds the shared Xcode scheme
in Release mode, checks the bundle, arm64 binary and ad hoc signature, and
replaces the selected output after verification. Set `GO_EXECUTABLE` to the
pinned Go binary so the Xcode phase uses it. The selected Go toolchain resolves
its usual cache locations in the current user environment. Set either
`GOCACHE` or `GOMODCACHE` to override that cache independently. You can check
the effective paths with `"$GO_EXECUTABLE" env GOCACHE GOMODCACHE`.

Packaging reuses Xcode DerivedData in `.build/macos-release` for the standard
app and `.build/macos-release-qa` for the QA app. Add `--fresh` to either
command to build once in temporary DerivedData. This preserves the reusable
Xcode directories and the Go caches.

For local testing, `--fast` keeps the Release configuration but disables Swift
optimization and uses incremental Swift compilation. Its first build populates
separate `.build/macos-fast` or `.build/macos-fast-qa` DerivedData; later builds
can reuse it. `--qa` selects the QA name and bundle ID in either mode, and
`--fresh` also works with `--fast`. Fast builds replace the same selected app
in `dist/` as regular builds and are not release candidates. Use the ordinary
Release build for distribution.

Run `python3 scripts/tests/test-macos-build-cache.py` on Linux or macOS to
check Xcode cache selection and Go cache forwarding with synthetic build
commands. On Apple Silicon the check also changes the ABI version in an isolated
source copy, rebuilds the real Go archive and opens a synthetic ledger through C.

For a distribution image, follow the [release runbook](release.md#build-and-sign-the-candidate).

## Package the NestSaldo Skill

Run `scripts/build/macos-build package-skill` to write
`dist/nestsaldo-skill-<VERSION>.zip`. This command requires Git and Python 3.
It resolves `HEAD` to a commit and reads both `skills/nestsaldo/VERSION` and
the tracked Skill files from that commit. Use `--ref <revision>` to select a
different commit or tag. VERSION must be a numeric `major.minor.patch`.

The ZIP unpacks into a single `nestsaldo/` directory containing `SKILL.md`,
`VERSION`, `agents/`, and `references/`. It is a separate artifact from the
app and contains no local MCP configuration, credentials, ledger, or cache
files. Run `python3 scripts/tests/test-macos-build-skill.py` to verify the
packaging path with synthetic Git commits.

## Shared Go caches

Use the same build and module caches across local tasks, checkouts and
worktrees. Keep each existing host override independently and let the
selected toolchain resolve unset values. Standard user caches such as
`~/Library/Caches/go-build` and `~/go/pkg/mod` are expected on macOS.
Avoid per-run copies under the checkout, temporary directories or home
directory. Isolated CI jobs and cache-isolation tests may use private paths.

To investigate growth, run this read-only check before and after each
normal test or build stage. A missing directory is normal before first use.

```sh
export GO_EXECUTABLE="${GO_EXECUTABLE:-$(command -v go)}"
"$GO_EXECUTABLE" version
"$GO_EXECUTABLE" env GOCACHE GOMODCACHE GOOS GOARCH CGO_ENABLED GOFLAGS
for cache_dir in "$("$GO_EXECUTABLE" env GOCACHE)" "$("$GO_EXECUTABLE" env GOMODCACHE)" \
  .build/go-cache .build/go-mod .build/native-accounts/go-cache
do
  if [ -d "$cache_dir" ]; then du -sk "$cache_dir"; fi
done
df -k .
```

Record the revision, source edits, command and elapsed time alongside each
sample. Compare ordinary tests, coverage, race, tagged tests and the native
bridge separately. They can produce distinct archives. Compare a later
unchanged run to check reuse. `-count=1` still allows compilation reuse.
Keep required checks enabled and avoid clearing caches between runs.

## Build the Debug QA app

Open `macOS/NestSaldo.xcodeproj` for source editing. On a shared Mac, use the
same fixed DerivedData directory and the QA lock for the build and interactive
run. Follow the [shared cache policy](#shared-go-caches) across worktrees.

```sh
export GO_EXECUTABLE="${GO_EXECUTABLE:-$(command -v go)}"
scripts/qa/native-overview-qa-process.swift lock /bin/bash -c '
  set -euo pipefail
  derived="$PWD/.build/native-overview"
  app="$derived/Build/Products/Debug/NestSaldo QA.app"
  if [[ -d "$app" ]]; then
    scripts/qa/native-overview-qa-process.swift idle "$app"
  fi
  xcodebuild -project macOS/NestSaldo.xcodeproj -scheme "NestSaldo QA" \
    -configuration Debug -destination "platform=macOS,arch=arm64" \
    -derivedDataPath "$derived" build
  qa_run="$(scripts/qa/native-accounts-qa prepare overview)"
  scripts/qa/native-accounts-qa run "$app" "$qa_run" complete
'
```

Use a logged-in macOS GUI session. The runner verifies the QA app and synthetic
fixture, supplies both `NESTSALDO_DATABASE_PATH` and
`NESTSALDO_SETTINGS_PATH`, and closes its owned process after each case.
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

The preview and ordinary cleanup preserve the legacy repository-local
`.build/go-cache`, `.build/go-mod` and `.build/go-path` directories. The
explicit `--all --apply` command also removes those repository-local directories.
Cleanup is scoped to `.build/`. User-level Go caches outside `.build/`,
packaged apps in `dist/`, and QA data in `.local/` are outside its scope.
