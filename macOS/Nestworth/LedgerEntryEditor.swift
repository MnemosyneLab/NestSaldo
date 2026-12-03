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

    enum Kind: String, CaseIterable, Identifiable {
        case moneyIn = "money_added"
        case moneyOut = "money_removed"
        case transfer = "cash_transfer"
        case conversion = "fx_conversion"
        case value = "value_update"
        case cashBalance = "cash_balance"
        case draw = "debt_draw"
        case payment = "debt_payment"

        var id: Self { self }
        var isDebt: Bool { self == .draw || self == .payment }
        var hasPeer: Bool { self == .transfer || isDebt }
        var hasTwoCurrencies: Bool { self == .transfer || self == .conversion }
        var hasFee: Bool { hasTwoCurrencies || self == .payment }
        var hasReason: Bool { self == .moneyIn || self == .moneyOut || self == .value }
    }

    private enum Field: Hashable {
        case kind, account, peer, currency, peerCurrency, amount, received, fee, reason, date, time, note
    }

    private enum Work: Equatable { case preview, confirm }

    private struct Issue: Equatable {
        let field: Field?
        let message: String
    }

    private struct Draft: Equatable {
        var kind: Kind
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

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Field?
    @FocusState private var amountFocused: Bool
    @FocusState private var receivedFocused: Bool
    @FocusState private var feeFocused: Bool
    @FocusState private var confirmFocused: Bool
    @AccessibilityFocusState private var issueFocused: Bool
    @State private var draft: Draft
    @State private var plan: LedgerPlan?
    @State private var work: Work?
    @State private var issue: Issue?
    @State private var confirmationUncertain = false

    init(paths: LedgerPaths, options: LedgerFormContext, accountID: String? = nil, suggestedKind: String? = nil,
         intent: LedgerEntryIntent = .record, accountAction: Kind? = nil, strings: AppLocalization,
         reconciliation: ReconciliationAdjustment.Link? = nil,
         clock: @escaping () -> Date = Date.init, didSave: @escaping (String) -> Void) {
        self.paths = paths
        self.options = options
        self.accountID = accountID
        self.intent = intent
        self.accountAction = accountAction
        self.strings = strings
        self.didSave = didSave
        self.reconciliation = reconciliation
        self.clock = clock

        let context = options.accounts.first { $0.account.id == accountID }?.account
        let initialKind = context?.trackingMode == "manual_value" ? Kind.value : context?.liability == true ? .payment : .moneyIn
        let kind = accountAction ?? (intent.draft?.kind ?? suggestedKind).flatMap(Kind.init(rawValue:)) ?? initialKind
        let now = clock()
        let original = intent.isFix ? Self.instant(intent.original?.effectiveAt) : nil
        let selection = original ?? now
        let time = options.calendar?.localTime(at: selection) ?? .midnight
        var initial = Draft(kind: kind, date: selection, time: time,
                            exactTime: intent.isFix ? intent.original?.effectiveAt : Self.iso(now))
        if let command = intent.draft {
            Self.load(command, into: &initial, strings: strings)
        } else if kind.isDebt {
            if context?.liability == true { initial.accountID = accountID }
            else { initial.peerID = accountID }
        } else {
            initial.accountID = accountID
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

    private var allowedKinds: [Kind] {
        Kind.allCases.filter { kind in
            if let accountAction { return kind == accountAction }
            guard options.commandKinds.contains(kind.rawValue) else { return false }
            if intent.isRepeat { return kind.rawValue == intent.draft?.kind }
            if intent.isFix && kind == .cashBalance { return false }
            guard let context, !intent.isFix else { return true }
            if kind.isDebt && !context.liability { return Self.cashEligible(context) }
            return Self.eligible(context, for: kind)
        }
    }
    private var visibleAccounts: [LedgerAccountRecord] {
        let originalIDs = if intent.isFix, let source = intent.draft {
            Set([source.accountId, source.fromAccountId, source.toAccountId, source.debtAccountId, source.cashAccountId].compactMap { $0 })
        } else {
            Set<String>()
        }
        return options.accounts.filter { !$0.account.archived || originalIDs.contains($0.account.id) }
    }
    private var primaryAccounts: [LedgerAccountRecord] {
        visibleAccounts.filter {
            (accountAction == nil || $0.account.id == accountID) && Self.eligible($0.account, for: draft.kind)
        }
    }
    private var peerAccounts: [LedgerAccountRecord] {
        let selected = account(id: draft.accountID)?.account
        return visibleAccounts.filter { record in
            let candidate = record.account
            guard Self.cashEligible(candidate), candidate.id != selected?.id else { return false }
            return !draft.kind.isDebt || selected == nil || candidate.defaultCurrency == selected?.defaultCurrency
        }
    }
    private var reasons: [String] {
        let liability = account(id: draft.accountID)?.account.liability == true
        let candidates: [String] = switch draft.kind {
        case .moneyIn: liability ? (options.liabilityIncreaseReasons ?? []) : options.moneyInReasons
        case .moneyOut: liability ? (options.liabilityDecreaseReasons ?? []) : options.moneyOutReasons
        case .value: liability ? options.valueUpdateReasons.filter { $0 == "reconciliation" } : options.valueUpdateReasons
        default: []
        }
        return candidates.filter {
            $0 != "card_purchase" && $0 != "card_refund" &&
                (!intent.isRepeat || $0 != "reconciliation")
        }
    }
    private var selectedReason: String {
        if reasons.contains(draft.reason) { return draft.reason }
        if draft.kind == .value && reasons.contains("reconciliation") { return "reconciliation" }
        return reasons.contains("other") ? "other" : reasons.first ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(plan == nil ? title : strings.ledger("entry.previewTitle"))
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    if let plan {
                        review(plan.preview)
                    } else {
                        form
                    }
                }
                .frame(maxHeight: 440)
                .disabled(work != nil)
                .onChange(of: issue) { _, value in
                    if let field = value?.field { proxy.scrollTo(field, anchor: .center) }
                }
            }
            issueLabel(for: nil)
            Divider()
            footer
        }
        .padding(20)
        .frame(minWidth: 390, idealWidth: 500, maxWidth: 550)
        .interactiveDismissDisabled(work != nil || confirmationUncertain)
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
                    Text(strings.ledger("entry.noEligibleAccounts")).foregroundStyle(.secondary)
                } else {
                    kindField
                    accountFields
                    amountFields
                    if draft.kind.hasReason {
                        if reconciliation != nil {
                            fact("entry.reason", strings.ledger("reason.reconciliation"), identifier: "ledger-entry-reason")
                        } else {
                            reasonField
                        }
                    }
                    Divider()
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
            .padding(.vertical, 3)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var kindField: some View {
        row(.kind) {
            if allowedKinds.count > 1 {
                LabeledContent(strings.ledger("entry.kind")) {
                    Picker(strings.ledger("entry.kind"), selection: Binding(get: { draft.kind }, set: changeKind)) {
                        ForEach(allowedKinds, id: \.self) { kind in Text(kindLabel(kind)).tag(kind) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .focused($focused, equals: .kind)
                    .accessibilityIdentifier("ledger-entry-kind")
                }
            } else {
                LabeledContent(strings.ledger("entry.kind"), value: kindLabel(draft.kind))
                    .accessibilityIdentifier("ledger-entry-kind")
            }
        }
    }

    private var accountFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            let key = draft.kind.isDebt ? "entry.debtAccount" : draft.kind == .transfer ? "entry.fromAccount" : "entry.account"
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
                accountPicker(draft.kind.isDebt ? "entry.cashAccount" : "entry.toAccount", choices: peerAccounts,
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
                amountField(kind == .payment ? "entry.interestFee" : "entry.fee", value: $draft.fee, currency: currency,
                            focus: $feeFocused, field: .fee, identifier: "ledger-entry-fee")
            }
        }
    }

    private var primaryAmountKey: String {
        switch draft.kind {
        case .transfer: "entry.sent"
        case .conversion: "entry.sold"
        case .draw, .payment: "entry.principal"
        case .value: account(id: draft.accountID)?.account.liability == true ? "entry.owed" : "entry.newValue"
        case .cashBalance: "entry.targetCashBalance"
        case .moneyIn, .moneyOut: "entry.amount"
        }
    }

    private var reasonField: some View {
        row(.reason) {
            Picker(strings.ledger("entry.reason"), selection: Binding(get: { selectedReason }, set: { draft.reason = $0 })) {
                ForEach(reasons, id: \.self) { reason in
                    Text(strings.ledger("reason." + reason)).tag(reason)
                }
            }
            .focused($focused, equals: .reason)
            .accessibilityIdentifier("ledger-entry-reason")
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
                    HStack {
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
        let choices = choices.map { record in
            let account = record.account
            let detail = [record.institutionName, account.defaultCurrency,
                          account.archived ? strings.directory("archived") : nil].compactMap { $0 }.joined(separator: " · ")
            return EntitySearchOption(id: account.id, title: account.name, detail: detail)
        }
        return row(field) {
            LabeledContent(label) {
                EntitySearchPicker(title: label, options: choices, selection: selection, strings: strings,
                                   accessibilityID: identifier)
                    .focused($focused, equals: field)
                    .disabled(choices.isEmpty)
            }
        }
    }

    private func currencyPicker(_ key: String, selection: Binding<String?>, available: [String],
                                field: Field, identifier: String) -> some View {
        let label = strings.ledger(key)
        let choices = available.map { code in
            EntitySearchOption(id: code, title: strings.locale.localizedString(forCurrencyCode: code) ?? code, detail: code)
        }
        return row(field) {
            LabeledContent(label) {
                EntitySearchPicker(title: label, options: choices, selection: selection,
                                   strings: strings, accessibilityID: identifier)
                    .focused($focused, equals: field)
            }
        }
    }

    private func amountField(_ key: String, value: Binding<String>, currency: String, focus: FocusState<Bool>.Binding,
                             field: Field, identifier: String) -> some View {
        row(field) {
            ExactAmountField(title: strings.ledger(key), draft: value, currency: currency,
                             rules: Self.rules, displayFractionDigits: currency == "JPY" || currency == "KRW" ? 0 : 2,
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
            Label(issue.message, systemImage: "exclamationmark.circle")
                .font(.callout)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ledger-entry-error")
                .accessibilityFocused($issueFocused)
        }
    }

    private var footer: some View {
        HStack {
            Button(strings.catalog("catalog.cancel")) { cancel() }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("ledger-entry-cancel")
                .disabled(work != nil || confirmationUncertain)
            if plan != nil && !confirmationUncertain {
                Button(strings.ledger("entry.edit"), action: back)
                    .accessibilityIdentifier("ledger-entry-back")
                    .disabled(work != nil)
            }
            Spacer()
            if work != nil { ProgressView().controlSize(.small) }
            if plan != nil {
                Button(strings.ledger(confirmationUncertain ? "entry.retryConfirm" : "entry.confirm"), action: confirm)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .focused($confirmFocused)
                    .accessibilityIdentifier("ledger-entry-confirm")
                    .disabled(work != nil)
            } else {
                Button(strings.ledger("entry.preview"), action: preview)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("ledger-entry-preview")
                    .disabled(work != nil || allowedKinds.isEmpty)
            }
        }
    }

    private func review(_ preview: LedgerPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(kindLabel(draft.kind)).font(.headline)
            if let calendar = options.calendar {
                Text(timestamp(preview.activity.effectiveAt, calendar: calendar))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("ledger-entry-review-time")
            }
            reviewFacts(preview)
            ForEach(Array((preview.review ?? []).enumerated()), id: \.offset) { _, endpoint in
                VStack(alignment: .leading, spacing: 5) {
                    Text(endpoint.instrument ?? reviewAccountName(endpoint)).font(.subheadline.weight(.semibold))
                    fact("entry.before", exact(endpoint.before, currency: endpoint.currency))
                    fact("entry.delta", exact(endpoint.delta, currency: endpoint.currency))
                    fact("entry.after", exact(endpoint.after, currency: endpoint.currency))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
            }
            if let note = preview.activity.note { LabeledContent(strings.ledger("entry.note"), value: note) }
        }
        .padding(.vertical, 3)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("ledger-entry-review")
    }

    private func reviewAccountName(_ endpoint: LedgerReview) -> String {
        guard let record = account(id: endpoint.accountId) else { return endpoint.accountName }
        if let institution = record.institutionName, !institution.isEmpty {
            return strings.text(.joinedDetails, endpoint.accountName, institution)
        }
        if let group = record.groupName, !group.isEmpty,
           options.accounts.contains(where: { $0.account.id != record.account.id && $0.account.name == record.account.name }) {
            return strings.text(.joinedDetails, endpoint.accountName, group)
        }
        return endpoint.accountName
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
            fact("entry.principal", exact(principal.amount, currency: principal.currency))
            if let fee = preview.effects.first(where: { $0.role == "fee" })?.money {
                fact("entry.reviewInterestFee", exact(fee.amount, currency: fee.currency))
            }
        } else if draft.kind != .value && draft.kind != .cashBalance, let amount = preview.effects.first?.money {
            fact("entry.amount", exact(amount.amount, currency: amount.currency))
        }
        if draft.kind.hasReason { fact("entry.reason", strings.ledger("reason." + preview.activity.reason)) }
    }

    private func fact(_ key: String, _ value: String, identifier: String? = nil) -> some View {
        LabeledContent(strings.ledger(key)) {
            Text(value)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .accessibilityIdentifier(identifier ?? "ledger-" + key)
    }

    private func exact(_ value: String, currency: String?) -> String {
        currency.map { MoneyText.format(value, currency: $0, strings: strings) }
            ?? MoneyText.quantity(value, strings: strings)
    }

    private func kindLabel(_ kind: Kind) -> String { strings.ledger("kind." + kind.rawValue) }

    private func account(id: String?) -> LedgerAccountRecord? {
        options.accounts.first { $0.account.id == id }
    }

    static func accountActions(_ account: LedgerAccount, options: LedgerFormContext) -> [Kind] {
        guard !account.archived else { return [] }
        let ordered: [Kind]
        if account.liability {
            ordered = [.value, .payment, .draw]
        } else if account.holdings {
            ordered = [.cashBalance, .moneyIn, .moneyOut, .conversion, .transfer]
        } else if account.trackingMode == "balance" {
            ordered = [.value, .moneyIn, .moneyOut, .transfer]
        } else {
            ordered = [.value]
        }
        return ordered.filter { kind in
            guard options.commandKinds.contains(kind.rawValue), eligible(account, for: kind) else { return false }
            return !kind.hasPeer || options.accounts.contains { record in
                let other = record.account
                return other.id != account.id && !other.archived && cashEligible(other)
                    && (!kind.isDebt || account.defaultCurrency == other.defaultCurrency)
            }
        }
    }

    private static func cashEligible(_ account: LedgerAccount) -> Bool {
        !account.liability && (account.trackingMode == "balance" || account.holdings)
    }

    private static func eligible(_ account: LedgerAccount, for kind: Kind) -> Bool {
        switch kind {
        case .moneyIn, .moneyOut:
            return cashEligible(account) || (account.liability && account.accountType != "credit_card")
        case .transfer: return cashEligible(account)
        case .conversion, .cashBalance: return account.holdings
        case .value: return !account.holdings
        case .draw: return account.liability && account.accountType != "credit_card"
        case .payment: return account.liability
        }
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
        case .moneyIn, .moneyOut, .cashBalance:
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
        case .value:
            initial.accountID = source.accountId
            initial.currency = source.newValueCurrency
            raw = (source.newValue, nil, nil)
        case .draw, .payment:
            initial.accountID = source.debtAccountId
            initial.peerID = source.cashAccountId
            initial.currency = source.principalCurrency
            raw = (source.principal, nil, source.interestOrFee)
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
        if kind.isDebt && context.map(Self.cashEligible) == true { next.peerID = accountID }
        else if let context, Self.eligible(context, for: kind) { next.accountID = accountID }
        else if let previous = account(id: previousID)?.account, Self.eligible(previous, for: kind) { next.accountID = previousID }
        draft = next
        if draft.accountID == nil && primaryAccounts.count == 1 { draft.accountID = primaryAccounts.first?.account.id }
        if kind.hasPeer && draft.peerID == nil && peerAccounts.count == 1 { draft.peerID = peerAccounts.first?.account.id }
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
        guard case .success(let value) = Self.rules.parse(raw, locale: strings.locale),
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
        guard let amount = parseAmount(draft.amount, at: .amount, allowZero: kind == .value || kind == .cashBalance) else { return nil }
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
        var request = LedgerChangeRequest(kind: kind.rawValue)
        switch kind {
        case .moneyIn, .moneyOut, .cashBalance:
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
        case .value:
            request.accountId = first
            request.newValue = amount
            request.newValueCurrency = currency
        case .draw, .payment:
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
        work = .preview
        Task { @MainActor in
            defer { work = nil }
            do {
                plan = try await LedgerClient.preview(paths, operation: reconciliation == nil ? intent.operation : "record_reconciliation",
                                                      activityID: intent.original?.id, command: command)
            } catch {
                showPreviewError(error)
            }
        }
    }

    private func confirm() {
        guard work == nil, let plan else { return }
        work = .confirm
        issue = nil
        Task { @MainActor in
            defer { work = nil }
            do {
                let receipt = try await LedgerClient.confirm(paths, planID: plan.planId)
                self.plan = nil
                didSave(receipt.activity.id)
                dismiss()
            } catch {
                if !confirmationUncertain && failureCode(error) == "stale_preview" {
                    self.plan = nil
                    discard(plan)
                    show("entry.stale")
                } else if !confirmationUncertain && error is LedgerFieldFailure {
                    self.plan = nil
                    discard(plan)
                    showPreviewError(error)
                } else {
                    confirmationUncertain = true
                    show("entry.confirmError")
                }
            }
        }
    }

    private func showPreviewError(_ error: Error) {
        if failureCode(error) == "insufficient_balance" {
            show("entry.insufficientFunds", at: .amount)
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
        guard work == nil, !confirmationUncertain, let plan else { return }
        self.plan = nil
        issue = nil
        discard(plan)
    }

    private func cancel() {
        guard work == nil, !confirmationUncertain else { return }
        back()
        dismiss()
    }
}
