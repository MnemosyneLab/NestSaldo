import SwiftUI

/// Direct entry points share the same draft and creation flow as Accounts.
struct NewAccountSheet: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    var suggestedType = "bank_account"
    let didSave: (LedgerAccountRecord) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var options: AccountFormContext?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let options {
                AccountEditor(paths: paths, options: options, record: nil, strings: strings,
                              suggestedType: suggestedType, didSave: didSave)
            } else {
                EditorSheet(title: strings.account("edit.createTitle"), issueField: Optional<String>.none,
                            busy: false, dismissLocked: false, preferredWidth: 480, scrollHeight: 445) {
                    if failed {
                        InlineErrorBanner(message: strings.account("edit.optionsLoadError"), retryTitle: strings.text(.retry)) {
                            attempt += 1
                        }
                    } else {
                        ProgressView(strings.text(.ledgerLoading))
                    }
                } banner: {} footer: {
                    Button(strings.directory("cancel")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .task(id: attempt) {
            guard options == nil else { return }
            failed = false
            do {
                options = try await AccountClient.options(paths)
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

struct AccountEditor: View {
    let paths: LedgerPaths
    @State private var options: AccountFormContext
    let record: LedgerAccountRecord?
    let strings: AppLocalization
    let referenceAdded: ((DirectoryEntry, DirectoryKind) -> Void)?
    let didSave: (LedgerAccountRecord) -> Void

    private struct Draft: Equatable {
        var name = ""
        var accountType: String
        var role: String
        var tracking: String
        var currency: String
        var amount = ""
        var openedOn: Date?
        var institutionID: String?
        var groupID: String?
        var iconKey = ""
        var note = ""
        var includeInNetWorth = true
        var ownerIDs: [String] = []
        var customShares = false
        var shares: [String: String] = [:]
    }

    private enum Field: Hashable {
        case name, type, role, tracking, currency, amount, owners, share(String), institution, group, icon, date, note
    }

    private struct Issue: Equatable {
        let field: Field?
        let message: String
    }

    private struct CreateReview {
        let input: AccountCreateRequest
        let shares: [AccountOwnershipPreview]
    }

    private struct NewReference: Identifiable {
        let kind: DirectoryKind
        let data: DirectoryPageData
        var id: DirectoryKind { kind }
    }

    private var amountRules: DecimalDraftRules {
        DecimalDraftRules(allowsNegative: draft.accountType == "credit_card", integerDigits: 12, fractionDigits: 4)
    }
    private static let shareRules = DecimalDraftRules(allowsNegative: false, integerDigits: 3, fractionDigits: 2)

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Field?
    @FocusState private var amountFocused: Bool
    @FocusState private var confirmFocused: Bool
    @AccessibilityFocusState private var errorFocused: Bool
    @State private var draft: Draft
    @State private var detailsExpanded = false
    @State private var issue: Issue?
    @State private var createReview: CreateReview?
    @State private var reference: NewReference?
    @State private var institutionTouched = false
    @State private var createOutcomeUnknown = false
    @State private var busy = false

    init(paths: LedgerPaths, options: AccountFormContext, record: LedgerAccountRecord?,
         strings: AppLocalization, suggestedType: String = "bank_account",
         referenceAdded: ((DirectoryEntry, DirectoryKind) -> Void)? = nil,
         didSave: @escaping (LedgerAccountRecord) -> Void) {
        self.paths = paths
        _options = State(initialValue: options)
        self.record = record
        self.strings = strings
        self.referenceAdded = referenceAdded
        self.didSave = didSave

        let activeMembers = options.members.filter { !$0.archived }
        let initialType = options.accountTypes.contains(suggestedType) ? suggestedType : options.accountTypes.first ?? ""
        let initialCombination = Self.recommended(options.accountCombinations.filter { $0.accountType == initialType })
        var initial = Draft(accountType: initialType, role: initialCombination?.balanceSheetRole ?? "",
                            tracking: initialCombination?.trackingMode ?? "", currency: options.baseCurrency,
                            institutionID: Self.suggestedInstitution(for: initialType, options: options), groupID: options.defaultGroupId,
                            includeInNetWorth: initialCombination?.includeInNetWorth ?? true,
                            ownerIDs: activeMembers.count == 1 ? activeMembers.map(\.id) : [])
        if let record {
            let account = record.account
            initial.name = account.name
            initial.accountType = account.accountType
            initial.role = account.balanceSheetRole
            initial.tracking = account.trackingMode
            initial.currency = account.defaultCurrency
            initial.institutionID = account.institutionId
            initial.groupID = account.groupId
            initial.iconKey = account.iconKey
            initial.note = account.note ?? ""
            initial.includeInNetWorth = account.includeInNetWorth
            initial.ownerIDs = record.ownership.map(\.memberId)
            initial.customShares = Self.hasCustomShares(record.ownership)
            initial.shares = Dictionary(uniqueKeysWithValues: record.ownership.map { share in
                (share.memberId, Self.shareText(share.shareBps, separator: strings.locale.decimalSeparator ?? "."))
            })
        }
        _draft = State(initialValue: initial)
    }

    private var isCreating: Bool { record == nil }
    private var nameLabel: String { strings.text(.previewAccountName) }
    private var amountLabel: String {
        if draft.accountType == "credit_card" { return strings.ledger("entry.cardDebtBasis") }
        if draft.role == "liability" { return strings.account("edit.debt") }
        return strings.account(draft.tracking == "manual_value" ? "edit.value" : "edit.balance")
    }
    private var filteredCombinations: [AccountCombination] {
        options.accountCombinations.filter { $0.accountType == draft.accountType }
    }
    private var roles: [String] {
        var observed: Set<String> = []
        return filteredCombinations.map(\.balanceSheetRole).filter { observed.insert($0).inserted }
    }
    private var trackings: [String] {
        filteredCombinations.filter { $0.balanceSheetRole == draft.role }.map(\.trackingMode)
    }
    private static let commonTypes = ["bank_account", "brokerage", "investment_account", "crypto_exchange", "digital_wallet",
                                      "property", "vehicle", "credit_card", "loan", "other"]
    private var types: [String] {
        guard let current = record?.account else {
            let first = Self.commonTypes.filter(options.accountTypes.contains)
            return first + options.accountTypes.filter { !first.contains($0) }
        }
        let compatible = options.accountCombinations.filter {
            $0.balanceSheetRole == current.balanceSheetRole && $0.trackingMode == current.trackingMode
        }
        return options.accountTypes.filter { type in
            if type == current.accountType { return true }
            if current.holdings && (type == "cash_on_hand") != (current.accountType == "cash_on_hand") { return false }
            return compatible.contains { $0.accountType == type }
        }
    }
    private var ownerOptions: [DirectoryEntry] {
        let retained = Set(record?.ownership.map(\.memberId) ?? [])
        return options.members.filter { !$0.archived || retained.contains($0.id) }
    }
    private var selectedInstitution: DirectoryEntry? {
        options.institutions.first { $0.id == draft.institutionID }
    }
    private var inheritedIconKey: String {
        selectedInstitution?.iconKey ?? options.defaultIconsByType[draft.accountType] ?? "account"
    }
    private var dates: (calendar: LedgerCalendar, range: ClosedRange<Date>)? {
        guard let calendar = options.calendar, let start = calendar.day(options.historyStartDate),
              let today = calendar.day(options.today), start <= today else { return nil }
        return (calendar, start...today)
    }

    var body: some View {
        EditorSheet(title: strings.account(isCreating ? "edit.createTitle" : "edit.title"),
                    issueField: issue?.field, busy: busy, dismissLocked: busy,
                    preferredWidth: 480, scrollHeight: 445) {
            ResponsiveFormRows(fillsControls: createReview == nil) {
                VStack(alignment: .leading, spacing: 15) {
                    if let createReview {
                        SectionPanel(style: .inset) { reviewFields(createReview) }
                    } else {
                        SectionPanel(style: .inset) { basics }
                        SectionPanel(style: .inset) { owners }
                        SectionPanel(style: .inset) { extraOptions }
                    }
                }
                .padding(.vertical, 3)
                .padding(.trailing, 8)
            }
        } banner: {
            issueLabel(at: nil, identifier: "account-editor-error")
        } footer: {
            if isCreating && !createOutcomeUnknown {
                ReviewFooter(strings: strings, id: "account-editor", reviewing: createReview != nil,
                             busy: busy, uncertain: false, canPreview: true, confirmationFocus: $confirmFocused,
                             cancel: { dismiss() }, edit: { createReview = nil }, preview: save,
                             confirm: { if let createReview { confirmCreate(createReview.input) } },
                             previewTitle: strings.ledger("entry.preview"), previewID: "account-editor-save",
                             confirmTitle: strings.account("edit.create"), confirmID: "account-editor-confirm-create")
            } else {
                HStack {
                    Button(strings.directory("cancel")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("account-editor-cancel")
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    if isCreating {
                        Button(strings.account("edit.create")) {}
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("account-editor-confirm-create")
                            .disabled(true)
                    } else {
                        Button(strings.directory("save"), action: save)
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                            .accessibilityIdentifier("account-editor-save")
                    }
                }
                .disabled(busy)
            }
        }
        .onChange(of: createReview != nil) { _, reviewing in confirmFocused = reviewing }
        .onChange(of: draft) { _, _ in issue = nil }
        .defaultFocus($focus, .name)
        .sheet(item: $reference) { request in
            DirectoryEditor(paths: paths, kind: request.kind, existing: nil, data: request.data,
                            strings: strings) { entry in
                options.include(entry, kind: request.kind)
                referenceAdded?(entry, request.kind)
                switch request.kind {
                case .institution:
                    institutionTouched = true
                    draft.institutionID = entry.id
                case .member:
                    if !draft.ownerIDs.contains(entry.id) { draft.ownerIDs.append(entry.id) }
                case .group: draft.groupID = entry.id
                }
            }
        }
    }

    private var basics: some View {
        VStack(alignment: .leading, spacing: 9) {
            LabeledContent(nameLabel) {
                TextField(nameLabel, text: $draft.name)
                    .labelsHidden()
                    .accessibilityLabel(nameLabel)
                    .accessibilityIdentifier("account-editor-name")
                    .focused($focus, equals: .name)
            }
            .id(Field.name)
            issueLabel(at: .name, identifier: "account-editor-name-error")

            FormPickerRow(title: strings.account("edit.type"),
                          selection: Binding(get: { draft.accountType }, set: changeType), options: types,
                          accessibilityID: "account-editor-type", optionImage: AccountTypeIcon.menuImage) {
                strings.account("type." + $0)
            }
            .focused($focus, equals: .type)
            .id(Field.type)
            issueLabel(at: .type, identifier: "account-editor-type-error")

            let roleLabel = strings.account("edit.role")
            if isCreating && roles.count > 1 {
                FormPickerRow(title: roleLabel, selection: Binding(get: { draft.role }, set: changeRole),
                              options: roles, accessibilityID: "account-editor-role") {
                    strings.account("role." + $0)
                }
                .focused($focus, equals: .role)
                .id(Field.role)
            } else {
                LabeledContent(roleLabel, value: strings.account("role." + draft.role))
                    .accessibilityIdentifier("account-editor-role")
                    .id(Field.role)
            }
            issueLabel(at: .role, identifier: "account-editor-role-error")

            let trackingLabel = strings.account("edit.tracking")
            if isCreating && trackings.count > 1 {
                FormPickerRow(title: trackingLabel, selection: $draft.tracking, options: trackings,
                              accessibilityID: "account-editor-tracking", optionTitle: trackingName)
                    .focused($focus, equals: .tracking)
                    .id(Field.tracking)
            } else {
                LabeledContent(trackingLabel, value: trackingName(draft.tracking))
                    .accessibilityIdentifier("account-editor-tracking")
                    .id(Field.tracking)
            }
            issueLabel(at: .tracking, identifier: "account-editor-tracking-error")
            if isCreating {
                if trackings.count > 1 {
                    let tracking = draft.tracking == "holdings" && draft.accountType == "cash_on_hand" ? "multiCurrencyCash" : draft.tracking
                    let hint = draft.accountType == "bank_account" && draft.tracking == "holdings"
                        ? "edit.bankTrackingHint"
                        : "edit.trackingHelp." + tracking
                    VStack(alignment: .leading, spacing: 3) {
                        Text(strings.account(hint))
                            .fixedSize(horizontal: false, vertical: true)
                        Text(strings.account("edit.trackingLocked"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("account-editor-tracking-help")
                }
                institution
                issueLabel(at: .institution, identifier: "account-editor-institution-error")
            }

            let currencyLabel = strings.account("edit.currency")
            if isCreating {
                LabeledContent(currencyLabel) {
                    EntitySearchPicker.currency(title: currencyLabel, codes: options.currencies,
                                                selection: $draft.currency, fallback: options.baseCurrency,
                                                strings: strings, accessibilityID: "account-editor-currency",
                                                allowsClearing: true)
                    .focused($focus, equals: .currency)
                }
                .id(Field.currency)
            } else {
                LabeledContent(currencyLabel) {
                    CurrencyCodeLabel(code: draft.currency, locale: strings.locale)
                }
                    .accessibilityIdentifier("account-editor-currency")
                    .id(Field.currency)
            }
            issueLabel(at: .currency, identifier: "account-editor-currency-error")

            if isCreating && draft.tracking != "holdings" {
                ExactAmountField(title: amountLabel, draft: $draft.amount, currency: draft.currency,
                                 rules: amountRules,
                                 displayFractionDigits: draft.currency == "JPY" || draft.currency == "KRW" ? 0 : 2,
                                 showError: false, focus: $amountFocused, strings: strings,
                                 accessibilityID: "account-editor-amount")
                    .id(Field.amount)
                issueLabel(at: .amount, identifier: "account-editor-amount-error")
            }
            if isCreating, let dates {
                openingDate(calendar: dates.calendar, range: dates.range)
            }
        }
    }

    private var institution: some View {
        let title = strings.account("edit.institution")
        let preferred = Self.preferredInstitutions(for: draft.accountType)
        let active = options.institutions.filter { !$0.archived }
        let suggested = active.filter { $0.institutionType.map(preferred.contains) == true }
        let remainder = active.filter { !suggested.contains($0) }
        let ordered = suggested + remainder
        let suggestedIDs = Set(suggested.map(\.id))
        return LabeledContent(title) {
            HStack(spacing: 6) {
                EntitySearchPicker.directory(title: title, kind: .institution, entries: ordered, selection: Binding(
                    get: { draft.institutionID },
                    set: { id in
                        institutionTouched = true
                        draft.institutionID = id
                    }
                ), strings: strings, accessibilityID: "account-editor-institution",
                emptySelectionTitle: strings.catalog("catalog.inputNone"),
                entryDetail: { entry in suggestedIDs.contains(entry.id) ? strings.account("edit.suggested") : "" })
                    .focused($focus, equals: .institution)
                addReferenceButton(.institution, field: .institution)
            }
        }
        .id(Field.institution)
    }

    private func addReferenceButton(_ kind: DirectoryKind, field: Field) -> some View {
        let title = strings.directory("add." + kind.rawValue)
        return Button {
            busy = true
            issue = nil
            Task { @MainActor in
                defer { busy = false }
                do {
                    let data = try await DirectoryClient.list(paths: paths, kind: kind, includeArchived: false)
                    reference = NewReference(kind: kind, data: data)
                } catch {
                    present(strings.account("edit.referenceLoadError"), at: field)
                }
            }
        } label: {
            Label(title, systemImage: "plus").labelStyle(.iconOnly)
        }
        .help(title)
        .accessibilityIdentifier("account-editor-add-" + kind.rawValue)
    }

    private static func preferredInstitutions(for type: String) -> [String] {
        switch type {
        case "bank_account", "credit_card": ["bank"]
        case "brokerage": ["brokerage", "bank"]
        case "investment_account": ["brokerage", "bank", "insurer"]
        case "crypto_exchange": ["exchange"]
        case "digital_wallet": ["bank", "exchange"]
        case "loan": ["bank", "government", "employer"]
        case "pension": ["employer", "government", "insurer", "brokerage"]
        case "insurance_policy": ["insurer"]
        default: []
        }
    }

    private static func suggestedInstitution(for type: String, options: AccountFormContext) -> String? {
        for choice in preferredInstitutions(for: type) {
            if let institution = options.institutions.first(where: { !$0.archived && $0.institutionType == choice }) {
                return institution.id
            }
        }
        return options.defaultInstitutionId
    }

    private func reviewFields(_ review: CreateReview) -> some View {
        let value = review.input
        return VStack(alignment: .leading, spacing: 9) {
            Label(strings.account("edit.review"), systemImage: "checkmark.circle")
                .font(.headline)
                .accessibilityIdentifier("account-editor-create-review")
            LabeledContent(nameLabel, value: value.name)
            LabeledContent(strings.account("edit.type")) {
                HStack(spacing: 6) {
                    AccountTypeIcon(type: value.accountType)
                    Text(strings.account("type." + value.accountType))
                }
            }
            LabeledContent(strings.account("edit.tracking"), value: trackingName(value.trackingMode))
            LabeledContent(strings.account("edit.currency"), value: value.defaultCurrency)
            if let institution = options.institutions.first(where: { $0.id == value.institutionId }) {
                LabeledContent(strings.account("edit.institution"), value: institution.name)
            }
            if let group = options.groups.first(where: { $0.id == value.groupId }) {
                LabeledContent(strings.account("edit.group"), value: group.name)
            }
            LabeledContent(strings.account("edit.openedOn"), value: strings.civilDate(value.openedOn ?? options.today))
            if let amount = value.initialAmount {
                LabeledContent(amountLabel) {
                    let opening = Money(amount: amount, currency: value.defaultCurrency)
                    FinancialValueText(MoneyText.audit(opening, strings: strings), role: .body)
                }
            }
            if !value.includeInNetWorth {
                LabeledContent(strings.text(.netWorth)) {
                    StatusBadge(label: strings.account("excluded"), symbol: "eye.slash", tone: .neutral)
                        .font(.caption)
                }
            }
            Divider()
            if review.shares.count > 1 {
                LabeledContent(strings.account("ownership"),
                               value: strings.account(value.ownershipPercentages == nil ? "edit.equalShares" : "edit.byPercentage"))
            }
            ForEach(review.shares) { share in
                if let member = options.members.first(where: { $0.id == share.memberId }) {
                    LabeledContent(member.name) {
                        let percentage = MoneyText.basisPoints(share.shareBps, strings: strings)
                        if let opening = share.openingAmount, review.shares.count > 1 {
                            let amount = MoneyText.audit(opening, strings: strings)
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 8) {
                                    Text(percentage).monospacedDigit()
                                    FinancialValueText(amount, role: .body)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(percentage).monospacedDigit()
                                    FinancialValueText(amount, role: .body)
                                }
                            }
                        } else {
                            Text(percentage).monospacedDigit()
                        }
                    }
                    .accessibilityIdentifier("account-editor-review-share-" + member.id)
                }
            }
        }
    }

    private var owners: some View {
        let title = strings.account("edit.owners")
        let choices = ownerOptions
        let selectedOwners = Binding(
            get: { Set(draft.ownerIDs) },
            set: { draft.ownerIDs = EntitySelectionDraft.orderedIDs($0, preserving: draft.ownerIDs) }
        )
        return VStack(alignment: .leading, spacing: 6) {
            LabeledContent(title) {
                HStack(spacing: 6) {
                    EntitySearchPicker.directory(title: title, kind: .member, entries: choices,
                                                 selection: selectedOwners, strings: strings,
                                                 accessibilityID: "account-editor-owners",
                                                 searchPrompt: strings.account("edit.searchOwners"),
                                                 emptySelectionTitle: strings.account("edit.chooseOwners"),
                                                 selectionCountKey: "catalog.account.edit.ownerCount",
                                                 entryTitle: directoryName, entryDetail: { _ in "" })
                    .focused($focus, equals: .owners)
                    if isCreating || referenceAdded != nil { addReferenceButton(.member, field: .owners) }
                }
            }
            if draft.ownerIDs.count > 1 {
                LabeledContent {
                    Toggle(strings.account("edit.customShares"), isOn: $draft.customShares)
                        .toggleStyle(.checkbox)
                        .accessibilityIdentifier("account-editor-custom-shares")
                } label: {
                    EmptyView()
                }
                if draft.customShares {
                    ForEach(choices.filter { draft.ownerIDs.contains($0.id) }) { member in
                        let name = directoryName(member)
                        LabeledContent(name) { shareInput(member, name: name) }
                            .id(Field.share(member.id))
                    }
                    if let total = enteredShareTotal {
                        LabeledContent(strings.account("edit.shareTotal")) {
                            Text(MoneyText.percentage(NSDecimalNumber(decimal: total.sum).stringValue, strings: strings))
                                .monospacedDigit()
                                .financialValueTone(total.complete && total.sum == 100 ? .success : .warning)
                        }
                    }
                } else {
                    let owners = choices.filter { draft.ownerIDs.contains($0.id) }.map(directoryName)
                    LabeledContent(strings.account("edit.equalShares"),
                                   value: owners.formatted(.list(type: .and).locale(strings.locale)))
                        .accessibilityIdentifier("account-editor-equal-shares")
                }
            }
            issueLabel(at: .owners, identifier: "account-editor-owners-error")
        }
        .id(Field.owners)
    }

    private var enteredShareTotal: (sum: Decimal, complete: Bool)? {
        var total: Decimal = 0
        var parsedCount = 0
        for id in draft.ownerIDs {
            if case .success(let raw) = Self.shareRules.parse(draft.shares[id] ?? "", locale: strings.locale),
               let share = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")) {
                total += share
                parsedCount += 1
            }
        }
        guard parsedCount > 0 else { return nil }
        return (total, parsedCount == draft.ownerIDs.count)
    }

    private func shareInput(_ member: DirectoryEntry, name: String) -> some View {
        HStack(spacing: 4) {
            let label = strings.account("edit.shareFor", name)
            TextField(label, text: Binding(
                get: { draft.shares[member.id] ?? "" },
                set: { draft.shares[member.id] = $0 }
            ))
            .labelsHidden()
            .font(.body.monospacedDigit())
            .multilineTextAlignment(.trailing)
            .frame(width: 60)
            .focused($focus, equals: .share(member.id))
            .accessibilityLabel(label)
            .accessibilityIdentifier("account-editor-owner-share-" + member.id)
            Text("%").foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }

    private var extraOptions: some View {
        DisclosureGroup(strings.account("edit.options"), isExpanded: $detailsExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                if !isCreating {
                    referencePicker(strings.account("edit.institution"), kind: .institution, entries: options.institutions,
                                    retainedID: record?.account.institutionId, selection: $draft.institutionID,
                                    field: .institution, identifier: "account-editor-institution")
                }
                referencePicker(strings.account("edit.group"), kind: .group, entries: options.groups,
                                retainedID: record?.account.groupId, selection: $draft.groupID,
                                field: .group, identifier: "account-editor-group")
                LabeledContent(strings.directory("icon")) {
                    DirectoryIconPicker(available: options.icons, allowBanks: true,
                                        kind: .account(type: draft.accountType, institutionID: draft.institutionID),
                                        inheritedKey: inheritedIconKey,
                                        inheritedArtwork: DirectoryIcons.accountArtwork(inheritedIconKey, type: draft.accountType,
                                            institutionID: draft.institutionID, institutionIconType: selectedInstitution?.automaticInstitutionIconType,
                                            usesTypeIcon: selectedInstitution == nil),
                                        strings: strings, key: $draft.iconKey)
                        .focused($focus, equals: .icon)
                }
                .id(Field.icon)
                issueLabel(at: .icon, identifier: "account-editor-icon-error")
                LabeledContent(strings.account("edit.note")) {
                    TextField(strings.account("edit.note"), text: $draft.note, axis: .vertical)
                        .labelsHidden()
                        .accessibilityLabel(strings.account("edit.note"))
                        .lineLimit(1...3)
                        .focused($focus, equals: .note)
                        .accessibilityIdentifier("account-editor-note")
                }
                .id(Field.note)
                issueLabel(at: .note, identifier: "account-editor-note-error")
                LabeledContent {
                    Toggle(strings.account("edit.include"), isOn: $draft.includeInNetWorth)
                        .toggleStyle(.checkbox)
                        .accessibilityIdentifier("account-editor-net-worth")
                } label: {
                    EmptyView()
                }
            }
            .padding(.vertical, 8)
        }
        .disclosureIdentifier("account-editor-options")
    }

    @ViewBuilder private func referencePicker(_ title: String, kind: DirectoryKind, entries: [DirectoryEntry], retainedID: String?,
                                 selection: Binding<String?>, field: Field, identifier: String) -> some View {
        let available = entries.filter { !$0.archived || $0.id == retainedID }
        LabeledContent(title) {
            HStack(spacing: 6) {
                EntitySearchPicker.directory(title: title, kind: kind, entries: available, selection: selection, strings: strings,
                                             accessibilityID: identifier, emptySelectionTitle: strings.catalog("catalog.inputNone"))
                    .focused($focus, equals: field)
                if isCreating || referenceAdded != nil { addReferenceButton(kind, field: field) }
            }
        }
        .id(field)
        issueLabel(at: field, identifier: identifier + "-error")
    }

    private func openingDate(calendar: LedgerCalendar, range: ClosedRange<Date>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            LedgerDateField(title: strings.account("edit.openedOn"),
                            date: Binding(get: { draft.openedOn ?? range.upperBound }, set: { draft.openedOn = $0 }),
                            bounds: range, dates: calendar, strings: strings, clock: { range.upperBound },
                            accessibilityID: "account-editor-opening-date")
                .focused($focus, equals: .date)
            issueLabel(at: .date, identifier: "account-editor-opening-date-error")
        }
        .id(Field.date)
    }

    @ViewBuilder
    private func issueLabel(at field: Field?, identifier: String) -> some View {
        if let issue, issue.field == field {
            FormIssueBanner(message: issue.message, id: identifier, focus: $errorFocused)
        }
    }

    private static func recommended(_ combinations: [AccountCombination]) -> AccountCombination? {
        guard let first = combinations.first else { return nil }
        let preferredMode: String
        switch first.accountType {
        case "cash_on_hand", "bank_account", "digital_wallet", "receivable", "other":
            preferredMode = "balance"
        default:
            preferredMode = "holdings"
        }
        return combinations.first { $0.balanceSheetRole == first.balanceSheetRole && $0.trackingMode == preferredMode } ?? first
    }

    private static func hasCustomShares(_ shares: [AccountOwnership]) -> Bool {
        guard let min = shares.map(\.shareBps).min(), let max = shares.map(\.shareBps).max() else { return false }
        return max - min > 1
    }

    private static func shareText(_ basisPoints: Int, separator: String) -> String {
        let whole = basisPoints / 100
        let fraction = basisPoints % 100
        if fraction == 0 { return String(whole) }
        if fraction % 10 == 0 { return String(whole) + separator + String(fraction / 10) }
        return String(whole) + separator + String(format: "%02d", fraction)
    }

    private func trackingName(_ tracking: String) -> String {
        strings.accountTracking(tracking, type: draft.accountType)
    }

    private func directoryName(_ entry: DirectoryEntry) -> String {
        entry.archived ? strings.text(.joinedDetails, entry.name, strings.directory("archived")) : entry.name
    }

    private func changeType(_ type: String) {
        guard draft.accountType != type else { return }
        draft.accountType = type
        if isCreating, let combination = Self.recommended(options.accountCombinations.filter { $0.accountType == type }) {
            draft.role = combination.balanceSheetRole
            draft.tracking = combination.trackingMode
            if !institutionTouched { draft.institutionID = Self.suggestedInstitution(for: type, options: options) }
        }
    }

    private func changeRole(_ role: String) {
        draft.role = role
        if let combination = Self.recommended(filteredCombinations.filter { $0.balanceSheetRole == role }) {
            draft.tracking = combination.trackingMode
        }
    }

    private func present(_ message: String, at field: Field?) {
        if let field, [.group, .icon, .note].contains(field) || (field == .institution && !isCreating) { detailsExpanded = true }
        issue = Issue(field: field, message: message)
        if field == .amount {
            amountFocused = true
        } else {
            focus = field
        }
        errorFocused = true
    }

    private func save() {
        guard !busy else { return }
        issue = nil
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            present(strings.account("edit.nameRequired"), at: .name)
            return
        }
        guard !draft.ownerIDs.isEmpty else {
            present(strings.account("edit.ownersRequired"), at: .owners)
            return
        }
        guard let combination = filteredCombinations.first(where: {
            $0.balanceSheetRole == draft.role && $0.trackingMode == draft.tracking
        }) else {
            present(strings.account("edit.invalidCombination"), at: .type)
            return
        }
        var initialAmount: String?
        if isCreating && draft.tracking != "holdings" {
            let input = draft.amount.trimmingCharacters(in: .whitespacesAndNewlines)
            guard case .success(let value) = amountRules.parse(input.isEmpty ? "0" : input, locale: strings.locale) else {
                present(strings.account("edit.amountInvalid"), at: .amount)
                return
            }
            initialAmount = value
        }
        var percentages: [String]?
        if draft.customShares && draft.ownerIDs.count > 1 {
            var values: [String] = []
            for id in draft.ownerIDs {
                guard case .success(let value) = Self.shareRules.parse(draft.shares[id] ?? "", locale: strings.locale),
                      MoneyText.direction(of: value) > 0 else {
                    present(strings.account("edit.invalidShares"), at: .owners)
                    focus = .share(id)
                    return
                }
                values.append(value)
            }
            percentages = values
        }

        let rawNote = draft.note.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = rawNote.isEmpty ? nil : rawNote
        guard let record else {
            let request = AccountCreateRequest(
                name: name, accountType: draft.accountType, balanceSheetRole: draft.role,
                trackingMode: draft.tracking, defaultCurrency: draft.currency,
                institutionId: draft.institutionID, groupId: draft.groupID, note: note,
                openedOn: draft.openedOn.flatMap { options.calendar?.label($0) }, initialAmount: initialAmount,
                includeInNetWorth: draft.includeInNetWorth, includeInPortfolio: combination.includeInPortfolio,
                includeInLiquidAssets: combination.includeInLiquidAssets, ownerIds: draft.ownerIDs,
                ownershipPercentages: percentages, iconKey: draft.iconKey.isEmpty ? nil : draft.iconKey
            )
            busy = true
            Task { @MainActor in
                defer { busy = false }
                do {
                    let shares = try await AccountClient.previewOwnership(paths, input: request)
                    createReview = CreateReview(input: request, shares: shares)
                } catch {
                    presentFailure(error)
                }
            }
            return
        }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let saved = try await AccountClient.update(paths, id: record.account.id,
                    input: updateRequest(record, name: name, note: note, percentages: percentages))
                didSave(saved)
                dismiss()
            } catch {
                presentFailure(error)
            }
        }
    }

    private func confirmCreate(_ request: AccountCreateRequest) {
        guard !busy, !createOutcomeUnknown else { return }
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do {
                let saved = try await AccountClient.create(paths, input: request)
                didSave(saved)
                dismiss()
            } catch let failure as LedgerFieldFailure {
                createReview = nil
                presentFailure(failure)
            } catch {
                createOutcomeUnknown = true
                present(strings.account("edit.createUnknown"), at: nil)
            }
        }
    }

    private func updateRequest(_ record: LedgerAccountRecord, name: String, note: String?, percentages: [String]?) -> AccountUpdateRequest {
        let account = record.account
        let originalIDs = record.ownership.map(\.memberId)
        let originalPercentages = record.ownership.map { Self.shareText($0.shareBps, separator: ".") }
        let sameShares = if let percentages {
            percentages.count == originalPercentages.count && zip(percentages, originalPercentages).allSatisfy { pair in
                let canonical = Locale(identifier: "en_US_POSIX")
                return Decimal(string: pair.0, locale: canonical) == Decimal(string: pair.1, locale: canonical)
            }
        } else {
            !Self.hasCustomShares(record.ownership)
        }
        let ownersChanged = draft.ownerIDs != originalIDs || !sameShares
        return AccountUpdateRequest(
            changesFrom: account, name: name, accountType: draft.accountType,
            institutionId: draft.institutionID, groupId: draft.groupID, note: note,
            includeInNetWorth: draft.includeInNetWorth, ownerIds: ownersChanged ? draft.ownerIDs : nil,
            ownershipPercentages: ownersChanged ? percentages : nil, iconKey: draft.iconKey
        )
    }

    private func presentFailure(_ error: Error) {
        guard let failure = error as? LedgerFieldFailure else {
            present(strings.account("edit.saveError"), at: nil)
            return
        }
        switch failure.field {
        case "name":
            let message = failure.maxLength.map { strings.account("edit.nameLimit", strings.count($0)) }
            present(message ?? strings.account("edit.nameRequired"), at: .name)
        case "ownership", "members":
            let key = failure.code == "not_found" ? "edit.ownerUnavailable" : "edit.invalidShares"
            present(strings.account(key), at: .owners)
        case "institutionId":
            present(strings.account("edit.referenceUnavailable"), at: .institution)
        case "groupId":
            present(strings.account("edit.referenceUnavailable"), at: .group)
        case "iconKey":
            present(strings.directory("invalidIcon"), at: .icon)
        case "openedOn", "startDate":
            present(strings.account("edit.dateInvalid"), at: .date)
        case "amount", "initialAmount":
            present(strings.account("edit.amountInvalid"), at: .amount)
        case "accountType":
            present(strings.account("edit.invalidCombination"), at: .type)
        case "balanceSheetRole":
            present(strings.account("edit.invalidCombination"), at: .role)
        case "trackingMode":
            present(strings.account("edit.invalidCombination"), at: .tracking)
        case "currency", "defaultCurrency":
            present(strings.account("edit.referenceUnavailable"), at: .currency)
        case "note":
            present(strings.account("edit.noteLimit"), at: .note)
        case "accountId" where failure.code == "conflict":
            present(strings.account("edit.archived"), at: nil)
        default:
            present(strings.account("edit.saveError"), at: nil)
        }
    }
}
