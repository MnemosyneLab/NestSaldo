import Foundation

struct LocalBackupStatus: Decodable, Sendable {
    struct Last: Decodable, Sendable {
        let available: Bool
        let backupFileName: String?
        let createdAt: String?
        let schemaVersion: Int?
        let verificationResult: String?
    }
    let last: Last
    let suggestedName: String

    // The Go filename includes the archive extension. NSSavePanel supplies
    // that extension itself when its allowed content type is configured.
    var suggestedStem: String { (suggestedName as NSString).deletingPathExtension }
}

struct LocalBackupResult: Decodable, Sendable {
    let cancelled: Bool
    let fileName: String?
    let verificationResult: String?
}

struct LocalRestorePreview: Identifiable, Decodable, Sendable {
    let token: String
    let fileName: String
    let createdAt: String
    let backupHousehold: String?
    let backupCurrency: String?
    let backupAccounts, backupHoldings, backupActivities: Int
    let currentHousehold: String?
    let currentCurrency: String?
    let currentAccounts, currentHoldings, currentActivities: Int
    let settingsReadable: Bool
    var id: String { token }
}

struct LocalRestoreResult: Decodable, Sendable {
    let restartRequired: Bool
    let errorCode: String?
}

struct LocalRebuildResult: Decodable, Sendable {
    let from, to: String
    let snapshotDays, incompleteDays: Int
}

enum LocalDataClient {
    static func status(_ paths: LedgerPaths) async throws -> LocalBackupStatus {
        try await BridgeClient.withManagement(paths: paths) { handle in
            try BridgeClient.read { nestsaldo_local_backup_status(handle, $0) }
        }
    }

    static func backup(_ paths: LedgerPaths, destination: URL, replace: Bool) async throws -> LocalBackupResult {
        try await BridgeClient.withManagement(paths: paths) { handle in
            try BridgeClient.withText(destination.path) { path in
                try BridgeClient.read { nestsaldo_local_create_backup(handle, path, replace ? 1 : 0, $0) }
            }
        }
    }

    static func inspect(_ paths: LedgerPaths, source: URL) async throws -> LocalRestorePreview {
        try await BridgeClient.withManagement(paths: paths) { handle in
            try BridgeClient.withText(source.path) { path in
                try BridgeClient.read { nestsaldo_local_inspect_backup(handle, path, $0) }
            }
        }
    }

    static func discard(_ paths: LedgerPaths, token: String) async throws {
        try await BridgeClient.withManagement(paths: paths) { handle in
            var result = nestsaldo_buffer()
            defer { nestsaldo_release(&result) }
            let status = BridgeClient.withText(token) { nestsaldo_local_discard_preview(handle, $0, &result) }
            try BridgeClient.check(status, result)
        }
    }

    static func restore(_ paths: LedgerPaths, token: String, confirmation: String,
                        acknowledged: Bool, chrome: Bool, format: Bool) async throws -> LocalRestoreResult {
        try await BridgeClient.withManagement(paths: paths) { handle in
            try BridgeClient.withText(token) { candidate in
                try BridgeClient.withText(confirmation) { phrase in
                    try BridgeClient.read {
                        nestsaldo_local_confirm_restore(handle, candidate, phrase, acknowledged ? 1 : 0, chrome ? 1 : 0, format ? 1 : 0, $0)
                    }
                }
            }
        }
    }

    static func rebuild(_ paths: LedgerPaths) async throws -> LocalRebuildResult {
        try await BridgeClient.withManagement(paths: paths) { handle in
            try BridgeClient.read { nestsaldo_local_rebuild(handle, $0) }
        }
    }
}
