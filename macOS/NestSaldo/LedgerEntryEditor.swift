import SwiftUI

struct LedgerEntryEditor: View {
    let paths: LedgerPaths
    let options: LedgerFormContext
    let accountID: String?
    let intent: LedgerEntryIntent
    let strings: AppLocalization
    let accountAction: Kind?
    let didSave: (String) -> Void
    let reconciliation: ReconciliationAdjustment.Link?
    let clock: () -> Date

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

    enum Field: Hashable {
        case kind, direction, account, peer, currency, peerCurrency, amount, received, fee, reason, date, time, note
    }


    struct Issue: Equatable {
        let field: Field?
        let message: String
    }

    struct Draft: Equatable {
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

    static let rules = DecimalDraftRules(allowsNegative: false, integerDigits: 12, fractionDigits: 4)
    static let signedRules = DecimalDraftRules(allowsNegative: true, integerDigits: 12, fractionDigits: 4)

    @Environment(\.dismiss) var dismiss
    @FocusState var focused: Field?
    @FocusState var amountFocused: Bool
    @FocusState var receivedFocused: Bool
    @FocusState var feeFocused: Bool
    @FocusState var confirmFocused: Bool
    @AccessibilityFocusState var issueFocused: Bool
    @State var lifecycle = LedgerPlanLifecycle<LedgerPlan>()
    var plan: LedgerPlan? { lifecycle.plan }
    var work: LedgerPlanLifecycle<LedgerPlan>.Work? { lifecycle.work }
    var confirmationUncertain: Bool { lifecycle.confirmationUncertain }

    @State var draft: Draft
    @State var issue: Issue?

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

    var title: String {
        switch intent {
        case .record: strings.ledger("entry.record")
        case .fix: strings.ledger("entry.fix")
        case .repeatEntry: strings.ledger("entry.repeat")
        }
    }

    var context: LedgerAccount? { account(id: accountID)?.account }
    var currency: String {
        effectiveCurrency(draft.currency, account: account(id: draft.accountID)?.account)
    }
    var otherCurrency: String {
        if draft.kind == .conversion {
            return draft.peerCurrency ?? options.currencies.first { $0 != currency } ?? currency
        }
        return effectiveCurrency(draft.peerCurrency, account: account(id: draft.peerID)?.account)
    }
    var isCreditCard: Bool {
        if let selected = account(id: draft.accountID)?.account { return selected.accountType == "credit_card" }
        return draft.kind == .payment && LedgerPostingAction.cardPaymentOnly(in: options, accountID: lockedID)
    }
    var allowsSignedAmount: Bool { draft.kind == .debtBalance && isCreditCard }
    var feeKey: String { draft.kind == .payment && !isCreditCard ? "entry.interestFee" : "entry.fee" }

    var hasReceived: Bool {
        draft.kind == .conversion || (draft.kind == .transfer && currency != otherCurrency)
    }

    var fxQuoteRequest: EntryQuoteRequest? {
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

    var lockedID: String? {
        if let accountID, !intent.isFix { return accountID }
        return intent.isFix && draft.kind.cardReason != nil ? intent.draft?.accountId : nil
    }

    var lockedEndpoint: Endpoint? {
        account(id: lockedID).map { draft.kind.endpoint(for: $0.account, direction: draft.transferDirection) }
    }

    var visibleAccounts: [LedgerAccountRecord] {
        let originalIDs = if intent.isFix, let source = intent.draft, draft.kind.cardReason == nil {
            Set([source.accountId, source.fromAccountId, source.toAccountId, source.debtAccountId, source.cashAccountId].compactMap { $0 })
        } else {
            Set<String>()
        }
        return options.accounts.filter { !$0.account.archived || originalIDs.contains($0.account.id) }
    }

    var primaryAccounts: [LedgerAccountRecord] {
        let peer = lockedEndpoint == .peer ? account(id: lockedID)?.account : nil
        return visibleAccounts.filter { record in
            let primary = record.account
            guard draft.kind.accepts(primary, at: .primary), lockedEndpoint != .primary || primary.id == lockedID else { return false }
            if let peer { return draft.kind.matches(primary, peer) }
            return !draft.kind.hasPeer || visibleAccounts.contains { draft.kind.matches(primary, $0.account) }
        }
    }

    var peerAccounts: [LedgerAccountRecord] {
        let primary = account(id: draft.accountID)?.account
        return visibleAccounts.filter { record in
            let peer = record.account
            guard draft.kind.accepts(peer, at: .peer), lockedEndpoint != .peer || peer.id == lockedID else { return false }
            return primary.map { draft.kind.matches($0, peer) } ?? true
        }
    }

    var reasons: [String] {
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
    var selectedReason: String {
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

    var form: some View {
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

    var kindField: some View {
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

    @ViewBuilder var debtAdjustmentHint: some View {
        if draft.kind.adjustsDebtOnly {
            Text(strings.ledger("entry.debtAdjustmentOnly"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ledger-entry-debt-adjustment-hint")
        }
    }

    var accountFields: some View {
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

    var amountFields: some View {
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

    var primaryAmountKey: String {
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

    var reasonField: some View {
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

    @ViewBuilder var dateFields: some View {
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

    func accountPicker(_ key: String, choices: [LedgerAccountRecord], selection: Binding<String?>,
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

    func currencyPicker(_ key: String, selection: Binding<String?>, available: [String],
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

    func amountField(_ key: String, value: Binding<String>, currency: String, focus: FocusState<Bool>.Binding,
                             field: Field, identifier: String) -> some View {
        row(field) {
            ExactAmountField(title: strings.ledger(key), draft: value, currency: currency,
                             rules: field == .amount && allowsSignedAmount ? Self.signedRules : Self.rules, displayFractionDigits: currency == "JPY" || currency == "KRW" ? 0 : 2,
                             showError: false, focus: focus, strings: strings, accessibilityID: identifier)
        }
    }

    func row<Content: View>(_ field: Field, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            content()
            issueLabel(for: field)
        }
        .id(field)
    }

    @ViewBuilder func issueLabel(for field: Field?) -> some View {
        if let issue, issue.field == field {
            FormIssueBanner(message: issue.message, id: "ledger-entry-error", focus: $issueFocused)
        }
    }

}
