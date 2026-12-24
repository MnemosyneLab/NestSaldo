import Foundation

struct LedgerActivity: Decodable, Identifiable, Sendable {
    enum CardTransaction: String {
        case purchase = "card_purchase"
        case refund = "card_refund"
    }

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

        enum Action: String {
            case depositOpened, depositPrincipalReceived, productSubscribed, productRedeemed
            case productRecorded, productInterestReceived, productReversed

            func title(_ strings: AppLocalization) -> String {
                strings.catalog("catalog.ledger.productAction." + rawValue)
            }
        }

        var action: Action? {
            switch purpose {
            case "acquisition": productKind == "term_deposit" ? .depositOpened : .productSubscribed
            case "redemption": productKind == "term_deposit" ? .depositPrincipalReceived : .productRedeemed
            case "existing_position": .productRecorded
            case "interest": .productInterestReceived
            case "reversal": .productReversed
            default: nil
            }
        }
    }

    let id, kind, reason, effectiveAt, effectiveLocalDate, createdAt: String
    let note, reversesActivityId, correctionGroupId, transactionFxRate: String?
    let repeatEligible: Bool
    let repeatIneligibleReason: String
    let effects: [LedgerEffect]
    var accountChange: Money? = nil
    let resulting: [LedgerEndpoint]?
    let tradeDetail: Trade?
    let dividendDetail: Dividend?
    let productContext: Product?

    var isReversal: Bool {
        kind == "reversal" || reversesActivityId != nil || productContext?.purpose == "reversal"
    }

    var cardTransaction: CardTransaction? {
        guard !isReversal, productContext == nil else { return nil }
        return CardTransaction(rawValue: reason)
    }

    static func days(_ activities: [Self]) -> [(date: String, activities: [Self])] {
        let byDate = Dictionary(grouping: activities, by: \.effectiveLocalDate)
        return byDate.keys.sorted(by: >).map { ($0, byDate[$0, default: []]) }
    }
}

enum LedgerActivityArtwork {
    static let artworkByKind = [
        "cash_in": "cash_in",
        "cash_out": "cash_out",
        "cash_dividend": "cash_dividend",
        "cash_transfer": "cash_transfer",
        "fx_conversion": "fx_conversion",
        "position_transfer": "position_transfer",
        "buy": "buy",
        "sell": "sell",
        "cost_adjustment": "cost_adjustment",
        "debt_draw": "debt_draw",
        "debt_payment": "debt_payment",
        "reversal": "reversal",
        "cash_balance": "cash_balance",
        "value_update": "value_update",
        "money_added": "cash_in",
        "money_removed": "cash_out",
    ]

    static func assetName(for activity: LedgerActivity, liabilityChange: Int? = nil) -> String {
        let artwork: String
        if activity.isReversal {
            artwork = "reversal"
        } else if let card = activity.cardTransaction {
            artwork = card == .purchase ? "debt_draw" : "debt_payment"
        } else if let liabilityChange {
            switch liabilityChange {
            case ..<0: artwork = "debt_draw"
            case 1...: artwork = "debt_payment"
            default: artwork = "value_update"
            }
        } else {
            return assetName(forKind: activity.kind)
        }
        return "LedgerAction-" + artwork
    }

    static func assetName(forKind kind: String) -> String {
        "LedgerAction-" + (artworkByKind[kind] ?? "unknown")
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
