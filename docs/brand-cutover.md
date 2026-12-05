# NestSaldo cutover

## Reference inventory

| Surface | Before | After |
| --- | --- | --- |
| GitHub | `MnemosyneLab/NestworthUI` | `MnemosyneLab/NestSaldo` after acceptance |
| Go module | `github.com/MnemosyneLab/NestworthUI/backend/v2` | `github.com/MnemosyneLab/NestSaldo/backend/v2` |
| C bridge | `cmd/nestworth-bridge`, `Nestworth*.h`, `libnestworth.a`, `nw_*`, `NW_*` | `cmd/nestsaldo-bridge`, `NestSaldo*.h`, `libnestsaldo.a`, `nestsaldo_*`, `NESTSALDO_*` |
| Xcode | `macOS/Nestworth.xcodeproj`, `Nestworth QA`, `NestworthTests`, `NestworthUITests` | `macOS/NestSaldo.xcodeproj`, `NestSaldo QA`, `NestSaldoTests`, `NestSaldoUITests` |
| App bundles | `Nestworth.app` or prerelease `NestSaldo.app`, `Nestworth QA.app` | `NestSaldo.app`, `NestSaldo QA.app` |
| Bundle IDs and data roots | `com.mnemosynelab.nestworth` and `.qa` under `~/Library/Application Support/` | `com.mnemosynelab.nestsaldo` and `com.mnemosynelab.nestsaldo.qa` under the same parent |
| Settings and QA | `NESTWORTHUI_*`, `NESTWORTH_*`, old QA launch marker and lock | `NESTSALDO_*`, `--nestsaldo-qa-owner`, lock keyed to the new QA bundle ID |
| Backup and recovery | `Nestworth` manifest, `.nestworthui-backup`, old restore and status names | `NestSaldo` manifest, `.nestsaldo-backup`, `.nestsaldo-restore-journal.json`, `.nestsaldo-backup-status.json` |
| MCP | `Nestworth` handshake, `nestworth` configuration key and metadata prefix | `nestsaldo` handshake and configuration key, `nestsaldo.errorRecovery` |
| Skill | `skills/nestworth`, `$nestworth` | `skills/nestsaldo`, `$nestsaldo` |
| Release artifacts | Historical prerelease asset names | `NestSaldo-<version>-macOS-arm64.dmg`, `SHA256SUMS.txt` |

The runtime uses the new bundle IDs for preferences and the default support
directories. Its per-ledger instance lock is adjacent to the selected ledger,
and the QA launcher lock uses the QA ID. The native project has no app-owned
Keychain service constant. The release owner's notarization Keychain profile
is selected separately through `NOTARY_PROFILE`.

## Repository and release order

1. Review the brand PR in `MnemosyneLab/NestworthUI`. Confirm both GitHub CI
   jobs cover its revision and record their run and job URLs. Complete the
   Mac mini checks below with synthetic data and record the tested head.
2. After approval, merge in the current repository. The repository
   administrator then renames it to `MnemosyneLab/NestSaldo`. Until that
   cutover, use `https://github.com/MnemosyneLab/NestworthUI.git` for checkouts.
3. Update existing developer remotes, open Codex environments or saved
   templates bound to the old repository, and CI or integration references
   outside this repository. Confirm the personal connector still lists the
   repository and that a fresh Codex checkout resolves `main` under the new
   slug. For an existing clone, verify the remote and module from the root:

   ```sh
   git remote set-url origin https://github.com/MnemosyneLab/NestSaldo.git
   git ls-remote origin refs/heads/main
   (cd backend && GOWORK=off go list -m)
   ```

4. Disable the old app's MCP listener when retiring that instance. On the
   new app, authorize the required mode and install the new `mcpServers.nestsaldo`
   entry from Settings. Remove the retired client entry, replace the installed
   skill with [`skills/nestsaldo`](../skills/nestsaldo/) and reopen the client or
   Codex chat to refresh discovery. For authorization details see the
   [skill connection guide](../skills/nestsaldo/references/connection.md).
5. Verify the clone, issue form, contribution, security and release URLs
   under the new slug. Follow the [release runbook](release.md) to package,
   sign, notarize and approve the exact candidate before publishing.

## Mac mini acceptance

- Build both packages with `scripts/build/macos-build package` and
  `scripts/build/macos-build package --qa`. Check their app filenames,
  display names, executable names, bundle IDs, arm64 binaries and signatures.
  With both cache overrides unset, compare the Go build's shared cache
  locations with the selected toolchain's `go env GOCACHE GOMODCACHE`.
- Launch on a disposable Mac mini account. Verify production starts at
  onboarding and creates its own ledger and preferences. Place synthetic
  sentinel files in the earlier native support directory and verify they
  remain untouched. Run the QA app with the isolated data paths and
  [single-instance recipe](development.md#build-the-debug-qa-app).
- Create a synthetic NestSaldo backup and inspect its name, manifest and
  restore preview. Try a legacy native archive, including a copy renamed
  with the new extension. Restore a new-brand archive through onboarding,
  reopen it and verify the ledger and disabled MCP state. Exercise the
  [Wails restore workflow](../backend/tools/import-wails-ledger/README.md#open-the-result)
  with a synthetic converter output.
- With an isolated client config, connect using the newly copied entry.
  Verify the app shows read-only versus read-write as selected,
  `initialize` reports `nestsaldo`, read-only hides and rejects writes, and
  read-write can write only to the disposable ledger. Record results with
  the token redacted, revoke the test authorization and close the QA instance.
- Spot-check About and the installation, onboarding and backup labels in
  English, Simplified Chinese, Traditional Chinese and Japanese. Record
  whether each check was hosted CI, command-line or a real-window test.

## Audit tracked references

Run from the root after staging all renames. The pathname scan should be empty.

```sh
git ls-files | LC_ALL=C grep -in 'nestworth'
git grep --cached -ail 'nestworth'
git grep --cached -inI 'nestworth'
git grep --cached -nI -E '\b(nw_|NW_)'
```

The expected content hits are:

- This inventory and runbook names the pre-cutover repository and old
  identifiers. The README and release runbook identify the historical
  prerelease. The changelog preserves its earlier entry.
- The Wails importer guide, fixture producer and overlay script retain the
  independent NestworthGo name, its Go module and Wails backup extension.
  README navigation, provenance and linked upstream Wails/Gio evidence
  also retain the independent project name. The imported backend's license
  retains the original copyright.
- The QA guide links to a historical commit using its original GitHub URL.
- The review position epoch seed is an input to the existing deterministic
  Wails UUID derivation. Preserving it keeps imported investment-review IDs
  stable. The numeric SQLite application ID and schema stay the same.
- The default-path and backup rejection tests use old identifiers as
  negative fixtures. All ledger and app data used by these checks is synthetic.
