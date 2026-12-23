import Foundation

struct WealthReportPeriod: Codable, Hashable, Identifiable, Sendable {
    let id, kind, weekStart, start, end, from, to, openingDate, openingBasis: String
    let preview, available: Bool
    // Bound at list admission. A queued batch must never open a database
    // or carry its selected periods across a same-path restore.
    var session: UInt64?
}

struct WealthReportList: Decodable, Sendable {
    let timezone, today, originDate, householdName, baseCurrency: String
    var rows: [WealthReportRow]
}

struct WealthReportRow: Decodable, Identifiable, Sendable {
    var period: WealthReportPeriod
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
    let summary: [WealthReportSummaryFact]?
    let activity: WealthReportActivity?
    let residualIssueCount: Int
    let attributedTotal, attributionGap: Money?
    let income, expenses, savings, investmentReturn: Money?
    let savingsRate, returnRate: String?
    let ratedDays, totalDays: Int
    let exchanges: [WealthReportExchange]
}

struct WealthReportActivity: Decodable, Sendable {
    struct Account: Decodable, Sendable {
        let accountId, name: String
        let income, expenses: Money?
    }

    struct Entry: Decodable, Sendable {
        let activityId, date, accountId, name, kind: String
        let money: Money
    }

    let accounts: [Account]
    let top: [Entry]
}

struct WealthReportSummaryFact: Decodable, Sendable {
    let key: String
    let driver: String?
    let money: Money?
}

struct WealthReportNativeAnalysis: Decodable, Sendable {
    let currency: String
    let analysis: WealthReportAnalysis
}

struct WealthReportPoint: Decodable, Sendable {
    let date: String
    let money: Money
}

struct WealthReportContribution: Decodable, Sendable {
    let from, to: String
    let comparable: Bool
    let change: Money?
}

struct WealthReportDrawdown: Decodable, Sendable {
    let peak, trough: WealthReportPoint
    let change: Money
    let rate: String
}

struct WealthReportHighlights: Decodable, Sendable {
    let totalDays, validCloses, comparableDays, comparableMonths: Int
    let topDays: [WealthReportPoint]
    let months, quarters: [WealthReportContribution]
    let highestMonth, lowestMonth: WealthReportContribution?
    let high, low: WealthReportPoint?
    let drawdown: WealthReportDrawdown?
}

struct WealthReportComparisonMetric: Decodable, Sendable {
    let key: String
    let current, reference, delta, rate: String?
}

struct WealthReportPeriodComparison: Decodable, Sendable {
    struct Currency: Decodable, Sendable {
        let currency: String
        let metrics: [WealthReportComparisonMetric]
    }

    let kind, from, to: String
    let comparable: Bool
    let household: [WealthReportComparisonMetric]
    let currencies: [Currency]
}

struct WealthReportMonthlyHistory: Decodable, Sendable {
    struct Month: Decodable, Sendable {
        let from, to: String
        let change, savings, investmentReturn: Money?
    }

    let months: [Month]
    let averageChange, averageSavings, averageInvestmentReturn: Money?
}

struct WealthReportAllocation: Decodable, Sendable {
    let currency: String
    let household: Bool
    let opening, closing: WealthReportAmount
    let classes, institutions, currencies: [WealthReportAllocationRow]
}

struct WealthReportAllocationRow: Decodable, Sendable {
    let key, name: String
    let opening, closing: WealthReportAmount
    let change: Money?
    let openingShare, closingShare, shareChange: String?
}

struct WealthReportDebt: Decodable, Sendable {
    let currency: String
    let household: Bool
    let borrowed, principalPaid, interestAndFees: WealthReportAmount
    let accounts: [WealthReportDebtAccount]
}

struct WealthReportDebtAccount: Decodable, Sendable {
    let accountId, accountName, accountType: String
    let opening, closing, change, openingOverpayment, closingOverpayment: WealthReportAmount
    let borrowed, principalPaid, interestAndFees: WealthReportAmount
    let events: [WealthReportDebtEvent]
}

struct WealthReportDebtEvent: Decodable, Sendable {
    let activityId, date, kind: String
    let reversal: Bool
    let amount: WealthReportAmount
    let nativeAmount: Money?
}

struct WealthReportEvents: Decodable, Sendable {
    struct Currency: Decodable, Sendable {
        let currency: String
        let top: [WealthReportEvent]
    }

