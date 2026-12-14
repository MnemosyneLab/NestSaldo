import SwiftUI

enum InvestmentEntryOperation: String, CaseIterable, Identifiable {
    case buy, sell, dividend, existing, transfer, adjust

    var id: Self { self }

    var command: String {
        switch self {
        case .buy, .sell: "trade"
        case .dividend: "cash_dividend"
        case .existing: "position_import"
        case .transfer: "position_transfer"
        case .adjust: "position_adjustment"
        }
    }

    var isTrade: Bool { self == .buy || self == .sell }
    var choosesInstrument: Bool { self == .buy || self == .existing }
    var movesCash: Bool { isTrade || self == .dividend }

    var artworkKind: String {
        switch self {
        case .buy: "buy"
        case .sell: "sell"
        case .dividend: "cash_dividend"
        case .existing, .adjust: "cost_adjustment"
        case .transfer: "position_transfer"
        }
    }

    func label(_ strings: AppLocalization) -> String {
        switch self {
        case .buy: strings.ledger("kind.buy")
        case .sell: strings.ledger("kind.sell")
        case .dividend: strings.ledger("kind.cash_dividend")
        case .existing: strings.investment("entry.existing")
        case .transfer: strings.ledger("kind.position_transfer")
        case .adjust: strings.investment("entry.adjust")
        }
    }
}

struct InvestmentCorrection {
    let original: LedgerActivity
    let draft: LedgerChangeRequest

    var operation: InvestmentEntryOperation? {
        switch draft.kind {
        case "trade":
            guard let side = draft.side, side == "buy" || side == "sell" else { return nil }
            return InvestmentEntryOperation(rawValue: side)
        case "cash_dividend": return .dividend
        case "position_transfer": return .transfer
        case "position_adjustment": return .adjust
        default: return nil
        }
    }
}

struct InvestmentEntryEditor: View {
    let paths: LedgerPaths
    let options: LedgerFormContext
    let accountID: String?
    let instrumentID: String?
    let holdingID: String?
    let correction: InvestmentCorrection?
    let accountAction: InvestmentEntryOperation?
    let strings: AppLocalization
    let didSave: (String) -> Void
    let reconciliation: ReconciliationAdjustment.Link?

    private enum Field: Hashable {
        case operation, account, instrument, holding, destination, direction, quantity, amount, currency, fee, cost, date, time, note
    }


    private struct Draft: Equatable {
        var operation: InvestmentEntryOperation
        var accountID, instrumentID, holdingID, destinationID, dividendCurrency: String?
        var quantity = ""
        var amount = ""
        var fee = ""
        var cost = ""
        var adding = true
        var date: Date
        var time: LedgerLocalTime
        var exactTime: String?
        var note = ""
    }

    private struct Issue: Equatable {
        let field: Field?
        let message: String
    }

    private static let quantityRules = DecimalDraftRules(allowsNegative: false, integerDigits: 18, fractionDigits: 8)
    private static let amountRules = DecimalDraftRules(allowsNegative: false, integerDigits: 12, fractionDigits: 4)
    private static let costRules = DecimalDraftRules(allowsNegative: false, integerDigits: 12, fractionDigits: 8)

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Field?
    @FocusState private var quantityFocused: Bool
    @FocusState private var amountFocused: Bool
    @FocusState private var feeFocused: Bool
    @FocusState private var costFocused: Bool
    @FocusState private var confirmFocused: Bool
    @AccessibilityFocusState private var issueFocused: Bool
    @State private var lifecycle = LedgerPlanLifecycle<LedgerPlan>()
    private var plan: LedgerPlan? { lifecycle.plan }
    private var work: LedgerPlanLifecycle<LedgerPlan>.Work? { lifecycle.work }
    private var uncertain: Bool { lifecycle.confirmationUncertain }

    @State private var draft: Draft
    @State private var issue: Issue?

    init(paths: LedgerPaths, options: LedgerFormContext, accountID: String? = nil, instrumentID: String? = nil,
         holdingID: String? = nil, suggestedOperation: InvestmentEntryOperation? = nil,
         correction: InvestmentCorrection? = nil, accountAction: InvestmentEntryOperation? = nil, strings: AppLocalization,
         reconciliation: ReconciliationAdjustment.Link? = nil, didSave: @escaping (String) -> Void) {
        self.paths = paths
        self.options = options
        self.correction = correction
        self.accountAction = accountAction
        let source = correction?.draft
        let contextHolding = source?.holdingId ?? source?.fromHoldingId ?? holdingID
        let holding = options.holdings?.first { $0.id == contextHolding }
        let contextAccount = source?.settlementAccountId ?? source?.accountId ?? accountID ?? holding?.accountId
        let contextInstrument = source?.instrumentId ?? instrumentID ?? holding?.instrumentId
        self.accountID = contextAccount
        self.instrumentID = contextInstrument
        self.holdingID = contextHolding
        self.strings = strings
        self.didSave = didSave
        self.reconciliation = reconciliation

        let now = Date()
        let date = correction.flatMap { Self.instant($0.original.effectiveAt) } ?? now
        let time = options.calendar?.localTime(at: date) ?? .midnight
        let operation = Self.initialOperation(correction?.operation ?? accountAction ?? suggestedOperation,
                                              options: options, accountID: contextAccount,
                                              instrumentID: contextInstrument, holdingID: contextHolding)
        var initial = Draft(operation: operation, accountID: contextAccount,
                            instrumentID: contextInstrument, holdingID: contextHolding, date: date, time: time,
                            exactTime: correction?.original.effectiveAt ?? Self.iso(now))
        if let source {
            initial.destinationID = options.holdings?.first { $0.id == source.toHoldingId }?.accountId
            initial.dividendCurrency = source.currency
            initial.quantity = Self.localizedInput(source.quantity, strings: strings)
            initial.amount = Self.localizedInput(source.gross ?? source.amount, strings: strings)
            initial.fee = Self.localizedInput(source.fee, strings: strings)
            initial.cost = Self.localizedInput(source.unitCost, strings: strings)
            initial.adding = source.added ?? false
            initial.note = source.note ?? ""
        }
        _draft = State(initialValue: initial)
    }

