# CI checks

CI runs on ready-for-review pull requests targeting `main` and pushes to `main`. Draft PR jobs are skipped; marking a PR ready starts CI, and converting it back to draft requests cancellation of its previous run. GitHub may display skipped runs. New PR revisions cancel older runs for that PR.

| Changed paths | Linux Go | macOS native |
| --- | --- | --- |
| `backend/`, shared bridge headers/config, workflows, or other unclassified files | Run | Run |
| `skills/nestsaldo/` only | Run | Skip |
| `macOS/`, `bridge/tests/`, `scripts/build/`, `scripts/qa/`, or `scripts/tests/` only | Skip | Run |
| `docs/`, listed top-level docs, or repository templates/metadata only | Skip | Skip |

The path check runs for ready PRs and main pushes and selects both jobs if it cannot establish a
base. If the checks become required, require **Changed paths** along with
**Linux Go** and **macOS native** so a path-selection failure blocks merging.
GitHub reports deliberately skipped jobs as successful for required checks.

## Quick checks

From `backend/`, using the Go version in `go.mod` and a C compiler:

```sh
CGO_ENABLED=1 GOWORK=off go test -mod=readonly -short -count=1 -timeout=5m ./...
CGO_ENABLED=1 GOWORK=off go test -mod=readonly -tags=jsoncompat -count=1 ./internal/jsoncodec ./internal/domain
CGO_ENABLED=1 GOWORK=off go vet -mod=readonly ./...
CGO_ENABLED=1 GOWORK=off go vet -mod=readonly -tags=wailsledgerimport ./tools/import-wails-ledger
CGO_ENABLED=1 GOWORK=off go test -mod=readonly -tags=wailsledgerimport -count=1 ./tools/import-wails-ledger
```

The Linux Go job also runs `python3 scripts/tests/test-macos-build-skill.py` to
verify standalone Skill packaging.

On arm64 with Xcode 27.2, the native job checks shared date/time picker use,
runs `scripts/tests/test-native-catalog` and the standalone chart/input checks,
builds the **NestSaldo QA** Debug app from [the development guide](../docs/development.md),
then uses the documented synthetic seed and `scripts/tests/test-native-bridge` to
check the C ABI against the Go Overview and trend DTOs. This also checks buffer
ownership, invalid input, concurrent close and that the ledgers remain unchanged.
The job also runs `scripts/tests/test-native-overview-parity` and the headless
`scripts/tests/test-native-management-client` suites (`wealth-reports`,
`accounts`, `activity`, `investments`, `maintenance`, `wealth-history`,
`asset-changes`, `return-analysis`, `directory`, `local-data`, `preferences`,
`themes`, and `external-mcp`) against isolated ledgers.
The smoke tests explicitly reuse the arm64 Go archive from the same fresh QA
Xcode build; standalone scripts build their own unless an absolute
`NESTSALDO_BRIDGE_ARCHIVE` is supplied. CI also passes the C smoke test’s seed
executable to the Swift suites via `NESTSALDO_BRIDGE_SEED`. Each Swift suite
compiles its sources in one pass and shares the SDK module cache. Fixtures
and test executables remain isolated.
The warm-cache build check changes only the public header in a temporary source
copy and confirms that the rebuilt Go archive reports the new ABI version. It
runs for all main pushes and for PR changes outside Swift source and documented
metadata; unknown or unavailable comparisons run it. The lightweight packaging
cache assertions still run whenever the macOS job runs.
Use the development guide for manual GUI acceptance runs on an isolated QA host.

Both jobs use the setup-go cache for modules and compiled objects, scoped by
runner platform, architecture, Go version and `backend/go.sum`. The macOS job
builds directly with Xcode and inherits the cached Go directories. The local
packaging wrapper inherits the selected Go toolchain's cache defaults and
supports independent environment overrides. It runs outside this workflow.

## Extended checks

From `backend/`:

- Drop `-short` to run the dense SQLite parameter-boundary regression, the
  full analysis wall-clock profile, the response-size measurement profile, and
  the representative MCP wire-size and request-count profile. Quick CI keeps
  the mixed-currency value assertions on a small fixture and retains MCP
  payload parity, pagination and the wire ceiling.
- Run `go test -mod=readonly -tags=perf -run '^TestMCPPayloadBudgetsLarge$' ./internal/mcpserver`
  for the large synthetic MCP profile. Other scale tests use `-tags=perf` and
  an explicit `-run` for the named test. Benchmarks are opt-in with `-bench`.
- Use `NESTSALDO_LIVE_MARKET_DATA=1` with `TestControlledLiveProviderChecks`
  for opt-in provider HTTP tests, `-tags=jsoncompat` for JSON compatibility,
  or `tools/import-wails-ledger/test-import-wails-ledger` with the pinned Wails
  checkout for the cross-repo migration fixture.

## Manual iDroid experiment (dispatch-only)

[Experimental iDroid](workflows/idroid.yml) is a serial Linux ARM64 compatibility
probe for times when the native runner is unavailable. It cannot satisfy the
macOS check. Keep it optional. It has no automatic trigger or release step.

**Review terms before triggering.** The
[Xcode and Apple SDKs Agreement](https://www.apple.com/legal/sla/docs/xcode.pdf)
limits execution to Apple-branded hardware running macOS. The hosted Ubuntu
runner does not meet that condition. The [MIT-licensed action](https://github.com/owngoal-dev/xcodebuild-linux-action-arm64/tree/cdab9a9dba1b7651d394ddbd1918b5661d36f173)
runs privileged setup, fetches firmware from Apple, disables WindowServer and
[invokes license acceptance](https://github.com/owngoal-dev/xcodebuild-linux-action-arm64/blob/cdab9a9dba1b7651d394ddbd1918b5661d36f173/scripts/fetch-toolchain.sh).
Its license grants no rights to Apple software. Review these operations and
the [pinned iDroid source](https://github.com/tiann/iDroid/tree/5dbe45e0d780b6e2027f61804ce739302540e92c)
on updates. Firmware and runner packages are still external dependencies.

The workflow pins the upstream helper scripts, pre-checks out the pinned iDroid
revision to avoid a floating clone, fetches the upstream `toolchain-xcode-27.3`
(`27C47`) release asset verified by its SHA-256 digest
(`xcode-27.3-trimmed.tar.zst`), and verifies Darwin Go against its pinned digest.
Update that Go digest and version together with `backend/go.mod`.
Open-source host tools (`ikernel`, `fwprep`, the Darwin Go archive) and Go
module/build caches are cached via `actions/cache`; Apple firmware, macOS
rootfs and Xcode archives are never cached or published as artifacts.
Inside the guest, [idroid-checks.sh](idroid-checks.sh) builds the unsigned QA
app and Go archive once, then runs the independent C, overview, 13 management
suites, catalog, geometry, input model and cache regressions concurrently across
four workers.

After the workflow exists on the [default branch](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#workflow_dispatch),
select **Actions → Experimental iDroid → Run workflow** on a trusted ref, or run
`gh workflow run idroid.yml --ref main`. Inspect the job log for setup time,
the unsigned QA build and each timed check. The [guest script](idroid-checks.sh)
checks the arm64 app and archive, then runs synthetic C, overview, 13 management
suites, catalog, geometry, input models and cache regressions. The host checks
date/time field usage. A failed step stops the run. Later checks remain untested.
The app is never launched. Hosted NestSaldoTests, interactive UI and signing
are outside this workflow. Use real macOS for those and the existing Linux Go
job for backend coverage.
