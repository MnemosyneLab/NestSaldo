import Foundation

struct InvestmentHoldingsQuery: Equatable {
    let accountID: String?
    let includeClosed: Bool
    let revision: Int
}

struct InvestmentHoldingsRead<Value> {
    private var read = KeyedRead<InvestmentHoldingsQuery, Int, Value>()
    typealias Request = KeyedRead<InvestmentHoldingsQuery, Int, Value>.Request

    mutating func begin(_ query: InvestmentHoldingsQuery) -> Request {
        read.begin(query, revision: query.revision, retainingValue: false)
    }

    mutating func finish(_ request: Request, value: Value?) {
        read.finish(request, value: value)
    }

    func value(for query: InvestmentHoldingsQuery) -> Value? {
        read.value(for: query, revision: query.revision)
    }

    func failed(for query: InvestmentHoldingsQuery) -> Bool {
        read.failed(for: query, revision: query.revision)
    }
}

struct InvestmentSummary: Decodable, Sendable {
    let currency: String
    let valuation: Valuation
    let missingInputs: [MissingInput]
    let instrumentCount, positionCount: Int
}

struct HoldingAmounts: Decodable, Sendable {
    let quantity: String
    let totalCost, currentValue, unrealizedGain: Money?
    let costMissingReason, valueMissingReason, gainMissingReason: String?
}

struct HoldingMember: Decodable, Identifiable, Sendable {
    let holdingId, accountId, accountName: String
    let amounts: HoldingAmounts

    var id: String { holdingId }
}

struct InvestmentEvidence: Decodable, Sendable {
    let effectiveDate: String?
    let quotedAt, sourceKind: String?
    let source: String?
}

struct InvestmentRow: Decodable, Identifiable, Sendable {
    let instrumentId, type, name, symbol, quoteCurrency, quantityUnit: String
    let shortName, providerSymbol: String?
    let archived: Bool
    let amounts: HoldingAmounts
    let holdings: [HoldingMember]
    let baseValue: Money?
    let weightBps: Int?
    let priceEvidence: InvestmentEvidence?
    let managedProductId: String?

    var id: String { instrumentId }
    var displayName: String { instrumentDisplayName(shortName: shortName, fullName: name, symbol: symbol, providerSymbol: providerSymbol) ?? name }
    var sortQuantity: InvestmentSortAmount { InvestmentSortAmount(amounts.quantity) }
    var sortCost: InvestmentSortAmount { InvestmentSortAmount(amounts.totalCost?.amount) }
    var sortValue: InvestmentSortAmount { InvestmentSortAmount(baseValue?.amount) }
    var sortGain: InvestmentSortAmount { InvestmentSortAmount(amounts.unrealizedGain?.amount) }
    var sortWeight: Int { weightBps ?? Int.min }
}

struct InvestmentSortAmount: Comparable, Sendable {
    private let value: Decimal?

    init(_ amount: String?) {
        value = amount.flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        // Missing values precede every known amount in ascending order.
        guard let left = lhs.value else { return rhs.value != nil }
        guard let right = rhs.value else { return false }
        return left < right
    }
}

enum InvestmentSort: String, CaseIterable {
    case value, name, weight

    func ordered(_ rows: [InvestmentRow]) -> [InvestmentRow] {
        rows.sorted(by: precedes)
    }

    func precedes(_ first: InvestmentRow, _ second: InvestmentRow) -> Bool {
        switch self {
        case .value:
            let a = first.sortValue
            let b = second.sortValue
            if a != b { return a > b }
        case .weight:
            if first.sortWeight != second.sortWeight { return first.sortWeight > second.sortWeight }
        case .name:
            break
        }
        let order = first.name.localizedStandardCompare(second.name)
        return order == .orderedSame ? first.id < second.id : order == .orderedAscending
    }
}

struct InvestmentPage: Decodable, Sendable {
    let summary: InvestmentSummary
    let holdings: [InvestmentRow]
}

struct LedgerInstrument: Decodable, Identifiable, Sendable {
    let id, type, name, quoteCurrency, quoteSource: String
    let shortName, symbol, quantityUnit, note, archivedAt, managedProductId: String?
    let metalTemplate, marketCode, countryCode, isin, providerKey, providerSymbol: String?
    let iconKey: String
    let usesTypeIcon: Bool?
    let sortOrder: Int

    var displayName: String {
        instrumentDisplayName(shortName: shortName, fullName: name, symbol: symbol, providerSymbol: providerSymbol) ?? name
    }
}

