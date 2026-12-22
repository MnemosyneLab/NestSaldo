import Foundation
import OSLog

struct LedgerPaths: Hashable, Sendable {
    let database: String
    let settings: String

    init?(environment: [String: String]) {
        let database = environment["NESTSALDO_DATABASE_PATH"]
        let settings = environment["NESTSALDO_SETTINGS_PATH"]
        if database != nil || settings != nil {
            guard let database, !database.isEmpty, let settings, !settings.isEmpty else { return nil }
            self.database = database
            self.settings = settings
        } else {
            guard let identifier = Bundle.main.bundleIdentifier,
                  let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            else { return nil }
            let directory = support.appending(path: identifier, directoryHint: .isDirectory)
            self.database = directory.appending(path: "ledger.sqlite").path
            self.settings = directory.appending(path: "preferences.json").path
        }
    }
}

struct LedgerStartup: Decodable, Sendable {
    enum State: String, Decodable, Sendable { case empty, ready }

    let state: State
    let supportedCurrencies: [String]?
    let defaultCurrency: String?
    let timezone: String?
    let historyStartDate: String?

    struct Setup: Sendable {
        let currencies: [String]
        let currency: String
        let timezone: String
        let calendar: LedgerCalendar
    }

    func setup() throws -> Setup {
        guard state == .empty, let supportedCurrencies, let defaultCurrency, let timezone,
              supportedCurrencies.contains(defaultCurrency), let zone = TimeZone(identifier: timezone),
              let historyStartDate else { throw LedgerFailure.invalidResponse }
        let calendar = LedgerCalendar(timeZone: zone)
        guard calendar.day(historyStartDate) != nil else { throw LedgerFailure.invalidResponse }
        return Setup(currencies: supportedCurrencies, currency: defaultCurrency, timezone: timezone,
                     calendar: calendar)
    }
}

enum LedgerFailure: Error, Equatable {
    case backend(String)
    case closeFailed
    case invalidResponse

    var title: AppText {
        switch self {
        case .backend("ledger_unavailable"): .ledgerOpenError
        case .backend("ledger_in_use"): .ledgerInUse
        case .closeFailed: .ledgerCloseError
        case .backend("preferences_unavailable"): .preferencesError
        case .backend("unsupported_abi"): .abiError
        default: .overviewError
        }
    }

