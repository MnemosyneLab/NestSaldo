import Foundation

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
    let shortName: String?
    let archived: Bool
    let amounts: HoldingAmounts
    let holdings: [HoldingMember]
    let baseValue: Money?
    let weightBps: Int?
    let priceEvidence: InvestmentEvidence?
    let managedProductId: String?

    var id: String { instrumentId }
}

struct InvestmentPage: Decodable, Sendable {
    let summary: InvestmentSummary
    let holdings: [InvestmentRow]
}

struct LedgerInstrument: Decodable, Identifiable, Sendable {
    let id, type, name, quoteCurrency, quoteSource: String
    let shortName, symbol, quantityUnit, note, archivedAt, managedProductId: String?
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

struct InstrumentSetup: Encodable, Sendable {
    let name, type, quoteCurrency: String
    let symbol, note: String?
}

enum InvestmentClient {
    private struct Filter: Encodable, Sendable {
        let accountId: String?
        let includeClosed: Bool
    }

    private struct DetailRequest: Encodable, Sendable {
        let instrumentId: String
        let range: String
    }

    static func list(_ paths: LedgerPaths, accountID: String? = nil, includeClosed: Bool = false) async throws -> InvestmentPage {
        let payload = try json(Filter(accountId: accountID, includeClosed: includeClosed))
        return try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nw_investments_list(session, request, $0) }
            }
        }
    }

    static func detail(_ paths: LedgerPaths, instrumentID: String, range: String = "1y") async throws -> InvestmentDetail {
        let payload = try json(DetailRequest(instrumentId: instrumentID, range: range))
        return try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nw_investment_detail(session, request, $0) }
            }
        }
    }

    static func createInstrument(_ paths: LedgerPaths, input: InstrumentSetup) async throws -> LedgerInstrument {
        let payload = try json(input)
        return try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nw_investment_create_instrument(session, request, $0) }
            }
        }
    }

    private static func json(_ value: some Encodable) throws -> String {
        try String(decoding: JSONEncoder().encode(value), as: UTF8.self)
    }
}
