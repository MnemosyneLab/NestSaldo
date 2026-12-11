import SwiftUI

extension AppLocalization {
    func product(_ key: String) -> String { account("product." + key) }
}

struct AccountProductsPanel: View {
    let paths: LedgerPaths
    let account: LedgerAccount
    let options: AccountFormContext
    let revision: Int
    let strings: AppLocalization
    let didChange: () -> Void

    private struct Request: Identifiable {
        let id = UUID()
        let productID: String?
    }

    @State private var products: [AccountProductDetail]?
    @State private var failed = false
    @State private var refresh = 0
    @State private var request: Request?

    var body: some View {
        if !account.archived || products?.isEmpty == false || failed {
            SectionPanel {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(strings.product("title")).font(.headline)
                        Spacer()
                        if products != nil, !account.archived {
                            Button(strings.product("add"), systemImage: "plus") { request = Request(productID: nil) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .accessibilityIdentifier("account-product-add")
                        }
                    }
                    if failed {
                        InlineErrorBanner(message: strings.account("tools.error"), retryTitle: strings.text(.retry)) {
                            refresh += 1
                        }
                    }
                    if let products, products.isEmpty {
                        PanelEmptyState(title: strings.product("empty"), symbol: "tray")
                    } else if let products {
                        AlternatingRows(products, interactive: true) { detail in
                            Button {
                                request = Request(productID: detail.id)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(detail.product.name).font(.callout.weight(.medium))
                                        let due = detail.product.maturityOn.map(strings.civilDate)
                                        Text([strings.product("state." + detail.product.displayState), due]
                                            .compactMap { $0 }.joined(separator: " · "))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    FinancialValueText(detail.product.currentValue, strings: strings,
                                                       unavailable: strings.text(.unavailable))
                                    Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("account-product-" + detail.id)
                        }
                    } else if !failed {
                        PanelLoadingState(title: strings.account("loading"), minHeight: 68)
                    }
                }
            }
            .accessibilityIdentifier("account-products")
            .sheet(item: $request) { value in
                AccountProductSheet(paths: paths, account: account, options: options, selectedID: value.productID, strings: strings) {
                    refresh += 1
                    didChange()
                }
            }
            .task(id: [account.id, String(revision), String(refresh)]) { await load() }
        } else if account.archived && products == nil {
            Color.clear.frame(height: 0).task { await load() }.accessibilityHidden(true)
        }
    }

    private func load() async {
        failed = false
        do {
            let result: [AccountProductDetail] = try await AccountService.call(paths, .products, "list",
                ProductListRequest(accountId: account.id, includeClosed: true))
            guard !Task.isCancelled else { return }
            products = result
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
        }
    }
}

private struct ProductListRequest: Encodable {
    let accountId: String
    let includeClosed: Bool
}

private struct ProductHistoryRequest: Encodable {
    let productId: String
    let cursor: String?
    let limit = 30
}

private enum ProductLifecycle: String, CaseIterable, Identifiable {
    case settle, interest = "receive_interest", valuation, undo, terms
    var id: Self { self }
}

struct ProductDraft {
    var kind = "term_deposit"
    var currency: String
    var method = "open"
    var name = ""
    var shortName = ""
    var note = ""
    var principal = ""
    var amount = ""
    var cost = ""
    var interest = ""
    var fee = ""
    var annualRate = ""
    var originalRate: String?
    var interestMode = "none"
    var startOn: String
    var maturityOn: String?
    var paidThroughOn: String?
    var transactionAt: Date?
    var cashExcludesProduct = false
    var policy = ProductPolicy()

    var usesSimpleInterest: Bool { interestMode.hasPrefix("simple_") }

    func interestPaidThroughOn(editingTerms: Bool) -> String? {
        guard usesSimpleInterest else { return nil }
        return editingTerms || method == "record_existing" ? (paidThroughOn ?? startOn) : startOn
    }
}

