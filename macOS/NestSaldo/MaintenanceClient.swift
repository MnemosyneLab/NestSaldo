import Foundation

enum MarketTarget: Hashable, Identifiable, Sendable {
    case instrument(String)
    case fx(String, String)

    var id: String {
        switch self {
        case let .instrument(id): "instrument:" + id
        case let .fx(base, quote): "fx:" + base + ":" + quote
        }
    }

    var selection: MarketSelection {
        switch self {
        case let .instrument(id): MarketSelection(kind: "instrument", instrumentId: id)
        case let .fx(base, quote): MarketSelection(kind: "fx", currencyA: base, currencyB: quote)
        }
    }

    var request: MarketSyncRequest {
        let target = selection
        return MarketSyncRequest(scope: target.kind, instrumentId: target.instrumentId,
                                 currencyA: target.currencyA, currencyB: target.currencyB)
    }
}

struct MarketSelection: Codable, Sendable {
    let kind: String
    var instrumentId: String?
    var currencyA: String?
    var currencyB: String?
}

struct MaintenanceHealth: Decodable, Sendable {
    let healthy: Bool
    let incompleteSince, coverageThrough, lastFinalizedMarketDate: String?
    let issueCount, executableCount, prerequisiteCount, snapshotDays: Int
    let issues: [MaintenanceIssue]?
}

struct MaintenanceIssue: Decodable, Identifiable, Sendable {
    let id, kind, severity, groupKey, targetKey, action: String
    let label, provider, instrumentId, accountId, currencyA, currencyB: String?
    let rangeStart, rangeEnd, code, reason, nextCheckAt: String?
    let rangeCount: Int?
    let executable: Bool
    let collapsed: Bool?

    var marketTarget: MarketTarget? {
        if let instrumentId { return .instrument(instrumentId) }
        if let currencyA, let currencyB { return .fx(currencyA, currencyB) }
        return nil
    }
}

struct MaintenanceCatalog: Decodable, Sendable {
    let instruments: [MarketInstrument]
    let fxPairs: [MarketFXPair]
    let currencies: [String]
    let instrumentProviders, quoteSources: [String]?
    let baseCurrency, timezone, historyStartDate, today, fxProvider: String

    var calendar: LedgerCalendar? { TimeZone(identifier: timezone).map(LedgerCalendar.init(timeZone:)) }
}

struct MarketInstrument: Decodable, Identifiable, Sendable {
    let id, name, type, quoteCurrency, quoteSource: String
    let shortName, symbol, providerKey, providerSymbol, archivedAt, managedProductId: String?
    let iconKey: String
    let usesTypeIcon: Bool?
    let currentQuote: MarketQuote?

    var displayName: String {
        instrumentDisplayName(shortName: shortName, fullName: name, symbol: symbol, providerSymbol: providerSymbol) ?? name
    }
}

struct MarketFXPair: Decodable, Identifiable, Sendable {
    let currencyA, currencyB: String
    let sourceKind: String?
    let currentQuote: MarketQuote?

    var id: String { target.id }
    var target: MarketTarget { .fx(currencyA, currencyB) }
}

struct MarketQuote: Decodable, Sendable {
    let unitPrice, rate, value, currency, baseCurrency, quoteCurrency: String?
    let sourceKind, quotedAt: String
    let sourceKey, observationKind, effectiveDate, priceBasis, timestampBasis: String?
    let delayed: Bool
}

struct MarketDetail: Decodable, Sendable {
    let instrumentQuote, fxQuote: MarketQuote?
    let fxDisplayRate: String?
    let fxAvailability: FXAvailability?
    let series: MarketSeries
}

struct FXAvailability: Decodable, Sendable {
    struct Range: Decodable, Sendable {
        let start, end: String
    }

    let currentAvailable, openingMissing, needsManual, unavailable: Bool
    let openingAnchor, pendingDate, nextCheckAt: String?
    let openingWork, missing: [Range]?
}

struct MarketSeries: Decodable, Sendable {
    let points, observations: [MarketPoint]
    let outsideRange: Bool
}

