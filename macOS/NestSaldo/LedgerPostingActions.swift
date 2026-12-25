import SwiftUI

enum LedgerEntryIntent {
    case record
    case fix(original: LedgerActivity, draft: LedgerChangeRequest)
    case repeatEntry(original: LedgerActivity, draft: LedgerChangeRequest)

    var operation: String {
        switch self {
        case .record: "record"
        case .fix: "fix"
        case .repeatEntry: "repeat"
        }
    }

    var original: LedgerActivity? {
        switch self {
        case .record: nil
        case .fix(let original, _), .repeatEntry(let original, _): original
        }
    }

    var draft: LedgerChangeRequest? {
        switch self {
        case .record: nil
        case .fix(_, let draft), .repeatEntry(_, let draft): draft
        }
    }

    var isFix: Bool { operation == "fix" }
    var isRepeat: Bool { operation == "repeat" }
}

enum LedgerPostingAction: Hashable, Identifiable {
    case ledger(LedgerEntryEditor.Kind)
    case investment(InvestmentEntryOperation)

    var id: Self { self }

    var accessibilityKey: String {
        switch self {
        case .ledger(let kind): kind.rawValue
        case .investment(let operation): operation.rawValue
        }
    }

    enum Group { case everyday, card, investments, adjustments }

    var group: Group {
        switch self {
        case .ledger(.moneyIn), .ledger(.moneyOut), .ledger(.transfer), .ledger(.payment): .everyday
        case .ledger(.cardPurchase), .ledger(.cardRefund): .card
        case .investment: .investments
        case .ledger: .adjustments
        }
    }

    static func cardPaymentOnly(in options: LedgerFormContext, accountID: String?) -> Bool {
        let context = options.accounts.first { $0.id == accountID }?.account
        let payment = LedgerEntryEditor.Kind.payment
        let debts = options.accounts.map(\.account).filter { debt in
            guard payment.accepts(debt, at: .primary), !debt.archived else { return false }
            if let context, !context.liability { return !context.archived && payment.matches(debt, context) }
            return (accountID == nil || accountID == debt.id) && payment.isAvailable(for: debt, in: options)
        }
        return !debts.isEmpty && debts.allSatisfy { $0.accountType == "credit_card" }
    }

    func label(_ strings: AppLocalization, cardPaymentOnly: Bool = false) -> String {
        switch self {
        case .ledger(.moneyIn): strings.ledger("action.recordIncome")
        case .ledger(.moneyOut): strings.ledger("action.recordExpense")
        case .ledger(.payment): strings.ledger(cardPaymentOnly ? "action.card_payment" : "action.repay")
        case .ledger(let kind): kind.label(strings)
        case .investment(let operation): operation.label(strings)
        }
    }

    @MainActor
    static func available(in options: LedgerFormContext, accountID: String?, instrumentID: String? = nil) -> [Self] {
        let accounts = options.accounts.map(\.account).filter { accountID == nil || $0.id == accountID }
        let ledger = instrumentID == nil ? LedgerEntryEditor.Kind.allCases.filter { kind in
            accounts.contains { kind.isAvailable(for: $0, in: options) }
        } : []
        let investments = Set(accounts.flatMap {
            InvestmentEntryEditor.accountActions($0, options: options, instrumentID: instrumentID)
        })
        return ledger.map(Self.ledger) + InvestmentEntryOperation.allCases.filter(investments.contains).map(Self.investment)
    }
}

struct LedgerPostingMenu: View {
    let actions: [LedgerPostingAction]
    let strings: AppLocalization
    let identifierPrefix: String
    let cardPaymentOnly: Bool
    let select: (LedgerPostingAction) -> Void

    var body: some View {
        let hasTopLevel = actions.contains { $0.group == .everyday || $0.group == .card }
        let hasInvestmentSubmenu = !actions.allSatisfy { $0.group == .investments } && actions.contains { $0.group == .investments }
        let hasAdjustmentsSubmenu = actions.contains { $0.group == .adjustments }
        buttons(.everyday)
        buttons(.card)
        if hasTopLevel && (hasInvestmentSubmenu || hasAdjustmentsSubmenu) {
            Divider()
        }
        if actions.allSatisfy({ $0.group == .investments }) {
            buttons(.investments)
        } else if hasInvestmentSubmenu {
            Menu(strings.ledger("menu.investments")) { buttons(.investments) }
                .accessibilityIdentifier(identifierPrefix + "investments")
        }
        if hasAdjustmentsSubmenu {
            Menu(strings.ledger("menu.adjustments")) { buttons(.adjustments) }
                .accessibilityIdentifier(identifierPrefix + "adjustments")
        }
    }

    private func buttons(_ group: LedgerPostingAction.Group) -> some View {
        ForEach(actions.filter { $0.group == group }) { action in
            Button(action.label(strings, cardPaymentOnly: cardPaymentOnly)) { select(action) }
                .accessibilityIdentifier(identifierPrefix + action.accessibilityKey)
        }
    }
}

struct LedgerPostingRequest: Identifiable {
    let id = UUID()
    let accountID: String?
    var instrumentID: String? = nil
    let action: LedgerPostingAction
}

struct LedgerPostingEditor: View {
    let paths: LedgerPaths
    let options: LedgerFormContext
    let request: LedgerPostingRequest
    let strings: AppLocalization
    let didSave: (String) -> Void

    var body: some View {
        switch request.action {
        case .ledger(let kind):
            LedgerEntryEditor(paths: paths, options: options, accountID: request.accountID,
                              accountAction: kind, strings: strings, didSave: didSave)
        case .investment(let operation):
            InvestmentEntryEditor(paths: paths, options: options, accountID: request.accountID,
                                  instrumentID: request.instrumentID, accountAction: operation,
                                  strings: strings, didSave: didSave)
        }
    }
}

