import Foundation

struct LedgerPaths: Sendable {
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

    var title: String {
        switch self {
        case .backend("ledger_unavailable"): "Couldn’t open the ledger"
        case .backend("preferences_unavailable"): "Couldn’t read the preferences"
        case .backend("unsupported_abi"): "Backend version mismatch"
        default: "Couldn’t load the overview"
        }
    }

    var detail: String {
        switch self {
        case .backend("ledger_unavailable"): "Check that the selected v2 ledger exists and is readable, then try again."
        case .backend("preferences_unavailable"): "Check that the selected preferences file is readable, then try again."
        case .backend("unsupported_abi"): "Rebuild the app and Go backend from the same checkout."
        default: "The ledger read did not finish. You can try again."
        }
    }
}

enum BridgeClient {
    private struct WireError: Decodable { let code: String }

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

    private static func read<T: Decodable>(_ operation: (UnsafeMutablePointer<nw_buffer>) -> Int32) throws -> T {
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

    private static func check(_ status: Int32, _ response: nw_buffer) throws {
        if status == NW_OK { return }
        if status == NW_ERROR, let bytes = response.data, response.length > 0,
           let error = try? JSONDecoder().decode(WireError.self, from: Data(bytes: bytes, count: response.length)) {
            throw LedgerFailure.backend(error.code)
        }
        throw LedgerFailure.invalidResponse
    }

    private static func withText<T>(_ text: String, _ action: (nw_text) throws -> T) rethrows -> T {
        try Array(text.utf8).withUnsafeBufferPointer { buffer in
            try action(nw_text(data: buffer.baseAddress, length: buffer.count))
        }
    }
}
