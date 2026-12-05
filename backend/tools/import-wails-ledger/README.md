# Import a Wails ledger into NestSaldo

Run the standalone command using the Go version in [backend/go.mod](../../go.mod).
The command and its tests are opt-in through the `wailsledgerimport` build tag.
Ordinary backend package discovery skips the tool. The CLI runs locally on
macOS and Linux from a NestSaldo checkout. Run the commands below from the
repository root.

```sh
cd backend/tools/import-wails-ledger
GOWORK=off go run -mod=readonly -tags=wailsledgerimport . --source "/path/to/wails.sqlite" --check
GOWORK=off go run -mod=readonly -tags=wailsledgerimport . --source "/path/to/wails.sqlite" --output "/path/to/new-native-import"
```

Use a trusted Wails SQLite file. The safest input is `database.sqlite` from a
fresh Wails local backup. Extract that member into a private directory and
retain the original backup.

```sh
umask 077
source_dir=$(mktemp -d)
unzip -p "/path/to/Wails.nestworth-backup" database.sqlite > "$source_dir/wails.sqlite"
```

Close Wails before using its data directory directly. Keep any WAL file beside the database. The converter copies the main database and WAL into a private work directory and opens that copy with read-only SQLite. Committed WAL frames are included. The source DB, WAL, SHM, and backup archive remain untouched.

`--output` names an absent directory under an existing parent. The command
publishes only after the native validators, replay and archive writer succeed.
The directory contains `ledger.nestsaldo-backup` and
`migration-report.json`. Both files are private to the current user.
`--check` runs the same conversion and archive verification in private
temporary storage, prints the report and removes the temporary files.
Large histories take longer because the command recomputes closed days from
the ledger's Starting Point.

## Open the result

On a fresh NestSaldo installation, choose **Restore from a Local Backup…** on
the onboarding screen and select `ledger.nestsaldo-backup`. Follow the native
restore preview and confirmation. Compare the household, currency, balances,
positions and dates against Wails before continuing work in NestSaldo.
The converter leaves any existing native ledger in place. The native app's
**Settings → Local Data → Restore from Backup…** flow replaces a ledger after explicit
confirmation. Make a native backup first if using that flow.

After restore, the native app rotates its financial tracking epoch and marks
review publication pending. Review rules, suppressions, and episode handling
follow the restored ledger. Open **Tasks & checks → Investment Review** to
inspect rules, coverage and alerts. See
[native backup and restore](../../../docs/install.md#back-up-and-restore)
for reopening and external MCP authorization after recovery.

## Ledger formats and tested revisions

| Version | Git commit | SQLite identity | Backup |
| --- | --- | --- | --- |
| NestworthGo `main` | `b0734cd3f5d60a790c66c330aa23a1f6fa8f3cb6` | `application_id=0`, `user_version=23` | Format 1, `.nestworth-backup` |
| NestworthGo `v0.3.11` | `2ff64c562af6a11afc7b32f501e78fffcf0f8fd3` | `application_id=0`, `user_version=23` | Format 1, `.nestworth-backup` |
| NestSaldo destination (same audited SQLite schema) | `8b4c7548a1d295f70ebc8a049b77ae6728427ac3d3f30e4d9d2e5e1f1f2912cf` | `application_id=0x4e575549` (`NWUI`), `user_version=2` | Format 2, `.nestsaldo-backup`, `app_name=NestSaldo` |

The SQLite input contains a schema version and application ID, so the importer
validates the audited layout and reports the Wails reference commit. It cannot
identify the exact Wails executable that last wrote the file. The command
takes a SQLite file. The native restore consumes the format-2 archive.

## What the converter does

| Data | Treatment |
| --- | --- |
| Household, base currency, members, institutions, groups, accounts, inclusion flags, currencies and basis-point ownership | Preserve IDs, associations, dates, notes, archive state and shares. Ledger dates use `history_origins.timezone`; every stored activity's local date is checked against that zone. |
| Opening state, balances, holdings and costs | Preserve Starting Point components, account state and ownership observations, holding and instrument state, opening quantities and unit costs. Preserve balance, cash and holding baseline, event and replay rows. An absolute value update's event row is needed for historical replay. The native Go domain computes cost basis from opening cost, trade and position effects. |
| Activities, trades, dividends, reversals and corrections | Preserve the activity, ordered effect, original/replacement link, and business mutation receipt IDs and contents. Copy decimal text exactly and check equality in SQLite. Duplicate event projections and broken projection links block conversion. |
| Prices and FX | Preserve manual, provider and agent observations, revisions, preferences, bindings, observation slots, day status, and agent quote provenance and closures. Native valuation uses stored facts and the saved quote policy. Missing evidence remains visible as incomplete days in the report. |
| Product and reconciliation records | Preserve contracts, contractual access terms, operations, linked activities, terms mutation receipts, reconciliation sessions, evidence and account financial revisions. Drop ordinary access rules and reservation data, including obsolete release references in past operation evidence. Omit in-flight desktop reconciliation previews. |
| Investment review | Copy current daily rules, condition versions, targets, suppressions, historical episode IDs, acknowledgements, events and mutation receipts. Fold the Wails priority override into native severity. With no override, `warning` becomes `p1` and `notice` becomes `p2`. Decode and validate all condition versions and semantic hashes before publishing with the native review engine. Rebuild results for current rule versions and keep episode audit history. |
| Rebuildable state | Rebuild closed-day valuations, history snapshot bookkeeping, the financial source journal and epoch, and review inputs, results, evaluation state and temporal checkpoints. The report includes source row counts for retired projections and the new evaluation and snapshot counts. |
| Private and obsolete data | Exclude keychain and sidecar settings, credentials, transport-specific AI/MCP authorization, plans and receipts, and unused legacy review migration and quarantine payloads. Reconstruct durable settings from the household, history timezone and saved quote policy with fresh presentation defaults. Historical agent quote facts remain available for valuation. |
| Incompatible input | Block other SQLite versions or application IDs, unknown tables/columns or configuration keys, an empty ledger, inconsistent dates, damaged or noncanonical facts, mobile audit/quote receipts, legacy review evaluators and review state marked as requiring repair. Failures publish no new directory and preserve any existing path. |

The source table manifest is in
[schema.go](schema.go). The published JSON
report contains counts, dates, currency and timezone. Treat the output archive
as a private ledger backup.

## Reproduce verification

Run the following from this directory with Python 3 and Go
available. Supply separate clean Wails checkouts at the pinned revisions above.

```sh
./test-import-wails-ledger /path/to/NestworthGo-main
./test-import-wails-ledger /path/to/NestworthGo-v0.3.11
```

The test script overlays a test into each pinned Wails checkout and uses its
Go schema creator and ledger writes to generate a synthetic SQLite snapshot.
The native tests install the generated backup in a fresh temporary directory,
open it with the native persistence layer and check exact balances, cost,
history, valuation evidence, dates, review evaluation and preserved identity.
Each fixture records the manual price and FX at Singapore midnight, on the
previous UTC date. The tests check the ledger-local reference day in current
Overview and in the trend over rebuilt closed-day snapshots.
They also cover uncheckpointed WAL, source byte preservation, exclusive output,
incompatible source data and staging cleanup. The suite exercises the Go
backend and restore flow. It does not require a desktop session or a real ledger.
