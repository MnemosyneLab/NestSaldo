import Foundation

struct EntryQuoteRequest: Encodable, Equatable, Sendable {
    enum Kind: String, Encodable, Sendable { case fx, trade }

    let kind: Kind
    var currencyA: String? = nil
    let currencyB: String
    var instrumentId: String? = nil
    var quantityUnit: String? = nil
    var effectiveAt: String? = nil
    var effectiveLocalDate: String? = nil
    var effectiveLocalTime: String? = nil
    var amountA: String? = nil
    var amountB: String? = nil
    var expectedQuoteId: String? = nil
}

struct EntryQuoteResult: Decodable, Sendable {
    struct Reference: Decodable, Sendable {
        let id, value, quoteCurrency, sourceKind, sourceKey, referenceDate: String
        let baseCurrency, quantityUnit: String?
        let delayed: Bool
    }

    let status: String
    let quote: Reference?
    let filledSide, value: String?
}

struct LedgerReview: Decodable, Sendable {
    let target, accountName, before, delta, after: String
    let instrument, currency, accountId: String?
}

struct LedgerPreview: Decodable, Sendable {
    let activity: LedgerActivity
    let effects: [LedgerEffect]
    let resulting: [LedgerEndpoint]
    let derivedRate, derivedUnitPrice: String?
    let review: [LedgerReview]?
}

struct LedgerPlan: Decodable, Sendable {
    let planId: String
    let preview: LedgerPreview
}

struct LedgerCursor: Decodable, Equatable, Sendable {
    let effectiveAt, createdAt, id: String
}

struct LedgerPage: Decodable, Sendable {
    let activities: [LedgerActivity]
    let next: LedgerCursor?
    let hasMore: Bool
}

struct LedgerFilter: Encodable, Equatable, Sendable {
    // Matches the cap enforced by the ledger activity repository.
    static let maximumPageSize = 100

    var accountId: String? = nil
    var instrumentId: String? = nil
    var kinds: [String] = []
    var fromLocalDate: String? = nil
    var toLocalDate: String? = nil
    var afterEffectiveAt, afterCreatedAt, afterId: String?
    var limit = 60

    func continuing(from cursor: LedgerCursor) -> Self {
        var query = self
        query.afterEffectiveAt = cursor.effectiveAt
        query.afterCreatedAt = cursor.createdAt
        query.afterId = cursor.id
        return query
    }
}

struct LedgerPageState {
    struct Query: Equatable {
        let filter: LedgerFilter
        let revision: Int
    }

    struct Request: Equatable {
        let query: Query
        let id = UUID()
    }

    struct Rows {
        var activities: [LedgerActivity]
        var next: LedgerCursor?
        fileprivate var appendRequest: Request?
        fileprivate(set) var appendFailed = false

        var appending: Bool { appendRequest != nil }
    }

    enum Phase {
        case loading
        case failed
        case ready(Rows)
    }

    private var firstRequest: Request?
    private var phase = Phase.loading
    private var limit = 0

    func phase(for query: Query) -> Phase {
        firstRequest?.query == query ? phase : .loading
    }

    mutating func begin(_ query: Query, restoringCount: Int = 0) -> (Request, LedgerFilter) {
        var filter = query.filter
        filter.limit = max(filter.limit, min(restoringCount, LedgerFilter.maximumPageSize))
        if firstRequest?.query.filter == query.filter {
            if case let .ready(rows) = phase { limit = max(limit, min(rows.activities.count, LedgerFilter.maximumPageSize)) }
            filter.limit = max(filter.limit, limit)
        }
        limit = filter.limit
        let request = Request(query: query)
        firstRequest = request
        phase = .loading
        return (request, filter)
    }

    mutating func finish(_ request: Request, page: LedgerPage?) {
        guard firstRequest == request else { return }
        if let page {
            phase = .ready(Rows(activities: page.activities, next: page.hasMore ? page.next : nil))
        } else {
            phase = .failed
        }
    }

