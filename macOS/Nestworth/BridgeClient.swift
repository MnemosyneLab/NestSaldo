import Foundation

struct LedgerPaths: Equatable, Sendable {
    let database: String
    let settings: String

    init?(environment: [String: String]) {
        guard let database = environment["NESTWORTHUI_DATABASE_PATH"], !database.isEmpty,
              let settings = environment["NESTWORTHUI_SETTINGS_PATH"], !settings.isEmpty else { return nil }
        self.database = database
        self.settings = settings
    }
}

enum LedgerFailure: Error, Equatable {
    case backend(String)
    case invalidResponse

    var title: AppText {
        switch self {
        case .backend("ledger_unavailable"): .ledgerOpenError
        case .backend("preferences_unavailable"): .preferencesError
        case .backend("unsupported_abi"): .abiError
        default: .overviewError
        }
    }

    var detail: AppText {
        switch self {
        case .backend("ledger_unavailable"): .ledgerOpenDetail
        case .backend("preferences_unavailable"): .preferencesErrorDetail
        case .backend("unsupported_abi"): .abiErrorDetail
        default: .overviewErrorDetail
        }
    }
}

struct LedgerFieldFailure: Error, Equatable {
    let code: String
    let field: String
    let maxLength: Int?
}

enum BridgeClient {
    private struct WireError: Decodable {
        let code: String
        let field: String?
        let maxLength: Int?
    }

    static func withManagement<T: Sendable>(paths: LedgerPaths,
        operation: @escaping @Sendable (UInt64) throws -> T) async throws -> T {
        try await ManagementConnection.shared.perform(paths: paths, operation)
    }

    static func load(paths: LedgerPaths) async throws -> OverviewPage {
        try await Task.detached(priority: .userInitiated) {
            try readPage(paths: paths)
        }.value
    }

    private static func readPage(paths: LedgerPaths) throws -> OverviewPage {
        var handle: UInt64 = 0
        var response = nw_buffer()
        defer { nw_release(&response) }
        let status = withText(paths.database) { database in
            withText(paths.settings) { settings in
                nw_open(UInt32(NW_ABI_VERSION), database, settings, &handle, &response)
            }
        }
        try check(status, response)
        guard handle != 0 else { throw LedgerFailure.invalidResponse }
        defer {
            var result = nw_buffer()
            _ = nw_close(handle, &result)
            nw_release(&result)
        }

        let overview: Overview = try read { nw_overview(handle, $0) }
        guard overview.accountCount > 0 else { return OverviewPage(overview: overview, trend: nil) }
        let trend: NetWorthTrend = try withText("30d") { range in
            try read { nw_net_worth_trend(handle, range, $0) }
        }
        return OverviewPage(overview: overview, trend: trend)
    }

    static func read<T: Decodable>(_ operation: (UnsafeMutablePointer<nw_buffer>) -> Int32) throws -> T {
        var response = nw_buffer()
        defer { nw_release(&response) }
        let status = operation(&response)
        try check(status, response)
        guard let bytes = response.data, response.length > 0,
              let result = try? JSONDecoder().decode(T.self, from: Data(bytes: bytes, count: response.length)) else {
            throw LedgerFailure.invalidResponse
        }
        return result
    }

    static func check(_ status: Int32, _ response: nw_buffer) throws {
        if status == NW_OK { return }
        if status == NW_ERROR, let bytes = response.data, response.length > 0,
           let error = try? JSONDecoder().decode(WireError.self, from: Data(bytes: bytes, count: response.length)) {
            if let field = error.field, ["validation", "conflict", "not_found"].contains(error.code) {
                throw LedgerFieldFailure(code: error.code, field: field, maxLength: error.maxLength)
            }
            throw LedgerFailure.backend(error.code)
        }
        throw LedgerFailure.invalidResponse
    }

    static func withText<T>(_ text: String, _ action: (nw_text) throws -> T) rethrows -> T {
        try Array(text.utf8).withUnsafeBufferPointer { buffer in
            try action(nw_text(data: buffer.baseAddress, length: buffer.count))
        }
    }
}

// One writer for the application's lifetime. Executing calls on the same serial
// queue keeps SQLite work off the UI thread and orders shutdown after active work.
final class ManagementConnection: @unchecked Sendable {
    static let shared = ManagementConnection()
    private let queue = DispatchQueue(label: "com.mnemosynelab.nestworth.management", qos: .userInitiated)
    private var current: (paths: LedgerPaths, handle: UInt64)?

    func perform<T: Sendable>(paths: LedgerPaths, _ operation: @escaping @Sendable (UInt64) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try operation(self.handle(for: paths)) })
            }
        }
    }

    private func handle(for paths: LedgerPaths) throws -> UInt64 {
        if let current {
            guard current.paths == paths else { throw LedgerFailure.backend("ledger_in_use") }
            return current.handle
        }
        var handle: UInt64 = 0
        var response = nw_buffer()
        defer { nw_release(&response) }
        let status = BridgeClient.withText(paths.database) { db in
            BridgeClient.withText(paths.settings) { prefs in
                nw_open_management(UInt32(NW_ABI_VERSION), db, prefs, &handle, &response)
            }
        }
        try BridgeClient.check(status, response)
        guard handle != 0 else { throw LedgerFailure.invalidResponse }
        current = (paths, handle)
        return handle
    }

    func close() {
        queue.sync {
            guard let current else { return }
            var response = nw_buffer()
            _ = nw_close(current.handle, &response)
            nw_release(&response)
            self.current = nil
        }
    }
}