    private var operations: [InvestmentEntryOperation] {
        if let correction {
            return InvestmentEntryOperation.allCases.filter {
                options.commandKinds.contains($0.command) && $0 == correction.operation
            }
        }
        if reconciliation != nil, let accountAction { return [accountAction] }
        return Self.availableOperations(options, accountID: accountID, instrumentID: instrumentID, holdingID: holdingID)
            .filter { accountAction == nil || $0 == accountAction }
    }

    static func initialOperation(_ requested: InvestmentEntryOperation?, options: LedgerFormContext,
                                 accountID: String?, instrumentID: String?, holdingID: String?) -> InvestmentEntryOperation {
        requested ?? availableOperations(options, accountID: accountID, instrumentID: instrumentID, holdingID: holdingID).first ?? .buy
    }

    static func availableOperations(_ options: LedgerFormContext, accountID: String?, instrumentID: String? = nil,
                                    holdingID: String? = nil) -> [InvestmentEntryOperation] {
        let accounts = options.accounts.filter { accountID == nil || $0.id == accountID }
        let available = Set(accounts.flatMap {
            accountActions($0.account, options: options, instrumentID: instrumentID, holdingID: holdingID)
        })
        return InvestmentEntryOperation.allCases.filter { available.contains($0) }
    }

    static func isInvestmentAccount(_ account: LedgerAccount) -> Bool {
        account.holdings && !account.liability && account.accountType != "cash_on_hand"
    }

    enum EntryAvailability: String {
        case needsAccount = "empty.account"
        case needsInstrument = "empty.instrument"
        case unavailable = "empty.unavailable"
        case ready = "empty.detail"
    }

    static func availability(_ options: LedgerFormContext, accountID: String?, instrumentID: String? = nil) -> EntryAvailability {
        guard options.accounts.contains(where: {
            (accountID == nil || $0.id == accountID) && !$0.account.archived && isInvestmentAccount($0.account)
        }) else { return .needsAccount }
        guard (options.instruments ?? []).contains(where: {
            (instrumentID == nil || $0.id == instrumentID) && $0.archived == false && isRecordableInstrument($0, options: options)
        }) else { return .needsInstrument }
        return availableOperations(options, accountID: accountID, instrumentID: instrumentID).isEmpty ? .unavailable : .ready
    }

    private static func isRecordableInstrument(_ instrument: LedgerFormContext.Instrument, options: LedgerFormContext) -> Bool {
        instrument.managedProductId == nil && instrument.quoteCurrency.map(options.currencies.contains) == true
    }

    static func accountActions(_ account: LedgerAccount, options: LedgerFormContext,
                               instrumentID: String? = nil, holdingID: String? = nil) -> [InvestmentEntryOperation] {
        guard !account.archived, isInvestmentAccount(account) else { return [] }
        let tradable = Set((options.instruments ?? []).filter {
            $0.archived == false && (instrumentID == nil || $0.id == instrumentID) && isRecordableInstrument($0, options: options)
        }.map(\.id))
        let holdings = (options.holdings ?? []).filter {
            $0.accountId == account.id && (holdingID == nil || $0.id == holdingID) &&
                $0.archivedAt == nil && $0.managedProductId == nil && tradable.contains($0.instrumentId)
        }
        let heldInstruments = Set(holdings.map(\.instrumentId))
        let positiveHoldings = holdings.contains { MoneyText.direction(of: $0.quantity) > 0 }
        return InvestmentEntryOperation.allCases.filter { operation in
            guard options.commandKinds.contains(operation.command) else { return false }
            switch operation {
            case .buy: return holdingID == nil ? !tradable.isEmpty : !holdings.isEmpty
            case .sell: return positiveHoldings
            case .dividend, .adjust: return !holdings.isEmpty
            case .existing: return holdingID == nil && !tradable.subtracting(heldInstruments).isEmpty
            case .transfer:
                return positiveHoldings && options.accounts.contains {
                    $0.id != account.id && !$0.account.archived && isInvestmentAccount($0.account)
                }
            }
        }
    }

    private var retainedHoldingIDs: Set<String> {
        guard let correction else { return [] }
        return Set([correction.draft.holdingId, correction.draft.fromHoldingId, correction.draft.toHoldingId].compactMap { $0 })
    }

    private var eligibleAccounts: [LedgerAccountRecord] {
        let originalHoldings = retainedHoldingIDs
        let retained = Set((options.holdings ?? []).filter { originalHoldings.contains($0.id) }.map(\.accountId))
        return options.accounts.filter { record in
            let account = record.account
            return (!account.archived || retained.contains(account.id)) &&
                Self.isInvestmentAccount(account)
        }
    }

