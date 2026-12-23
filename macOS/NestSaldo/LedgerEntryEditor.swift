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

struct LedgerEntryEditor: View {
    let paths: LedgerPaths
    let options: LedgerFormContext
    let accountID: String?
    let intent: LedgerEntryIntent
    let strings: AppLocalization
    let accountAction: Kind?
    let didSave: (String) -> Void
    let reconciliation: ReconciliationAdjustment.Link?
    private let clock: () -> Date

    enum TransferDirection: String, CaseIterable {
        case outgoing, incoming
    }

    enum Endpoint: Equatable {
        case primary, peer
    }

    enum Kind: String, CaseIterable, Identifiable {
        case moneyIn = "money_added"
        case moneyOut = "money_removed"
        case cardPurchase = "card_purchase"
        case cardRefund = "card_refund"
        case liabilityIncrease = "liability_increase"
        case liabilityDecrease = "liability_decrease"
        case transfer = "cash_transfer"
        case conversion = "fx_conversion"
        case value = "value_update"
        case debtBalance = "debt_balance"
        case cashBalance = "cash_balance"
        case draw = "debt_draw"
        case cashAdvance = "cash_advance"
        case overpaymentReturn = "card_overpayment_return"
        case payment = "debt_payment"

        var id: Self { self }

        var command: String {
            switch self {
            case .cardPurchase, .liabilityIncrease: Kind.moneyIn.rawValue
            case .cardRefund, .liabilityDecrease: Kind.moneyOut.rawValue
            case .cashAdvance: Kind.draw.rawValue
            case .debtBalance: Kind.value.rawValue
            default: rawValue
            }
        }

        var isDebt: Bool { self == .draw || self == .cashAdvance || self == .payment || self == .overpaymentReturn }
        var hasPeer: Bool { self == .transfer || isDebt }
        var hasTwoCurrencies: Bool { self == .transfer || self == .conversion }
        var hasFee: Bool { hasTwoCurrencies || self == .payment || self == .overpaymentReturn }
        var hasReason: Bool { command == Kind.moneyIn.rawValue || command == Kind.moneyOut.rawValue || command == Kind.value.rawValue }
        var cardReason: String? { self == .cardPurchase || self == .cardRefund ? rawValue : nil }
        var adjustsDebtOnly: Bool { self == .liabilityIncrease || self == .liabilityDecrease || self == .debtBalance }

        func selectedReason(_ current: String, choices: [String], newEntry: Bool) -> String {
            if choices.contains(current) { return current }
            if newEntry, self == .moneyIn, choices.contains("income") { return "income" }
            if newEntry, self == .moneyOut, choices.contains("expense") { return "expense" }
            if command == Kind.value.rawValue, choices.contains("reconciliation") { return "reconciliation" }
            return choices.contains("other") ? "other" : choices.first ?? ""
        }

        func reportHintKey(reason: String, account: LedgerAccount, options: LedgerFormContext) -> String? {
            let eligible: [String]?
            switch self {
            case .moneyIn: eligible = options.recordedIncomeReasons
            case .moneyOut: eligible = options.recordedSpendingReasons
            default: return nil
            }
            guard let eligible else { return nil }
            guard account.includeInNetWorth else { return "entry.reportExcludedAccount" }
            guard eligible.contains(reason) else { return "entry.reportOutsideCashFlow" }
            return self == .moneyIn ? "entry.reportIncome" : "entry.reportSpending"
        }

        var artworkKind: String {
            switch self {
            case .cardPurchase, .liabilityIncrease, .draw, .cashAdvance, .overpaymentReturn: "debt_draw"
            case .cardRefund, .liabilityDecrease, .payment: "debt_payment"
            case .debtBalance: "value_update"
            default: rawValue
            }
        }

        func label(_ strings: AppLocalization) -> String {
            if let cardReason { return strings.ledger("reason." + cardReason) }
            switch self {
            case .liabilityIncrease, .liabilityDecrease, .cashAdvance, .debtBalance, .overpaymentReturn:
                return strings.ledger("action." + rawValue)
            default:
                return strings.ledger("kind." + rawValue)
            }
        }

        func endpoint(for account: LedgerAccount, direction: TransferDirection = .outgoing) -> Endpoint {
            if (self == .transfer && direction == .incoming) || (isDebt && !account.liability) { return .peer }
            return .primary
        }

        func accepts(_ account: LedgerAccount, at endpoint: Endpoint) -> Bool {
            let debt = account.liability && account.trackingMode == "balance"
            let card = debt && account.accountType == "credit_card"
            if endpoint == .peer {
                return self == .transfer ? !account.liability :
                    isDebt && !account.liability && (account.trackingMode == "balance" || account.holdings)
            }

            switch self {
            case .moneyIn, .moneyOut, .transfer: return !account.liability
            case .cardPurchase, .cardRefund, .cashAdvance, .overpaymentReturn: return card
            case .liabilityIncrease, .liabilityDecrease, .draw: return debt && !card
            case .conversion, .cashBalance: return !account.liability && account.holdings
            case .value: return !account.liability && !account.holdings
            case .debtBalance, .payment: return debt
            }
        }

        func matches(_ primary: LedgerAccount, _ peer: LedgerAccount) -> Bool {
            accepts(primary, at: .primary) && accepts(peer, at: .peer) &&
                primary.id != peer.id && (!isDebt || primary.defaultCurrency == peer.defaultCurrency)
        }

        func isAvailable(for account: LedgerAccount, in options: LedgerFormContext) -> Bool {
            let endpoint = endpoint(for: account)
            guard !account.archived, options.commandKinds.contains(command), accepts(account, at: endpoint) else { return false }
            return !hasPeer || options.accounts.contains {
                let peer = $0.account
                guard !peer.archived else { return false }
                return endpoint == .primary ? matches(account, peer) : matches(peer, account)
            }
        }

