import Foundation

struct WealthReportPeriod: Codable, Hashable, Identifiable, Sendable {
    let id, kind, weekStart, start, end, from, to, openingDate, openingBasis: String
    let preview, available: Bool
}

struct WealthReportList: Decodable, Sendable {
    let timezone, today, originDate, householdName, baseCurrency: String
    let rows: [WealthReportRow]
}

struct WealthReportRow: Decodable, Identifiable, Sendable {
    let period: WealthReportPeriod
    let version: Int
    let stale: Bool
    let staleFrom, staleReason: String?
    let generatedAt: String
    let closing, change: WealthReportAmount?

    var id: String { period.id }
}

struct WealthReportAmount: Decodable, Equatable, Sendable {
    let currency, amount, status: String
    let estimated: Bool

    var money: Money? {
        guard status == "ok" || status == "partial", !amount.isEmpty else { return nil }
        return Money(amount: amount, currency: currency)
    }
}

struct WealthReportBalance: Decodable, Sendable {
    let date: String
    let assets, liabilities, netWorth: WealthReportAmount
}

struct WealthReportSeries: Decodable, Sendable {
    let currency: String
    let opening, closing, change: WealthReportBalance
    let trend: [WealthReportBalance]
    let growthRate: String?
}

struct WealthReportBalanceSource: Decodable, Sendable {
    let date, accountId, accountName, holdingId, instrumentId, instrumentName, currency: String
    let nativeAmount, baseAmount, role, reason, priceId, priceDate, fxId, fxDate: String
    let opening, estimated: Bool
}

struct WealthReportBalances: Decodable, Sendable {
    let household: WealthReportSeries
    let currencies: [WealthReportSeries]
    let sources: [WealthReportBalanceSource]
}

struct WealthReportDriver: Decodable, Sendable {
    let key: String
    let money: Money?
}

struct WealthReportExchange: Decodable, Sendable {
    let date, activityId: String
    let sold, bought: Money
    let fee: Money?
}

struct WealthReportAnalysis: Decodable, Sendable {
    let status, returnStatus: String
    let drivers: [WealthReportDriver]
    let residualIssueCount: Int
    let attributedTotal, attributionGap: Money?
    let income, expenses, savings, investmentReturn: Money?
    let returnRate: String?
    let ratedDays, totalDays: Int
    let exchanges: [WealthReportExchange]
}

struct WealthReportDetail: Decodable, Sendable {
    let period: WealthReportPeriod
    let timezone, householdName: String
    let version: Int
    let versions: [Int]
    let stale, changed: Bool
    let staleFrom, staleReason: String?
    let generatedAt, verifiedAt: String
    let balances: WealthReportBalances
    let analysis: WealthReportAnalysis
}

struct WealthReportComparison: Decodable, Sendable {
    let fromVersion, toVersion: Int
    let household: WealthReportSeriesComparison
    let currencies: [WealthReportSeriesComparison]
}

struct WealthReportSeriesComparison: Decodable, Sendable {
    let currency: String
    let opening, closing, change: WealthReportAmountComparison
    let fromGrowthRate, toGrowthRate: String?
}

struct WealthReportAmountComparison: Decodable, Sendable {
    let before, after: WealthReportAmount?
    let delta: String?
    let status: String
}

enum WealthReportsClient {
    private struct CompareRequest: Encodable {
        let id: String
        let fromVersion, toVersion: Int
    }
    private struct ListRequest: Encodable { let weekStart: String }
    private struct ReadRequest: Encodable { let id: String; let version: Int }
    private struct GenerateRequest: Encodable { let id: String; let preview: Bool }

    static func list(_ paths: LedgerPaths, weekStart: String) async throws -> WealthReportList {
        try await request(paths, ListRequest(weekStart: weekStart), nestsaldo_wealth_reports_list)
    }

    static func read(_ paths: LedgerPaths, _ period: WealthReportPeriod, version: Int = 0) async throws -> WealthReportDetail {
        try await request(paths, ReadRequest(id: period.id, version: version), nestsaldo_wealth_report_read)
    }

    static func compare(_ paths: LedgerPaths, _ period: WealthReportPeriod, fromVersion: Int, toVersion: Int) async throws -> WealthReportComparison {
        let comparison = CompareRequest(id: period.id, fromVersion: fromVersion, toVersion: toVersion)
        return try await request(paths, comparison, nestsaldo_wealth_report_compare)
    }

    static func generate(_ paths: LedgerPaths, _ period: WealthReportPeriod) async throws -> WealthReportDetail {
        try await request(paths, GenerateRequest(id: period.id, preview: period.preview), nestsaldo_wealth_report_generate)
    }

    private static func request<Response: Decodable & Sendable>(
        _ paths: LedgerPaths, _ request: some Encodable,
        _ operation: @escaping @Sendable (UInt64, nestsaldo_text, UnsafeMutablePointer<nestsaldo_buffer>?) -> Int32,
        endpoint: StaticString = #function
    ) async throws -> Response {
        let payload = try String(decoding: JSONEncoder().encode(request), as: UTF8.self)
        return try await BridgeClient.withManagementRead(paths: paths) { handle in
            try BridgeClient.withText(payload) { input in
                try BridgeClient.read(endpoint: endpoint) { operation(handle, input, $0) }
            }
        }
    }
}
