import Foundation

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@main
enum LocalDataBridgeChecks {
    static func main() async throws {
        guard let paths = LedgerPaths(environment: ProcessInfo.processInfo.environment),
              CommandLine.arguments.count == 2 else { throw CheckFailure("Run scripts/tests/test-native-local-data") }
        defer { ManagementConnection.shared.close() }
        switch CommandLine.arguments[1] {
        case "mutate": try await mutate(paths)
        case "reopen": try await reopen(paths)
        case "empty":
            try await expect(.backend("history_origin_missing")) { _ = try await LocalDataClient.rebuild(paths) }
            print("Empty ledger: missing history origin reported.")
        default: throw CheckFailure("Unknown command")
        }
    }

    private static func check(_ value: Bool, _ detail: String) throws {
        if !value { throw CheckFailure(detail) }
    }

    private static func expect(_ failure: LedgerFailure, _ call: @Sendable () async throws -> Void) async throws {
        do {
            try await call()
        } catch let error as LedgerFailure {
            try check(error == failure, "Expected \(failure), got \(error)")
            return
        }
        throw CheckFailure("Expected \(failure)")
    }

    private static func databaseDump(_ paths: LedgerPaths) throws -> Data {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/sqlite3")
        process.arguments = ["-readonly", paths.database, ".dump"]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try check(process.terminationStatus == 0, "Could not read synthetic ledger")
        return data
    }

