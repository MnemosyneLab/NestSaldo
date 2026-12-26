import Foundation

struct ReturnAnalysisContext: Decodable, Sendable {
    let catalog: AssetChangesContext
    let defaultMonth: String
    let trendPresets: [AssetChangesContext.Preset]

    private enum CodingKeys: String, CodingKey { case defaultMonth, trendPresets }

    init(from decoder: any Decoder) throws {
        catalog = try AssetChangesContext(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        defaultMonth = try container.decode(String.self, forKey: .defaultMonth)
        trendPresets = try container.decode([AssetChangesContext.Preset].self, forKey: .trendPresets)
    }
}

struct ReturnAnalysisCalendarBounds: Decodable, Sendable {
    let cursor, firstMonth, lastMonth: String
    let month, year, grid: WealthHistoryRange?
    let previousMonth, nextMonth, previousYear, nextYear: String?
}

struct ReturnAnalysisComponent: Decodable, Identifiable, Sendable {
    let component: String
    let amount: Money?

    var id: String { component }
}

struct ReturnAnalysisContributor: Decodable, Identifiable, Sendable {
    let key, label: String
    let amount: Money?
    let rate: String?
    let ratedDays, totalDays: Int

    var id: String { key }
}

struct ReturnAnalysisSource: Decodable, Identifiable, Sendable {
    let key, label: String
    let amount: Money?
    let share: String?

    var id: String { key }
}

struct ReturnAnalysisIssue: Decodable, Sendable {
    let date, status: String
    let missingReason, missingPaymentFxPair: String?
}

protocol ReturnAnalysisObservation: Sendable {
    var returnAmount: Money? { get }
    var returnRate: String? { get }
    var amountStatus: String { get }
    var ratedDays: Int { get }
    var totalDays: Int { get }
}

struct ReturnAnalysisDay: Decodable, Identifiable, ReturnAnalysisObservation {
    let valuation, currency, date: String
    let beginningInvestedValue, endingInvestedValue, returnAmount: Money?
    let returnRate, rateMissingReason, missingReason, valuationForced: String?
    let amountStatus, status: String
    let ratedDays, totalDays: Int
    let available: Bool
    let composition: [ReturnAnalysisComponent]?
    let contributors: [ReturnAnalysisContributor]?
    let issues: [ReturnAnalysisIssue]?

    var id: String { date }
}

struct ReturnAnalysisSummary: Decodable, ReturnAnalysisObservation {
    let beginningInvestedValue, endingInvestedValue, estimatedEndingInvestedValue, returnAmount: Money?
    let returnRate, rateMissingReason: String?
    let amountStatus: String
    let ratedDays, totalDays: Int
    let missingValuationDays, amountWithoutRateDays: Int?
}

struct ReturnAnalysisMonth: Decodable, Identifiable, ReturnAnalysisObservation {
    let month, amountStatus: String
    let returnAmount: Money?
    let returnRate: String?
    let ratedDays, totalDays: Int

    var id: String { month }
}

struct ReturnAnalysisCalendarResult: Decodable, Sendable {
    let valuation, currency, status: String
    let available: Bool
    let missingReason, valuationForced, rateMissingReason: String?
    let summary: ReturnAnalysisSummary
    let months: [ReturnAnalysisMonth]?
    let cells: [ReturnAnalysisDay]?
    let partialDailyRates: [String: String]?
    let topContributors: [ReturnAnalysisContributor]?
    let issues: [ReturnAnalysisIssue]?
}

struct ReturnAnalysisTrendResult: Decodable, Sendable {
    struct Point: Decodable, Identifiable, Sendable {
        let date, status: String
        let amount, value: Money?
        let rate, missingReason, rateMissingReason: String?
        let ratedDays, totalDays: Int
        let available: Bool
        let valuationMissing: Bool?

        var id: String { date }
    }

    let display, status: String
    let available: Bool
    let amount: Money?
    let rate, rateMissingReason, missingReason, valuationForced: String?
    let ratedDays, totalDays: Int
    let missingValuationDays, amountWithoutRateDays: Int?
    let points: [Point]?
    let sources: [ReturnAnalysisSource]?
}

struct ReturnAnalysisContributionRow: Decodable, Identifiable, Sendable {
    let key, label, status: String
    let amount: Money?
    let rate, rateMissingReason, missingReason: String?
    let ratedDays, totalDays: Int
    let available: Bool

