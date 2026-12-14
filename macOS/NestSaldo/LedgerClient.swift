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
    var previous: LedgerCursor? = nil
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
    var anchorId: String?
    var newer: Bool? = nil
    var limit = 60

    func continuing(from cursor: LedgerCursor, newer: Bool = false) -> Self {
        var query = self
        query.anchorId = nil
        query.newer = newer ? true : nil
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
        var newer = false
        let id = UUID()
    }

    struct Rows {
        var activities: [LedgerActivity]
        var next: LedgerCursor?
        var previous: LedgerCursor?
        fileprivate var appendRequest: Request?
        fileprivate(set) var appendFailed = false
        fileprivate(set) var newerFailed = false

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
            phase = .ready(Rows(activities: page.activities, next: page.hasMore ? page.next : nil, previous: page.previous))
        } else {
            phase = .failed
        }
    }

    mutating func beginAppend(_ query: Query, newer: Bool = false) -> (Request, LedgerFilter)? {
        guard case var .ready(rows) = phase(for: query), !rows.appending,
              let cursor = newer ? rows.previous : rows.next else { return nil }
        let request = Request(query: query, newer: newer)
        rows.appendRequest = request
        if newer { rows.newerFailed = false } else { rows.appendFailed = false }
        phase = .ready(rows)
        return (request, query.filter.continuing(from: cursor, newer: newer))
    }

    mutating func finishAppend(_ request: Request, page: LedgerPage?) {
        guard case var .ready(rows) = phase(for: request.query), rows.appendRequest == request else { return }
        rows.appendRequest = nil
        if let page {
            var existing = Set(rows.activities.map(\.id))
            let additional = page.activities.filter { existing.insert($0.id).inserted }
            if request.newer {
                rows.activities.insert(contentsOf: additional, at: 0)
                rows.previous = page.hasMore ? page.next : nil
            } else {
                rows.activities.append(contentsOf: additional)
                rows.next = page.hasMore ? page.next : nil
            }
        } else if request.newer {
            rows.newerFailed = true
        } else {
            rows.appendFailed = true
        }
        phase = .ready(rows)
    }
}

struct LedgerFormContext: Decodable, Sendable {
    struct Instrument: Decodable, Identifiable, Sendable {
        let id: String
        let fullName, shortName, symbol, providerSymbol, searchLabel: String?
        let quoteCurrency, marketCode, type, quantityUnit, managedProductId: String?
        let archived: Bool?
        let iconKey: String?
        let usesTypeIcon: Bool?
        private let legacyName: String?

        private enum CodingKeys: String, CodingKey {
            case id, fullName, shortName, symbol, providerSymbol, searchLabel
            case quoteCurrency, marketCode, type, quantityUnit, managedProductId, archived
            case iconKey, usesTypeIcon
            case legacyName = "name"
        }

        var displayName: String? {
            instrumentDisplayName(shortName: shortName, fullName: fullName ?? legacyName,
                                  symbol: symbol, providerSymbol: providerSymbol)
        }

        var searchTerms: [String] {
            [searchLabel ?? legacyName, fullName, shortName, symbol, providerSymbol].compactMap { $0 }
        }

        static func searchOptions(_ instruments: [Self], fallback: String, includeCurrency: Bool = false) -> [EntitySearchOption] {
            let titles = instruments.map { $0.displayName ?? fallback }
            let counts = Dictionary(titles.map { ($0, 1) }, uniquingKeysWith: +)
            return zip(instruments, titles).map { instrument, title in
                let code = instrumentDisplayName(shortName: nil, fullName: nil,
                                                 symbol: instrument.symbol, providerSymbol: instrument.providerSymbol)
                let duplicate = counts[title, default: 0] > 1
                var seen = Set([title])
                let detail = [code, duplicate ? instrument.marketCode : nil, duplicate ? instrument.fullName : nil,
                              includeCurrency ? instrument.quoteCurrency : nil]
                    .compactMap { $0 }.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: " · ")
                return EntitySearchOption(id: instrument.id, title: title, detail: detail, searchTerms: instrument.searchTerms)
            }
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
    let recordedIncomeReasons, recordedSpendingReasons: [String]?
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
        guard let anchor, first.hasMore, !first.activities.contains(where: { $0.id == anchor }) else { return first }
        try Task.checkCancellation()
        var anchored = filter
        anchored.anchorId = anchor
        var page = try await read(anchored)
        guard let head = page.activities.first, head.id == anchor else { return first }
        page.previous = LedgerCursor(effectiveAt: head.effectiveAt, createdAt: head.createdAt, id: head.id)
        return page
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