    private static func mutate(_ paths: LedgerPaths) async throws {
        let dir = URL(filePath: paths.database).deletingLastPathComponent()
        let output = dir.appending(path: "Verified.nestworthui-backup")
        let sentinel = dir.appending(path: ".nestworth-snapshot-tmp.sqlite")
        let unrelated = Data("Existing unrelated file".utf8)
        try unrelated.write(to: sentinel, options: .withoutOverwriting)
        let before = try await LocalDataClient.status(paths)
        try check(!before.last.available && !before.suggestedStem.hasSuffix(".nestworthui-backup") &&
                  before.suggestedStem + ".nestworthui-backup" == before.suggestedName, "Save panel default must have one extension")

        _ = try await PreferencesClient.save(paths: paths, changes: ["appearance": "dark", "dateFormat": "day-first"])
        let created = try await LocalDataClient.backup(paths, destination: output, replace: false)
        try check(!created.cancelled && created.fileName == output.lastPathComponent && created.verificationResult == "ok", "Backup not verified")
        try check(try Data(contentsOf: sentinel) == unrelated, "Backup overwrote a preexisting file in the destination directory")
        let last = try await LocalDataClient.status(paths).last
        // The fixture is created on the current native SQLite schema. Archive
        // format and the archived/restored database are checked independently
        // by the calling script.
        try check(last.available && last.backupFileName == created.fileName && last.schemaVersion == 2, "Last backup readback")
        let original = try Data(contentsOf: output)
        let refused = try await LocalDataClient.backup(paths, destination: output, replace: false)
        try check(refused.cancelled && (try? Data(contentsOf: output)) == original, "Unconfirmed replacement")
        let replaced = try await LocalDataClient.backup(paths, destination: output, replace: true)
        try check(!replaced.cancelled && replaced.verificationResult == "ok", "Explicit replacement")

        let collision = dir.appending(path: "Collision.nestworthui-backup")
        try original.write(to: collision, options: .withoutOverwriting)
        _ = try await LocalDataClient.backup(paths, destination: collision, replace: false)
        try unrelated.write(to: collision, options: .atomic)
        do {
            _ = try await LocalDataClient.backup(paths, destination: collision, replace: true)
            throw CheckFailure("Replaced a different file than the confirmed destination")
        } catch let error as LedgerFieldFailure {
            try check(error.field == "backupDestination" && error.code == "conflict", "Wrong replacement conflict")
        }
        try check(try Data(contentsOf: collision) == unrelated, "Overwrote a concurrent file")

        for (i, protectedPath) in [paths.database, paths.settings].enumerated() {
            let alias = dir.appending(path: "Protected-\(i).nestworthui-backup")
            try FileManager.default.linkItem(at: URL(filePath: protectedPath), to: alias)
            _ = try await LocalDataClient.backup(paths, destination: alias, replace: false)
            do {
                _ = try await LocalDataClient.backup(paths, destination: alias, replace: true)
                throw CheckFailure("Accepted live ledger or settings as a backup destination")
            } catch let error as LedgerFieldFailure {
                try check(error.code == "validation" && error.field == "destination", "Wrong protected destination error")
            }
            try FileManager.default.removeItem(at: alias)
        }
        print("Confirmed replacement, changed-identity rejection and protected ledger/preferences aliases passed.")
        print("Backup verified, status read back, preexisting destination and unrelated file preserved.")

        let beforeRejectedInspect = try databaseDump(paths)
        let bad = dir.appending(path: "Invalid.nestworthui-backup")
        try Data("Not a ledger archive".utf8).write(to: bad, options: .withoutOverwriting)
        try await expect(.backend("backup_invalid_format")) { _ = try await LocalDataClient.inspect(paths, source: bad) }
        let cancelled = try await LocalDataClient.inspect(paths, source: output)
        try await LocalDataClient.discard(paths, token: cancelled.token)
        try await expect(.backend("not_found")) {
            _ = try await LocalDataClient.restore(paths, token: cancelled.token, confirmation: "RESTORE", acknowledged: true, chrome: false, format: false)
        }
        try check(try databaseDump(paths) == beforeRejectedInspect, "Invalid or cancelled restore changed the ledger")

        let fromLedger = try await BridgeClient.load(paths: paths).overview
        let rebuilt = try await LocalDataClient.rebuild(paths)
        try check(rebuilt.from <= rebuilt.to && rebuilt.snapshotDays > 0 && rebuilt.incompleteDays >= 0, "Rebuild result")
        let afterLedger = try await BridgeClient.load(paths: paths).overview
        try check(fromLedger.displayValuation.netWorth.amount == afterLedger.displayValuation.netWorth.amount, "Rebuild changed financial facts")
        _ = try await PreferencesClient.save(paths: paths, changes: ["appearance": "light", "dateFormat": "month-first"])
        _ = try await DirectoryClient.create(paths: paths, kind: .group, name: "After backup", iconKey: "folder")
        let preview = try await LocalDataClient.inspect(paths, source: output)
        try check(preview.currentHousehold == "Synthetic native overview QA" && preview.currentHousehold == preview.backupHousehold &&
                  preview.currentAccounts == 4 && preview.backupAccounts == 4 && preview.currentHoldings == 2 &&
                  preview.backupHoldings == 2 && preview.settingsReadable, "Restore comparison does not match fixture")
        let beforeRejectedConfirmation = try databaseDump(paths)
        try await expect(.backend("backup_restore_confirmation_required")) {
            _ = try await LocalDataClient.restore(paths, token: preview.token, confirmation: "RESTORE", acknowledged: false, chrome: true, format: false)
        }
        try await expect(.backend("backup_restore_confirmation_required")) {
            _ = try await LocalDataClient.restore(paths, token: preview.token, confirmation: "wrong", acknowledged: true, chrome: true, format: false)
        }
        try check(try databaseDump(paths) == beforeRejectedConfirmation, "Rejected confirmation changed the ledger")
        let installed = try await LocalDataClient.restore(paths, token: preview.token, confirmation: " RESTORE ",
                                                         acknowledged: true, chrome: true, format: false)
        try check(installed.restartRequired && installed.errorCode == nil, "Install did not request a clean restart")
        try await expect(.backend("restart_required")) { _ = try await LocalDataClient.status(paths) }
        print("Invalid archive rejected, cancelled token invalidated, current/backup preview and both consent checks passed.")
        print("Rebuilt \(rebuilt.from) – \(rebuilt.to), \(rebuilt.snapshotDays) snapshot days, \(rebuilt.incompleteDays) incomplete. Restore installed; session sealed.")
    }

    private static func reopen(_ paths: LedgerPaths) async throws {
        let saved = try await PreferencesClient.load(paths: paths).preferences
        try check(saved.appearance == "dark" && saved.dateFormat == "month-first", "Selected chrome or unselected formats not respected")
        let groups = try await DirectoryClient.list(paths: paths, kind: .group, includeArchived: true)
        try check(!groups.entries.contains { $0.name == "After backup" }, "Post-backup group survived replacement")
        let page = try await BridgeClient.load(paths: paths)
        try check(page.overview.displayValuation.netWorth.amount == Money(amount: "115", currency: "CNY"), "Restored exact net worth")
        let journal = URL(filePath: paths.database).deletingLastPathComponent().appending(path: ".nestworthui-restore-journal.json")
        try check(!FileManager.default.fileExists(atPath: journal.path), "Restore journal not reconciled")
        print("Fresh process: replaced database, exact CNY 115, selected chrome and retained formats verified.")
    }
}
