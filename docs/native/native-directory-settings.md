# Native Directory and Settings acceptance record

This record captures the Apple silicon acceptance performed during the original
Directory and Settings work. For current behavior use the
[workflow guide](workflows.md#directory-and-settings) and
[backup and restore instructions](../install.md#back-up-and-restore).
Release smoke is tracked in the [release checklist](../release.md#required-smoke).

## Reference implementations

- The original directory views cover names, icons and archival. The native list and detail use the same durable object IDs. [Wails Directory](https://github.com/MnemosyneLab/NestworthGo/blob/ec64bce292a4d181bb2253a1a955943239008df5/frontend/src/features/directory/DirectoryPage.tsx) · [Gio object view](https://github.com/MnemosyneLab/NestworthGo/blob/ec64bce292a4d181bb2253a1a955943239008df5/experiments/gio/internal/desktop/directory_object.go) · [Native Directory](../../macOS/NestSaldo/DirectoryScreen.swift)
- The settings adapters preserve the Go validation and storage contracts. [Wails Settings](https://github.com/MnemosyneLab/NestworthGo/blob/ec64bce292a4d181bb2253a1a955943239008df5/frontend/src/features/settings/SettingsPage.tsx) · [Gio Settings](https://github.com/MnemosyneLab/NestworthGo/blob/ec64bce292a4d181bb2253a1a955943239008df5/experiments/gio/internal/desktop/settings.go) · [Native Settings](../../macOS/NestSaldo/NativeSettingsScreen.swift)
- Restore verification, archival references and MCP permission changes are tested with real synthetic SQLite files. [Directory checks](../../macOS/Checks/DirectoryBridgeChecks.swift) · [Preference checks](../../macOS/Checks/PreferencesBridgeChecks.swift) · [Restore checks](../../macOS/Checks/LocalDataBridgeChecks.swift) · [MCP checks](../../macOS/Checks/ExternalMCPBridgeChecks.swift)

## Historical acceptance

| Surface | Observed result on isolated fixtures |
| --- | --- |
| Directory in the QA app | Created and renamed each category, changed icons, exercised the active-owner guard and archived/restored a member. Bank B listed the linked account Savings. All three edited names and icons survived reopening the app. |
| General, Market Data, Diagnostics and About in the QA app | Saved each of the four languages, checked narrow light and dark windows, rejected overlapping separators, discarded a draft, and reset defaults while keeping the separately stored provider key. A reopened window used the saved appearance, date format and three-hour quote TTL. Diagnostics exposed the real isolated log path. About matched the signed QA bundle. |
| Searchable time zone | Selected Taipei using the native result button, moved to Tashkent with Down and confirmed with Return. Up and Escape preserved the last confirmed value. An empty search could not commit. A unique Tokyo result saved and the long Japanese time-zone hint wrapped in the 480-point window. |
| External MCP | The native panel started the loopback service, revealed and hid its configuration, confirmed a switch to read/write, then disabled it. A separate authenticated client read and wrote a synthetic record, observed a receipt, rejected a revoked token, resumed across processes and verified shutdown. |
| Local data | The window rebuilt 12 snapshot days with zero incomplete days. A default filename and a manually entered filename with the full extension both produced verified archives with a single suffix. The bridge rejected incompatible archives, stale confirmations and changed overwrite destinations. A fresh bridge process read exact CNY 115 and the selected preference classes after a real restore. Through the window, restoring only formats restored the archived ledger and ISO date display while preserving the current Japanese dark appearance. |
| Release and language resources | Xcode 27.2 on macOS 27.2.1 built the arm64 Release app and the Debug test targets. Each compiled language bundle contains 640 keys with matching interpolation contracts. The packaged resources passed exact-decimal display, civil-date and timestamp checks in all four languages. |

In a native window test, restoring an older verified archive with an enabled connection caused the app to quit. After reopening, MCP was off, the process had no TCP listener and the source archive checksum still matched. The [native QA recipes](qa.md#native-directory-and-settings-qa) list the independent bridge checks.

The XCUITest runner timed out while enabling UI automation on this Mac before its first test ran. The window cases above were exercised separately through the running application. The accessibility interface activated the native result button. Independent physical-pointer targeting of that separate popover could not be verified through the available window driver.