    private var sourceAccounts: [LedgerAccountRecord] {
        guard correction == nil, let accountID else { return eligibleAccounts }
        return eligibleAccounts.filter { $0.id == accountID }
    }

    private var eligibleInstruments: [LedgerFormContext.Instrument] {
        (options.instruments ?? []).filter { instrument in
            let retained = correction != nil && instrument.id == instrumentID
            guard instrument.archived == false || retained else { return false }
            return (correction != nil || instrumentID == nil || instrument.id == instrumentID) &&
                Self.isRecordableInstrument(instrument, options: options)
        }
    }

    private var eligibleHoldings: [LedgerFormContext.Holding] {
        let instrumentIDs = Set(eligibleInstruments.map(\.id))
        let accountIDs = Set(eligibleAccounts.map(\.account.id))
        let retained = retainedHoldingIDs
        return (options.holdings ?? []).filter { holding in
            (holding.archivedAt == nil || retained.contains(holding.id)) && holding.managedProductId == nil &&
                accountIDs.contains(holding.accountId) && instrumentIDs.contains(holding.instrumentId)
        }
    }

    private var instrumentOptions: [LedgerFormContext.Instrument] {
        guard draft.operation == .existing || (correction != nil && draft.operation == .buy) else { return eligibleInstruments }
        let existing = Set(eligibleHoldings.filter { $0.accountId == draft.accountID }.map(\.instrumentId))
        return eligibleInstruments.filter { instrument in
            draft.operation == .existing ? !existing.contains(instrument.id) : existing.contains(instrument.id)
        }
    }

    private var holdingOptions: [LedgerFormContext.Holding] {
        let removesQuantity = draft.operation == .sell || draft.operation == .transfer || (draft.operation == .adjust && !draft.adding)
        let sources = Set(sourceAccounts.map(\.id))
        return eligibleHoldings.filter {
            sources.contains($0.accountId) && (correction != nil || holdingID == nil || $0.id == holdingID) &&
                (correction != nil || !removesQuantity || MoneyText.direction(of: $0.quantity) > 0)
        }
    }

    private var selection: LedgerFormContext.Holding? {
        holdingOptions.first { $0.id == draft.holdingID }
    }

    private var instrument: LedgerFormContext.Instrument? {
        let id = draft.operation.choosesInstrument ? draft.instrumentID : selection?.instrumentId
        return instrumentOptions.first { $0.id == id }
    }

    private var destinations: [LedgerAccountRecord] {
        eligibleAccounts.filter { account in
            guard account.account.id != selection?.accountId else { return false }
            return correction == nil || destinationPosition(account.account.id) != nil
        }
    }

    private func destinationPosition(_ accountID: String?) -> LedgerFormContext.Holding? {
        guard let instrumentID = selection?.instrumentId, let accountID else { return nil }
        let matches = eligibleHoldings.filter { $0.accountId == accountID && $0.instrumentId == instrumentID }
        return matches.first { $0.id == correction?.draft.toHoldingId } ?? matches.first
    }

    private var currency: String {
        if draft.operation == .dividend, let selected = draft.dividendCurrency { return selected }
        return instrument?.quoteCurrency ?? options.baseCurrency
    }

    private var tradeQuoteRequest: EntryQuoteRequest? {
        guard draft.operation.isTrade, let instrument else { return nil }
        let calendar = options.calendar
        return EntryQuoteRequest(kind: .trade, currencyB: currency, instrumentId: instrument.id, quantityUnit: instrument.quantityUnit,
                                 effectiveAt: draft.exactTime,
                                 effectiveLocalDate: draft.exactTime == nil ? calendar?.label(draft.date) : nil,
                                 effectiveLocalTime: draft.exactTime == nil ? draft.time.wireValue : nil)
    }

    private var quantityUnit: String {
        switch instrument?.quantityUnit {
        case "g": strings.investment("entry.grams")
        case "troy_oz": strings.investment("entry.troyOunces")
        default: ""
        }
    }

    var body: some View {
        EditorSheet(title: plan != nil ? strings.reviewAction(.title) :
                    correction == nil ? strings.investment("entry.title") : strings.ledger("entry.fix"),
                    issueField: issue?.field, busy: work != nil, dismissLocked: work != nil || uncertain,
                    preferredWidth: 505, scrollHeight: 445) {
            Group {
                if let plan { review(plan.preview) } else { form }
            }
            .padding(.vertical, 3)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        } banner: {
            issueLabel(for: nil)
        } footer: {
            footer
        }
        .defaultFocus($focus, correction == nil ? .operation : draft.operation.choosesInstrument ? .account : .holding)
        .onAppear { completeSelection() }
        .onChange(of: draft) { _, _ in if work == nil { issue = nil } }
        .onChange(of: work) { _, value in
            guard value == nil else { return }
            if plan != nil && issue == nil { confirmFocused = true }
            if let issue { focusIssue(issue.field) }
        }
        .onDisappear {
            if let plan, work == nil && !uncertain { discard(plan) }
        }
    }

