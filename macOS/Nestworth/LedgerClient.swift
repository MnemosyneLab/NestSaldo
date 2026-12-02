import Foundation

struct LedgerActivity: Decodable, Identifiable, Sendable {
    let id, kind, reason, effectiveAt, effectiveLocalDate, createdAt: String
    let note, reversesActivityId, correctionGroupId, transactionFxRate: String?
    let repeatEligible: Bool
    let repeatIneligibleReason: String
    let effects: [LedgerEffect]
    let resulting: [LedgerEndpoint]?
}

struct LedgerEffect: Decodable, Identifiable, Sendable {
    let id, role, direction, target, classification: String
    let accountId, holdingId, instrumentId, quantity, costUnitPrice: String?
    let money: Money?
}

struct LedgerEndpoint: Decodable, Sendable {
    let target, name: String
    let accountId, holdingId, amount, currency, quantity, costUnitPrice: String?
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

struct LedgerCursor: Decodable, Sendable {
    let effectiveAt, createdAt, id: String
}

struct LedgerPage: Decodable, Sendable {
    let activities: [LedgerActivity]
    let next: LedgerCursor?
    let hasMore: Bool
}

struct LedgerFilter: Encodable, Equatable, Sendable {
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

struct LedgerFormContext: Decodable, Sendable {
    struct Instrument: Decodable, Identifiable, Sendable {
        let id, name: String
        let quoteCurrency, type, quantityUnit, managedProductId: String?
        let archived: Bool?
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
        return [record.account.name, record.institutionName].compactMap { $0 }.joined(separator: " · ")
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

enum LedgerClient {
    private struct PreviewInput: Encodable, Sendable {
        let operation: String
        let activityId: String?
        let command: LedgerChangeRequest?
    }

    static func options(_ paths: LedgerPaths) async throws -> LedgerFormContext {
        try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.read { nw_ledger_options(session, $0) }
        }
    }

    static func entryQuote(_ paths: LedgerPaths, request: EntryQuoteRequest) async throws -> EntryQuoteResult {
        let payload = try json(request)
        return try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nw_ledger_entry_quote(session, request, $0) }
            }
        }
    }

    static func page(_ paths: LedgerPaths, filter: LedgerFilter) async throws -> LedgerPage {
        let payload = try json(filter)
        return try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nw_ledger_list(session, request, $0) }
            }
        }
    }

    static func detail(_ paths: LedgerPaths, id: String) async throws -> LedgerActivityDetail {
        try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.withText(id) { key in
                try BridgeClient.read { nw_ledger_detail(session, key, $0) }
            }
        }
    }

    static func preview(_ paths: LedgerPaths, operation: String, activityID: String? = nil,
                        command: LedgerChangeRequest? = nil) async throws -> LedgerPlan {
        let payload = try json(PreviewInput(operation: operation, activityId: activityID, command: command))
        return try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nw_ledger_preview(session, request, $0) }
            }
        }
    }

    static func confirm(_ paths: LedgerPaths, planID: String) async throws -> LedgerPreview {
        try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.withText(planID) { key in
                try BridgeClient.read { nw_ledger_confirm(session, key, $0) }
            }
        }
    }

    static func discard(_ paths: LedgerPaths, planID: String) async throws {
        try await BridgeClient.withManagement(paths: paths) { session in
            var response = nw_buffer()
            defer { nw_release(&response) }
            let status = BridgeClient.withText(planID) { nw_ledger_discard(session, $0, &response) }
            try BridgeClient.check(status, response)
        }
    }

    private static func json(_ value: some Encodable) throws -> String {
        try String(decoding: JSONEncoder().encode(value), as: UTF8.self)
    }
}