struct MarketPoint: Decodable, Sendable {
    let value, quotedAt, sourceKind, sourceKey: String
    let currency, observationKind, effectiveDate, priceBasis, timestampBasis: String?
    let delayed: Bool
}

struct MarketSyncRequest: Codable, Equatable, Sendable {
    let scope: String
    var instrumentId: String?
    var currencyA: String?
    var currencyB: String?
    var forceRecheck: Bool?
    var latestOnly: Bool?
    var refreshLatest: Bool?
}

struct MarketBlocker: Decodable, Sendable {
    let targetKey, code, reason: String
    var label: String? = nil
    var startDate, endDate: String?
}

struct MarketWork: Decodable, Sendable {
    let targetKey, kind, status: String
    let label, symbol, startDate, endDate, detail, provider: String?
}

struct MarketReview: Decodable, Sendable {
    let reviewId: String?
    let scope: MarketSyncRequest
    let expiresAt: String?
    let estimatedRequestCount, snapshotWorkEstimate, instrumentTargets, fxTargets, fetchRanges: Int
    let items: [MarketWork]?
    let unresolved: [MarketBlocker]?
}

struct MarketJob: Decodable, Sendable {
    let jobId, phase, outcome: String
    let sequence: Int
    let scope: MarketSyncRequest
    let estimatedRequests, completedRequests, targetCount, completedTargets: Int
    let snapshotDaysPlanned, snapshotDaysRebuilt, committedBatches: Int
    let current: MarketWork?
    let items: [MarketWork]?
    let blockers, prerequisites: [MarketBlocker]?
    let nextEligibilityAt, errorCode: String?
    let itemCount, blockerCount, prerequisiteCount: Int?
    let firstBlockerReason: String?

    var running: Bool { outcome == "running" }
    var progressOnly: Bool { itemCount != nil }

    var hasEvidence: Bool {
        (itemCount ?? items?.count ?? 0) + (blockerCount ?? blockers?.count ?? 0) +
            (prerequisiteCount ?? prerequisites?.count ?? 0) > 0
    }

    var waitingForValuation: Bool {
        let blockers = self.blockers ?? []
        return outcome == "partial" && errorCode == nil && nextEligibilityAt == nil && !blockers.isEmpty &&
            blockers.allSatisfy { $0.reason == "snapshot_incomplete" } && (prerequisites ?? []).isEmpty
    }
}

struct MarketStart: Decodable, Sendable {
    let job: MarketJob
    let attached, conflict: Bool
    let reason: String?
}

private struct MarketJobResult: Decodable, Sendable {
    let job: MarketJob?
    let progress: MarketJob?
}

private struct MarketJobRequest: Encodable, Sendable {
    let jobId: String?
    var progressOnly: Bool? = nil
}

private struct MarketConfirmation: Encodable, Sendable {
    let request: MarketSyncRequest
    let reviewId: String
}

private struct MarketDetailRequest: Encodable, Sendable {
    let target: MarketSelection
    let range, sourceFilter: String

    func encode(to encoder: Encoder) throws {
        try target.encode(to: encoder)
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encode(range, forKey: .range)
        try fields.encode(sourceFilter, forKey: .sourceFilter)
    }

    private enum Key: CodingKey { case range, sourceFilter }
}

private struct MarketManualRequest: Encodable, Sendable {
    let target: MarketSelection
    let value, quotedAt: String
    let delayed: Bool

    func encode(to encoder: Encoder) throws {
        try target.encode(to: encoder)
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encode(value, forKey: target.kind == "fx" ? .rate : .unitPrice)
        try fields.encode(quotedAt, forKey: .quotedAt)
        try fields.encode(delayed, forKey: .delayed)
    }

    private enum Key: CodingKey { case unitPrice, rate, quotedAt, delayed }
}

private struct MarketSourceRequest: Encodable, Sendable {
    let target: MarketSelection
    let sourceKind: String
    let providerKey, providerSymbol: String?