    mutating func beginAppend(_ query: Query) -> (Request, LedgerFilter)? {
        guard case var .ready(rows) = phase(for: query), let cursor = rows.next, !rows.appending else { return nil }
        let request = Request(query: query)
        rows.appendRequest = request
        rows.appendFailed = false
        phase = .ready(rows)
        return (request, query.filter.continuing(from: cursor))
    }

    mutating func finishAppend(_ request: Request, page: LedgerPage?) {
        guard case var .ready(rows) = phase(for: request.query), rows.appendRequest == request else { return }
        rows.appendRequest = nil
        if let page {
            var existing = Set(rows.activities.map(\.id))
            rows.activities.append(contentsOf: page.activities.filter { existing.insert($0.id).inserted })
            rows.next = page.hasMore ? page.next : nil
        } else {
            rows.appendFailed = true
        }
        phase = .ready(rows)
    }
}

struct LedgerFormContext: Decodable, Sendable {
    struct Instrument: Decodable, Identifiable, Sendable {
        let id, name: String
        let fullName, shortName, symbol, providerSymbol: String?
        let quoteCurrency, type, quantityUnit, managedProductId: String?
        let archived: Bool?

        var displayName: String? {
            compactInstrumentName(shortName: shortName, name: fullName ?? name, symbol: symbol, providerSymbol: providerSymbol)
        }

        var preferredName: String {
            displayName ?? name
        }
    }

    struct Holding: Decodable, Identifiable, Sendable {
        let id, accountId, instrumentId, quantity: String
        let archivedAt, managedProductId: String?
    }

    let accounts: [LedgerAccountRecord]
    let instruments: [Instrument]?
    let instrumentTypes: [String]?
    let holdings: [Holding]?
    let currencies, activityKinds, commandKinds, moneyInReasons, moneyOutReasons, valueUpdateReasons: [String]
    let liabilityIncreaseReasons, liabilityDecreaseReasons: [String]?
    let baseCurrency, timezone, historyStartDate, today: String

    var calendar: LedgerCalendar? { TimeZone(identifier: timezone).map(LedgerCalendar.init(timeZone:)) }

    func accountName(_ id: String) -> String? {
        accounts.first { $0.account.id == id }?.account.name
    }

    func disambiguatedAccount(_ id: String?, fallback: String) -> String {
        guard let id, let record = accounts.first(where: { $0.account.id == id }) else { return fallback }
        let duplicate = accounts.contains { $0.account.id != id && $0.account.name == record.account.name }
        return disambiguatedAccountName(record.account.name, institution: record.institutionName,
                                        group: record.groupName, hasDuplicateName: duplicate)
    }
}

struct LedgerChangeRequest: Codable, Sendable {
    var kind: String
    var accountId, fromAccountId, toAccountId, settlementAccountId, debtAccountId, cashAccountId: String?
    var holdingId, fromHoldingId, toHoldingId, instrumentId: String?
    var side, quantity, unitCost: String?
    var added: Bool?
    var amount, currency, sent, sentCurrency, received, receivedCurrency: String?
    var sold, soldCurrency, bought, boughtCurrency, gross, grossCurrency, fee, feeCurrency: String?
    var newValue, newValueCurrency, principal, principalCurrency, interestOrFee, interestOrFeeCurrency: String?
    var reason, effectiveAt, effectiveLocalDate, effectiveLocalTime, note, mutationId: String?
    var reconciliationLink: ReconciliationAdjustment.Link?
}

struct LedgerActivityDetail: Decodable, Sendable {
    let activity: LedgerActivity
    let undoEligible, fixEligible: Bool
    let fixDraft, repeatDraft: LedgerChangeRequest?
    let reversedById: String?

    private enum Keys: String, CodingKey { case undoEligible, fixEligible, fixDraft, repeatDraft, reversedById }