    var detail: AppText {
        switch self {
        case .backend("ledger_unavailable"): .ledgerOpenDetail
        case .backend("ledger_in_use"): .ledgerInUseDetail
        case .closeFailed: .ledgerCloseDetail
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
    fileprivate static let logger = Logger(subsystem: "com.mnemosynelab.nestsaldo", category: "bridge")

    private struct WireError: Decodable {
        let code: String
        let field: String?
        let maxLength: Int?
    }

    static func withManagement<T: Sendable>(paths: LedgerPaths,
        operation: @escaping @Sendable (UInt64) throws -> T) async throws -> T {
        try await ManagementConnection.shared.perform(paths: paths, operation)
    }

    static func withManagementRead<T: Sendable>(paths: LedgerPaths,
        operation: @escaping @Sendable (UInt64) throws -> T) async throws -> T {
        try await ManagementConnection.shared.performRead(paths: paths, operation)
    }

    static func load(paths: LedgerPaths, range: ClosedRange<String>? = nil, preset: String = "1m") async throws -> OverviewPage {
        // The window's ledger session owns the active FX route and quote TTL.
        // Read the portfolio with that configuration, including after a preference change.
        try await withManagementRead(paths: paths) { handle in
            let overview: Overview = try read { nestsaldo_overview(handle, $0) }
            guard overview.accountCount > 0 else { return OverviewPage(overview: overview, trend: nil, trendFailed: false) }
            let trend = try? readTrend(handle, overview: overview, range: range, preset: preset)
            return OverviewPage(overview: overview, trend: trend, trendFailed: trend == nil)
        }
    }

    static func loadOverview(paths: LedgerPaths) async throws -> Overview {
        try await withManagementRead(paths: paths) { handle in
            try read { nestsaldo_overview(handle, $0) }
        }
    }

    static func loadOverviewTrend(paths: LedgerPaths, overview: Overview, range: ClosedRange<String>?,
                                  preset: String) async throws -> NetWorthTrend {
        try await withManagementRead(paths: paths) { handle in
            try readTrend(handle, overview: overview, range: range, preset: preset)
        }
    }

    private static func readTrend(_ handle: UInt64, overview: Overview, range: ClosedRange<String>?,
                                  preset: String) throws -> NetWorthTrend {
        let query = (range ?? overview.trendRange(for: preset)).map { "\($0.lowerBound):\($0.upperBound)" } ?? "30d"
        return try withText(query) { request in
            try read { nestsaldo_net_worth_trend(handle, request, $0) }
        }
    }

    static func loadOverviewOperatingSummary(paths: LedgerPaths) async throws -> OverviewOperatingSummary {
        try await withManagementRead(paths: paths) { handle in
            try read { nestsaldo_overview_summaries(handle, $0) }
        }
    }

    static func read<T: Decodable>(endpoint: StaticString = #function, file: StaticString = #fileID,
                                   _ operation: (UnsafeMutablePointer<nestsaldo_buffer>) -> Int32) throws -> T {
        var response = nestsaldo_buffer()
        defer { nestsaldo_release(&response) }
        let status = operation(&response)
        try check(status, response, endpoint: endpoint, file: file)
        return try decode(T.self, response, status: status, endpoint: endpoint, file: file)
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ response: nestsaldo_buffer, status: Int32,
                                              endpoint: StaticString, file: StaticString) throws -> T {
        guard let bytes = response.data, response.length > 0 else {
            let source = "\(file).\(endpoint)"
            logger.error("Empty bridge response at \(source, privacy: .public), status \(status)")
            throw LedgerFailure.invalidResponse
        }
        do {
            return try JSONDecoder().decode(type, from: Data(bytes: bytes, count: response.length))
        } catch {
            let source = "\(file).\(endpoint)"
            let path = decodingPath(error)
            logger.error("Invalid bridge response at \(source, privacy: .public), status \(status), field \(path, privacy: .public)")
            throw LedgerFailure.invalidResponse
        }
    }

    // Dictionary keys and decoder messages can contain ledger data. Keep
    // synthesized model keys and redact dynamic keys, including numeric ones.
    static func decodingPath(_ error: any Error) -> String {
        let keys: [any CodingKey]
        switch error {
        case DecodingError.keyNotFound(let key, let context): keys = context.codingPath + [key]
        case DecodingError.dataCorrupted(let context), DecodingError.typeMismatch(_, let context),
             DecodingError.valueNotFound(_, let context): keys = context.codingPath
        default: return "$"
        }
        return keys.reduce(into: "$") { path, key in
            if Mirror(reflecting: key).displayStyle == .enum && String(describing: type(of: key)) == "CodingKeys" {
                path += "." + key.stringValue
            } else {
                path += ".*"
            }
        }
    }

    static func check(_ status: Int32, _ response: nestsaldo_buffer,
                      endpoint: StaticString = #function, file: StaticString = #fileID) throws {
        if status == NESTSALDO_OK { return }
        if status == NESTSALDO_ERROR {
            let error = try decode(WireError.self, response, status: status, endpoint: endpoint, file: file)
            let fieldCodes = ["validation", "conflict", "not_found", "invalid_change_time",
                              "insufficient_balance", "card_overpayment_exceeded"]
            if let field = error.field, fieldCodes.contains(error.code) {
                throw LedgerFieldFailure(code: error.code, field: field, maxLength: error.maxLength)
            }
            throw LedgerFailure.backend(error.code)
        }
        let source = "\(file).\(endpoint)"
        logger.error("Missing bridge response at \(source, privacy: .public), status \(status)")
        throw LedgerFailure.invalidResponse
    }

    static func withText<T>(_ text: String, _ action: (nestsaldo_text) throws -> T) rethrows -> T {
        try Array(text.utf8).withUnsafeBufferPointer { buffer in
            try action(nestsaldo_text(data: buffer.baseAddress, length: buffer.count))
        }
    }
}

enum QueuedLedgerRead {
    private final class Admission: @unchecked Sendable {
        private enum State { case pending, cancelled, started }
        private let lock = NSLock()
        private var state = State.pending

        func cancel() {
            lock.withLock {
                if state == .pending { state = .cancelled }
            }
        }

        func start() -> Bool {
            lock.withLock {
                guard state == .pending else { return false }
                state = .started
                return true
            }
        }
    }

    static func perform<T: Sendable>(on queue: DispatchQueue,
                                    _ operation: @escaping @Sendable () throws -> T) async throws -> T {
        let admission = Admission()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    guard admission.start() else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    continuation.resume(with: Result { try operation() })
                }
            }
        } onCancel: {
            admission.cancel()
        }
    }
}

