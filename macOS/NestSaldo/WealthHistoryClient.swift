import Foundation

struct WealthHistoryContext: Decodable, Sendable {
    struct AccountIcon: Decodable, Sendable {
        let key, accountType: String
        let usesTypeIcon: Bool?
        let institutionIconType: String?
        let institutionId: String?
    }

    let timezone, originDate, today, lastClosedDate: String
    let defaultDate, defaultFrom, defaultTo: String?
    let maxSeriesDays: Int
    let accountIcons: [String: AccountIcon]

    var dates: LedgerCalendar? { TimeZone(identifier: timezone).map(LedgerCalendar.init(timeZone:)) }
    var closedDays: ClosedRange<String>? {
        originDate <= lastClosedDate ? originDate...lastClosedDate : nil
    }

    var defaultRange: WealthHistoryRange? {
        guard let defaultFrom, let defaultTo else { return nil }
        return WealthHistoryRange(from: defaultFrom, to: defaultTo)
    }
}

struct WealthHistoryRange: Codable, Equatable, Sendable {
    let from, to: String

    static func activityDays(on day: String, comparedTo other: String?, through lastDay: String? = nil,
                             in dates: LedgerCalendar) -> LedgerDayRange? {
        guard let selected = dates.day(day) else { return nil }
        var start = selected
        var end = selected
        if let other {
            guard let comparison = dates.day(other),
                  let afterOpening = dates.calendar.date(byAdding: .day, value: 1, to: min(selected, comparison)) else { return nil }
            start = afterOpening
            end = max(selected, comparison)
        }
        if let lastDay {
            guard let limit = dates.day(lastDay) else { return nil }
            end = min(end, limit)
        }
        return dates.range(start: start, end: end)
    }
}

enum WealthHistoryMetric: String, CaseIterable, Identifiable {
    case netWorth, assets, liabilities

    var id: Self { self }
    var titleKey: String { rawValue }

    func coverage(in value: HouseholdValuation) -> Valuation {
        switch self {
        case .netWorth: value.netWorth
        case .assets: value.assets
        case .liabilities: value.liabilities
        }
    }

    func amount(in point: WealthHistoryPoint) -> String? {
        switch self {
        case .netWorth: point.netWorth
        case .assets: point.assets
        case .liabilities: point.liabilities
        }
    }

    func connects(_ point: WealthHistoryPoint) -> Bool {
        switch self {
        case .netWorth: point.connectNetWorth
        case .assets: point.connectAssets
        case .liabilities: point.connectLiabilities
        }
    }

    func amount(in value: WealthHistoryTotals) -> String? {
        switch self {
        case .netWorth: value.netWorth
        case .assets: value.assets
        case .liabilities: value.liabilities
        }
    }
}

struct WealthHistorySeries: Decodable, Sendable {
    struct Overview: Decodable, Sendable {
        struct Side: Decodable, Sendable { let currency: String }
        let left: Side
    }

    let overview: Overview
    var currency: String { overview.left.currency }
    let from, to: String
    let points: [WealthHistoryPoint]
}

struct WealthHistoryPoint: Decodable, Identifiable, Sendable {
    let date: String
    let assets, liabilities, netWorth, gapReason: String?
    let available, connectAssets, connectLiabilities, connectNetWorth: Bool
    let displayValuation: HouseholdValuation?

    var id: String { date }
}

struct WealthHistoryRequest: Codable, Equatable, Sendable {
    let date: String
    var compareTo: String?
}

struct WealthHistoryTotals: Decodable, Sendable {
    let assets, liabilities, netWorth: String?
}

struct WealthHistoryDay: Decodable, Sendable {
    struct Allocation: Decodable, Identifiable, Sendable {
        let key, amount, share: String
        var id: String { key }
    }

    let date, cutoffAt, currency: String
    let current, complete: Bool
    let assets, liabilities, netWorth: String?
    let displayValuation: HouseholdValuation
    let byClass, byCurrency: [Allocation]?
    let assetConcentration: WealthHistoryConcentration?

    var totals: WealthHistoryTotals { .init(assets: assets, liabilities: liabilities, netWorth: netWorth) }
}

struct WealthHistorySnapshot: Decodable, Sendable {
    let date, cutoffAt, calculatedAt, status, currency: String
    let revision, componentCount, missingCount: Int
    let complete: Bool
    let assets, liabilities, netWorth: String?

    var totals: WealthHistoryTotals { .init(assets: assets, liabilities: liabilities, netWorth: netWorth) }
}

struct WealthHistoryRow: Decodable, Identifiable, Sendable {
    let key, accountId, instrumentId, parentKey, kind, name, role: String
    let left, right: WealthHistoryCell?
    let baseChange, estimatedBaseChange: String?
    let changed: Bool

    var id: String { key }
}