    init(from decoder: Decoder) throws {
        activity = try LedgerActivity(from: decoder)
        let values = try decoder.container(keyedBy: Keys.self)
        undoEligible = try values.decode(Bool.self, forKey: .undoEligible)
        fixEligible = try values.decode(Bool.self, forKey: .fixEligible)
        fixDraft = try values.decodeIfPresent(LedgerChangeRequest.self, forKey: .fixDraft)
        repeatDraft = try values.decodeIfPresent(LedgerChangeRequest.self, forKey: .repeatDraft)
        reversedById = try values.decodeIfPresent(String.self, forKey: .reversedById)
    }
}

enum LedgerFundingIssue: Equatable {
    case overpaymentLimit, amount, fee

    init?(_ error: any Error) {
        switch AccountService.code(error) {
        case "card_overpayment_exceeded":
            self = .overpaymentLimit
        case "insufficient_balance":
            let field = (error as? LedgerFieldFailure)?.field
            self = field == "fee" || field == "interestOrFee" ? .fee : .amount
        default:
            return nil
        }
    }

    var key: String {
        self == .overpaymentLimit ? "entry.cardOverpaymentExceeded" : "entry.insufficientFunds"
    }
}

enum LedgerClient {
    private struct PreviewInput: Encodable, Sendable {
        let operation: String
        let activityId: String?
        let command: LedgerChangeRequest?
    }

    static func options(_ paths: LedgerPaths) async throws -> LedgerFormContext {
        try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.read { nestsaldo_ledger_options(session, $0) }
        }
    }

    static func entryQuote(_ paths: LedgerPaths, request: EntryQuoteRequest) async throws -> EntryQuoteResult {
        let payload = try json(request)
        return try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nestsaldo_ledger_entry_quote(session, request, $0) }
            }
        }
    }

    static func page(_ paths: LedgerPaths, filter: LedgerFilter) async throws -> LedgerPage {
        let payload = try json(filter)
        return try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nestsaldo_ledger_list(session, request, $0) }
            }
        }
    }

    @MainActor
    static func pageRestoring(_ filter: LedgerFilter, anchor: String?,
                              read: (LedgerFilter) async throws -> LedgerPage) async throws -> LedgerPage {
        let first = try await read(filter)
        guard let anchor, !first.activities.contains(where: { $0.id == anchor }) else { return first }
        var rows = first.activities
        var ids = Set(rows.map(\.id))
        var page = first
        var continuation = filter
        continuation.limit = LedgerFilter.maximumPageSize
        for _ in 0..<32 {
            try Task.checkCancellation()
            guard page.hasMore, let cursor = page.next else { break }
            page = try await read(continuation.continuing(from: cursor))
            rows.append(contentsOf: page.activities.filter { ids.insert($0.id).inserted })
            if ids.contains(anchor) {
                return LedgerPage(activities: rows, next: page.next, hasMore: page.hasMore)
            }
            if page.next == cursor { break }
        }
        return first
    }

    static func detail(_ paths: LedgerPaths, id: String) async throws -> LedgerActivityDetail {
        try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.withText(id) { key in
                try BridgeClient.read { nestsaldo_ledger_detail(session, key, $0) }
            }
        }
    }

    static func preview(_ paths: LedgerPaths, operation: String, activityID: String? = nil,
                        command: LedgerChangeRequest? = nil) async throws -> LedgerPlan {
        let payload = try json(PreviewInput(operation: operation, activityId: activityID, command: command))
        return try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nestsaldo_ledger_preview(session, request, $0) }
            }
        }
    }

    static func confirm(_ paths: LedgerPaths, planID: String) async throws -> LedgerPreview {
        try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.withText(planID) { key in
                try BridgeClient.read { nestsaldo_ledger_confirm(session, key, $0) }
            }
        }
    }

    static func discard(_ paths: LedgerPaths, planID: String) async throws {
        try await BridgeClient.withManagement(paths: paths) { session in
            var response = nestsaldo_buffer()
            defer { nestsaldo_release(&response) }
            let status = BridgeClient.withText(planID) { nestsaldo_ledger_discard(session, $0, &response) }
            try BridgeClient.check(status, response)
        }
    }

    private static func json(_ value: some Encodable) throws -> String {
        try String(decoding: JSONEncoder().encode(value), as: UTF8.self)
    }
}