    func encode(to encoder: Encoder) throws {
        try target.encode(to: encoder)
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encode(sourceKind, forKey: .sourceKind)
        try fields.encodeIfPresent(providerKey, forKey: .providerKey)
        try fields.encodeIfPresent(providerSymbol, forKey: .providerSymbol)
    }

    private enum Key: CodingKey { case sourceKind, providerKey, providerSymbol }
}

private struct MarketManualResult: Decodable, Sendable {
    let instrumentQuote, fxQuote: MarketQuote?
    let repricingError: String?
}

private struct MarketSourceResult: Decodable, Sendable {
    let repricingError: String?
}

enum MaintenanceClient {
    static func health(_ paths: LedgerPaths) async throws -> MaintenanceHealth {
        try await BridgeClient.withManagement(paths: paths) { handle in
            try BridgeClient.read { nestsaldo_maintenance_health(handle, $0) }
        }
    }

    static func catalog(_ paths: LedgerPaths) async throws -> MaintenanceCatalog {
        try await BridgeClient.withManagement(paths: paths) { handle in
            try BridgeClient.read { nestsaldo_market_catalog(handle, $0) }
        }
    }

    static func detail(_ paths: LedgerPaths, _ target: MarketTarget, range: String, source: String) async throws -> MarketDetail {
        try await read(paths, MarketDetailRequest(target: target.selection, range: range, sourceFilter: source), nestsaldo_market_detail)
    }

    @discardableResult
    static func saveManual(_ paths: LedgerPaths, _ target: MarketTarget, value: String, quotedAt: String, delayed: Bool) async throws -> String? {
        let result: MarketManualResult = try await read(paths, MarketManualRequest(target: target.selection, value: value, quotedAt: quotedAt,
                                                                                  delayed: delayed), nestsaldo_market_save_manual)
        return result.repricingError
    }

    @discardableResult
    static func setSource(_ paths: LedgerPaths, _ target: MarketTarget, sourceKind: String, providerKey: String?, providerSymbol: String?) async throws -> String? {
        let result: MarketSourceResult = try await read(paths, MarketSourceRequest(target: target.selection, sourceKind: sourceKind,
                                                       providerKey: providerKey, providerSymbol: providerSymbol), nestsaldo_market_set_source)
        return result.repricingError
    }

    static func review(_ paths: LedgerPaths, _ request: MarketSyncRequest) async throws -> MarketReview {
        try await read(paths, request, nestsaldo_market_sync_review)
    }

    static func confirm(_ paths: LedgerPaths, _ plan: MarketReview) async throws -> MarketStart {
        guard let reviewId = plan.reviewId else { throw LedgerFailure.invalidResponse }
        return try await read(paths, MarketConfirmation(request: plan.scope, reviewId: reviewId), nestsaldo_market_sync_confirm)
    }

    static func job(_ paths: LedgerPaths, id: String? = nil) async throws -> MarketJob? {
        try await readJob(paths, request: MarketJobRequest(jobId: id)).job
    }

    static func polledJob(_ paths: LedgerPaths, id: String? = nil) async throws -> MarketJob? {
        guard let progress = try await jobProgress(paths, id: id) else { return nil }
        if progress.running { return progress }
        guard let full = try await job(paths, id: progress.jobId) else { throw LedgerFailure.invalidResponse }
        return full
    }

    static func jobProgress(_ paths: LedgerPaths, id: String? = nil) async throws -> MarketJob? {
        try await readJob(paths, request: MarketJobRequest(jobId: id, progressOnly: true)).progress
    }

    private static func readJob(_ paths: LedgerPaths, request: MarketJobRequest) async throws -> MarketJobResult {
        let payload = try String(decoding: JSONEncoder().encode(request), as: UTF8.self)
        return try await BridgeClient.withManagementRead(paths: paths) { handle in
            try BridgeClient.withText(payload) { input in
                try BridgeClient.read(endpoint: "nestsaldo_market_sync_job") { nestsaldo_market_sync_job(handle, input, $0) }
            }
        }
    }

