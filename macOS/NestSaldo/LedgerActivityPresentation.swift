import Foundation
import SwiftUI

extension AccountCashObservation {
    func title(_ strings: AppLocalization) -> String {
        productContext?.action?.title(strings)
            ?? activityKind.map { strings.ledgerLabel("kind", $0) }
            ?? strings.account(observationKind == "event" ? "cashHistory" : "openingCash")
    }
}

struct LedgerActivityNames {
    var accounts: [String: String] = [:]
    var accountDetails: [String: LedgerAccount] = [:]
    var instruments: [String: String] = [:]
    var holdingAccounts: [String: String] = [:]
    var holdingInstruments: [String: String] = [:]
    var liabilities: Set<String> = []
    var creditCards: Set<String> = []

    init() {}

    init(_ options: LedgerFormContext?) {
        guard let options else { return }
        accounts = Dictionary(uniqueKeysWithValues: options.accounts.map { ($0.id, $0.account.name) })
        accountDetails = Dictionary(uniqueKeysWithValues: options.accounts.map { ($0.id, $0.account) })
        instruments = Dictionary(uniqueKeysWithValues: (options.instruments ?? []).compactMap { item in
            item.displayName.map { (item.id, $0) }
        })
        holdingAccounts = Dictionary(uniqueKeysWithValues: (options.holdings ?? []).map { ($0.id, $0.accountId) })
        holdingInstruments = Dictionary(uniqueKeysWithValues: (options.holdings ?? []).map { ($0.id, $0.instrumentId) })
        liabilities = Set(options.accounts.filter { $0.account.liability }.map { $0.account.id })
        creditCards = Set(options.accounts.filter { $0.account.accountType == "credit_card" }.map { $0.account.id })
    }
}

struct LedgerActivityPresentation {
    let activity: LedgerActivity
    let names: LedgerActivityNames
    let strings: AppLocalization

    struct ResultingRow {
        let label, value, exact: String
        let account, instrument: String?
    }

    private struct LiabilityChange {
        let effect: LedgerEffect
        let delta: Money
        let isCreditCard: Bool

        var direction: Int { MoneyText.direction(of: delta.amount) }
        var state: String {
            if direction < 0 { return "increased" }
            if direction > 0 { return "decreased" }
            return "unchanged"
        }
    }

    private var liabilityChange: LiabilityChange? {
        guard !activity.isReversal, activity.productContext == nil, activity.cardTransaction == nil else { return nil }
        let reconciliation = activity.reason == "reconciliation"
        guard ["cash_in", "cash_out", "money_added", "money_removed"].contains(activity.kind) ||
                  (reconciliation && activity.kind == "value_update"),
              let effect = activity.effects.first(where: {
                  $0.role == "amount" && $0.target == "account_value" && (!reconciliation || $0.classification == "remeasurement")
              }),
              let id = effect.accountId, names.liabilities.contains(id),
              let magnitude = effect.money, ["added", "removed"].contains(effect.direction) else { return nil }
        // The effect carries a magnitude and a direction in owed-amount terms.
        // The resulting endpoint separately carries the signed stored observation.
        let delta = magnitude.signedAccountValue(liability: effect.direction == "added")
        return LiabilityChange(effect: effect, delta: delta, isCreditCard: names.creditCards.contains(id))
    }

    private var isOverpaymentReturn: Bool {
        activity.kind == "debt_draw" && effect("debt")?.classification == "internal_transfer"
    }

    private var isCardPayment: Bool {
        activity.kind == "debt_payment" && names.creditCards.contains(effect("debt")?.accountId ?? "")
    }

    var title: String {
        if let product = activity.productContext,
           let action = activity.isReversal ? .productReversed : product.action {
            return action.title(strings)
        }
        if let card = activity.cardTransaction { return strings.ledgerLabel("reason", card.rawValue) }
        if isOverpaymentReturn { return strings.ledger("action.card_overpayment_return") }
        if isCardPayment { return strings.ledger("action.card_payment") }
        if activity.kind == "debt_draw", let id = effect("debt")?.accountId, names.creditCards.contains(id) {
            return strings.ledger("action.cash_advance")
        }
        if activity.kind == "position_transfer", activity.reason == "reconciliation",
           activity.effects.count == 1, let adjustment = activity.effects.first,
           adjustment.role == "quantity", adjustment.target == "holding_quantity", adjustment.quantity != nil {
            return InvestmentEntryOperation.adjust.label(strings)
        }
        return liabilityChange.map(liabilityTitle) ?? strings.ledgerLabel("kind", activity.kind)
    }

    var artwork: String {
        LedgerActivityArtwork.assetName(for: activity, liabilityChange: liabilityChange?.direction)
    }

    private var transfer: (source: LedgerEffect, destination: LedgerEffect)? {
        guard let from = effect("transfer_from"), let to = effect("transfer_to") else { return nil }
        return from.direction == "added" && to.direction == "removed" ? (to, from) : (from, to)
    }

