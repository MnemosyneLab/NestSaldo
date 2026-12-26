# Install and maintain NestSaldo on macOS

Get the DMG and `SHA256SUMS.txt` from [NestSaldo 2.1.0](https://github.com/MnemosyneLab/NestSaldo/releases/tag/v2.1.0).
This build targets Apple silicon (arm64) and macOS 27.0 or later. The release
also includes `nestsaldo-skill-3.0.28.zip` for MCP clients.

## Install the app

1. Keep the published filenames and save the DMG and checksum manifest in the
   same folder.
2. From that folder, verify the DMG. The command should print `OK`:

   ```sh
   grep '  NestSaldo-2.1.0-macOS-arm64[.]dmg$' SHA256SUMS.txt | shasum -a 256 -c -
   ```

   If you also downloaded the Skill ZIP, run `shasum -a 256 -c SHA256SUMS.txt`
   to verify both files together.
3. Open the DMG in Finder, drag **NestSaldo.app** to Applications, eject the
   image, and open the installed app.

The DMG is ad hoc signed and unnotarized. Gatekeeper may block the
downloaded app even when its checksum matches. If it does, stop and report the
message via the [issue form](https://github.com/MnemosyneLab/NestSaldo/issues/new/choose),
or try a [local build](development.md#package-a-local-release-app).

## Install the Skill

Use the ZIP from the same release as the app. The [unreleased changes](../CHANGELOG.md#unreleased)
for Skill 3.0.29 require a newer app for Wealth Reports over MCP and standardized
MCP prompts and resources. Source builds and future releases also bundle the
matching Skill ZIP inside `NestSaldo.app`, so you can export it directly from
**Settings → External MCP → Export Skill Package…**.

Import the ZIP through your client's skill installer, or unpack it into the
client's skill directory. In NestSaldo, open **Settings → External MCP** to
authorize the client and copy the local server configuration. See the
[connection guide](../skills/nestsaldo/references/connection.md).

## First launch

Create a household ledger and choose its base currency, time zone and history
start, or select **Restore from a Local Backup…** and preview a compatible
`.nestsaldo-backup`. A ready ledger opens Overview. A standard install keeps
`ledger.sqlite` and `preferences.json` under
`~/Library/Application Support/com.mnemosynelab.nestsaldo/`.

For a ledger from the Wails app, start with the
[standalone importer](../backend/tools/import-wails-ledger/README.md). It produces
the native archive that the onboarding restore accepts.

## Back up and restore

1. Open **Settings → Local Data → Create Backup…**. Save the verified
   `.nestsaldo-backup` in a private location separate from the live ledger.
   Backups are unencrypted. They can contain all household records, provider
   API keys, MCP plans and operation receipts. Builds with the
   [unreleased backup changes](../CHANGELOG.md#unreleased) omit this Mac's
   MCP authorization. Treat earlier backups and pre-restore safety copies as
   confidential. Revoke the authorization if a copy may have been exposed.
2. To restore into an initialized ledger, use **Settings → Local Data →
   Restore from Backup…**. Read the preview, choose which optional
   preferences to restore and confirm. Restoring replaces the ledger and
   can reinstate saved provider keys. NestSaldo quits after a successful install.
3. Reopen NestSaldo and check the household, balances, recent records and
   dates. External MCP starts disabled after restore. Create a fresh
   authorization in Settings if you use a client.

NestSaldo backups use archive format 2. Archives with the NestSaldo identity,
valid checksums and native schema 1 or 2 are supported. Schema 1 is upgraded on a private
staging copy during restore. Keep the original archive. See
[storage and recovery](architecture.md#storage-and-recovery).

## Data from an earlier native build

Install NestSaldo as a fresh app. Keep the earlier app, its support directory,
and a verified backup made with that build. NestSaldo starts with its own
preferences, ledger, and MCP authorization. Legacy native archives are
incompatible with its restore flow. Renaming an archive extension cannot
convert it. Leave the old database, SQLite sidecars and backup together for a
separately planned manual migration.

To bring data into NestSaldo today, restore a compatible NestSaldo backup, use
the separate Wails importer for a supported Wails ledger, or create a fresh
ledger with manually verified opening balances and positions. Check the
household, currency, ledger time zone and history start before recording new
activity. Keep both data sets private.

For a later NestSaldo upgrade, create a verified backup, quit, and retain a
private copy of its full support directory, including any SQLite sidecars.
If rollback is needed, quit the current version, preserve any newer work, and
pair the earlier build with its matching copy. Compare balances and dates
before recording further activity.