struct WealthHistoryCell: Decodable, Sendable {
    let status, currency, assetClass, valueSourceAt: String
    let valuationRole: String?
    let included, complete, manual: Bool
    let nativeAmount, baseAmount, quantity: String?
    let displayValuation: Valuation?
    let price, fx: WealthHistoryEvidence?
    let missingDetails: [WealthHistoryMissing]?
}

struct WealthHistoryEvidence: Decodable, Sendable {
    let source, effectiveAt, marketDate, freshness, currency, baseCurrency, quoteCurrency, operation, observationKind: String
    let fetchedAt, value: String?
    let closedCarry: Bool?
}

struct WealthHistoryMissing: Decodable, Sendable {
    let kind, baseCurrency, quoteCurrency, instrumentId: String

    var target: MarketTarget? {
        switch kind {
        case "instrument_price":
            instrumentId.isEmpty ? nil : .instrument(instrumentId)
        case "fx_rate":
            baseCurrency.isEmpty || quoteCurrency.isEmpty ? nil : .fx(baseCurrency, quoteCurrency)
        default:
            nil
        }
    }
}

struct WealthHistoryCategory: Decodable, Sendable {
    struct Cell: Decodable, Sendable {
        let status: String
        let amount, knownAmount, share: String?
    }

    let role, dimension, key: String
    let left, right: Cell
    let amountChange, shareChangePp: String?
}

struct WealthHistoryReconciliation: Decodable, Sendable {
    struct Contribution: Decodable, Identifiable, Sendable {
        let key, amount: String
        var id: String { key }
    }

    let status: String
    let supported, residual: String?
    let contributions: [Contribution]
    let reasons: [String]
}

struct WealthHistoryOverview: Decodable, Sendable {
    let timezone, lastClosedDate, capturedAt: String
    let left: WealthHistoryDay
    let right: WealthHistoryDay?
    let change, estimatedChange: WealthHistoryTotals?
    let rows: [WealthHistoryRow]?
    let categories: [WealthHistoryCategory]?
    let leftSnapshot, rightSnapshot: WealthHistorySnapshot?
    let reconciliation: WealthHistoryReconciliation?

    // Both the household and account actions describe the displayed cutoffs.
    // A range carried in from another page may include unrelated transactions.
    var assetChangesRange: WealthHistoryRange? {
        guard let zone = TimeZone(identifier: timezone) else { return nil }
        let dates = LedgerCalendar(timeZone: zone)
        guard let interval = WealthHistoryRange.activityDays(
            on: left.date, comparedTo: right?.date, through: lastClosedDate, in: dates
        ) else { return nil }
        return WealthHistoryRange(from: dates.label(interval.start), to: dates.label(interval.end))
    }
}

enum WealthHistoryClient {
    static func context(_ paths: LedgerPaths) async throws -> WealthHistoryContext {
        try await BridgeClient.withManagementRead(paths: paths) { handle in
            try BridgeClient.read { nestsaldo_wealth_history_context(handle, $0) }
        }
    }

    static func overview(_ paths: LedgerPaths, _ request: WealthHistoryRequest) async throws -> WealthHistoryOverview {
        if request.date == "current" {
            return try await BridgeClient.withManagementRead(paths: paths) { handle in
                try BridgeClient.read { nestsaldo_wealth_history_current(handle, $0) }
            }
        }
        return try await read(paths, request, nestsaldo_wealth_history_overview)
    }

    static func series(_ paths: LedgerPaths, _ range: WealthHistoryRange) async throws -> WealthHistorySeries {
        try await read(paths, range, nestsaldo_wealth_history_series)
    }

    private static func read<T: Decodable & Sendable>(_ paths: LedgerPaths, _ request: some Encodable,
        _ operation: @escaping @Sendable (UInt64, nestsaldo_text, UnsafeMutablePointer<nestsaldo_buffer>?) -> Int32,
        endpoint: StaticString = #function) async throws -> T {
        let payload = try String(decoding: JSONEncoder().encode(request), as: UTF8.self)
        return try await BridgeClient.withManagementRead(paths: paths) { handle in
            try BridgeClient.withText(payload) { input in
                try BridgeClient.read(endpoint: endpoint) { operation(handle, input, $0) }
            }
        }
    }
}

struct WealthHistoryConcentration: Decodable, Sendable {
    struct Group: Decodable, Identifiable, Sendable {
        let id, assetClass, label, amount, ratio: String
        let leafIds: [String]
        let missingCount, provisionalCount: Int
    }

    struct Leaf: Decodable, Identifiable, Sendable {
        let id, assetClass, kind, label, account, currency: String
        let amount, ratio: String?
        let provisional: Bool
    }

    let positive, negative: String
    let zeroCount, missingCount, provisionalCount: Int
    let classes, assets: [Group]
    let leaves: [Leaf]
}