    var id: String { key }
}

struct ReturnAnalysisContributionResult: Decodable, Sendable {
    struct Summary: Decodable, Sendable {
        let total, positive, negative: Money?
        let amountStatus: String
    }

    let summary: Summary
    let returnType, groupBy, status: String
    let available: Bool
    let missingReason, valuationForced: String?
    let ratedDays, totalDays: Int
    let rows: [ReturnAnalysisContributionRow]?
}

struct ReturnAnalysisContributionItem: Decodable, Sendable {
    struct Component: Decodable, Identifiable, Sendable {
        let key: String
        let accountId, instrumentId, currency: String?
        let amount: Money?

        var id: String { key }
    }

    struct HistoryHint: Decodable, Sendable {
        let kinds: [String]?
        let accountId, instrumentId: String?
        let from, to: String
    }

    let key, label, status: String
    let amount: Money?
    let rate, rateMissingReason, missingReason, valuationForced: String?
    let ratedDays, totalDays: Int
    let available: Bool
    let components, byAccount: [Component]?
    let historyHint: HistoryHint
}

enum ReturnAnalysisClient {
    private struct CalendarRequest: Encodable { let query: AssetChangesQuery; let cursor, granularity: String }
    private struct CalendarBoundsRequest: Encodable { let cursor, from, to, weekStart: String }
    private struct DayRequest: Encodable { let query: AssetChangesQuery; let date: String }
    private struct TrendRequest: Encodable { let query: AssetChangesQuery; let display: String }
    private struct ContributionRequest: Encodable {
        let query: AssetChangesQuery
        let returnType, groupBy: String
        var ordering, groupKey: String?
    }

    static func context(_ paths: LedgerPaths) async throws -> ReturnAnalysisContext {
        try await BridgeClient.withManagementRead(paths: paths) { handle in
            try BridgeClient.read { nestsaldo_return_analysis_context(handle, $0) }
        }
    }

    static func calendarBounds(_ paths: LedgerPaths, _ query: AssetChangesQuery, cursor: String,
                               weekStart: String) async throws -> ReturnAnalysisCalendarBounds {
        try await read(paths, CalendarBoundsRequest(cursor: cursor, from: query.from, to: query.to, weekStart: weekStart),
                       nestsaldo_return_analysis_calendar_bounds)
    }

    static func calendar(_ paths: LedgerPaths, _ query: AssetChangesQuery, cursor: String,
                         granularity: String = "day") async throws -> ReturnAnalysisCalendarResult {
        try await read(paths, CalendarRequest(query: query, cursor: cursor, granularity: granularity), nestsaldo_return_analysis_calendar)
    }

    static func day(_ paths: LedgerPaths, _ query: AssetChangesQuery, date: String) async throws -> ReturnAnalysisDay {
        try await read(paths, DayRequest(query: query, date: date), nestsaldo_return_analysis_day)
    }

    static func trend(_ paths: LedgerPaths, _ query: AssetChangesQuery, display: String) async throws -> ReturnAnalysisTrendResult {
        try await read(paths, TrendRequest(query: query, display: display), nestsaldo_return_analysis_trend)
    }

    static func contribution(_ paths: LedgerPaths, _ query: AssetChangesQuery, returnType: String, groupBy: String,
                             ordering: String) async throws -> ReturnAnalysisContributionResult {
        try await read(paths, ContributionRequest(query: query, returnType: returnType, groupBy: groupBy, ordering: ordering),
                       nestsaldo_return_analysis_contribution)
    }

    static func contributionItem(_ paths: LedgerPaths, _ query: AssetChangesQuery, returnType: String, groupBy: String,
                                 groupKey: String) async throws -> ReturnAnalysisContributionItem {
        try await read(paths, ContributionRequest(query: query, returnType: returnType, groupBy: groupBy, groupKey: groupKey),
                       nestsaldo_return_analysis_contribution_item)
    }

    private static func read<Response: Decodable & Sendable>(_ paths: LedgerPaths, _ request: some Encodable,
        _ operation: @escaping @Sendable (UInt64, nestsaldo_text, UnsafeMutablePointer<nestsaldo_buffer>?) -> Int32,
        endpoint: StaticString = #function) async throws -> Response {
        let payload = try String(decoding: JSONEncoder().encode(request), as: UTF8.self)
        return try await BridgeClient.withManagementRead(paths: paths) { handle in
            try BridgeClient.withText(payload) { input in
                try BridgeClient.read(endpoint: endpoint) { operation(handle, input, $0) }
            }
        }
    }
}
