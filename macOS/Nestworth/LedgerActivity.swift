import Foundation

struct LedgerActivity: Decodable, Identifiable, Sendable {
    struct Trade: Decodable, Sendable {
        let instrumentId, quantity: String
        let gross: Money
        let fee: Money?
    }

    struct Dividend: Decodable, Sendable {
        let instrumentId: String
        let amount: Money
    }

    struct Product: Decodable, Sendable {
        let purpose, instrumentId, productKind: String
    }

    let id, kind, reason, effectiveAt, effectiveLocalDate, createdAt: String
    let note, reversesActivityId, correctionGroupId, transactionFxRate: String?
    let repeatEligible: Bool
    let repeatIneligibleReason: String
    let effects: [LedgerEffect]
    let resulting: [LedgerEndpoint]?
    let tradeDetail: Trade?
    let dividendDetail: Dividend?
    let productContext: Product?

    var isReversal: Bool {
        kind == "reversal" || reversesActivityId != nil || productContext?.purpose == "reversal"
    }

    static func days(_ activities: [Self]) -> [(date: String, activities: [Self])] {
        let byDate = Dictionary(grouping: activities, by: \.effectiveLocalDate)
        return byDate.keys.sorted(by: >).map { ($0, byDate[$0, default: []]) }
    }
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