    static func fetchFX(_ paths: LedgerPaths, _ target: MarketTarget) async throws -> MarketJob {
        var request = target.request
        request.refreshLatest = true
        let plan = try await review(paths, request)
        let start = try await confirm(paths, plan)
        guard !start.conflict else { throw LedgerFailure.backend(start.reason ?? "another_plan_running") }
        var job = start.job
        while job.running {
            try await Task.sleep(for: .milliseconds(350))
            guard let latest = try await polledJob(paths, id: job.jobId) else { throw LedgerFailure.invalidResponse }
            job = latest
        }
        return job
    }

    static func cancel(_ paths: LedgerPaths, id: String) async throws -> MarketJob? {
        let result: MarketJobResult = try await BridgeClient.withManagement(paths: paths) { handle in
            try BridgeClient.withText(id) { input in
                try BridgeClient.read { nestsaldo_market_sync_cancel(handle, input, $0) }
            }
        }
        return result.job
    }

    private typealias ReadOperation = @Sendable (UInt64, nestsaldo_text, UnsafeMutablePointer<nestsaldo_buffer>?) -> Int32

    private static func read<T: Decodable & Sendable>(_ paths: LedgerPaths, _ request: some Encodable,
                                                     _ operation: @escaping ReadOperation, endpoint: StaticString = #function) async throws -> T {
        let payload = try String(decoding: JSONEncoder().encode(request), as: UTF8.self)
        return try await BridgeClient.withManagement(paths: paths) { handle in
            try BridgeClient.withText(payload) { input in
                try BridgeClient.read(endpoint: endpoint) { operation(handle, input, $0) }
            }
        }
    }
}

enum MarketProgressPolling {
    @MainActor
    static func run<Value>(
        read: () async throws -> Value,
        pause: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        update: (Result<Value, any Error>) -> Bool
    ) async {
        let backoff: [Duration] = [.milliseconds(450), .milliseconds(900), .milliseconds(1800)]
        var failures = 0
        while !Task.isCancelled {
            let delay: Duration
            do {
                let value = try await read()
                try Task.checkCancellation()
                failures = 0
                guard update(.success(value)) else { return }
                delay = .milliseconds(450)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                guard update(.failure(error)), failures < backoff.count else { return }
                delay = backoff[failures]
                failures += 1
            }
            do { try await pause(delay) }
            catch { return }
        }
    }
}

struct SnapshotChunk: Codable, Sendable {
    let startDate, endDate: String
    let dayCount: Int
}

struct SnapshotReview: Decodable, Sendable {
    let planId, startDate, endDate: String
    let dayCount: Int
    let chunks: [SnapshotChunk]
}

struct SnapshotProgressReceipt: Decodable, Sendable {
    let startDate, endDate: String
    let dayCount, rebuiltCount, completedDays: Int
    let done: Bool
}

extension MaintenanceClient {
    private struct SnapshotRange: Encodable, Sendable {
        let startDate, endDate: String
    }

    private struct SnapshotConfirmation: Encodable, Sendable {
        let planId: String
        let chunkIndex: Int
    }

    static func reviewSnapshot(_ paths: LedgerPaths, start: String, end: String) async throws -> SnapshotReview {
        try await read(paths, SnapshotRange(startDate: start, endDate: end), nestsaldo_snapshot_review)
    }

    static func confirmSnapshot(_ paths: LedgerPaths, planId: String, chunk: Int) async throws -> SnapshotProgressReceipt {
        try await read(paths, SnapshotConfirmation(planId: planId, chunkIndex: chunk), nestsaldo_snapshot_confirm)
    }

    static func discardSnapshot(_ paths: LedgerPaths, planId: String) async throws {
        try await BridgeClient.withManagement(paths: paths) { handle in
            var response = nestsaldo_buffer()
            defer { nestsaldo_release(&response) }
            let status = BridgeClient.withText(planId) { input in nestsaldo_snapshot_discard(handle, input, &response) }
            try BridgeClient.check(status, response)
        }
    }
}
