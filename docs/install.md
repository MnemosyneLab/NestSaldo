# Install and maintain NestSaldo on macOS

NestSaldo targets Apple silicon (arm64) and macOS 27.0 or later. To try the
current source, build
`dist/NestSaldo.app` with the [local packager](development.md#package-a-local-release-app).

## Install a packaged app

For a local build, move `dist/NestSaldo.app` to Applications in Finder and open
it. The local packager uses ad hoc signing. For a NestSaldo DMG, verify its
checksum first, open the image, drag **NestSaldo.app** to Applications, eject the
image and open the installed app. If macOS rejects the public candidate,
stop and report the exact message via the [issue form](https://github.com/MnemosyneLab/NestworthUI/issues/new/choose).

From the folder containing the published DMG and its checksum manifest, run
`shasum -a 256 -c SHA256SUMS.txt`. Continue only if the DMG is reported as
`OK`. Get both files from the same official release and keep the filenames
as published. A matching hash checks the download's bytes. macOS assesses
the distribution signature separately.

## First launch

Create a household ledger and choose its base currency, time zone and history
start, or select **Restore from a Local Backup…** and preview a compatible
`.nestworthui-backup`. A ready ledger opens Overview. A standard install keeps
`ledger.sqlite` and `preferences.json` under
`~/Library/Application Support/com.mnemosynelab.nestworth/`.

For a ledger from the Wails app, start with the
[standalone importer](../backend/tools/import-wails-ledger/README.md). It produces
the native archive that the onboarding restore accepts.

## Back up and restore

1. Open **Settings → Local Data → Create Backup…**. Save the verified
   `.nestworthui-backup` in a private location separate from the live ledger.
   It can contain all household records, provider API keys and saved settings.
2. To restore into an initialized ledger, use **Settings → Local Data →
   Restore from Backup…**. Read the preview, choose which optional
   preferences to restore and confirm. Restoring replaces the ledger and
   can reinstate saved provider keys. NestSaldo quits after a successful install.
3. Reopen NestSaldo and check the household, balances, recent records and
   dates. External MCP starts disabled after restore. Create a fresh
   authorization in Settings if you use a client.

Native backups use archive format 2. Native schema 1 and 2 archives with a
valid manifest and database are supported. Schema 1 is upgraded on a private
staging copy during restore. Keep the original archive. See
[storage and recovery](architecture.md#storage-and-recovery).

## Upgrade and roll back

NestSaldo is the new name of the native Nestworth app. To upgrade from
`Nestworth.app`, back up the ledger, quit the old app, and move the old app
out of Applications before installing `NestSaldo.app`. Keep the old copy
with its backup for rollback. Leave the existing Application Support folder
in place. The two app names use the same bundle identifier and ledger
location. Open only the replacement from Applications and update any old
Dock shortcut.

Before replacing an earlier native app, create a backup with that build, quit
the app, and retain the original app and a private copy of its entire
Application Support folder. Copy the closed folder as a unit, including any
SQLite sidecars. Install the replacement app, then verify version and build
in **Settings → About**, the expected ledger, and its latest records.

Opening a supported older native ledger can upgrade it. To roll back, quit
the current app, preserve a separate copy of its ledger and any new work, then
use the previous app with its matching pre-upgrade support folder or an
archive verified with that app. If restoring the old support folder, move the
newer folder aside before putting back the complete older folder. A binary
swap alone can leave the previous app facing a newer schema. Review any changes
made after the backup before resuming work.