    private var listEffect: LedgerEffect? {
        effect("principal") ?? activity.effects.first { $0.money != nil && $0.role != "fee" }
            ?? activity.effects.first
    }

    var listInformation: String {
        let position = activity.effects.first { $0.holdingId != nil || $0.instrumentId != nil }
        let instrumentID = activity.productContext?.instrumentId ?? activity.tradeDetail?.instrumentId
            ?? activity.dividendDetail?.instrumentId ?? position?.instrumentId
            ?? position?.holdingId.flatMap { names.holdingInstruments[$0] }
        let instrumentName = instrumentID.flatMap { names.instruments[$0] }
        let accounts: String
        if let transfer {
            let source = account(transfer.source)
            let destination = account(transfer.destination)
            accounts = source == destination && transfer.source.accountId != nil
                && transfer.source.accountId == transfer.destination.accountId ? source : "\(source) → \(destination)"
        } else if let cash = effect("principal"), let debt = effect("debt") {
            let source = cash.direction == "removed" ? cash : debt
            let destination = cash.direction == "removed" ? debt : cash
            accounts = "\(account(source)) → \(account(destination))"
        } else if let primary = listEffect {
            accounts = account(primary)
        } else {
            accounts = ""
        }
        let tradeQuantity = activity.tradeDetail?.quantity ?? (listEffect?.money != nil ? position?.quantity : nil)
        return [accounts, instrumentName ?? "", tradeQuantity.map { listQuantity($0) } ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var monetaryListValues: [LedgerDataCell] {
        if let transfer, let sent = transfer.source.money, let received = transfer.destination.money {
            if sent.currency == received.currency && sent.amount == received.amount {
                return [LedgerDataCell(money(sent), help: sent.exactDescription)]
            }
            let isExchange = activity.kind == "fx_conversion" || (activity.isReversal
                && transfer.source.accountId != nil && transfer.source.accountId == transfer.destination.accountId)
            return [signedListAmount(sent, decreasing: true, showsTone: isExchange),
                    signedListAmount(received, decreasing: false, showsTone: isExchange)]
        }
        let primary = listEffect
        if let amount = activity.tradeDetail?.gross ?? activity.dividendDetail?.amount ?? primary?.money {
            guard let primary, effect("debt") == nil, ["added", "removed"].contains(primary.direction) else {
                return [LedgerDataCell(money(amount), help: amount.exactDescription)]
            }
            return [signedListAmount(amount, decreasing: decreasesValue(primary))]
        }
        return []
    }

    var listValues: [LedgerDataCell] {
        let monetary = monetaryListValues
        if !monetary.isEmpty { return monetary }
        let primary = listEffect
        if let quantity = transfer?.source.quantity ?? transfer?.destination.quantity {
            return [LedgerDataCell(listQuantity(quantity), help: quantity)]
        }
        if let quantity = primary?.quantity {
            return [LedgerDataCell(listQuantity(quantity, direction: primary?.direction), help: quantity)]
        }
        if let cost = primary?.costUnitPrice {
            return [LedgerDataCell(strings.ledger("detail.unitCost") + " " + MoneyText.quantity(cost, strings: strings), help: cost)]
        }
        return []
    }

    var listFee: String? {
        guard listEffect?.role != "fee", let fee = activity.tradeDetail?.fee ?? effect("fee")?.money else { return nil }
        return strings.ledgerLabel("role", "fee") + " " + money(fee)
    }

    func accountChangeAmount(_ accountID: String) -> String? {
        let monetary = activity.effects.filter { $0.money != nil && $0.accountId == accountID }
        guard monetary.count == 1, let effect = monetary.first, let amount = effect.money else { return nil }
        guard ["added", "removed"].contains(effect.direction) else { return money(amount) }
        return signedListAmount(amount, decreasing: decreasesValue(effect)).value
    }

    private func decreasesValue(_ effect: LedgerEffect) -> Bool {
        let liability = effect.target == "account_value" && names.liabilities.contains(effect.accountId ?? "")
        return (effect.direction == "removed") != liability
    }

    private func signedListAmount(_ amount: Money, decreasing: Bool, showsTone: Bool = true) -> LedgerDataCell {
        let signed = amount.signedAccountValue(liability: decreasing)
        return LedgerDataCell(MoneyText.audit(signed, strings: strings, signed: true),
                              help: signed.exactDescription,
                              tone: showsTone ? MoneyText.changeTone(signed) : nil)
    }

    func effectTone(_ effect: LedgerEffect) -> ProductTone? {
        guard let amount = effect.money, ["added", "removed"].contains(effect.direction) else { return nil }
        return MoneyText.changeTone(amount.signedAccountValue(liability: decreasesValue(effect)))
    }

    private func listQuantity(_ quantity: String, direction: String? = nil) -> String {
        let sign: String
        if MoneyText.direction(of: quantity) == 0 {
            sign = ""
        } else {
            switch direction {
            case "added": sign = "+"
            case "removed": sign = "−"
            default: sign = ""
            }
        }
        return strings.ledger("role.quantity") + " " + sign + MoneyText.quantity(quantity, strings: strings)
    }

    func effectAmount(_ effect: LedgerEffect) -> (value: String, exact: String)? {
        guard let amount = effect.money else { return nil }
        let delta: Money
        if let adjustment = liabilityChange, adjustment.effect.id == effect.id {
            delta = adjustment.delta
        } else if let card = activity.cardTransaction, effect.target == "account_value",
                  ["amount", "debt"].contains(effect.role) {
            delta = amount.signedAccountValue(liability: card == .purchase)
        } else if let debt = self.effect("debt"), names.creditCards.contains(debt.accountId ?? ""),
                  ["debt", "principal", "fee"].contains(effect.role) {
            delta = amount.signedAccountValue(liability: decreasesValue(effect))
        } else {
            return (amount.display(strings), amount.exactDescription)
        }
        let prefix = MoneyText.direction(of: delta.amount) > 0 ? "+" : ""
        return (MoneyText.audit(delta, strings: strings, signed: true), prefix + delta.exactDescription)
    }

    func resultingBalance(_ endpoint: LedgerEndpoint) -> Money? {
        guard let balance = endpoint.amount, let currency = endpoint.currency else { return nil }
        let liability = endpoint.target == "account_value" && names.liabilities.contains(endpoint.accountId ?? "")
        return Money(amount: balance, currency: currency).signedAccountValue(liability: liability)
    }

    var resultingRows: [ResultingRow] {
        (activity.resulting ?? []).flatMap { endpoint -> [ResultingRow] in
            let holdingID = endpoint.holdingId
            let effect = holdingID.flatMap { id in activity.effects.first { $0.holdingId == id } }
            let accountID = endpoint.accountId ?? holdingID.flatMap { names.holdingAccounts[$0] } ?? effect?.accountId
            let account = accountID.flatMap { names.accountDetails[$0] }
            let instrumentID = holdingID.flatMap { names.holdingInstruments[$0] } ?? effect?.instrumentId
            let recordedName = endpoint.name.isEmpty ? nil : endpoint.name
            let accountName = account?.name ?? (holdingID == nil ? recordedName : nil)
            let instrumentName = instrumentID.flatMap { names.instruments[$0] } ?? (holdingID == nil ? nil : recordedName)

            if let balance = resultingBalance(endpoint) {
                let label: String
                if endpoint.target == "account_cash" {
                    label = strings.reconciliation("kind.cash")
                } else if names.creditCards.contains(accountID ?? "") {
                    label = strings.ledger(MoneyText.cardBalanceKey(balance.amount))
                } else if account?.liability == true {
                    label = strings.ledger("detail.debtBalance")
                } else if account?.trackingMode == "manual_value" {
                    label = strings.ledger("detail.accountValue")
                } else {
                    label = strings.reconciliation("kind.balance")
                }
                return [ResultingRow(label: label, value: MoneyText.audit(balance, strings: strings), exact: balance.amount,
                                     account: accountName, instrument: nil)]
            }

            let values = [("detail.holdingQuantity", endpoint.quantity), ("detail.unitCost", endpoint.costUnitPrice)]
            return values.compactMap { key, exact in
                guard let exact else { return nil }
                return ResultingRow(label: strings.ledger(key), value: MoneyText.quantity(exact, strings: strings), exact: exact,
                                    account: accountName, instrument: instrumentName)
            }
        }
    }

    private func liabilityTitle(_ adjustment: LiabilityChange) -> String {
        let subject = adjustment.isCreditCard ? "card" : "debt"
        return strings.ledger("reconciliation." + subject + "." + adjustment.state)
    }

    var sentence: String {
        if activity.isReversal {
            return reversalSentence
        }
        let core = productSentence ?? activitySentence
        let fee = activity.tradeDetail?.fee ?? effect("fee")?.money
        return fee.map { copy(activity.kind == "debt_payment" && !isCardPayment ? "withDebtFee" : "withFee", core, money($0)) } ?? core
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
        if let adjustment = liabilityChange {
            return copy("liabilityReconciliation", account(adjustment.effect), liabilityTitle(adjustment),
                        MoneyText.audit(adjustment.delta, strings: strings, signed: true))
        }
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
            if let endpoint, let value = resultingBalance(endpoint) {
                let label = endpoint.accountId.flatMap { names.accounts[$0] } ?? endpoint.name
                return copy("updatedValue", label, money(value))
            }
            if let amount, let direction = primary?.direction, ["added", "removed"].contains(direction) {
                return copy(direction == "removed" ? "valueRemoved" : "valueAdded",
                            account(primary), money(amount))
            }
        case "debt_draw", "debt_payment":
            return debtSentence
        default:
            break
        }
        let label = strings.ledgerLabel("kind", activity.kind)
        let facts = [primary.flatMap(accountName), amount.map(money)].compactMap { $0 }
        return ([label] + facts).joined(separator: " · ")
    }

    private var debtSentence: String {
        let debt = effect("debt")
        let cash = effect("principal")
        guard let principal = debt?.money ?? cash?.money else { return strings.ledgerLabel("kind", activity.kind) }
        if isOverpaymentReturn {
            return copy("returnedCardOverpayment", money(principal), account(debt), account(cash))
        }
        if activity.kind == "debt_draw" {
            return copy("drewDebt", money(principal), account(debt), account(cash))
        }
        if isCardPayment {
            let payment = copy("paidCard", money(principal), account(cash), account(debt))
            let posix = Locale(identifier: "en_US_POSIX")
            if let endpoint = activity.resulting?.first(where: { $0.accountId == debt?.accountId }),
               let after = resultingBalance(endpoint), MoneyText.direction(of: after.amount) >= 0,
               let balance = Decimal(string: after.amount, locale: posix),
               let paid = Decimal(string: principal.amount, locale: posix), paid > balance {
                return payment + " · " + strings.ledger("card.paidOff")
            }
            return payment
        }
        return copy("paidDebt", money(principal), account(cash), account(debt))
    }

    private var reversalSentence: String {
        let heading = copy(activity.productContext == nil ? "reversal" : "productReversed")
        let changes = activity.effects.compactMap(reversalChange)
        return ([heading] + changes).joined(separator: " · ")
    }

    private func reversalChange(_ effect: LedgerEffect) -> String? {
        let destination = account(effect)
        let added = effect.direction == "added"
        if let amount = effect.money {
            if effect.role == "fee" {
                return copy(added ? "reversalFeeReturned" : "reversalFeeRemoved", money(amount), destination)
            }
            if names.creditCards.contains(effect.accountId ?? "") {
                let delta = amount.signedAccountValue(liability: added)
                return copy("reversalCardBalance", destination, MoneyText.audit(delta, strings: strings, signed: true))
            }
            if effect.role == "debt" || names.liabilities.contains(effect.accountId ?? "") {
                return copy(added ? "reversalDebtIncreased" : "reversalDebtDecreased", destination, money(amount))
            }
            return copy(added ? "added" : "removed", money(amount), destination)
        }
        if let quantity = effect.quantity {
            return copy(added ? "addedQuantity" : "removedQuantity",
                        MoneyText.quantity(quantity, strings: strings), instrument(effect), destination)
        }
        return nil
    }

    private var productSentence: String? {
        guard let product = activity.productContext, let action = product.action, action != .productReversed else { return nil }
        let principal = effect("principal") ?? activity.effects.first(where: { $0.money != nil })
        let name = instrument(principal, id: product.instrumentId)
        if action == .productRecorded {
            return copy(action.rawValue, name, account(principal ?? activity.effects.first))
        }
        let value = activity.tradeDetail?.gross ?? principal?.money
        return copy(action.rawValue, name, account(principal), value.map(money) ?? strings.text(.unavailable))
    }

    private func effect(_ role: String) -> LedgerEffect? { activity.effects.first { $0.role == role } }

    private func accountName(_ effect: LedgerEffect) -> String? {
        let id = effect.accountId ?? effect.holdingId.flatMap { names.holdingAccounts[$0] }
        if let name = id.flatMap({ names.accounts[$0] }) { return name }
        return activity.resulting?.first { endpoint in
            !endpoint.name.isEmpty && endpoint.holdingId == nil && id != nil && endpoint.accountId == id
        }?.name
    }

    private func account(_ effect: LedgerEffect?) -> String {
        effect.flatMap(accountName) ?? copy("unknownAccount")
    }

    private func instrument(_ effect: LedgerEffect?, id: String? = nil) -> String {
        let id = id ?? effect?.instrumentId ?? effect?.holdingId.flatMap { names.holdingInstruments[$0] }
        return id.flatMap { names.instruments[$0] } ?? copy("unknownInstrument")
    }

    private func money(_ value: Money) -> String { MoneyText.audit(value, strings: strings) }

    private func copy(_ key: String, _ arguments: String...) -> String {
        let template = strings.catalog("catalog.ledger.sentence." + key)
        return arguments.isEmpty ? template : String(format: template, locale: strings.locale, arguments: arguments)
    }
}

struct LedgerActivityIcon: View {
    let artwork: String

    var body: some View {
        EntityIcon(artwork: .catalogArtwork(artwork), size: 28).accessibilityHidden(true)
    }
}