struct AccountProductSheet: View {
    let paths: LedgerPaths
    let account: LedgerAccount
    let options: AccountFormContext
    let selectedID: String?
    let strings: AppLocalization
    let didChange: () -> Void
    let reconciliation: ReconciliationAdjustment.Link?
    let beginReceipt: Bool

    private enum Review {
        case operation(ProductOperationConfirmation, ProductOperationPreview)
        case valuation(ProductValuationConfirmation, ProductValuationReview.Preview)
        case terms(ProductTermsUpdate)
    }

    @Environment(\.dismiss) private var dismiss
    @State private var detail: AccountProductDetail?
    @State private var action: ProductLifecycle?
    @State private var review: Review?
    @State private var history: AccountProductOperations?
    @State private var rows: [AccountProductOperation] = []
    @State private var draft: ProductDraft
    @State private var busy = false
    @State private var uncertain = false
    @State private var issue: String?
    @AccessibilityFocusState private var issueFocused: Bool
    @FocusState private var amountFocused: Bool

    init(paths: LedgerPaths, account: LedgerAccount, options: AccountFormContext, selectedID: String?,
         strings: AppLocalization, reconciliation: ReconciliationAdjustment.Link? = nil, beginReceipt: Bool = false,
         didChange: @escaping () -> Void) {
        self.paths = paths
        self.account = account
        self.options = options
        self.selectedID = selectedID
        self.strings = strings
        self.didChange = didChange
        self.reconciliation = reconciliation
        self.beginReceipt = beginReceipt
        _draft = State(initialValue: ProductDraft(currency: account.defaultCurrency, startOn: options.today))
    }