struct InvestmentQuote: Decodable, Sendable {
    let unitPrice, currency, sourceKind, sourceKey, quotedAt: String
    let effectiveDate: String?
    let delayed: Bool
}

struct InvestmentQuotePoint: Decodable, Sendable {
    let value, sourceKind, quotedAt: String
    let currency, effectiveDate: String?
    let delayed: Bool
}

struct InvestmentQuoteSeries: Decodable, Sendable {
    let displayCurrency: String?
    let points: [InvestmentQuotePoint]
    let outsideRange: Bool
}

struct InvestmentDetail: Decodable, Sendable {
    let instrument: LedgerInstrument
    let position: InvestmentRow?
    let latestQuote: InvestmentQuote?
    let quoteSeries: InvestmentQuoteSeries
}

struct InstrumentCatalog: Decodable, Sendable {
    let instruments: [LedgerInstrument]
    let instrumentTypes, quoteSources, providers, countries, markets: [String]
    let marketTimezones: [String: String]
}

struct InstrumentSetup: Encodable, Sendable {
    var replace = false
    var name = ""
    var type = "stock"
    var quoteCurrency: String
    var shortName = ""
    var symbol = ""
    var countryCode = ""
    var marketCode = ""
    var isin = ""
    var note = ""
    var iconKey = ""
    var sortOrder = 0
    var metalTemplate = ""
    var quantityUnit = ""
    var quoteSource = "manual"
    var providerKey = ""
    var providerSymbol = ""

    init(_ instrument: LedgerInstrument?, defaultCurrency: String) {
        quoteCurrency = instrument?.quoteCurrency ?? defaultCurrency
        guard let instrument else { return }
        replace = true
        name = instrument.name
        type = instrument.type
        shortName = instrument.shortName ?? ""
        symbol = instrument.symbol ?? ""
        countryCode = instrument.countryCode ?? ""
        marketCode = instrument.marketCode ?? ""
        isin = instrument.isin ?? ""
        note = instrument.note ?? ""
        iconKey = instrument.usesTypeIcon == true ? "" : instrument.iconKey
        sortOrder = instrument.sortOrder
        metalTemplate = instrument.metalTemplate ?? ""
        quantityUnit = instrument.quantityUnit ?? ""
        quoteSource = instrument.quoteSource
        providerKey = instrument.providerKey ?? ""
        providerSymbol = instrument.providerSymbol ?? ""
    }
}

struct InstrumentClosureReceipt: Decodable, Sendable {
    let snapshotStatus: String
}

enum InstrumentPerformancePeriod: String, CaseIterable {
    case week, month, quarter, halfYear, year, all

    var days: Int {
        switch self {
        case .week: 7
        case .month: 30
        case .quarter: 90
        case .halfYear: 180
        case .year: 365
        case .all: 0
        }
    }
}

struct InvestmentPerformancePoint: Decodable, Sendable {
    let currency, effectiveDate, value, sourceKind, sourceKey: String
    let delayed, breakBefore: Bool
}

struct InvestmentPerformanceReturn: Decodable, Sendable {
    let windowDays: Int
    let baselineOn, latestOn, periodPercent: String
}

struct InstrumentPerformanceSeries: Decodable, Sendable {
    let windowDays: Int
    let from, to, unavailableReason: String?
    let item: InvestmentPerformanceReturn?
    let points: [InvestmentPerformancePoint]
}

struct InstrumentPerformanceReturns: Decodable, Sendable {
    private let decodedItems: [InvestmentPerformanceReturn]?
    let unavailableReason: String?
    var items: [InvestmentPerformanceReturn] { decodedItems ?? [] }

    private enum CodingKeys: String, CodingKey {
        case decodedItems = "items", unavailableReason
    }
}

struct PortfolioAllocationPage: Decodable, Sendable {
    struct Calendar: Decodable, Sendable {
        let today, originDate, timezone: String
    }

    struct Allocation: Decodable, Sendable {
        struct Category: Decodable, Identifiable, Sendable {
            let key: String
            let amount: Money
            let shareBps: Int
            var id: String { key }
        }

        let currency: String
        let displayValuation: Valuation
        let byInstrumentType: [Category]
        let accounts: [LedgerAccountRow]
        let complete: Bool
    }

    let allocation: Allocation
    let calendar: Calendar
}