// One writer for the application's lifetime. Executing calls on the same serial
// queue keeps SQLite work off the UI thread and orders shutdown after active work.
final class ManagementConnection: @unchecked Sendable {
    static let shared = ManagementConnection()
    private let queue = DispatchQueue(label: "com.mnemosynelab.nestsaldo.management", qos: .userInitiated)
    private var current: (paths: LedgerPaths, handle: UInt64, startup: LedgerStartup?)?

    func perform<T: Sendable>(paths: LedgerPaths, _ operation: @escaping @Sendable (UInt64) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try operation(self.handle(for: paths)) })
            }
        }
    }

    func performRead<T: Sendable>(paths: LedgerPaths, requiring session: UInt64? = nil,
                                  _ operation: @escaping @Sendable (UInt64) throws -> T) async throws -> T {
        // Admission is checked at the head of the serial queue, before opening
        // a handle or entering C. Started operations still report their result.
        try await QueuedLedgerRead.perform(on: queue) {
            if let session, self.current?.handle != session { throw CancellationError() }
            return try operation(self.handle(for: paths))
        }
    }

    func startup(paths: LedgerPaths, timezone: String, reopening: Bool) async throws -> LedgerStartup {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result {
                    if reopening { try self.closeCurrent() }
                    if let current = self.current {
                        guard current.paths == paths, let startup = current.startup else {
                            throw LedgerFailure.backend("ledger_in_use")
                        }
                        return startup
                    }
                    var handle: UInt64 = 0
                    do {
                        let startup: LedgerStartup = try BridgeClient.withText(paths.database) { db in
                            try BridgeClient.withText(paths.settings) { prefs in
                                try BridgeClient.withText(timezone) { zone in
                                    try BridgeClient.read {
                                        nestsaldo_open_startup(UInt32(NESTSALDO_ABI_VERSION), db, prefs, zone, &handle, $0)
                                    }
                                }
                            }
                        }
                        guard handle != 0 else { throw LedgerFailure.invalidResponse }
                        self.current = (paths, handle, startup)
                        return startup
                    } catch {
                        if handle != 0 { try self.closeHandle(handle) }
                        throw error
                    }
                })
            }
        }
    }

    private func handle(for paths: LedgerPaths) throws -> UInt64 {
        if let current {
            guard current.paths == paths else { throw LedgerFailure.backend("ledger_in_use") }
            return current.handle
        }
        var handle: UInt64 = 0
        var response = nestsaldo_buffer()
        defer { nestsaldo_release(&response) }
        let status = BridgeClient.withText(paths.database) { db in
            BridgeClient.withText(paths.settings) { prefs in
                nestsaldo_open_management(UInt32(NESTSALDO_ABI_VERSION), db, prefs, &handle, &response)
            }
        }
        try BridgeClient.check(status, response)
        guard handle != 0 else { throw LedgerFailure.invalidResponse }
        current = (paths, handle, nil)
        return handle
    }

    func close() {
        // The caller is terminating. closeHandle logs a failed shutdown.
        queue.sync { try? closeCurrent() }
    }

    private func closeCurrent() throws {
        guard let current else { return }
        // Go removes the handle before attempting to close its resources.
        self.current = nil
        try closeHandle(current.handle)
    }

    private func closeHandle(_ handle: UInt64) throws {
        var response = nestsaldo_buffer()
        defer { nestsaldo_release(&response) }
        let status = nestsaldo_close(handle, &response)
        guard status == NESTSALDO_OK else {
            BridgeClient.logger.error("nestsaldo_close failed with status \(status)")
            throw LedgerFailure.closeFailed
        }
    }
}