    var body: some View {
        EditorSheet(title: detail?.product.name ?? strings.product(selectedID == nil ? "add" : "title"),
                    issueField: issue != nil ? "issue" : nil, busy: busy, dismissLocked: busy || uncertain,
                    preferredWidth: 540, scrollHeight: 480) {
            VStack(alignment: .leading, spacing: 13) {
                Text(account.name).font(.callout).foregroundStyle(.secondary)
                if let review {
                    reviewed(review)
                } else if selectedID == nil || action != nil {
                    editor
                } else if let detail {
                    facts(detail)
                } else if busy {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 5)
        } banner: {
            if let issue {
                FormIssueBanner(message: issue, id: "account-product-error", focus: $issueFocused)
            }
        } footer: {
            footer
        }
        .task {
            if let selectedID { await load(selectedID) }
        }
    }

    private func facts(_ detail: AccountProductDetail) -> some View {
        let product = detail.product
        return VStack(alignment: .leading, spacing: 11) {
            Text(strings.product("kind." + product.kind) + " · " + strings.product("state." + product.displayState))
                .font(.headline)
            ResponsiveFormRows {
                VStack(alignment: .leading, spacing: 8) {
                    money("principal", product.principal)
                    money("currentValue", product.currentValue)
                    LabeledContent(strings.product("start"), value: strings.civilDate(product.startOn))
                    if let maturity = product.maturityOn {
                        LabeledContent(strings.product("maturity"), value: strings.civilDate(maturity))
                    }
                    if let rate = product.annualRate {
                        LabeledContent(strings.product("annualRate"), value: MoneyText.ratio(rate, strings: strings))
                    }
                    if let interest = product.maturityInterest { money("maturityInterest", interest) }
                    if let through = product.interestPaidThroughOn {
                        LabeledContent(strings.product("paidThrough"), value: strings.civilDate(through))
                    }
                }
            }
            if let note = product.note, !note.isEmpty { Text(note).textSelection(.enabled) }
            if !account.archived {
                Menu {
                    ForEach(actions(detail)) { action in
                        Button(strings.product("action." + action.rawValue)) { begin(action, product: product) }
                            .accessibilityIdentifier("account-product-" + action.rawValue)
                    }
                } label: {
                    Label(strings.account("actions"), systemImage: "ellipsis.circle")
                }
                .disabled(busy)
                .accessibilityIdentifier("account-product-actions")
            }
            if !rows.isEmpty {
                Divider()
                Text(strings.product("history")).font(.headline)
                AlternatingRows(rows) { row in
                    HStack {
                        Text(strings.product("operation." + row.kind))
                        if row.reversedByOperationId != nil {
                            Text(strings.product("reversed")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(strings.accountDate(row.effectiveAt)).foregroundStyle(.secondary)
                    }
                }
            }
            if history?.next != nil {
                Button(strings.product("more")) { more(product.id) }.disabled(busy)
            }
        }
    }

    private func actions(_ detail: AccountProductDetail) -> [ProductLifecycle] {
        ProductLifecycle.allCases.filter {
            switch $0 {
            case .settle, .interest: detail.permittedActions.contains($0.rawValue)
            case .valuation: detail.product.kind == "locked_product" && detail.product.state == "open"
            case .undo: history?.undo.allowed == true
            case .terms: true
            }
        }
    }

    private var editor: some View {
        ResponsiveFormRows {
            VStack(alignment: .leading, spacing: 11) {
                if let action { Text(strings.product("action." + action.rawValue)).font(.headline) }
                if selectedID == nil {
                    picker("kind", choice: $draft.kind, choices: ["term_deposit", "locked_product"])
                    picker("method", choice: $draft.method, choices: ["open", "record_existing"])
                    LabeledContent(strings.product("currency")) {
                        EntitySearchPicker.currency(title: strings.product("currency"), codes: options.currencies,
                                                    selection: $draft.currency, fallback: account.defaultCurrency,
                                                    strings: strings, accessibilityID: "account-product-currency",
                                                    allowsClearing: false)
                    }
                    moneyField("principal", $draft.principal)
                    if draft.method == "record_existing" {
                        moneyField("currentValue", $draft.amount)
                        moneyField("cost", $draft.cost)
                        Toggle(strings.product("cashExcludes"), isOn: $draft.cashExcludesProduct)
                            .accessibilityIdentifier("account-product-cash-excludes")
                    }
                    termsFields
                    if draft.method == "open" { transactionFields }
                } else if let action, let detail {
                    operationFields(action, detail)
                }
            }
        }
        .disabled(busy)
    }

    private var termsFields: some View {
        Group {
            text("name", $draft.name)
            text("shortName", $draft.shortName)
            if action == .terms {
                LabeledContent(strings.product("start"), value: strings.civilDate(draft.startOn))
                    .accessibilityIdentifier("account-product-fixed-start")
            } else {
                date("start", Binding(get: { draft.startOn }, set: { draft.startOn = $0 ?? options.today }), optional: false)
            }
            if detail?.product.state == "open" || detail == nil {
                date("maturity", $draft.maturityOn)
                if draft.kind == "term_deposit" {
                    picker("interest", choice: $draft.interestMode, choices: ["none", "manual_maturity_amount", "simple_act_365", "simple_act_360"])
                    if draft.usesSimpleInterest {
                        if let rate = draft.originalRate {
                            LabeledContent(strings.product("currentRate"), value: MoneyText.ratio(rate, strings: strings))
                        }
                        rateField("annualRate", $draft.annualRate)
                        if action == .terms || draft.method == "record_existing" {
                            date("paidThrough", Binding(get: { draft.interestPaidThroughOn(editingTerms: action == .terms) },
                                                        set: { draft.paidThroughOn = $0 }), optional: false)
                        }
                    }
                    if draft.interestMode == "manual_maturity_amount" { moneyField("maturityInterest", $draft.interest) }
                }
                DisclosureGroup(strings.product("rules")) { policyFields }
            } else {
                Text(strings.product("closedMetadata")).font(.caption).foregroundStyle(.secondary)
            }
            text("note", $draft.note)
        }
    }

    private var policyFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            picker("access", choice: Binding(get: {
                draft.kind == "term_deposit" && draft.policy.accessKind == "on_request" ? "on_date" : draft.policy.accessKind
            }, set: { draft.policy.accessKind = $0 }), choices: draft.kind == "term_deposit"
                ? ["on_date", "unknown", "excluded"] : ["on_request", "on_date", "unknown", "excluded"])
            if draft.kind == "locked_product" && ["on_date", "on_request"].contains(draft.policy.accessKind) {
                date("unlock", $draft.policy.unlockOn)
            }
            if !["unknown", "excluded"].contains(draft.policy.accessKind) {
                text("settlementDays", optionalInt($draft.policy.settlementDays))
                settlementBasis("basis", selection: $draft.policy.dayBasis)
                date("receiptDate", $draft.policy.receiptOnOverride)
                text("exitFee", optionalText($draft.policy.normalExitFee))
            }
            picker("early", choice: $draft.policy.earlyKind, choices: ["not_allowed", "allowed", "unknown"])
            if draft.policy.earlyKind == "allowed" {
                text("earlyDays", optionalInt($draft.policy.earlySettlementDays))
                settlementBasis("earlyBasis", selection: $draft.policy.earlyDayBasis)
                text("earlyFee", optionalText($draft.policy.earlyFee))
                picker("earlyAmount", choice: Binding(get: { draft.policy.earlyAmountMode ?? "current_value" },
                    set: { draft.policy.earlyAmountMode = $0 }), choices: ["current_value", "fixed_gross"])
                if draft.policy.earlyAmountMode == "fixed_gross" { text("earlyGross", optionalText($draft.policy.earlyGrossAmount)) }
            }
        }
        .padding(.top, 5)
    }

    @ViewBuilder private func operationFields(_ action: ProductLifecycle, _ detail: AccountProductDetail) -> some View {
        switch action {
        case .terms:
            termsFields
        case .settle:
            let isDeposit = detail.product.kind == "term_deposit"
            moneyField(isDeposit ? "returnedPrincipal" : "gross", $draft.amount,
                       title: beginReceipt && !isDeposit ? strings.checks("actualGross") : nil)
            if detail.product.kind == "term_deposit" { moneyField("receivedInterest", $draft.interest) }
            moneyField("fee", $draft.fee, title: beginReceipt ? strings.checks("actualFee") : nil)
            transactionFieldsWithoutFee
        case .interest:
            moneyField("receivedInterest", $draft.amount)
            if detail.product.interestMode.hasPrefix("simple_") { date("paidThrough", $draft.paidThroughOn) }
            if detail.product.interestMode == "manual_maturity_amount" { moneyField("remaining", $draft.interest) }
            transactionFieldsWithoutFee
        case .valuation:
            moneyField("currentValue", $draft.amount)
        case .undo:
            if let previous = history?.undo.operation {
                Text(strings.product("operation." + previous.kind))
                Text(strings.accountDate(previous.effectiveAt)).foregroundStyle(.secondary)
            }
        }
    }

    private var transactionFields: some View {
        Group {
            moneyField("fee", $draft.fee)
            transactionFieldsWithoutFee
        }
    }

    private var transactionFieldsWithoutFee: some View {
        DisclosureGroup(strings.product("transactionTime")) {
            if let calendar = options.calendar, let today = calendar.day(options.today),
               let first = calendar.day("1900-01-01"),
               let day = calendar.calendar.dateInterval(of: .day, for: today) {
                LedgerDateTimeField(title: strings.ledger("entry.date"), selection: $draft.transactionAt,
                                    dates: calendar, strings: strings, clock: Date.init, precision: .second,
                                    accessibilityID: "account-product-transaction-time", lowerBound: first,
                                    upperBound: day.end.addingTimeInterval(-1), allowsClear: true)
            }
        }
    }

    private func text(_ key: String, _ field: Binding<String>, title: String? = nil) -> some View {
        let label = title ?? strings.product(key)
        return LabeledContent(label) {
            TextField(label, text: field).labelsHidden().accessibilityIdentifier("account-product-field-" + key)
        }
    }

    private func moneyField(_ key: String, _ field: Binding<String>, title: String? = nil) -> some View {
        let label = title ?? strings.product(key)
        let fractionDigits = (draft.currency == "JPY" || draft.currency == "KRW") ? 0 : 2
        return ExactAmountField(title: label, draft: field, currency: draft.currency,
                                rules: DecimalDraftRules(allowsNegative: false, integerDigits: 12, fractionDigits: 4),
                                displayFractionDigits: fractionDigits, showError: false,
                                focus: $amountFocused, strings: strings,
                                accessibilityID: "account-product-field-" + key)
    }

    private func rateField(_ key: String, _ field: Binding<String>) -> some View {
        ExactAmountField(title: strings.product(key), draft: field, currency: "%",
                         rules: DecimalDraftRules(allowsNegative: false, integerDigits: 4, fractionDigits: 8),
                         displayFractionDigits: 4, showError: false,
                         focus: $amountFocused, strings: strings,
                         accessibilityID: "account-product-field-" + key)
    }

    private func picker(_ field: String, choice: Binding<String>, choices: [String]) -> some View {
        FormPickerRow(title: strings.product(field), selection: choice, options: choices,
                      accessibilityID: "account-product-field-" + field) {
            strings.product(field + "." + $0)
        }
    }

    private func settlementBasis(_ field: String, selection: Binding<String?>) -> some View {
        picker(field, choice: Binding(get: { selection.wrappedValue ?? "calendar" }, set: { selection.wrappedValue = $0 }),
               choices: ["calendar", "weekdays"])
    }

    @ViewBuilder private func date(_ key: String, _ selection: Binding<String?>, optional: Bool = true) -> some View {
        if let calendar = options.calendar, let today = calendar.day(options.today),
           let first = calendar.day("1900-01-01"), let last = calendar.day("9999-12-31") {
            LedgerDateField(title: strings.product(key), selection: Binding(
                get: { selection.wrappedValue.map { calendar.day($0) ?? today } ?? (optional ? nil : today) },
                set: { selection.wrappedValue = $0.map(calendar.label) }
            ), dates: calendar, strings: strings, clock: { today },
                accessibilityID: "account-product-date-" + key, lowerBound: first,
                upperBound: key == "start" || key == "paidThrough" ? today : last,
                allowsClear: optional)
        }
    }

    private func optionalText(_ field: Binding<String?>) -> Binding<String> {
        Binding(get: { field.wrappedValue ?? "" }, set: { field.wrappedValue = $0.isEmpty ? nil : $0 })
    }

    private func optionalInt(_ field: Binding<Int?>) -> Binding<String> {
        Binding(get: { field.wrappedValue.map(String.init) ?? "" }, set: { field.wrappedValue = Int($0) })
    }

    private func money(_ key: String, _ value: Money?) -> some View {
        LabeledContent(strings.product(key)) {
            FinancialValueText(value, strings: strings, role: .body, unavailable: strings.text(.unavailable))
        }
    }

    @ViewBuilder private func reviewed(_ review: Review) -> some View {
        Text(strings.reviewAction(.title)).font(.headline).accessibilityIdentifier("account-product-review")
        switch review {
        case .operation(_, let preview):
            Text(strings.civilDate(preview.localDate)).foregroundStyle(.secondary)
            SectionPanel(style: .inset) {
                VStack(alignment: .leading, spacing: 8) {
                    if !preview.cashBefore.isEmpty || !preview.cashAfter.isEmpty {
                        moneyList("cashBefore", preview.cashBefore)
                        moneyList("cashAfter", preview.cashAfter)
                    }
                    money("before", preview.productBefore)
                    money("after", preview.productAfter)
                    money("netWorth", preview.netWorthDelta)
                }
            }
            let notices = (preview.warnings ?? []) + (preview.assumptions ?? [])
            if !notices.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    StatusBadge(label: strings.product("reviewWarnings"), symbol: "exclamationmark.triangle", tone: .warning)
                    ForEach(notices, id: \.self) { note in
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let missing = preview.missingFields, !missing.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.product("reviewMissing")).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    Text(missing.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
            }
        case .valuation(_, let preview):
            SectionPanel(style: .inset) {
                VStack(alignment: .leading, spacing: 8) {
                    money("before", preview.currentValueBefore)
                    money("after", preview.currentValueAfter)
                    money("netWorth", preview.netWorthDelta)
                }
            }
        case .terms(let request):
            SectionPanel(style: .inset) {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent(strings.product("name"), value: request.terms.name)
                    LabeledContent(strings.product("start"), value: strings.civilDate(request.terms.startOn))
                    if let maturity = request.terms.maturityOn {
                        LabeledContent(strings.product("maturity"), value: strings.civilDate(maturity))
                    }
                }
            }
            Text(strings.product("reviewTerms")).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func moneyList(_ key: String, _ values: [Money]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(strings.product(key)).font(.subheadline.weight(.semibold))
            ForEach(values, id: \.currency) { value in
                FinancialValueText(value, strings: strings, role: .body)
            }
        }
    }

    private var footer: some View {
        let isEditing = review != nil || selectedID == nil || action != nil
        return HStack {
            Button(isEditing ? strings.catalog("catalog.cancel") : strings.catalog("catalog.ledger.done")) { dismiss() }
                .keyboardShortcut(.cancelAction).disabled(busy || uncertain)
                .accessibilityIdentifier("account-product-close")
            if !uncertain && (review != nil || (!beginReceipt && action != nil)) {
                Button(strings.reconciliation("back")) {
                    issue = nil
                    if review != nil { review = nil } else { action = nil }
                }
                .disabled(busy).accessibilityIdentifier("account-product-back")
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            if let review {
                Button(strings.reviewAction(uncertain ? .retryConfirm : .confirm)) { confirm(review) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(busy)
                    .accessibilityIdentifier("account-product-confirm")
            } else if selectedID == nil || action != nil {
                Button(strings.reviewAction(.preview), action: preview)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(busy)
                    .accessibilityIdentifier("account-product-preview")
            } else if let selectedID, detail == nil && !busy {
                Button(strings.text(.retry)) { Task { await load(selectedID) } }
            }
        }
    }

    private func begin(_ action: ProductLifecycle, product: AccountProduct) {
        issue = nil
        self.action = action
        draft = ProductDraft(currency: product.currency, startOn: product.startOn)
        draft.kind = product.kind
        if action == .terms {
            draft.name = product.name
            draft.shortName = product.shortName ?? ""
            draft.note = product.note ?? ""
            draft.maturityOn = product.maturityOn
            draft.interestMode = product.interestMode
            draft.originalRate = product.annualRate
            draft.interest = localized(product.maturityInterest?.amount)
            draft.paidThroughOn = product.interestPaidThroughOn
            draft.policy = product.policy.input
            draft.policy.normalExitFee = product.policy.normalExitFee.map { localized($0.amount) }
            draft.policy.earlyFee = product.policy.earlyFee.map { localized($0.amount) }
            draft.policy.earlyGrossAmount = product.policy.earlyGrossAmount.map { localized($0.amount) }
        } else if action == .settle {
            if !beginReceipt {
                draft.amount = localized(product.kind == "term_deposit" ? product.principal.amount : product.currentValue?.amount)
                draft.interest = "0"
                draft.fee = "0"
            }
        } else if action == .valuation {
            draft.amount = localized(product.currentValue?.amount)
        }
    }

    private func localized(_ exact: String?) -> String { AccountService.decimalCodec(strings: strings).draft(exact) }

    private func terms() throws -> ProductTerms {
        let rate = draft.usesSimpleInterest
        let editableRate = rate ? try number(draft.annualRate, maximum: 8) : nil
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return try ProductTerms(kind: draft.kind, name: name.isEmpty && draft.kind == "term_deposit"
            ? strings.product("kind.term_deposit") : name, startOn: draft.startOn, interestMode: draft.interestMode,
            shortName: draft.shortName, note: draft.note, maturityOn: draft.maturityOn,
            annualRate: rate && editableRate == nil ? draft.originalRate : nil, annualRatePercent: editableRate,
            maturityInterest: draft.interestMode == "manual_maturity_amount" ? number(draft.interest) : nil,
            interestPaidThroughOn: draft.interestPaidThroughOn(editingTerms: action == .terms))
    }

    private func policy() throws -> ProductPolicy {
        var value = draft.policy
        if draft.kind == "term_deposit" && !["unknown", "excluded"].contains(value.accessKind) {
            value.accessKind = "on_date"
            value.unlockOn = draft.maturityOn
        }
        if ["unknown", "excluded"].contains(value.accessKind) { value.unlockOn = nil }
        value.normalExitFee = try number(value.normalExitFee)
        if value.earlyKind == "allowed" {
            value.earlyFee = try number(value.earlyFee)
            value.earlyGrossAmount = value.earlyAmountMode == "fixed_gross" ? try number(value.earlyGrossAmount) : nil
            value.earlyDayBasis = value.earlyDayBasis ?? "calendar"
            value.earlyAmountMode = value.earlyAmountMode ?? "current_value"
        } else {
            value.earlyDayBasis = nil
            value.earlyAmountMode = nil
            value.earlyFee = nil
            value.earlyGrossAmount = nil
            value.earlySettlementDays = nil
        }
        return value
    }

    private func number(_ entry: String?, maximum: Int = 4) throws -> String? {
        guard let entry, !entry.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return try AccountService.decimalCodec(maximum: maximum, strings: strings).parse(entry).get()
    }

    private func command() throws -> ProductCommand? {
        let calendar = options.calendar
        let when = draft.transactionAt.flatMap { calendar?.label($0) }
        let time = draft.transactionAt.flatMap { calendar?.localTime(at: $0).wireValue }
        if let product = detail?.product, let action {
            switch action {
            case .settle:
                let deposit = product.kind == "term_deposit"
                return try ProductCommand(kind: "settle", settle: .init(productId: product.id,
                    returnedPrincipal: deposit ? number(draft.amount) : nil, interest: deposit ? number(draft.interest) : nil,
                    grossProceeds: deposit ? nil : number(draft.amount), fee: number(draft.fee),
                    effectiveLocalDate: when, effectiveLocalTime: time))
            case .interest:
                return try ProductCommand(kind: "receive_interest", receiveInterest: .init(productId: product.id,
                    amount: number(draft.amount) ?? "", interestPaidThroughOn: draft.paidThroughOn,
                    remainingInterest: number(draft.interest), effectiveLocalDate: when, effectiveLocalTime: time))
            case .undo:
                return history?.undo.operation.map { ProductCommand(kind: "undo", undo: .init(operationId: $0.id)) }
            default: return nil
            }
        }
        let principal = try number(draft.principal) ?? ""
        if draft.method == "record_existing" {
            let fallback = draft.kind == "term_deposit" ? principal : ""
            return try ProductCommand(kind: "record_existing", recordExisting: .init(
                accountId: account.id, currency: draft.currency, principal: principal,
                totalCostBasis: number(draft.cost) ?? fallback, currentValue: number(draft.amount) ?? fallback,
                cashExcludesProduct: draft.cashExcludesProduct, terms: terms(), policy: policy()))
        }
        return try ProductCommand(kind: "open", open: .init(
            accountId: account.id, currency: draft.currency, principal: principal, openingFee: number(draft.fee),
            effectiveLocalDate: when, effectiveLocalTime: time,
            terms: terms(), policy: policy()))
    }

    private func preview() {
        do { try preparePreview() }
        catch { issue = strings.account("tools.error.amount") }
    }

    private func preparePreview() throws {
        if beginReceipt, action == .settle,
           try (number(draft.amount) == nil || number(draft.fee) == nil ||
            (detail?.product.kind == "term_deposit" && number(draft.interest) == nil)) {
            issue = strings.checks(detail?.product.kind == "term_deposit" ? "actualReceiptRequired" : "actualGrossRequired")
            return
        }
        let mutation = UUID().uuidString.lowercased()
        if action == .terms, let product = detail?.product {
            issue = nil
            let reviewedPolicy = product.state == "open" ? try policy() : product.policy.input
            review = try .terms(.init(reconciliationLink: reconciliation, productId: product.id,
                                  expectedRevision: product.revision, terms: terms(), policy: reviewedPolicy))
        } else if action == .valuation, let product = detail?.product {
            let amount = try number(draft.amount) ?? ""
            run {
                let command = ProductValuationCommand(productId: product.id, amount: amount,
                                                       observedAt: Date().formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                                                       reconciliationLink: reconciliation)
                let result: ProductValuationReview = try await AccountService.call(paths, .products, "preview_valuation", command)
                review = .valuation(.init(command: command, mutationId: mutation,
                                          reviewedStateHash: result.preview.reviewedStateHash, token: result.token), result.preview)
            }
        } else if var command = try command() {
            command.reconciliationLink = reconciliation
            run {
                let result: ProductOperationPreview = try await AccountService.call(paths, .products, "preview", command)
                review = .operation(.init(command: command, mutationId: mutation, reviewedStateHash: result.reviewedStateHash), result)
            }
        }
    }

    private func confirm(_ review: Review) {
        run(confirming: true) {
            switch review {
            case .operation(let request, _):
                let _: ProductOperationReceipt = try await AccountService.call(paths, .products, "confirm", request)
            case .valuation(let request, _):
                let _: ProductOperationReceipt = try await AccountService.call(paths, .products, "confirm_valuation", request)
            case .terms(let request):
                let _: AccountProductDetail = try await AccountService.call(paths, .products, "update_terms", request)
            }
            self.review = nil
            action = nil
            uncertain = false
            NotificationCenter.default.post(name: .taskChecksChanged, object: nil)
            didChange()
            if beginReceipt { return }
            if let selectedID {
                do { try await read(selectedID) }
                catch { issue = AccountService.error(error, strings: strings) }
            } else {
                dismiss()
            }
        }
    }

    private func read(_ id: String) async throws {
        detail = try await AccountService.call(paths, .products, "detail", AccountService.ID(id: id))
        let snapshot: AccountProductOperations = try await AccountService.call(paths, .products, "operations",
                                                                              ProductHistoryRequest(productId: id, cursor: nil))
        history = snapshot
        rows = snapshot.operations
    }

    private func load(_ id: String) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await read(id)
            if beginReceipt, let detail {
                if detail.permittedActions.contains("settle") {
                    begin(.settle, product: detail.product)
                } else {
                    issue = strings.checks("staleUpcoming")
                    NotificationCenter.default.post(name: .taskChecksChanged, object: nil)
                }
            }
        }
        catch { if !Task.isCancelled { issue = AccountService.error(error, strings: strings) } }
    }

    private func more(_ id: String) {
        guard let cursor = history?.next else { return }
        run {
            let page: AccountProductOperations = try await AccountService.call(paths, .products, "operations",
                                                                              ProductHistoryRequest(productId: id, cursor: cursor))
            history = page
            let loaded = Set(rows.map(\.id))
            rows.append(contentsOf: page.operations.filter { !loaded.contains($0.id) })
        }
    }

    private func run(confirming: Bool = false, _ work: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do { try await work() }
            catch {
                if confirming && !AccountService.canReviewAgain(error) {
                    uncertain = true
                } else if confirming {
                    uncertain = false
                    review = nil
                }
                issue = AccountService.error(error, strings: strings)
            }
        }
    }
}
