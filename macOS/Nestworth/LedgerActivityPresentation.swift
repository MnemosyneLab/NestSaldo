import Foundation

struct LedgerActivityNames {
    var accounts: [String: String] = [:]
    var instruments: [String: String] = [:]
    var holdingAccounts: [String: String] = [:]
    var holdingInstruments: [String: String] = [:]
    var liabilities: Set<String> = []

    init() {}

    init(_ options: LedgerFormContext?) {
        guard let options else { return }
        accounts = Dictionary(uniqueKeysWithValues: options.accounts.map { record in
            let account = record.account
            return (account.id, [account.name, record.institutionName].compactMap { $0 }.joined(separator: " · "))
        })
        instruments = Dictionary(uniqueKeysWithValues: (options.instruments ?? []).map { ($0.id, $0.name) })
        holdingAccounts = Dictionary(uniqueKeysWithValues: (options.holdings ?? []).map { ($0.id, $0.accountId) })
        holdingInstruments = Dictionary(uniqueKeysWithValues: (options.holdings ?? []).map { ($0.id, $0.instrumentId) })
        liabilities = Set(options.accounts.filter { $0.account.liability }.map { $0.account.id })
    }
}

struct LedgerActivityPresentation {
    let activity: LedgerActivity
    let names: LedgerActivityNames
    let strings: AppLocalization

    var sentence: String {
        if activity.reversesActivityId != nil {
            return copy(activity.productContext == nil ? "reversal" : "productReversed")
        }
        let core = productSentence ?? activitySentence
        let fee = activity.tradeDetail?.fee ?? effect("fee")?.money
        return fee.map { copy("withFee", core, money($0)) } ?? core
    }

    var reason: String? {
        let reason = activity.reason
        guard !["", "other", "card_purchase", "card_refund"].contains(reason),
              activity.reversesActivityId == nil, productSentence == nil,
              !["buy", "sell", "cash_dividend"].contains(activity.kind) else { return nil }
        let key = "catalog.ledger.reason." + reason
        let title = strings.catalog(key)
        return title == key ? nil : title
    }

    private var activitySentence: String {
        let firstMoney = activity.effects.first { $0.money != nil && $0.role != "fee" }
        let primary = firstMoney ?? activity.effects.first
        let amount = firstMoney?.money
        let from = effect("transfer_from")
        let to = effect("transfer_to")
        if let amount, activity.reason == "card_purchase" || activity.reason == "card_refund" {
            return copy(activity.reason == "card_purchase" ? "cardPurchase" : "cardRefund",
                        money(amount), account(primary))
        }
        switch activity.kind {
        case "cash_in", "money_added", "cash_out", "money_removed":
            if let amount {
                let outgoing = activity.kind == "cash_out" || activity.kind == "money_removed"
                return copy(outgoing ? "removed" : "added", money(amount), account(primary))
            }
        case "cash_transfer", "fx_conversion":
            if let sent = from?.money, let received = to?.money {
                if activity.kind == "fx_conversion", from?.accountId == to?.accountId {
                    return copy("converted", money(sent), money(received), account(from))
                }
                if sent.currency != received.currency || sent.amount != received.amount || activity.kind == "fx_conversion" {
                    return copy("transferAmounts", money(sent), account(from), money(received), account(to))
                }
                return copy("transferred", money(sent), account(from), account(to))
            }
        case "cash_dividend":
            if let received = activity.dividendDetail?.amount ?? amount {
                return copy("dividend", money(received),
                            instrument(primary, id: activity.dividendDetail?.instrumentId), account(primary))
            }
        case "buy", "sell":
            let position = activity.effects.first { $0.quantity != nil }
            let settlement = effect("principal") ?? firstMoney ?? position
            if let quantity = activity.tradeDetail?.quantity ?? position?.quantity,
               let gross = activity.tradeDetail?.gross ?? settlement?.money {
                return copy(activity.kind == "sell" ? "sold" : "bought", MoneyText.quantity(quantity, strings: strings),
                            instrument(position, id: activity.tradeDetail?.instrumentId), account(settlement), money(gross))
            }
        case "position_transfer":
            if let quantity = from?.quantity ?? to?.quantity {
                return copy("movedPosition", MoneyText.quantity(quantity, strings: strings),
                            instrument(from ?? to), account(from), account(to))
            }
            let position = effect("quantity") ?? primary
            if let quantity = position?.quantity {
                return copy(position?.direction == "removed" ? "removedQuantity" : "addedQuantity",
                            MoneyText.quantity(quantity, strings: strings), instrument(position), account(position))
            }
        case "cost_adjustment":
            let cost = activity.effects.first { $0.costUnitPrice != nil }
            if let price = cost?.costUnitPrice {
                return copy("updatedCost", instrument(cost), account(cost), MoneyText.quantity(price, strings: strings))
            }
        case "value_update", "cash_balance":
            let endpoint = activity.resulting?.first { $0.amount != nil }
            if let endpoint, let balance = endpoint.amount, let currency = endpoint.currency {
                // A liability endpoint stores the owed amount. Present its signed balance.
                let signed = names.liabilities.contains(endpoint.accountId ?? "") ? negated(balance) : balance
                let label = endpoint.accountId.flatMap { names.accounts[$0] } ?? endpoint.name
                return copy("updatedValue", label, money(Money(amount: signed, currency: currency)))
            }
            if let amount, let direction = primary?.direction, ["added", "removed"].contains(direction) {
                return copy(direction == "removed" ? "valueRemoved" : "valueAdded",
                            account(primary), money(amount))
            }
        case "debt_draw", "debt_payment":
            let debt = effect("debt") ?? primary
            if let principal = debt?.money {
                return copy(activity.kind == "debt_draw" ? "drewDebt" : "paidDebt",
                            money(principal), account(debt))
            }
        default:
            break
        }
        let label = strings.ledgerLabel("kind", activity.kind)
        let facts = [primary.flatMap(accountName), amount.map(money)].compactMap { $0 }
        return ([label] + facts).joined(separator: " · ")
    }