    private var form: some View {
        ResponsiveFormRows {
            VStack(alignment: .leading, spacing: 12) {
                if !canPreview {
                    let status = Self.availability(options, accountID: accountID, instrumentID: instrumentID)
                    PanelEmptyState(title: strings.investment(status == .ready ? "empty.unavailable" : status.rawValue), symbol: "tray")
                } else {
                    SectionPanel(style: .inset) {
                        VStack(alignment: .leading, spacing: 10) {
                            row(.operation) {
                                if operations.count > 1 {
                                    FormPickerRow(title: strings.ledger("entry.kind"),
                                                  selection: Binding(get: { draft.operation }, set: changeOperation),
                                                  options: operations, accessibilityID: "investment-entry-operation",
                                                  optionImage: { DirectoryIcons.activityKindMenuImage($0.artworkKind, appearance: $1) }) {
                                        $0.label(strings)
                                    }
                                    .focused($focus, equals: .operation)
                                } else {
                                    LabeledContent(strings.ledger("entry.kind"), value: draft.operation.label(strings))
                                        .accessibilityIdentifier("investment-entry-operation")
                                }
                            }
                            selectionFields
                        }
                    }
                    SectionPanel(style: .inset) { financialFields }
                    SectionPanel(style: .inset) {
                        VStack(alignment: .leading, spacing: 10) {
                            dateFields
                            row(.note) {
                                let label = strings.ledger("entry.note")
                                LabeledContent(label) {
                                    TextField(label, text: $draft.note, axis: .vertical)
                                        .labelsHidden()
                                        .lineLimit(1...3)
                                        .focused($focus, equals: .note)
                                        .accessibilityLabel(label)
                                        .accessibilityIdentifier("investment-entry-note")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var selectionFields: some View {
        VStack(alignment: .leading, spacing: 9) {
            if draft.operation.choosesInstrument {
                accountRow(draft.operation.isTrade ? strings.investment("entry.settlementAccount") : strings.ledger("entry.account"),
                           accounts: sourceAccounts, selection: Binding(
                               get: { draft.accountID },
                               set: { id in
                                   draft.accountID = id
                                   if !instrumentOptions.contains(where: { $0.id == draft.instrumentID }) {
                                       chooseInstrument(nil)
                                   }
                               }
                           ), field: .account, id: "investment-entry-account")
                instrumentRow(strings.investment("entry.instrument"),
                              instruments: instrumentOptions,
                              selection: Binding(get: { draft.instrumentID }, set: chooseInstrument),
                              field: .instrument, id: "investment-entry-instrument")
                if instrumentOptions.isEmpty {
                    Text(strings.investment("entry.noInstruments")).font(.callout).foregroundStyle(.secondary)
                }
            } else {
                entity(strings.investment(draft.operation == .transfer ? "entry.fromHolding" : "entry.holding"),
                       options: holdingOptions.compactMap(holdingOption), selection: Binding(
                           get: { draft.holdingID },
                           set: chooseHolding
                       ), field: .holding, id: "investment-entry-holding", artwork: { option in
                    holdingOptions.first { $0.id == option.id }.flatMap { holding in
                        instrumentOptions.first { $0.id == holding.instrumentId }.map(DirectoryIcons.instrumentArtwork)
                    }
                })
                if let selected = selection {
                    if draft.operation == .sell || draft.operation == .dividend {
                        LabeledContent(draft.operation == .sell ? strings.investment("entry.settlementAccount") : strings.ledger("entry.cashAccount"),
                                       value: options.disambiguatedAccount(selected.accountId, fallback: strings.text(.notAvailableMark)))
                            .accessibilityIdentifier("investment-entry-account")
                    }
                    if correction == nil {
                        LabeledContent(strings.investment("entry.available")) {
                            Text(MoneyText.quantity(selected.quantity, unit: quantityUnit, strings: strings)).monospacedDigit()
                        }
                        .accessibilityIdentifier("investment-entry-available-quantity")
                    }
                } else if holdingOptions.isEmpty {
                    Text(strings.investment("entry.noHoldings")).font(.callout).foregroundStyle(.secondary)
                }
                if draft.operation == .transfer {
                    accountRow(strings.ledger("entry.toAccount"), accounts: destinations,
                               selection: $draft.destinationID, field: .destination, id: "investment-entry-destination")
                }
            }
        }
    }

    private var financialFields: some View {
        VStack(alignment: .leading, spacing: 9) {
            if draft.operation == .adjust {
                row(.direction) {
                    FormPickerRow(title: strings.investment("entry.direction"), selection: $draft.adding,
                                  options: [true, false], accessibilityID: "investment-entry-direction") {
                        strings.investment($0 ? "entry.add" : "entry.remove")
                    }
                    .focused($focus, equals: .direction)
                    .onChange(of: draft.adding) { _, adding in
                        if !adding { draft.cost = "" }
                        if let id = draft.holdingID, !holdingOptions.contains(where: { $0.id == id }) { chooseHolding(nil) }
                    }
                }
            }
            if draft.operation != .dividend {
                number(strings.investment("entry.quantity"), draft: $draft.quantity, suffix: quantityUnit,
                       rules: Self.quantityRules, scale: 8, focus: $quantityFocused, field: .quantity,
                       id: "investment-entry-quantity")
            }
            if draft.operation == .dividend {
                row(.currency) {
                    LabeledContent(strings.ledger("entry.currency")) {
                        EntitySearchPicker.currency(title: strings.ledger("entry.currency"), codes: options.currencies,
                                                    selection: Binding(
                                                        get: { currency },
                                                        set: { code in
                                                            let previous = currency
                                                            draft.dividendCurrency = code
                                                            if previous != currency { draft.amount = "" }
                                                        }
                                                    ), strings: strings, accessibilityID: "investment-entry-currency")
                            .focused($focus, equals: .currency)
                            .disabled(options.currencies.isEmpty)
                    }
                }
                number(strings.ledger("entry.amount"), draft: $draft.amount, suffix: currency,
                       rules: Self.amountRules, scale: moneyScale, focus: $amountFocused, field: .amount,
                       id: "investment-entry-amount")
            } else if draft.operation.isTrade {
                number(strings.investment(draft.operation == .buy ? "entry.purchaseAmount" : "entry.saleProceeds"),
                       draft: $draft.amount, suffix: currency, rules: Self.amountRules, scale: moneyScale,
                       focus: $amountFocused, field: .amount, id: "investment-entry-amount")
                if let request = tradeQuoteRequest {
                    QuoteAmountAssistant(paths: paths, request: request, amountA: $draft.quantity,
                                         amountB: $draft.amount, strings: strings)
                }
                number(strings.ledger("entry.fee"), draft: $draft.fee, suffix: currency,
                       rules: Self.amountRules, scale: moneyScale, focus: $feeFocused, field: .fee,
                       id: "investment-entry-fee")
            }
            if draft.operation == .existing || (draft.operation == .adjust && draft.adding) {
                number(strings.investment(draft.operation == .existing ? "entry.unitCost" : "entry.adjustUnitCost"),
                       draft: $draft.cost, suffix: currency, rules: Self.costRules, scale: 8,
                       focus: $costFocused, field: .cost, id: "investment-entry-cost")
                if draft.operation == .adjust {
                    Text(strings.investment("entry.adjustUnitCostHint"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !draft.operation.movesCash {
                Text(strings.investment("entry.nonCash")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var moneyScale: Int { currency == "JPY" || currency == "KRW" ? 0 : 2 }

    @ViewBuilder private var dateFields: some View {
        if let correction, let calendar = options.calendar {
            let date = Self.instant(correction.original.effectiveAt) ?? draft.date
            LabeledContent(strings.ledger("entry.date"), value: timeLabel(date, calendar: calendar))
                .accessibilityIdentifier("investment-entry-date")
        } else if let calendar = options.calendar, let start = calendar.day(options.historyStartDate),
           let today = calendar.day(options.today), start <= today {
            VStack(alignment: .leading, spacing: 9) {
                row(.date) {
                    LedgerDateField(title: strings.ledger("entry.date"), date: Binding(
                        get: { calendar.calendar.startOfDay(for: draft.date) },
                        set: { day in
                            guard !calendar.calendar.isDate(day, inSameDayAs: draft.date) else { return }
                            draft.date = day
                            draft.exactTime = nil
                        }
                    ), bounds: start...today, dates: calendar, strings: strings, clock: { today },
                       accessibilityID: "investment-entry-date")
                    .focused($focus, equals: .date)
                }
                row(.time) {
                    LedgerLocalTimeField(title: strings.ledger("entry.time"), time: Binding(
                        get: { draft.time },
                        set: { time in
                            guard time != draft.time else { return }
                            draft.time = time
                            draft.exactTime = nil
                        }
                    ), precision: .second, strings: strings, accessibilityID: "investment-entry-time")
                    .focused($focus, equals: .time)
                }
                LabeledContent("") {
                    Button(strings.ledger("entry.clearDateTime")) {
                        let now = Date()
                        draft.date = now
                        draft.time = calendar.localTime(at: now)
                        draft.exactTime = Self.iso(now)
                    }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("investment-entry-now")
                }
            }
            .environment(\.calendar, calendar.calendar)
            .environment(\.timeZone, calendar.calendar.timeZone)
        }
    }

    private func accountRow(_ title: String, accounts: [LedgerAccountRecord], selection: Binding<String?>,
                            field: Field, id: String) -> some View {
        row(field) {
            if correction == nil, field == .account, let lock = accountID,
               let record = accounts.first(where: { $0.id == lock }) {
                LabeledContent(title, value: record.account.name)
                    .accessibilityIdentifier(id)
            } else {
                LabeledContent(title) {
                    EntitySearchPicker.account(title: title, accounts: accounts, selection: selection, strings: strings,
                                               accessibilityID: id, includeCurrency: true)
                        .focused($focus, equals: field)
                        .disabled(accounts.isEmpty)
                }
            }
        }
    }

    private func instrumentRow(_ title: String, instruments: [LedgerFormContext.Instrument], selection: Binding<String?>,
                               field: Field, id: String) -> some View {
        row(field) {
            if correction == nil, let lock = instrumentID,
               let item = instruments.first(where: { $0.id == lock }) {
                LabeledContent(title, value: item.displayName ?? strings.text(.unavailable))
                    .accessibilityIdentifier(id)
            } else {
                LabeledContent(title) {
                    EntitySearchPicker.instrument(title: title, instruments: instruments, selection: selection,
                                                  strings: strings, accessibilityID: id, includeCurrency: true)
                        .focused($focus, equals: field)
                        .disabled(instruments.isEmpty)
                }
            }
        }
    }

    private func holdingOption(_ holding: LedgerFormContext.Holding) -> EntitySearchOption? {
        guard let instrument = instrumentOptions.first(where: { $0.id == holding.instrumentId }) else { return nil }
        let account = options.disambiguatedAccount(holding.accountId, fallback: strings.text(.notAvailableMark))
        return EntitySearchOption(id: holding.id, title: instrument.displayName ?? strings.text(.unavailable),
                                  detail: account, searchTerms: instrument.searchTerms)
    }

    private func entity(_ title: String, options: [EntitySearchOption], selection: Binding<String?>,
                        field: Field, id: String, artwork: ((EntitySearchOption) -> EntityIcon.Artwork?)? = nil) -> some View {
        row(field) {
            let lock: String? = switch field {
            case .account: accountID
            case .instrument: instrumentID
            case .holding: holdingID
            default: nil
            }
            if correction == nil, let lock, let option = options.first(where: { $0.id == lock }) {
                LabeledContent(title, value: option.title)
                    .accessibilityIdentifier(id)
            } else {
                LabeledContent(title) {
                    EntitySearchPicker(title: title, options: options, selection: selection, strings: strings,
                                       accessibilityID: id, optionArtwork: artwork)
                        .focused($focus, equals: field)
                        .disabled(options.isEmpty)
                }
            }
        }
    }

    private func number(_ title: String, draft: Binding<String>, suffix: String, rules: DecimalDraftRules, scale: Int,
                        focus: FocusState<Bool>.Binding, field: Field, id: String) -> some View {
        row(field) {
            ExactAmountField(title: title, draft: draft, currency: suffix, rules: rules, displayFractionDigits: scale,
                             showError: false, focus: focus, strings: strings, accessibilityID: id)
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
            FormIssueBanner(message: issue.message, id: "investment-entry-error", focus: $issueFocused)
        }
    }

    private var footer: some View {
        ReviewFooter(strings: strings, id: "investment-entry", reviewing: plan != nil, busy: work != nil,
                     uncertain: uncertain, canPreview: canPreview, confirmationFocus: $confirmFocused,
                     cancel: cancel, edit: back, preview: preview, confirm: confirm)
    }

    private var canPreview: Bool { operations.contains(draft.operation) && !sourceAccounts.isEmpty }

    private func review(_ preview: LedgerPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionPanel(style: .inset) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        EntityIcon(artwork: DirectoryIcons.activityKindArtwork(draft.operation.artworkKind), size: 28)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(draft.operation.label(strings)).font(.headline)
                            if let name = instrument?.displayName {
                                Text(name).font(.subheadline.weight(.semibold))
                            }
                            if let calendar = options.calendar, let date = Self.instant(preview.activity.effectiveAt) {
                                Text(timeLabel(date, calendar: calendar))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("investment-entry-review-time")
                            }
                        }
                    }
                    reviewFacts(preview)
                }
            }
            ForEach(Array((preview.review ?? []).enumerated()), id: \.offset) { _, endpoint in
                let account = options.disambiguatedAccount(endpoint.accountId, fallback: endpoint.accountName)
                let endpointLabel = endpoint.target == "account_cash"
                    ? strings.ledger("entry.cashAccount") : strings.investment("entry.holding")
                let heading = account.isEmpty ? endpointLabel : strings.text(.joinedDetails, account, endpointLabel)
                let currency = endpoint.currency
                SectionPanel(style: .inset) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(heading)
                            .font(.subheadline.weight(.semibold))
                        fact(strings.ledger("entry.before"), amount(endpoint.before, currency: currency))
                        fact(strings.ledger("entry.delta"), amount(endpoint.delta, currency: currency),
                             tone: MoneyText.changeTone(for: endpoint.delta))
                        fact(strings.ledger("entry.after"), amount(endpoint.after, currency: currency))
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("investment-entry-review-" + endpoint.target)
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
        .accessibilityIdentifier("investment-entry-review")
    }

    @ViewBuilder private func reviewFacts(_ preview: LedgerPreview) -> some View {
        if let quantity = preview.effects.compactMap(\.quantity).first {
            fact(strings.investment("entry.quantity"), MoneyText.quantity(quantity, unit: quantityUnit, strings: strings), id: "investment-entry-review-quantity")
        }
        if draft.operation.isTrade, let gross = preview.effects.first(where: { $0.role == "principal" })?.money {
            fact(strings.investment(draft.operation == .buy ? "entry.purchaseAmount" : "entry.saleProceeds"),
                 MoneyText.audit(gross, strings: strings), id: "investment-entry-review-gross")
            if let fee = preview.effects.first(where: { $0.role == "fee" })?.money {
                fact(strings.ledger("entry.reviewFee"), MoneyText.audit(fee, strings: strings), id: "investment-entry-review-fee")
            }
            if correction == nil,
               let delta = preview.review?.first(where: { $0.target == "account_cash" && $0.currency == gross.currency })?.delta {
                let net = draft.operation == .buy && delta.hasPrefix("-") ? String(delta.dropFirst()) : delta
                fact(draft.operation == .buy ? strings.ledger("entry.sentTotal") : strings.investment("entry.netProceeds"),
                     amount(net, currency: gross.currency), id: "investment-entry-review-net")
            }
        } else if draft.operation == .dividend, let amount = preview.effects.first?.money {
            fact(strings.ledger("entry.amount"), MoneyText.audit(amount, strings: strings), id: "investment-entry-review-gross")
        }
        if let price = preview.derivedUnitPrice {
            fact(strings.investment(draft.operation.isTrade ? "entry.unitPrice" : "entry.unitCost"),
                 amount(price, currency: currency), id: "investment-entry-review-cost")
        }
    }

    private func fact(_ title: String, _ value: String, id: String? = nil, tone: ProductTone? = nil) -> some View {
        LabeledContent(title) {
            Text(value)
                .font(.financialAmount(.callout))
                .financialValueTone(tone)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .accessibilityIdentifier(id ?? "investment-entry-review-value")
    }

    private func amount(_ value: String, currency: String?) -> String {
        currency.map { MoneyText.audit(Money(amount: value, currency: $0), strings: strings) }
            ?? MoneyText.quantity(value, unit: quantityUnit, strings: strings)
    }

    private func changeOperation(_ operation: InvestmentEntryOperation) {
        guard operation != draft.operation else { return }
        draft = Draft(operation: operation, accountID: accountID, instrumentID: instrumentID, holdingID: holdingID,
                      date: draft.date, time: draft.time, exactTime: draft.exactTime, note: draft.note)
        completeSelection()
    }

    private func chooseInstrument(_ id: String?) {
        guard id != draft.instrumentID else { return }
        draft.instrumentID = id
        draft.quantity = ""
        draft.amount = ""
        draft.fee = ""
        draft.cost = ""
    }

    private func chooseHolding(_ id: String?) {
        guard id != draft.holdingID else { return }
        draft.holdingID = id
        draft.quantity = ""
        draft.amount = ""
        draft.fee = ""
        draft.cost = ""
        draft.dividendCurrency = nil
        if !destinations.contains(where: { $0.account.id == draft.destinationID }) {
            draft.destinationID = destinations.count == 1 ? destinations.first?.account.id : nil
        }
    }

    private func completeSelection() {
        guard correction == nil else { return }
        if !sourceAccounts.contains(where: { $0.account.id == draft.accountID }) {
            draft.accountID = sourceAccounts.count == 1 ? sourceAccounts.first?.account.id : nil
        }
        if draft.operation.choosesInstrument {
            if !instrumentOptions.contains(where: { $0.id == draft.instrumentID }) {
                draft.instrumentID = instrumentOptions.count == 1 ? instrumentOptions.first?.id : nil
            }
        } else if !holdingOptions.contains(where: { $0.id == draft.holdingID }) {
            let matching = holdingOptions.filter {
                (accountID == nil || $0.accountId == accountID) && (instrumentID == nil || $0.instrumentId == instrumentID)
            }
            draft.holdingID = matching.count == 1 ? matching.first?.id : nil
        }
        if draft.operation == .transfer && draft.destinationID == nil && destinations.count == 1 {
            draft.destinationID = destinations.first?.account.id
        }
    }

    private static func localizedInput(_ value: String?, strings: AppLocalization) -> String {
        (value ?? "").replacingOccurrences(of: ".", with: strings.locale.decimalSeparator ?? ".")
    }

    private func timeLabel(_ date: Date, calendar: LedgerCalendar) -> String {
        strings.civilDate(calendar.label(date)) + " " + calendar.localTime(at: date).wireValue
    }

    private static func iso(_ date: Date) -> String {
        Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date)
    }

    private static func instant(_ value: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value)) ??
            (try? Date.ISO8601FormatStyle().parse(value))
    }

    private func parse(_ raw: String, rules: DecimalDraftRules, allowZero: Bool = false,
                       error: String, field: Field) -> String? {
        guard case .success(let value) = rules.parse(raw, locale: strings.locale),
              allowZero || MoneyText.direction(of: value) > 0 else {
            show(error, at: field)
            return nil
        }
        return value
    }

    private func makeCommand() -> LedgerChangeRequest? {
        let operation = draft.operation
        guard operations.contains(operation) else { return nil }
        if operation.choosesInstrument && !sourceAccounts.contains(where: { $0.account.id == draft.accountID }) {
            show(strings.ledger("entry.requiredAccount"), at: .account)
            return nil
        }
        if !operation.choosesInstrument && selection == nil {
            show(strings.investment("entry.selectHolding"), at: .holding)
            return nil
        }
        guard let instrument else {
            show(strings.investment("entry.selectInstrument"), at: .instrument)
            return nil
        }
        if operation == .transfer && !destinations.contains(where: { $0.account.id == draft.destinationID }) {
            show(strings.ledger("entry.requiredAccount"), at: .destination)
            return nil
        }
        var request = LedgerChangeRequest(kind: operation.command)
        if operation != .dividend {
            guard let quantity = parse(draft.quantity, rules: Self.quantityRules, error: strings.investment("entry.invalidQuantity"),
                                       field: .quantity) else { return nil }
            request.quantity = quantity
        }
        if operation.movesCash {
            guard let amount = parse(draft.amount, rules: Self.amountRules, error: strings.ledger("entry.invalidAmount"),
                                     field: .amount) else { return nil }
            if operation.isTrade {
                request.gross = amount
                request.grossCurrency = currency
                if !draft.fee.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    guard let fee = parse(draft.fee, rules: Self.amountRules, allowZero: true,
                                          error: strings.ledger("entry.invalidAmount"), field: .fee) else { return nil }
                    if MoneyText.direction(of: fee) > 0 { request.fee = fee; request.feeCurrency = currency }
                }
            } else {
                request.amount = amount
                request.currency = currency
            }
        }
        if operation == .existing || (operation == .adjust && draft.adding && !draft.cost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            guard let cost = parse(draft.cost, rules: Self.costRules, allowZero: true,
                                   error: strings.investment("entry.costRequired"), field: .cost) else { return nil }
            request.unitCost = cost
        }
        switch operation {
        case .buy, .sell:
            request.side = operation.rawValue
            request.settlementAccountId = operation == .buy ? draft.accountID : selection?.accountId
            request.instrumentId = instrument.id
            if operation == .sell {
                request.holdingId = selection?.id
            } else if let holdingID, correction == nil {
                guard eligibleHoldings.contains(where: { $0.id == holdingID }) else {
                    show(strings.investment("entry.selectHolding"), at: .instrument)
                    return nil
                }
                request.holdingId = holdingID
            } else if correction != nil {
                let matches = eligibleHoldings.filter { $0.accountId == draft.accountID && $0.instrumentId == instrument.id }
                guard let holding = matches.first(where: { $0.id == correction?.draft.holdingId }) ?? matches.first else {
                    show(strings.investment("entry.selectHolding"), at: .instrument)
                    return nil
                }
                request.holdingId = holding.id
            }
        case .dividend:
            request.holdingId = selection?.id
        case .existing:
            request.accountId = draft.accountID
            request.instrumentId = instrument.id
            request.currency = instrument.quoteCurrency
        case .transfer:
            request.fromHoldingId = selection?.id
            if correction != nil {
                request.toHoldingId = destinationPosition(draft.destinationID)?.id
            } else {
                request.toAccountId = draft.destinationID
            }
        case .adjust:
            request.holdingId = selection?.id
            request.added = draft.adding
        }
        let note = draft.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty { request.note = note }
        if let exactTime = draft.exactTime {
            request.effectiveAt = exactTime
        } else if let calendar = options.calendar {
            request.effectiveLocalDate = calendar.label(draft.date)
            request.effectiveLocalTime = draft.time.wireValue
        } else {
            show(strings.ledger("entry.invalidDateTime"), at: .date)
            return nil
        }
        return request
    }

    private func preview() {
        guard work == nil, plan == nil else { return }
        issue = nil
        guard var command = makeCommand() else { return }
        command.reconciliationLink = reconciliation
        guard lifecycle.beginPreview() else { return }
        Task { @MainActor in
            do {
                let operation = reconciliation != nil ? "record_reconciliation" : (correction == nil ? "record" : "fix")
                let review = try await LedgerClient.preview(paths, operation: operation,
                                                      activityID: correction?.original.id, command: command)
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
                let stale = code(error) == "stale_preview"
                let recovered = lifecycle.rejectConfirmation(definitively: stale || error is LedgerFieldFailure)
                if recovered {
                    discard(plan)
                    if stale { show(strings.ledger("entry.stale")) }
                    else { showPreviewError(error) }
                } else {
                    show(strings.ledger("entry.confirmError"))
                }
            }
        }
    }

    private func code(_ error: Error) -> String? {
        if let failure = error as? LedgerFieldFailure { return failure.code }
        if case LedgerFailure.backend(let code) = error { return code }
        return nil
    }

    private func showPreviewError(_ error: Error) {
        switch code(error) {
        case "insufficient_quantity":
            show(strings.investment("entry.insufficientQuantity"), at: .quantity)
            return
        case "insufficient_balance":
            show(strings.ledger("entry.insufficientFunds"), at: .amount)
            return
        case "cost_basis_required":
            if draft.operation == .adjust && !draft.adding {
                show(strings.investment("costUnavailable"), at: .holding)
            } else {
                show(strings.investment("entry.costRequired"), at: .cost)
            }
            return
        default: break
        }
        guard let failure = error as? LedgerFieldFailure else {
            show(strings.ledger("entry.previewError"))
            return
        }
        switch failure.field {
        case "accountId", "settlementAccountId":
            if draft.operation.choosesInstrument {
                show(strings.ledger("entry.requiredAccount"), at: .account)
            } else {
                show(strings.investment("entry.selectHolding"), at: .holding)
            }
        case "toAccountId", "toHoldingId":
            show(strings.ledger("entry.requiredAccount"), at: .destination)
        case "holdingId", "fromHoldingId":
            show(strings.investment("entry.selectHolding"), at: .holding)
        case "instrumentId":
            if draft.operation.choosesInstrument {
                show(strings.investment("entry.selectInstrument"), at: .instrument)
            } else {
                show(strings.investment("entry.selectHolding"), at: .holding)
            }
        case "quantity":
            show(strings.investment("entry.invalidQuantity"), at: .quantity)
        case "amount", "gross":
            show(strings.ledger("entry.invalidAmount"), at: .amount)
        case "fee":
            show(strings.ledger("entry.invalidAmount"), at: .fee)
        case "unitCost", "unitPrice":
            show(strings.investment("entry.costRequired"), at: .cost)
        case "effectiveAt":
            show(strings.ledger("entry.invalidDateTime"), at: .date)
        case "date", "effectiveLocalDate":
            show(strings.ledger("entry.invalidDateTime"), at: .date)
        case "time", "effectiveLocalTime":
            show(strings.ledger("entry.invalidDateTime"), at: .time)
        case "note":
            show(strings.ledger("entry.previewError"), at: .note)
        default:
            show(strings.ledger("entry.previewError"))
        }
    }

    private func show(_ message: String, at field: Field? = nil) {
        issue = Issue(field: field, message: message)
        if work == nil { focusIssue(field) }
    }

    private func focusIssue(_ field: Field?) {
        switch field {
        case .quantity: quantityFocused = true
        case .amount: amountFocused = true
        case .fee: feeFocused = true
        case .cost: costFocused = true
        default: focus = field
        }
        issueFocused = true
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
        guard work == nil, !uncertain else { return }
        back()
        dismiss()
    }
}