        static func from(command: String, reason: String?, account: LedgerAccount?) -> Self? {
            if reason == "card_purchase" { return .cardPurchase }
            if reason == "card_refund" { return .cardRefund }
            guard let kind = Self(rawValue: command) else { return nil }
            guard account?.liability == true else { return kind }
            switch kind {
            case .moneyIn: return .liabilityIncrease
            case .moneyOut: return .liabilityDecrease
            case .value: return .debtBalance
            case .draw: return account?.accountType == "credit_card" ? .cashAdvance : kind
            default: return kind
            }
        }
    }

    private enum Field: Hashable {
        case kind, direction, account, peer, currency, peerCurrency, amount, received, fee, reason, date, time, note
    }


    private struct Issue: Equatable {
        let field: Field?
        let message: String
    }

    private struct Draft: Equatable {
        var kind: Kind
        var transferDirection: TransferDirection = .outgoing
        var accountID, peerID, currency, peerCurrency: String?
        var amount = ""
        var received = ""
        var fee = ""
        var reason = ""
        var note = ""
        var date: Date
        var time: LedgerLocalTime
        var exactTime: String?
    }

    private static let rules = DecimalDraftRules(allowsNegative: false, integerDigits: 12, fractionDigits: 4)
    private static let signedRules = DecimalDraftRules(allowsNegative: true, integerDigits: 12, fractionDigits: 4)

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Field?
    @FocusState private var amountFocused: Bool
    @FocusState private var receivedFocused: Bool
    @FocusState private var feeFocused: Bool
    @FocusState private var confirmFocused: Bool
    @AccessibilityFocusState private var issueFocused: Bool
    @State private var lifecycle = LedgerPlanLifecycle<LedgerPlan>()
    private var plan: LedgerPlan? { lifecycle.plan }
    private var work: LedgerPlanLifecycle<LedgerPlan>.Work? { lifecycle.work }
    private var confirmationUncertain: Bool { lifecycle.confirmationUncertain }

    @State private var draft: Draft
    @State private var issue: Issue?

    init(paths: LedgerPaths, options: LedgerFormContext, accountID: String? = nil, suggestedKind: String? = nil,
         intent: LedgerEntryIntent = .record, accountAction: Kind? = nil, strings: AppLocalization,
         reconciliation: ReconciliationAdjustment.Link? = nil,
         clock: @escaping () -> Date = Date.init, didSave: @escaping (String) -> Void) {
        self.paths = paths
        self.options = options
        self.accountID = accountID
        self.intent = intent
        let draftAccountID = intent.draft?.accountId ?? intent.draft?.debtAccountId
        let sourceAccount = options.accounts.first { $0.id == draftAccountID }?.account
        let sourceKind = intent.draft.flatMap { Kind.from(command: $0.kind, reason: $0.reason, account: sourceAccount) }
        let context = options.accounts.first { $0.id == accountID }?.account
        let explicitKind = accountAction.flatMap { Kind.from(command: $0.rawValue, reason: nil, account: context) }
        let locksSourceKind = intent.isRepeat || sourceKind?.cardReason != nil || sourceKind == .overpaymentReturn
        self.accountAction = explicitKind ?? (locksSourceKind ? sourceKind : nil)
        self.strings = strings
        self.didSave = didSave
        self.reconciliation = reconciliation
        self.clock = clock

        let suggested = suggestedKind.flatMap { Kind.from(command: $0, reason: nil, account: context) }
        let kind = explicitKind ?? sourceKind ?? suggested ?? .moneyIn
        let now = clock()
        let original = intent.isFix ? Self.instant(intent.original?.effectiveAt) : nil
        let selection = original ?? now
        let time = options.calendar?.localTime(at: selection) ?? .midnight
        var initial = Draft(kind: kind, date: selection, time: time,
                            exactTime: intent.isFix ? intent.original?.effectiveAt : Self.iso(now))
        if let command = intent.draft {
            Self.load(command, into: &initial, strings: strings)
        } else if let context {
            switch kind.endpoint(for: context) {
            case .primary: initial.accountID = context.id
            case .peer: initial.peerID = context.id
            }
        }
        _draft = State(initialValue: initial)
    }

    private var title: String {
        switch intent {
        case .record: strings.ledger("entry.record")
        case .fix: strings.ledger("entry.fix")
        case .repeatEntry: strings.ledger("entry.repeat")
        }
    }

    private var context: LedgerAccount? { account(id: accountID)?.account }
    private var currency: String {
        effectiveCurrency(draft.currency, account: account(id: draft.accountID)?.account)
    }
    private var otherCurrency: String {
        if draft.kind == .conversion {
            return draft.peerCurrency ?? options.currencies.first { $0 != currency } ?? currency
        }
        return effectiveCurrency(draft.peerCurrency, account: account(id: draft.peerID)?.account)
    }
    private var isCreditCard: Bool {
        if let selected = account(id: draft.accountID)?.account { return selected.accountType == "credit_card" }
        return draft.kind == .payment && LedgerPostingAction.cardPaymentOnly(in: options, accountID: lockedID)
    }
    private var allowsSignedAmount: Bool { draft.kind == .debtBalance && isCreditCard }
    private var feeKey: String { draft.kind == .payment && !isCreditCard ? "entry.interestFee" : "entry.fee" }

    private var hasReceived: Bool {
        draft.kind == .conversion || (draft.kind == .transfer && currency != otherCurrency)
    }