struct InvestmentPortfolioTrend: Decodable, Sendable {
    struct Point: Decodable, Identifiable, Sendable {
        let localDate, status: String
        let current: Bool?
        let displayValuation: Valuation
        var id: String { localDate }

        var chartRow: DailyChartPoint.Observation {
            if status == "missing" { return .init(day: localDate, amount: nil, state: .missing) }
            let row = displayValuation.chartRow(id: localDate, current: current == true)
            return .init(day: localDate, amount: row.amount, state: row.state)
        }
    }

    let range, currency: String
    let points: [Point]
}

enum InvestmentClient {
    enum DetailSection: String, Encodable, Sendable {
        case instrument, position, prices
    }

    private struct Filter: Encodable, Sendable {
        let accountId: String?
        let includeClosed: Bool
    }

    private struct DetailRequest: Encodable, Sendable {
        let instrumentId: String
        let range: String
        let section: DetailSection?
    }

    static func list(_ paths: LedgerPaths, accountID: String? = nil, includeClosed: Bool = false) async throws -> InvestmentPage {
        let payload = try json(Filter(accountId: accountID, includeClosed: includeClosed))
        return try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nestsaldo_investments_list(session, request, $0) }
            }
        }
    }

    static func detail(_ paths: LedgerPaths, instrumentID: String, range: String = "1y",
                       section: DetailSection? = nil) async throws -> InvestmentDetail {
        let payload = try json(DetailRequest(instrumentId: instrumentID, range: range, section: section))
        return try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nestsaldo_investment_detail(session, request, $0) }
            }
        }
    }

    private struct SaveRequest: Encodable {
        let instrumentId: String?
        let input: InstrumentSetup
    }

    private struct ArchiveRequest: Encodable {
        let instrumentId: String
        let archived: Bool
    }

    private struct ClosureRequest: Encodable {
        let instrumentId: String
        let operationId: UUID
        let date: String
    }

    static func catalog(_ paths: LedgerPaths) async throws -> InstrumentCatalog {
        try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.read { nestsaldo_instrument_catalog(session, $0) }
        }
    }

    static func saveInstrument(_ paths: LedgerPaths, instrumentID: String?, input: InstrumentSetup) async throws -> LedgerInstrument {
        let payload = try json(SaveRequest(instrumentId: instrumentID, input: input))
        return try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nestsaldo_instrument_save(session, request, $0) }
            }
        }
    }

    static func archiveInstrument(_ paths: LedgerPaths, instrumentID: String, archived: Bool) async throws {
        struct Receipt: Decodable, Sendable {}
        let payload = try json(ArchiveRequest(instrumentId: instrumentID, archived: archived))
        let _: Receipt = try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nestsaldo_instrument_archive(session, request, $0) }
            }
        }
    }

    static func closeQuoteDate(_ paths: LedgerPaths, instrumentID: String, operationID: UUID, date: String) async throws -> InstrumentClosureReceipt {
        let payload = try json(ClosureRequest(instrumentId: instrumentID, operationId: operationID, date: date))
        return try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nestsaldo_instrument_closed_date(session, request, $0) }
            }
        }
    }

    private struct PerformanceRequest: Encodable {
        let instrumentId: String
        let days: Int
    }

    static func performance(_ paths: LedgerPaths, instrumentID: String, days: Int) async throws -> InstrumentPerformanceSeries {
        let payload = try json(PerformanceRequest(instrumentId: instrumentID, days: days))
        return try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nestsaldo_instrument_performance(session, request, $0) }
            }
        }
    }

    static func performanceReturns(_ paths: LedgerPaths, instrumentID: String) async throws -> InstrumentPerformanceReturns {
        let payload = try json(PerformanceRequest(instrumentId: instrumentID, days: 0))
        return try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nestsaldo_instrument_performance_returns(session, request, $0) }
            }
        }
    }

    static func portfolio(_ paths: LedgerPaths) async throws -> PortfolioAllocationPage {
        try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.read { nestsaldo_investment_portfolio(session, $0) }
        }
    }

    static func portfolioTrend(_ paths: LedgerPaths, range: String) async throws -> InvestmentPortfolioTrend {
        struct PortfolioTrendRequest: Encodable { let range: String }
        let payload = try json(PortfolioTrendRequest(range: range))
        return try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nestsaldo_investment_portfolio_trend(session, request, $0) }
            }
        }
    }

    private static func json(_ value: some Encodable) throws -> String {
        try String(decoding: JSONEncoder().encode(value), as: UTF8.self)
    }
}