    private var productSentence: String? {
        guard let product = activity.productContext else { return nil }
        let principal = effect("principal") ?? activity.effects.first(where: { $0.money != nil })
        let name = instrument(principal, id: product.instrumentId)
        let value = activity.tradeDetail?.gross ?? principal?.money
        switch product.purpose {
        case "acquisition":
            return copy(product.productKind == "term_deposit" ? "depositOpened" : "productSubscribed",
                        name, account(principal), value.map(money) ?? strings.text(.unavailable))
        case "existing_position":
            return copy("productRecorded", name, account(principal ?? activity.effects.first))
        case "redemption":
            return copy(product.productKind == "term_deposit" ? "depositPrincipalReceived" : "productRedeemed",
                        name, account(principal), value.map(money) ?? strings.text(.unavailable))
        case "interest":
            return copy("productInterestReceived", name, account(principal), value.map(money) ?? strings.text(.unavailable))
        case "reversal":
            return copy("productReversed")
        default:
            return nil
        }
    }

    private func effect(_ role: String) -> LedgerEffect? { activity.effects.first { $0.role == role } }

    private func accountName(_ effect: LedgerEffect) -> String? {
        let id = effect.accountId ?? effect.holdingId.flatMap { names.holdingAccounts[$0] }
        return id.flatMap { names.accounts[$0] }
    }

    private func account(_ effect: LedgerEffect?) -> String {
        effect.flatMap(accountName) ?? copy("unknownAccount")
    }

    private func instrument(_ effect: LedgerEffect?, id: String? = nil) -> String {
        let id = id ?? effect?.instrumentId ?? effect?.holdingId.flatMap { names.holdingInstruments[$0] }
        return id.flatMap { names.instruments[$0] } ?? copy("unknownInstrument")
    }

    private func money(_ value: Money) -> String { MoneyText.audit(value, strings: strings) }

    private func negated(_ value: String) -> String {
        if value.hasPrefix("-") { return String(value.dropFirst()) }
        return "-" + value
    }

    private func copy(_ key: String, _ arguments: String...) -> String {
        let template = strings.catalog("catalog.ledger.sentence." + key)
        return arguments.isEmpty ? template : String(format: template, locale: strings.locale, arguments: arguments)
    }
}