    private var fxQuoteRequest: EntryQuoteRequest? {
        guard hasReceived, currency != otherCurrency, draft.accountID != nil,
              draft.kind == .conversion || draft.peerID != nil else { return nil }
        let calendar = options.calendar
        return EntryQuoteRequest(kind: .fx, currencyA: currency, currencyB: otherCurrency, effectiveAt: draft.exactTime,
                                 effectiveLocalDate: draft.exactTime == nil ? calendar?.label(draft.date) : nil,
                                 effectiveLocalTime: draft.exactTime == nil ? draft.time.wireValue : nil)
    }

    var allowedKinds: [Kind] {
        if let accountAction { return options.commandKinds.contains(accountAction.command) ? [accountAction] : [] }
        if intent.isRepeat { return [] }
        return Kind.allCases.filter { kind in
            guard options.commandKinds.contains(kind.command) else { return false }
            if intent.isFix { return kind != .cashBalance && kind.cardReason == nil }
            if let context { return kind.isAvailable(for: context, in: options) }
            return options.accounts.contains { kind.isAvailable(for: $0.account, in: options) }
        }
    }

    private var lockedID: String? {
        if let accountID, !intent.isFix { return accountID }
        return intent.isFix && draft.kind.cardReason != nil ? intent.draft?.accountId : nil
    }

    private var lockedEndpoint: Endpoint? {
        account(id: lockedID).map { draft.kind.endpoint(for: $0.account, direction: draft.transferDirection) }
    }

    private var visibleAccounts: [LedgerAccountRecord] {
        let originalIDs = if intent.isFix, let source = intent.draft, draft.kind.cardReason == nil {
            Set([source.accountId, source.fromAccountId, source.toAccountId, source.debtAccountId, source.cashAccountId].compactMap { $0 })
        } else {
            Set<String>()
        }
        return options.accounts.filter { !$0.account.archived || originalIDs.contains($0.account.id) }
    }

    private var primaryAccounts: [LedgerAccountRecord] {
        let peer = lockedEndpoint == .peer ? account(id: lockedID)?.account : nil
        return visibleAccounts.filter { record in
            let primary = record.account
            guard draft.kind.accepts(primary, at: .primary), lockedEndpoint != .primary || primary.id == lockedID else { return false }
            if let peer { return draft.kind.matches(primary, peer) }
            return !draft.kind.hasPeer || visibleAccounts.contains { draft.kind.matches(primary, $0.account) }
        }
    }

    private var peerAccounts: [LedgerAccountRecord] {
        let primary = account(id: draft.accountID)?.account
        return visibleAccounts.filter { record in
            let peer = record.account
            guard draft.kind.accepts(peer, at: .peer), lockedEndpoint != .peer || peer.id == lockedID else { return false }
            return primary.map { draft.kind.matches($0, peer) } ?? true
        }
    }

    private var reasons: [String] {
        if let cardReason = draft.kind.cardReason { return [cardReason] }
        let candidates: [String] = switch draft.kind {
        case .moneyIn: options.moneyInReasons
        case .moneyOut: options.moneyOutReasons
        case .liabilityIncrease: options.liabilityIncreaseReasons ?? []
        case .liabilityDecrease: options.liabilityDecreaseReasons ?? []
        case .debtBalance: options.valueUpdateReasons.filter { $0 == "reconciliation" }
        case .value: options.valueUpdateReasons
        default: []
        }
        return candidates.filter {
            $0 != "card_purchase" && $0 != "card_refund" && (!intent.isRepeat || $0 != "reconciliation")
        }
    }
    private var selectedReason: String {
        draft.kind.selectedReason(draft.reason, choices: reasons, newEntry: intent.original == nil && reconciliation == nil)
    }

    var body: some View {
        EditorSheet(title: plan == nil ? title : strings.reviewAction(.title),
                    issueField: issue?.field, busy: work != nil, dismissLocked: work != nil || confirmationUncertain,
                    preferredWidth: 500, scrollHeight: 440) {
            if let plan { review(plan.preview) } else { form }
        } banner: {
            issueLabel(for: nil)
        } footer: {
            footer
        }
        .onChange(of: draft) { _, _ in
            if work == nil { issue = nil }
        }
        .onChange(of: work) { _, value in
            guard value == nil else { return }
            if plan != nil && issue == nil { confirmFocused = true }
            if let issue { focusIssue(issue.field) }
        }
        .onAppear(perform: normalizeDraft)
        .onDisappear {
            if let plan, work == nil, !confirmationUncertain { discard(plan) }
        }
    }