    let household, unpriced: [WealthReportEvent]
    let currencies: [Currency]
    let milestones: [WealthReportMilestone]
}

struct WealthReportEvent: Decodable, Sendable {
    let activityId, date, kind, accountId, name: String
    let money: Money
    let otherAccountId, otherName, fxId: String?
    let otherMoney, base: Money?
}

struct WealthReportMilestone: Decodable, Sendable {
    let kind: String
    let before, after: WealthReportPoint
    let threshold: Money?

    var milestoneID: String { "\(kind)-\(after.date)" }
}

struct WealthReportDetail: Decodable, Sendable {
    var period: WealthReportPeriod
    let timezone, householdName: String
    let version: Int
    let versions: [Int]
    let stale, changed: Bool
    let staleFrom, staleReason: String?
    let generatedAt, verifiedAt: String
    let balances: WealthReportBalances
    let analysis: WealthReportAnalysis
    let nativeAnalysis: [WealthReportNativeAnalysis]?
    let periodComparisons: [WealthReportPeriodComparison]?
    let highlights: WealthReportHighlights?
    let monthlyHistory: WealthReportMonthlyHistory?
    let allocations: [WealthReportAllocation]?
    let debt: [WealthReportDebt]?
    let events: WealthReportEvents?

    func analysis(for nativeCurrency: String?) -> WealthReportAnalysis? {
        guard let nativeCurrency else { return analysis }
        return nativeAnalysis?.first { $0.currency == nativeCurrency }?.analysis
    }
}

struct WealthReportComparison: Decodable, Sendable {
    let fromVersion, toVersion: Int
    let household: WealthReportSeriesComparison
    let currencies: [WealthReportSeriesComparison]
}

struct WealthReportSeriesComparison: Decodable, Sendable {
    let currency: String
    let analysisChanges: [WealthReportComparisonMetric]?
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

    static func revision(_ paths: LedgerPaths) async throws -> UInt64 {
        try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.read { nestsaldo_wealth_reports_revision(session, $0) }
        }
    }

    static func list(_ paths: LedgerPaths, weekStart: String) async throws -> WealthReportList {
        try await request(paths, ListRequest(weekStart: weekStart), nestsaldo_wealth_reports_list) { list, handle in
            for i in list.rows.indices { list.rows[i].period.session = handle }
        }
    }

    static func read(_ paths: LedgerPaths, _ period: WealthReportPeriod, version: Int = 0) async throws -> WealthReportDetail {
        try await request(paths, ReadRequest(id: period.id, version: version), nestsaldo_wealth_report_read,
                          requiring: period.session) { $0.period.session = $1 }
    }

    static func compare(_ paths: LedgerPaths, _ period: WealthReportPeriod, fromVersion: Int, toVersion: Int) async throws -> WealthReportComparison {
        let comparison = CompareRequest(id: period.id, fromVersion: fromVersion, toVersion: toVersion)
        return try await request(paths, comparison, nestsaldo_wealth_report_compare, requiring: period.session)
    }

    static func generate(_ paths: LedgerPaths, _ period: WealthReportPeriod) async throws -> WealthReportDetail {
        guard let session = period.session else { throw LedgerFailure.invalidResponse }
        return try await request(paths, GenerateRequest(id: period.id, preview: period.preview),
                                 nestsaldo_wealth_report_generate, requiring: session) { $0.period.session = $1 }
    }

    private static func request<Response: Decodable & Sendable>(
        _ paths: LedgerPaths, _ request: some Encodable,
        _ operation: @escaping @Sendable (UInt64, nestsaldo_text, UnsafeMutablePointer<nestsaldo_buffer>?) -> Int32,
        requiring session: UInt64? = nil, endpoint: StaticString = #function,
        bind: @escaping @Sendable (inout Response, UInt64) -> Void = { _, _ in }
    ) async throws -> Response {
        let payload = try String(decoding: JSONEncoder().encode(request), as: UTF8.self)
        return try await ManagementConnection.shared.performRead(paths: paths, requiring: session) { handle in
            var result: Response = try BridgeClient.withText(payload) { input in
                try BridgeClient.read(endpoint: endpoint) { operation(handle, input, $0) }
            }
            bind(&result, handle)
            return result
        }
    }
}
