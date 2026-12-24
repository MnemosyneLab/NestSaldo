# Native macOS release

This is the maintainer runbook for NestSaldo releases. The native v2.0.0
prerelease used the Nestworth name and its original filenames. Before publishing,
verify that release links use the current `MnemosyneLab/NestSaldo` repository
as described in the [cutover guide](brand-cutover.md#repository-and-release-order).
The repository builds a local app and runs quick CI. Packaging and acceptance
of a distributable image are manual. This runbook's signing, notarization and
full smoke checks apply to a normal public release.

## Published release 2.1.0

[GitHub release v2.1.0](https://github.com/MnemosyneLab/NestSaldo/releases/tag/v2.1.0)
was published on December 24, 2026 at `ea8c02e` as the latest release.
Build 3 ships as an ad hoc signed, unnotarized Apple silicon DMG alongside
`nestsaldo-skill-3.0.28.zip` and `SHA256SUMS.txt`. Gatekeeper may block it.
See the [release notes](release-notes.md).

## Next release

Skill 3.0.29 and the Wealth Reports MCP tools are [unreleased](../CHANGELOG.md#unreleased).
Package the Skill from the intended release commit and verify its version
against the ZIP filename and release notes before uploading.

## Published preview: 2.0.1

The owner approved a [GitHub pre-release](https://github.com/MnemosyneLab/NestSaldo/releases/tag/v2.0.1) on December 11, 2026.
The tag points to `8a45794`. The assets are the ad hoc signed macOS arm64 DMG
for build 2, the standalone Skill 3.0.28 ZIP and their SHA-256 manifest.

The Mac mini running macOS 27.2.1 built the package and opened the app from an
isolated DMG install. Gatekeeper rejected the ad hoc build. Full packaged-app
GUI acceptance was still pending at publication. Backup and restore, old-brand
archive rejection and Wails migration passed their automated checks. The
release assets' SHA-256 digests match the local files.

See the [changelog](../CHANGELOG.md) for earlier releases.

## Version and platform audit

| Item | Repository state | Before publication |
| --- | --- | --- |
| App marketing version and build | Xcode sets `MARKETING_VERSION = 2.1.0` and `CURRENT_PROJECT_VERSION = 3` in Debug and Release. Settings → About reads the built bundle. | Owner confirms the version, build and tag for each release. Verify the final `CFBundleShortVersionString` and `CFBundleVersion`. |
| Go version stamp | [Go version defaults](../backend/internal/version/version.go) are `v2.1.0` and build `3`. The native backup manifest records `2.1.0` and `3`. | Keep Go's release stamp and its test aligned with the approved version and build. Verify both values in a fresh backup. Keep schema and archive versioning independent. |
| Ledger and archive | Native SQLite application ID `0x4e575549` (`NWUI`), current schema 2, backup format 2. Native schema 1 upgrades on open or in private restore staging. | Record the supported source formats and results from the upgrade and recovery smoke. |
| App identity and platform | Release ID `com.mnemosynelab.nestsaldo`, QA ID `com.mnemosynelab.nestsaldo.qa`. Xcode and Go target arm64 with a macOS 27.0 deployment target. CI uses Xcode 27.2. Historical QA includes macOS 27.2.1. | Verify the installed candidate on Apple silicon. Test the advertised minimum macOS version or narrow the published support to the verified versions. |
| CI | [Hosted CI](../.github/CI.md) runs quick backend tests and vets Go, builds a Debug QA app and checks the C bridge on relevant changes. | Obtain green coverage for the candidate commit. Documentation-only PRs may skip build jobs. Quick CI provides no packaged-app or Gatekeeper evidence. |

Use a clean checkout of the intended release commit. Record the commit,
Xcode and Go versions, macOS version and architecture. Use a dedicated macOS
test account or disposable environment with only synthetic data for the
shipping app. Keep the fixed QA bundle, DerivedData and shared Go caches for
QA builds, following the [native QA guide](native/qa.md). Keep real ledgers,
original captures, raw logs and signed artifacts out of Git.

## Build and sign the candidate

Build the shipping app using the maintained wrapper on Apple silicon:

```sh
set -e
export GO_EXECUTABLE="$(command -v go)"
release_commit="$(git rev-parse HEAD)"
scripts/build/macos-build package --fresh
app="$PWD/dist/NestSaldo.app"
plist="$app/Contents/Info.plist"
for key in CFBundleIdentifier CFBundleExecutable CFBundleShortVersionString CFBundleVersion LSMinimumSystemVersion; do
  /usr/libexec/PlistBuddy -c "Print :$key" "$plist"
done
xcrun lipo -archs "$app/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")"
codesign --verify --strict --verbose=2 "$app"
```

The local wrapper produces an ad hoc signed Release app. It validates the
arm64 binary, bundle identity and signature. Its output is the input to the
maintainer's distribution step. Keep distribution signing on a Mac with the
approved **Developer ID Application** identity and private key. Check the
bundle for embedded code and sign each nested code item inside out if present.
Sign the app with hardened runtime and a secure timestamp. Inspect the final
signature, runtime flags and entitlements. Follow
[Apple's distribution signing guide](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac).

Create a fresh staging directory for each image:

```sh
stage="$(mktemp -d "${TMPDIR:-/tmp}/nestsaldo-release.XXXXXX")"
mkdir "$stage/image"
ditto "$app" "$stage/image/NestSaldo.app"
staged_app="$stage/image/NestSaldo.app"
```

For distribution, the release owner supplies `DEVELOPER_ID_APPLICATION`
and `RELEASE_VERSION` without a leading `v`, then signs the staged app.
For a local ad hoc rehearsal, go straight to creating the image.

```sh
: "${DEVELOPER_ID_APPLICATION:?Set the approved signing identity}"
: "${RELEASE_VERSION:?Set the approved release version}"
codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$staged_app"
codesign --verify --deep --strict --verbose=2 "$staged_app"
codesign --display --verbose=4 "$staged_app"
```

Create and verify the image on the same Mac. Leave `RELEASE_VERSION` unset
for a local rehearsal so the image name contains `local`.

```sh
ln -s /Applications "$stage/image/Applications"
dmg="$stage/NestSaldo-${RELEASE_VERSION:-local}-macOS-arm64.dmg"
hdiutil create -volname NestSaldo -format UDZO -srcFolder "$stage/image" "$dmg"
hdiutil verify "$dmg"
```

For a local rehearsal, open this image in Finder on the isolated test account.
Copy **NestSaldo.app** to Applications, eject the image, and launch the copied
app. For distribution, sign the image before submitting it:

```sh
codesign --timestamp --identifier com.mnemosynelab.nestsaldo.dmg --sign "$DEVELOPER_ID_APPLICATION" "$dmg"
codesign --verify --strict --verbose=2 "$dmg"
```

## Notarize and verify the final image

The owner uses a local keychain `NOTARY_PROFILE` to submit the exact
signed image to Apple and keeps the submission ID, result and signing
evidence outside the repository. Proceed to stapling
only after the submission is **Accepted**. Retrieve the notary log for a
failed submission, fix and rebuild, then retest the new artifact. Follow
[Apple's DMG packaging guide](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)
and [notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

```sh
: "${NOTARY_PROFILE:?Set the local keychain profile name}"
xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait
```

Once the submission shows **Accepted**, verify the final image and package
the Skill from the same release commit. Stage the ZIP alongside the DMG and
record both checksums:

```sh
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
hdiutil verify "$dmg"
codesign --verify --strict --verbose=2 "$dmg"
skill_zip="$(scripts/build/macos-build package-skill --ref "$release_commit")"
unzip -t "$skill_zip"
cp "$skill_zip" "$stage/"
(
  cd "$stage"
  shasum -a 256 "$(basename "$dmg")" "$(basename "$skill_zip")" > SHA256SUMS.txt
  shasum -a 256 -c SHA256SUMS.txt
)
```

Check the app extracted from the final image with
`codesign --verify --deep --strict --verbose=2 /Applications/NestSaldo.app`
and `spctl --assess --type execute --verbose=4 /Applications/NestSaldo.app`.
Run the Finder install and first launch from a quarantined copy in a clean
test environment with Gatekeeper enabled. Verify the signer and normal
launch path, including an offline first-launch check for the stapled image.
Record results for the exact digest. Repackage, sign, notarize and repeat
the affected checks if any shipped bytes change.

## Required smoke

Run the shipping app installed from the exact final DMG. Use isolated
synthetic ledgers and leave the development/QA install and data alone.
Record OS and architecture, artifact digest, each case outcome, and any
uncovered branch. Use the [focused native recipes](native/qa.md) for
supporting bridge and GUI checks.

- [ ] **Install and launch.** Verify the checksum, mount the DMG, copy to
  Applications, eject and launch from Finder. Check Gatekeeper, About,
  full app Quit and relaunch. Confirm normal app storage and the shipping
  bundle ID.
- [ ] **Onboard and use the ledger.** Create a ledger with an explicit
  currency, ledger time zone and start date. Create accounts and record a
  cash entry and transfer. Check Overview, Ledger Activity and reopened
  balances against the recorded amounts and ledger-local dates.
- [ ] **Exercise valuation, Wealth Reports and reviewed actions.** Inspect one
  holding and a dated Wealth History valuation. Verify missing price or FX
  remains visible in a partial fixture. Generate a closed-period Wealth Report,
  switch between Household total and an original currency, verify opt-in
  background report generation/refresh under Settings → General → Wealth
  reports, and confirm retained reports survive backup and restore. Preview and
  cancel a repair or reconciliation, then confirm a fresh preview and verify its
  effects.
- [ ] **Back up and recover.** Make a local verified backup, cancel a restore
  preview, then restore in an isolated profile. Confirm the expected quit,
  reopened values and disabled external MCP. Exercise both first-launch
  restore and replacement of an initialized ledger. Check incompatible
  and damaged archives are rejected without replacing the live ledger.
- [ ] **Verify the brand cutover and schema support.** Use isolated synthetic
  fixtures to verify fresh storage and rejection of legacy native backups.
  Separately test the existing schema-1 upgrade and restore paths with
  synthetic ledger and archive copies using the NestSaldo identity. See
  [Mac mini acceptance](brand-cutover.md#mac-mini-acceptance).
- [ ] **Migrate a supported Wails fixture.** Run the standalone tool's
  `--check` and export on the audited synthetic schema-23 input. Verify the
  source is unchanged, review its report and restore the output in native
  onboarding. Compare household, balances, positions, dates and incomplete
  valuations. Preserve evidence of unsupported input rejection.
- [ ] **Check a normal and narrow window.** Navigate pages with keyboard and
  pointer, dismiss one date popover and verify focus returns. Check Light and
  Dark and spot-check all four languages, including About and recovery prompts.

## Public artifacts and GO/NO-GO

The proposed GitHub Release assets are
`NestSaldo-<version>-macOS-arm64.dmg`, `nestsaldo-skill-<VERSION>.zip`, and
`SHA256SUMS.txt` with hashes for both artifacts. The Skill filename takes its
version from the committed `skills/nestsaldo/VERSION`. Include the supported
platforms, signing state, known limitations,
installation, upgrade, backup and Wails migration links in the release notes.
The [Wails importer](../backend/tools/import-wails-ledger/README.md) is a
source-run tool with its own Go prerequisites and verification.
A separately shipped importer binary would need its own approved platform
scope, integrity and distribution checks.

- [ ] Owner approves the version, build, tag, release notes and artifact list.
- [ ] Build metadata and source commit match the notes. Candidate checks pass
  or explicitly skipped CI coverage has equivalent recorded evidence.
- [ ] Approved Developer ID identity, accepted notarization, staple verification,
  Gatekeeper checks and Finder installation all pass on the advertised platform.
- [ ] All required smoke cases pass against the final artifact, with recovery
  and migration evidence and a reproducible rollback.
- [ ] Compare final artifact names and checksum with the proposed public
  manifest. Keep the older app, pre-upgrade synthetic backup and the evidence
  needed to reproduce the tested candidate.

**GO** requires the owner to accept the recorded evidence for every gate.
Any missing required result or mismatch is **NO-GO**. Tag creation, GitHub
Release creation and asset uploads are separate owner actions after approval.
When the owner publishes, download the public assets again, verify
`SHA256SUMS.txt`, and check the release links and installed version.