    private var form: some View {
        ResponsiveFormRows {
            VStack(alignment: .leading, spacing: 12) {
                if allowedKinds.isEmpty {
                    PanelEmptyState(title: strings.ledger("entry.noEligibleAccounts"), symbol: "tray")
                } else {
                    SectionPanel(style: .inset) {
                        VStack(alignment: .leading, spacing: 10) {
                            kindField
                            accountFields
                            debtAdjustmentHint
                        }
                    }
                    SectionPanel(style: .inset) {
                        VStack(alignment: .leading, spacing: 10) {
                            amountFields
                            if draft.kind.hasReason {
                                if reconciliation != nil || draft.kind.cardReason != nil {
                                    let reason = reconciliation != nil ? "reconciliation" : selectedReason
                                    fact("entry.reason", strings.ledger("reason." + reason), identifier: "ledger-entry-reason")
                                } else {
                                    reasonField
                                }
                            }
                        }
                    }
                    SectionPanel(style: .inset) {
                        VStack(alignment: .leading, spacing: 10) {
                            if draft.kind != .cashBalance { dateFields }
                            row(.note) {
                                LabeledContent(strings.ledger("entry.note")) {
                                    TextField(strings.ledger("entry.note"), text: $draft.note, axis: .vertical)
                                        .labelsHidden()
                                        .lineLimit(1...3)
                                        .focused($focused, equals: .note)
                                        .accessibilityLabel(strings.ledger("entry.note"))
                                        .accessibilityIdentifier("ledger-entry-note")
                                }
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 3)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var kindField: some View {
        row(.kind) {
            if allowedKinds.count > 1 {
                FormPickerRow(title: strings.ledger("entry.kind"),
                              selection: Binding(get: { draft.kind }, set: changeKind),
                              options: allowedKinds, accessibilityID: "ledger-entry-kind",
                              optionImage: { DirectoryIcons.activityKindMenuImage($0.artworkKind, appearance: $1) },
                              optionTitle: kindLabel)
                    .focused($focused, equals: .kind)
            } else {
                LabeledContent(strings.ledger("entry.kind"), value: kindLabel(draft.kind))
                    .accessibilityIdentifier("ledger-entry-kind")
            }
        }
    }

    @ViewBuilder private var debtAdjustmentHint: some View {
        if draft.kind.adjustsDebtOnly {
            Text(strings.ledger("entry.debtAdjustmentOnly"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ledger-entry-debt-adjustment-hint")
        }
    }

    private var accountFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            if draft.kind == .transfer && lockedID != nil {
                row(.direction) {
                    FormPickerRow(title: strings.ledger("entry.transferDirection"),
                                  selection: Binding(get: { draft.transferDirection }, set: changeTransferDirection),
                                  options: TransferDirection.allCases, accessibilityID: "ledger-entry-transfer-direction") {
                        strings.ledger("entry.transfer." + $0.rawValue)
                    }
                    .focused($focused, equals: .direction)
                }
            }
            let key = draft.kind == .overpaymentReturn ? "entry.fromAccount"
                : draft.kind.isDebt ? "entry.debtAccount" : draft.kind == .transfer ? "entry.fromAccount" : "entry.account"
            accountPicker(key, choices: primaryAccounts, selection: Binding(
                get: { draft.accountID },
                set: { id in
                    updateCurrencies {
                        draft.accountID = id
                        draft.currency = nil
                        if !peerAccounts.contains(where: { $0.account.id == draft.peerID }) { draft.peerID = nil }
                    }
                }
            ), field: .account, identifier: "ledger-entry-account")
            if draft.kind.hasPeer {
                let peerKey = draft.kind.isDebt && draft.kind != .overpaymentReturn ? "entry.cashAccount" : "entry.toAccount"
                accountPicker(peerKey, choices: peerAccounts,
                              selection: Binding(get: { draft.peerID }, set: { id in
                                  updateCurrencies {
                                      draft.peerID = id
                                      draft.peerCurrency = nil
                                  }
                              }), field: .peer, identifier: "ledger-entry-peer")
            }
            if primaryAccounts.isEmpty || (draft.kind.hasPeer && peerAccounts.isEmpty) {
                Text(strings.ledger("entry.noEligibleAccounts")).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var amountFields: some View {
        let kind = draft.kind
        let primaryAccount = account(id: draft.accountID)?.account
        return VStack(alignment: .leading, spacing: 10) {
            if kind == .conversion || primaryAccount?.holdings == true {
                currencyPicker(kind == .conversion ? "entry.currencySold" : kind == .transfer ? "entry.currencySent" : "entry.currency",
                               selection: Binding(get: { currency }, set: { code in
                                   updateCurrencies {
                                       draft.currency = code
                                       if kind == .conversion && draft.peerCurrency == currency { draft.peerCurrency = nil }
                                   }
                               }),
                               available: options.currencies, field: .currency, identifier: "ledger-entry-currency")
            }
            amountField(primaryAmountKey, value: $draft.amount, currency: currency,
                        focus: $amountFocused, field: .amount, identifier: "ledger-entry-amount")

            if kind == .conversion || (kind == .transfer && account(id: draft.peerID)?.account.holdings == true) {
                let available = kind == .conversion ? options.currencies.filter { $0 != currency } : options.currencies
                currencyPicker(kind == .conversion ? "entry.currencyBought" : "entry.currencyReceived",
                               selection: Binding(get: { otherCurrency }, set: { code in
                                   updateCurrencies { draft.peerCurrency = code }
                               }),
                               available: available, field: .peerCurrency, identifier: "ledger-entry-peer-currency")
            }
            if hasReceived {
                amountField(kind == .conversion ? "entry.bought" : "entry.received", value: $draft.received, currency: otherCurrency,
                            focus: $receivedFocused, field: .received, identifier: "ledger-entry-received")
            }
            if let request = fxQuoteRequest {
                QuoteAmountAssistant(paths: paths, request: request, amountA: $draft.amount,
                                     amountB: $draft.received, strings: strings)
            }
            if kind.hasFee {
                amountField(feeKey, value: $draft.fee, currency: currency,
                            focus: $feeFocused, field: .fee, identifier: "ledger-entry-fee")
            }
        }
    }

    private var primaryAmountKey: String {
        switch draft.kind {
        case .transfer: "entry.sent"
        case .conversion: "entry.sold"
        case .draw, .cashAdvance, .overpaymentReturn: "entry.principal"
        case .payment: isCreditCard ? "entry.cardPaymentAmount" : "entry.principal"
        case .debtBalance: isCreditCard ? "entry.cardDebtBasis" : "entry.owed"
        case .value: "entry.newValue"
        case .cashBalance: "entry.targetCashBalance"
        case .moneyIn, .moneyOut, .cardPurchase, .cardRefund, .liabilityIncrease, .liabilityDecrease: "entry.amount"
        }
    }

    private var reasonField: some View {
        VStack(alignment: .leading, spacing: 4) {
            row(.reason) {
                FormPickerRow(title: strings.ledger("entry.reason"),
                              selection: Binding(get: { selectedReason }, set: { draft.reason = $0 }),
                              options: reasons, accessibilityID: "ledger-entry-reason") {
                    strings.ledger("reason." + $0)
                }
                .focused($focused, equals: .reason)
            }
            if reconciliation == nil, let account = account(id: draft.accountID)?.account,
               let key = draft.kind.reportHintKey(reason: selectedReason, account: account, options: options),
               key == "entry.reportOutsideCashFlow" || key == "entry.reportExcludedAccount" {
                Text(strings.ledger(key))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("ledger-entry-reason-cash-flow")
            }
        }
    }

    @ViewBuilder private var dateFields: some View {
        if let calendar = options.calendar {
            let today = calendar.calendar.startOfDay(for: clock())
            if intent.isFix, let original = intent.original {
                LabeledContent(strings.ledger("entry.date"), value: timestamp(original.effectiveAt, calendar: calendar))
                    .accessibilityIdentifier("ledger-entry-date")
            } else if let start = calendar.day(options.historyStartDate), start <= today {
                VStack(alignment: .leading, spacing: 9) {
                    row(.date) {
                        LedgerDateField(title: strings.ledger("entry.date"), date: Binding(
                            get: { calendar.calendar.startOfDay(for: draft.date) },
                            set: { day in
                                guard !calendar.calendar.isDate(day, inSameDayAs: draft.date) else { return }
                                draft.date = day
                                draft.exactTime = nil
                            }
                        ), bounds: start...today, dates: calendar, strings: strings, clock: clock,
                           accessibilityID: "ledger-entry-date")
                        .focused($focused, equals: .date)
                    }
                    row(.time) {
                        LedgerLocalTimeField(title: strings.ledger("entry.time"), time: Binding(
                            get: { draft.time },
                            set: { time in
                                guard time != draft.time else { return }
                                draft.time = time
                                draft.exactTime = nil
                            }
                        ), precision: .second, strings: strings, accessibilityID: "ledger-entry-time")
                        .focused($focused, equals: .time)
                    }
                    LabeledContent("") {
                        Button(strings.ledger("entry.clearDateTime")) { useNow() }
                            .buttonStyle(.link)
                            .accessibilityIdentifier("ledger-entry-now")
                    }
                }
                .environment(\.calendar, calendar.calendar)
                .environment(\.timeZone, calendar.calendar.timeZone)
            }
        }
    }

    private func accountPicker(_ key: String, choices: [LedgerAccountRecord], selection: Binding<String?>,
                               field: Field, identifier: String) -> some View {
        let label = strings.ledger(key)
        return row(field) {
            if (field == .account && lockedEndpoint == .primary) || (field == .peer && lockedEndpoint == .peer) {
                LabeledContent(label, value: options.disambiguatedAccount(lockedID, fallback: strings.text(.notAvailableMark)))
                    .accessibilityIdentifier(identifier)
            } else {
                LabeledContent(label) {
                    EntitySearchPicker.account(title: label, accounts: choices, selection: selection, strings: strings,
                                               accessibilityID: identifier, includeCurrency: true)
                        .focused($focused, equals: field)
                        .disabled(choices.isEmpty)
                }
            }
        }
    }

    private func currencyPicker(_ key: String, selection: Binding<String?>, available: [String],
                                field: Field, identifier: String) -> some View {
        let label = strings.ledger(key)
        return row(field) {
            LabeledContent(label) {
                EntitySearchPicker.currency(title: label, codes: available, selection: selection,
                                            strings: strings, accessibilityID: identifier)
                    .focused($focused, equals: field)
            }
        }
    }

    private func amountField(_ key: String, value: Binding<String>, currency: String, focus: FocusState<Bool>.Binding,
                             field: Field, identifier: String) -> some View {
        row(field) {
            ExactAmountField(title: strings.ledger(key), draft: value, currency: currency,
                             rules: field == .amount && allowsSignedAmount ? Self.signedRules : Self.rules, displayFractionDigits: currency == "JPY" || currency == "KRW" ? 0 : 2,
                             showError: false, focus: focus, strings: strings, accessibilityID: identifier)
        }
    }

    private func row<Content: View>(_ field: Field, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            content()
            issueLabel(for: field)
        }
        .id(field)
    }

    @ViewBuilder private func issueLabel(for field: Field?) -> some View {
        if let issue, issue.field == field {
            FormIssueBanner(message: issue.message, id: "ledger-entry-error", focus: $issueFocused)
        }
    }

    private var footer: some View {
        ReviewFooter(strings: strings, id: "ledger-entry", reviewing: plan != nil, busy: work != nil,
                     uncertain: confirmationUncertain, canPreview: !allowedKinds.isEmpty, confirmationFocus: $confirmFocused,
                     cancel: cancel, edit: back, preview: preview, confirm: confirm)
    }

    private func review(_ preview: LedgerPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionPanel(style: .inset) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        EntityIcon(artwork: DirectoryIcons.activityKindArtwork(draft.kind.artworkKind), size: 28)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(kindLabel(draft.kind)).font(.headline)
                            if let calendar = options.calendar {
                                Text(timestamp(preview.activity.effectiveAt, calendar: calendar))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("ledger-entry-review-time")
                            }
                        }
                    }
                    reviewFacts(preview)
                }
            }
            ForEach(Array((preview.review ?? []).enumerated()), id: \.offset) { _, endpoint in
                SectionPanel(style: .inset) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(endpoint.instrument ?? reviewAccountName(endpoint)).font(.subheadline.weight(.semibold))
                        fact("entry.before", exact(endpoint.before, currency: endpoint.currency))
                        fact("entry.delta", exact(endpoint.delta, currency: endpoint.currency),
                             tone: MoneyText.changeTone(for: endpoint.delta))
                        if let account = account(id: endpoint.accountId)?.account, account.accountType == "credit_card",
                           endpoint.target == "account_value" {
                            if draft.kind == .payment && MoneyText.direction(of: endpoint.before) < 0 &&
                                MoneyText.direction(of: endpoint.after) >= 0 {
                                Text(strings.ledger("card.paidOff")).font(.callout.weight(.medium))
                                    .accessibilityIdentifier("ledger-entry-card-paid-off")
                            }
                            fact(MoneyText.cardBalanceKey(endpoint.after), exact(endpoint.after, currency: endpoint.currency),
                                 identifier: "ledger-entry-card-balance")
                        } else {
                            fact("entry.after", exact(endpoint.after, currency: endpoint.currency))
                        }
                    }
                }
            }
            if let note = preview.activity.note, !note.isEmpty {
                SectionPanel(style: .inset) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(strings.ledger("entry.note")).font(.caption).foregroundStyle(.secondary)
                        Text(note).textSelection(.enabled)
                    }
                }
            }
        }
        .padding(.vertical, 3)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("ledger-entry-review")
    }

    private func reviewAccountName(_ endpoint: LedgerReview) -> String {
        options.disambiguatedAccount(endpoint.accountId, fallback: endpoint.accountName)
    }

    @ViewBuilder private func reviewFacts(_ preview: LedgerPreview) -> some View {
        let conversion = draft.kind == .conversion
        if let sent = preview.effects.first(where: { $0.role == "transfer_from" })?.money,
           let received = preview.effects.first(where: { $0.role == "transfer_to" })?.money {
            fact(conversion ? "entry.sold" : "entry.sent", exact(sent.amount, currency: sent.currency),
                 identifier: "ledger-entry-review-sent")
            if let fee = preview.effects.first(where: { $0.role == "fee" })?.money {
                fact("entry.reviewFee", exact(fee.amount, currency: fee.currency), identifier: "ledger-entry-review-fee")
                if !intent.isFix, let debit = preview.review?.first(where: {
                    $0.currency == sent.currency && MoneyText.direction(of: $0.delta) < 0
                })?.delta {
                    fact("entry.sentTotal", exact(String(debit.dropFirst()), currency: sent.currency))
                }
            }
            fact(conversion ? "entry.bought" : "entry.received", exact(received.amount, currency: received.currency),
                 identifier: "ledger-entry-review-received")
            if let rate = preview.derivedRate, sent.currency != received.currency {
                fact("entry.rate", MoneyText.exchangeRate(rate, base: sent.currency, quote: received.currency, strings: strings),
                     identifier: "ledger-entry-review-rate")
            }
        } else if let principal = preview.effects.first(where: { $0.role == "principal" })?.money {
            fact(primaryAmountKey, exact(principal.amount, currency: principal.currency))
            if let fee = preview.effects.first(where: { $0.role == "fee" })?.money {
                fact(feeKey, exact(fee.amount, currency: fee.currency))
            }
        } else if draft.kind.cardReason != nil, let effect = preview.effects.first,
                  let amount = LedgerActivityPresentation(activity: preview.activity, names: LedgerActivityNames(options),
                                                          strings: strings).effectAmount(effect) {
            fact("entry.amount", amount.value)
                .help(amount.exact)
        } else if draft.kind.command != Kind.value.rawValue && draft.kind != .cashBalance, let amount = preview.effects.first?.money {
            fact("entry.amount", exact(amount.amount, currency: amount.currency))
        }
        if draft.kind.hasReason { fact("entry.reason", strings.ledger("reason." + preview.activity.reason)) }
        if reconciliation == nil, let account = account(id: draft.accountID)?.account,
           let key = draft.kind.reportHintKey(reason: preview.activity.reason, account: account, options: options) {
            let muted = key == "entry.reportOutsideCashFlow" || key == "entry.reportExcludedAccount"
            StatusBadge(label: strings.ledger(key),
                        symbol: muted ? "info.circle" : "doc.text",
                        tone: .neutral,
                        style: .inline)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ledger-entry-review-cash-flow")
        }
    }

    private func fact(_ key: String, _ value: String, identifier: String? = nil, tone: ProductTone? = nil) -> some View {
        LabeledContent(strings.ledger(key)) {
            Text(value)
                .font(key == "entry.reason" ? .callout : .financialAmount(.callout))
                .financialValueTone(tone)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .accessibilityIdentifier(identifier ?? "ledger-" + key)
    }

    private func exact(_ value: String, currency: String?) -> String {
        currency.map { MoneyText.audit(Money(amount: value, currency: $0), strings: strings) }
            ?? MoneyText.quantity(value, strings: strings)
    }

    private func kindLabel(_ kind: Kind) -> String {
        kind == .payment && (isCreditCard || context?.accountType == "credit_card")
            ? strings.ledger("action.card_payment") : kind.label(strings)
    }

    private func account(id: String?) -> LedgerAccountRecord? {
        options.accounts.first { $0.account.id == id }
    }

    private func effectiveCurrency(_ choice: String?, account: LedgerAccount?) -> String {
        if let account, !account.holdings { return account.defaultCurrency }
        return choice ?? account?.defaultCurrency ?? options.baseCurrency
    }

    private static func localizedDraft(_ value: String?, strings: AppLocalization) -> String {
        (value ?? "").replacingOccurrences(of: ".", with: strings.locale.decimalSeparator ?? ".")
    }

    private static func load(_ source: LedgerChangeRequest, into initial: inout Draft, strings: AppLocalization) {
        let raw: (amount: String?, received: String?, fee: String?)
        switch initial.kind {
        case .moneyIn, .moneyOut, .cardPurchase, .cardRefund, .liabilityIncrease, .liabilityDecrease, .cashBalance:
            initial.accountID = source.accountId
            initial.currency = source.currency
            raw = (source.amount, nil, nil)
        case .transfer:
            initial.accountID = source.fromAccountId
            initial.peerID = source.toAccountId
            initial.currency = source.sentCurrency
            initial.peerCurrency = source.receivedCurrency
            raw = (source.sent, source.received, source.fee)
        case .conversion:
            initial.accountID = source.accountId
            initial.currency = source.soldCurrency
            initial.peerCurrency = source.boughtCurrency
            raw = (source.sold, source.bought, source.fee)
        case .value, .debtBalance:
            initial.accountID = source.accountId
            initial.currency = source.newValueCurrency
            raw = (source.newValue, nil, nil)
        case .draw, .cashAdvance, .payment, .overpaymentReturn:
            initial.accountID = source.debtAccountId
            initial.peerID = source.cashAccountId
            initial.currency = source.principalCurrency
            raw = (source.principal, nil, source.interestOrFee ?? source.fee)
        }
        initial.amount = localizedDraft(raw.amount, strings: strings)
        initial.received = localizedDraft(raw.received, strings: strings)
        initial.fee = localizedDraft(raw.fee, strings: strings)
        initial.reason = source.reason ?? ""
        initial.note = source.note ?? ""
    }

    private func normalizeDraft() {
        if let first = allowedKinds.first, !allowedKinds.contains(draft.kind) { changeKind(first) }
        if draft.accountID == nil && primaryAccounts.count == 1 { draft.accountID = primaryAccounts.first?.account.id }
        if draft.kind.hasPeer && draft.peerID == nil && peerAccounts.count == 1 { draft.peerID = peerAccounts.first?.account.id }
    }

    private func changeKind(_ kind: Kind) {
        guard kind != draft.kind else { return }
        let previousID = draft.accountID
        var next = Draft(kind: kind, date: draft.date, time: draft.time, exactTime: draft.exactTime)
        next.note = draft.note
        if let context, !intent.isFix {
            switch kind.endpoint(for: context) {
            case .primary: next.accountID = context.id
            case .peer: next.peerID = context.id
            }
        } else if let previous = account(id: previousID)?.account, kind.accepts(previous, at: .primary) {
            next.accountID = previousID
        }
        draft = next
        normalizeDraft()
    }

    private func changeTransferDirection(_ direction: TransferDirection) {
        guard direction != draft.transferDirection, let id = lockedID else { return }
        draft.transferDirection = direction
        let sourceID = draft.accountID
        let sourceCurrency = draft.currency
        draft.accountID = direction == .outgoing ? id : draft.peerID
        draft.peerID = direction == .incoming ? id : sourceID
        draft.currency = draft.peerCurrency
        draft.peerCurrency = sourceCurrency
        draft.amount = ""
        draft.received = ""
        draft.fee = ""
        normalizeDraft()
    }

    private func updateCurrencies(_ update: () -> Void) {
        let priorCurrency = currency
        let priorPeerCurrency = otherCurrency
        update()
        if currency != priorCurrency {
            draft.amount = ""
            draft.fee = ""
        }
        if otherCurrency != priorPeerCurrency { draft.received = "" }
    }

    private static func iso(_ date: Date) -> String {
        Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date)
    }

    private static func instant(_ value: String?) -> Date? {
        guard let value else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value)) ??
            (try? Date.ISO8601FormatStyle().parse(value))
    }

    private func timestamp(_ value: String, calendar: LedgerCalendar) -> String {
        guard let date = Self.instant(value) else { return value }
        return strings.withTimeZone(calendar.calendar.timeZone).timestamp(date, precision: .second)
    }

    private func useNow() {
        guard let calendar = options.calendar else { return }
        let now = clock()
        draft.date = now
        draft.time = calendar.localTime(at: now)
        draft.exactTime = Self.iso(now)
    }

    private func parseAmount(_ raw: String, at field: Field, allowZero: Bool = false) -> String? {
        let rules = field == .amount && allowsSignedAmount ? Self.signedRules : Self.rules
        guard case .success(let value) = rules.parse(raw, locale: strings.locale),
              allowZero || MoneyText.direction(of: value) > 0 else {
            show("entry.invalidAmount", at: field)
            return nil
        }
        return value
    }

    private func command() -> LedgerChangeRequest? {
        let kind = draft.kind
        guard allowedKinds.contains(kind), let first = draft.accountID,
              primaryAccounts.contains(where: { $0.account.id == first }) else {
            show("entry.requiredAccount", at: .account)
            return nil
        }
        if kind.hasPeer && !peerAccounts.contains(where: { $0.account.id == draft.peerID }) {
            show("entry.requiredAccount", at: .peer)
            return nil
        }
        if kind == .conversion && currency == otherCurrency {
            show("entry.distinctCurrencies", at: .peerCurrency)
            return nil
        }
        guard let amount = parseAmount(draft.amount, at: .amount, allowZero: kind.command == Kind.value.rawValue || kind == .cashBalance) else { return nil }
        let received: String
        if hasReceived {
            guard let value = parseAmount(draft.received, at: .received) else { return nil }
            received = value
        } else {
            received = amount
        }
        var fee: String?
        if kind.hasFee && !draft.fee.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let value = parseAmount(draft.fee, at: .fee, allowZero: true) else { return nil }
            if MoneyText.direction(of: value) > 0 { fee = value }
        }
        var request = LedgerChangeRequest(kind: kind.command)
        switch kind {
        case .moneyIn, .moneyOut, .cardPurchase, .cardRefund, .liabilityIncrease, .liabilityDecrease, .cashBalance:
            request.accountId = first
            request.amount = amount
            request.currency = currency
        case .transfer:
            request.fromAccountId = first
            request.toAccountId = draft.peerID
            request.sent = amount
            request.sentCurrency = currency
            request.received = received
            request.receivedCurrency = otherCurrency
        case .conversion:
            request.accountId = first
            request.sold = amount
            request.soldCurrency = currency
            request.bought = received
            request.boughtCurrency = otherCurrency
        case .value, .debtBalance:
            request.accountId = first
            request.newValue = amount
            request.newValueCurrency = currency
        case .draw, .cashAdvance, .payment, .overpaymentReturn:
            request.debtAccountId = first
            request.cashAccountId = draft.peerID
            request.principal = amount
            request.principalCurrency = currency
        }
        if let fee {
            if kind == .payment {
                request.interestOrFee = fee
                request.interestOrFeeCurrency = currency
            } else {
                request.fee = fee
                request.feeCurrency = currency
            }
        }
        if kind.hasReason { request.reason = selectedReason }
        let note = draft.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty { request.note = note }
        if kind == .cashBalance { return request }
        if let exactTime = draft.exactTime {
            request.effectiveAt = exactTime
        } else if let calendar = options.calendar {
            guard case .unique = calendar.resolve(day: draft.date, time: draft.time, preserving: nil) else {
                show("entry.invalidDateTime", at: .time)
                return nil
            }
            request.effectiveLocalDate = calendar.label(draft.date)
            request.effectiveLocalTime = draft.time.wireValue
        } else {
            show("entry.invalidDateTime", at: .date)
            return nil
        }
        return request
    }

    private func show(_ key: String, at field: Field? = nil) {
        issue = Issue(field: field, message: strings.ledger(key))
        if work == nil { focusIssue(field) }
    }

    private func focusIssue(_ field: Field?) {
        switch field {
        case .amount: amountFocused = true
        case .received: receivedFocused = true
        case .fee: feeFocused = true
        default: focused = field
        }
        issueFocused = true
    }

    private func preview() {
        guard work == nil, plan == nil else { return }
        issue = nil
        guard var command = command() else { return }
        if let reconciliation {
            command.reconciliationLink = reconciliation
            command.reason = "reconciliation"
        }
        guard lifecycle.beginPreview() else { return }
        Task { @MainActor in
            do {
                let review = try await LedgerClient.preview(paths, operation: reconciliation == nil ? intent.operation : "record_reconciliation",
                                                      activityID: intent.original?.id, command: command)
                lifecycle.finishPreview(review)
            } catch {
                lifecycle.finishPreview(nil)
                showPreviewError(error)
            }
        }
    }

    private func confirm() {
        guard let plan = lifecycle.beginConfirmation() else { return }
        issue = nil
        Task { @MainActor in
            do {
                let receipt = try await LedgerClient.confirm(paths, planID: plan.planId)
                lifecycle.finishConfirmation()
                didSave(receipt.activity.id)
                dismiss()
            } catch {
                let stale = failureCode(error) == "stale_preview"
                let recovered = lifecycle.rejectConfirmation(definitively: stale || error is LedgerFieldFailure)
                if recovered {
                    discard(plan)
                    if stale { show("entry.stale") }
                    else { showPreviewError(error) }
                } else {
                    show("entry.confirmError")
                }
            }
        }
    }

    private func showPreviewError(_ error: Error) {
        if let issue = LedgerFundingIssue(error) {
            show(issue.key, at: issue == .fee ? .fee : .amount)
            return
        }
        guard let failure = error as? LedgerFieldFailure else {
            show("entry.previewError")
            return
        }
        switch failure.field {
        case "accountId", "fromAccountId", "debtAccountId":
            show("entry.requiredAccount", at: .account)
        case "toAccountId", "cashAccountId":
            show("entry.requiredAccount", at: .peer)
        case "effectiveAt":
            show("entry.invalidDateTime", at: .date)
        case "effectiveLocalDate", "date":
            show("entry.invalidDateTime", at: .date)
        case "effectiveLocalTime", "time":
            show("entry.invalidDateTime", at: .time)
        case "currency", "soldCurrency", "sentCurrency", "newValueCurrency":
            show("entry.previewError", at: .currency)
        case "receivedCurrency", "boughtCurrency":
            show("entry.previewError", at: .peerCurrency)
        case "principal", "amount", "newValue", "sent", "sold":
            show("entry.invalidAmount", at: .amount)
        case "received", "bought":
            show("entry.invalidAmount", at: .received)
        case "fee", "interestOrFee":
            show("entry.invalidAmount", at: .fee)
        case "reason":
            show("entry.previewError", at: .reason)
        case "note":
            show("entry.previewError", at: .note)
        default:
            show("entry.previewError")
        }
    }

    private func failureCode(_ error: Error) -> String? {
        if let failure = error as? LedgerFieldFailure { return failure.code }
        if case LedgerFailure.backend(let code) = error { return code }
        return nil
    }

    private func discard(_ plan: LedgerPlan) {
        Task { try? await LedgerClient.discard(paths, planID: plan.planId) }
    }

    private func back() {
        guard let plan = lifecycle.abandon() else { return }
        issue = nil
        discard(plan)
    }

    private func cancel() {
        guard work == nil, !confirmationUncertain else { return }
        back()
        dismiss()
    }
}
