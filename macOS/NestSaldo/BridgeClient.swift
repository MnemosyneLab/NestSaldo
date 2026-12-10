import Foundation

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
        let presetRange = overview.trendPresets?.first { $0.key == preset }.map { "\($0.from):\($0.to)" }
        let query = range.map { "\($0.lowerBound):\($0.upperBound)" } ?? presetRange ?? "30d"
        return try withText(query) { request in
            try read { nestsaldo_net_worth_trend(handle, request, $0) }
        }
    }

    static func loadOverviewOperatingSummary(paths: LedgerPaths) async throws -> OverviewOperatingSummary {
        try await withManagementRead(paths: paths) { handle in
            try read { nestsaldo_overview_summaries(handle, $0) }
        }
    }

    static func read<T: Decodable>(_ operation: (UnsafeMutablePointer<nestsaldo_buffer>) -> Int32) throws -> T {
        var response = nestsaldo_buffer()
        defer { nestsaldo_release(&response) }
        let status = operation(&response)
        try check(status, response)
        guard let bytes = response.data, response.length > 0,
              let result = try? JSONDecoder().decode(T.self, from: Data(bytes: bytes, count: response.length)) else {
            throw LedgerFailure.invalidResponse
        }
        return result
    }

    static func check(_ status: Int32, _ response: nestsaldo_buffer) throws {
        if status == NESTSALDO_OK { return }
        if status == NESTSALDO_ERROR, let bytes = response.data, response.length > 0,
           let error = try? JSONDecoder().decode(WireError.self, from: Data(bytes: bytes, count: response.length)) {
            let fieldCodes = ["validation", "conflict", "not_found", "invalid_change_time",
                              "insufficient_balance", "card_overpayment_exceeded"]
            if let field = error.field, fieldCodes.contains(error.code) {
                throw LedgerFieldFailure(code: error.code, field: field, maxLength: error.maxLength)
            }
            throw LedgerFailure.backend(error.code)
        }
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

    func performRead<T: Sendable>(paths: LedgerPaths, _ operation: @escaping @Sendable (UInt64) throws -> T) async throws -> T {
        // Admission is checked at the head of the serial queue, before opening
        // a handle or entering C. Started operations still report their result.
        try await QueuedLedgerRead.perform(on: queue) {
            try operation(self.handle(for: paths))
        }
    }

    func startup(paths: LedgerPaths, timezone: String, reopening: Bool) async throws -> LedgerStartup {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result {
                    if reopening { self.closeCurrent() }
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
                        if handle != 0 { self.closeHandle(handle) }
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
        queue.sync { closeCurrent() }
    }

    private func closeCurrent() {
        guard let current else { return }
        closeHandle(current.handle)
        self.current = nil
    }

    private func closeHandle(_ handle: UInt64) {
        var response = nestsaldo_buffer()
        _ = nestsaldo_close(handle, &response)
        nestsaldo_release(&response)
    }
}
