import SwiftUI

struct AccountEditor: View {
    let paths: LedgerPaths
    let options: AccountFormContext
    let record: LedgerAccountRecord?
    let strings: AppLocalization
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
        var note = ""
        var includeInNetWorth = true
        var ownerIDs: [String] = []
        var customShares = false
        var shares: [String: String] = [:]
    }

    private enum Field: Hashable {
        case name, type, role, tracking, currency, amount, owners, owner(String), share(String), institution, group, date, note
    }

    private struct Issue: Equatable {
        let field: Field?
        let message: String
    }

    private static let amountRules = DecimalDraftRules(allowsNegative: false, integerDigits: 12, fractionDigits: 4)
    private static let shareRules = DecimalDraftRules(allowsNegative: false, integerDigits: 3, fractionDigits: 2)

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Field?
    @FocusState private var amountFocused: Bool
    @AccessibilityFocusState private var errorFocused: Bool
    @State private var draft: Draft
    @State private var detailsExpanded = false
    @State private var issue: Issue?
    @State private var busy = false

    init(paths: LedgerPaths, options: AccountFormContext, record: LedgerAccountRecord?,
         strings: AppLocalization, didSave: @escaping (LedgerAccountRecord) -> Void) {
        self.paths = paths
        self.options = options
        self.record = record
        self.strings = strings
        self.didSave = didSave

        let activeMembers = options.members.filter { !$0.archived }
        let initialType = options.accountTypes.contains("bank_account") ? "bank_account" : options.accountTypes.first ?? ""
        let initialCombination = Self.recommended(options.accountCombinations.filter { $0.accountType == initialType })
        var initial = Draft(accountType: initialType, role: initialCombination?.balanceSheetRole ?? "",
                            tracking: initialCombination?.trackingMode ?? "", currency: options.baseCurrency,
                            institutionID: options.defaultInstitutionId, groupID: options.defaultGroupId,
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
    private var types: [String] {
        guard let current = record?.account else { return options.accountTypes }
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
    private var currencyOptions: [EntitySearchOption] {
        options.currencies.map { code in
            EntitySearchOption(id: code, title: strings.locale.localizedString(forCurrencyCode: code) ?? code, detail: code)
        }
    }
    private var dates: (calendar: LedgerCalendar, range: ClosedRange<Date>)? {
        guard let calendar = options.calendar, let start = calendar.day(options.historyStartDate),
              let today = calendar.day(options.today), start <= today else { return nil }
        return (calendar, start...today)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(strings.account(isCreating ? "edit.createTitle" : "edit.title"))
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        ResponsiveFormRows { basics }
                        Divider()
                        owners
                        Divider()
                        ResponsiveFormRows { extraOptions }
                    }
                    .padding(.vertical, 3)
                    .padding(.trailing, 8)
                    .disabled(busy)
                }
                .frame(maxHeight: 445)
                .onChange(of: issue) { _, value in
                    if let field = value?.field { proxy.scrollTo(field, anchor: .center) }
                }
            }
            issueLabel(at: nil, identifier: "account-editor-error")
            Divider()
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(strings.directory("cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("account-editor-cancel")
                Button(isCreating ? strings.account("edit.create") : strings.directory("save"), action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("account-editor-save")
            }
            .disabled(busy)
        }
        .padding(20)
        .frame(minWidth: 390, idealWidth: 480, maxWidth: 535)
        .interactiveDismissDisabled(busy)
        .onChange(of: draft) { _, _ in issue = nil }
        .defaultFocus($focus, .name)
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

            LabeledContent(strings.account("edit.type")) {
                Picker(strings.account("edit.type"), selection: Binding(get: { draft.accountType }, set: changeType)) {
                    ForEach(types, id: \.self) { type in
                        Text(strings.account("type." + type)).tag(type)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .focused($focus, equals: .type)
                .accessibilityIdentifier("account-editor-type")
                .id(Field.type)
            }
            issueLabel(at: .type, identifier: "account-editor-type-error")

            let roleLabel = strings.account("edit.role")
            if isCreating && roles.count > 1 {
                LabeledContent(roleLabel) {
                    Picker(roleLabel, selection: Binding(get: { draft.role }, set: changeRole)) {
                        ForEach(roles, id: \.self) { role in
                            Text(strings.account("role." + role)).tag(role)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .focused($focus, equals: .role)
                    .accessibilityIdentifier("account-editor-role")
                    .id(Field.role)
                }
            } else {
                LabeledContent(roleLabel, value: strings.account("role." + draft.role))
                    .accessibilityIdentifier("account-editor-role")
                    .id(Field.role)
            }
            issueLabel(at: .role, identifier: "account-editor-role-error")

            let trackingLabel = strings.account("edit.tracking")
            if isCreating && trackings.count > 1 {
                LabeledContent(trackingLabel) {
                    Picker(trackingLabel, selection: $draft.tracking) {
                        ForEach(trackings, id: \.self) { tracking in
                            Text(trackingName(tracking)).tag(tracking)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .focused($focus, equals: .tracking)
                    .accessibilityIdentifier("account-editor-tracking")
                    .id(Field.tracking)
                }
            } else {
                LabeledContent(trackingLabel, value: trackingName(draft.tracking))
                    .accessibilityIdentifier("account-editor-tracking")
                    .id(Field.tracking)
            }
            issueLabel(at: .tracking, identifier: "account-editor-tracking-error")

            let currencyLabel = strings.account("edit.currency")
            if isCreating {
                LabeledContent(currencyLabel) {
                    EntitySearchPicker(title: currencyLabel, options: currencyOptions, selection: Binding(
                        get: { draft.currency },
                        set: { code in draft.currency = code ?? options.baseCurrency }
                    ), strings: strings, accessibilityID: "account-editor-currency")
                    .focused($focus, equals: .currency)
                }
                .id(Field.currency)
            } else {
                LabeledContent(currencyLabel, value: draft.currency)
                    .accessibilityIdentifier("account-editor-currency")
                    .id(Field.currency)
            }
            issueLabel(at: .currency, identifier: "account-editor-currency-error")

            if isCreating && draft.tracking != "holdings" {
                ExactAmountField(title: amountLabel, draft: $draft.amount, currency: draft.currency,
                                 rules: Self.amountRules,
                                 displayFractionDigits: draft.currency == "JPY" || draft.currency == "KRW" ? 0 : 2,
                                 showError: false, focus: $amountFocused, strings: strings,
                                 accessibilityID: "account-editor-amount")
                    .id(Field.amount)
                issueLabel(at: .amount, identifier: "account-editor-amount-error")
            }
        }
    }

    private var owners: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(strings.account("edit.owners")).font(.headline)
                .accessibilityAddTraits(.isHeader)
            ForEach(ownerOptions) { member in
                ownerRow(member)
            }
            if draft.ownerIDs.count > 1 {
                Toggle(strings.account("edit.customShares"), isOn: $draft.customShares)
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("account-editor-custom-shares")
            }
            issueLabel(at: .owners, identifier: "account-editor-owners-error")
        }
        .id(Field.owners)
    }

    private func ownerRow(_ member: DirectoryEntry) -> some View {
        let name = directoryName(member)
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            ownerToggle(member, name: name)
            Spacer(minLength: 4)
            if draft.customShares && draft.ownerIDs.count > 1 && draft.ownerIDs.contains(member.id) {
                shareInput(member, name: name)
            }
        }
        .id(Field.share(member.id))
    }

    private func ownerToggle(_ member: DirectoryEntry, name: String) -> some View {
        Toggle(name, isOn: Binding(
            get: { draft.ownerIDs.contains(member.id) },
            set: { selected in
                if selected { draft.ownerIDs.append(member.id) }
                else { draft.ownerIDs.removeAll { $0 == member.id } }
            }
        ))
        .toggleStyle(.checkbox)
        .focused($focus, equals: .owner(member.id))
        .accessibilityIdentifier("account-editor-owner-" + member.id)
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
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                    referencePicker(strings.account("edit.institution"), entries: options.institutions,
                                    retainedID: record?.account.institutionId, selection: $draft.institutionID,
                                    field: .institution, identifier: "account-editor-institution")
                    referencePicker(strings.account("edit.group"), entries: options.groups,
                                    retainedID: record?.account.groupId, selection: $draft.groupID,
                                    field: .group, identifier: "account-editor-group")
                }
                if isCreating, let dates {
                    openingDate(calendar: dates.calendar, range: dates.range)
                }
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
                Toggle(strings.account("edit.include"), isOn: $draft.includeInNetWorth)
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("account-editor-net-worth")
            }
            .padding(.vertical, 8)
        }
        .disclosureGroupStyle(FullWidthDisclosureStyle())
        .accessibilityIdentifier("account-editor-options")
    }

    @ViewBuilder private func referencePicker(_ title: String, entries: [DirectoryEntry], retainedID: String?,
                                 selection: Binding<String?>, field: Field, identifier: String) -> some View {
        let available = entries.filter { !$0.archived || $0.id == retainedID }
        let choices = available.map { entry in
            EntitySearchOption(id: entry.id, title: entry.name,
                               detail: entry.archived ? strings.directory("archived") : "")
        }
        GridRow(alignment: .center) {
            Text(title).accessibilityHidden(true)
            EntitySearchPicker(title: title, options: choices, selection: selection, strings: strings,
                               accessibilityID: identifier, emptySelectionTitle: strings.catalog("catalog.inputNone"))
                .focused($focus, equals: field)
        }
        .id(field)
        issueLabel(at: field, identifier: identifier + "-error")
    }

    private func openingDate(calendar: LedgerCalendar, range: ClosedRange<Date>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(strings.account("edit.chooseOpeningDate"), isOn: Binding(
                get: { draft.openedOn != nil },
                set: { draft.openedOn = $0 ? range.upperBound : nil }
            ))
            .toggleStyle(.checkbox)
            .accessibilityIdentifier("account-editor-opening-date-toggle")
            if draft.openedOn != nil {
                LedgerCivilDateField(title: strings.account("edit.openedOn"), date: Binding(
                    get: { draft.openedOn ?? range.upperBound },
                    set: { draft.openedOn = $0 }
                ), bounds: range, dates: calendar, locale: strings.locale,
                   accessibilityID: "account-editor-opening-date")
                .focused($focus, equals: .date)
            }
            issueLabel(at: .date, identifier: "account-editor-opening-date-error")
        }
        .id(Field.date)
    }

    @ViewBuilder
    private func issueLabel(at field: Field?, identifier: String) -> some View {
        if let issue, issue.field == field {
            Label(issue.message, systemImage: "exclamationmark.circle")
                .font(.callout)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(identifier)
                .accessibilityFocused($errorFocused)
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
        }
    }

    private func changeRole(_ role: String) {
        draft.role = role
        if let combination = Self.recommended(filteredCombinations.filter { $0.balanceSheetRole == role }) {
            draft.tracking = combination.trackingMode
        }
    }

    private func present(_ message: String, at field: Field?) {
        if let field, [.institution, .group, .date, .note].contains(field) { detailsExpanded = true }
        issue = Issue(field: field, message: message)
        if field == .amount {
            amountFocused = true
        } else if field == .owners {
            if let first = ownerOptions.first { focus = .owner(first.id) }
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
            guard case .success(let value) = Self.amountRules.parse(input.isEmpty ? "0" : input, locale: strings.locale) else {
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
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let saved: LedgerAccountRecord
                if let record {
                    saved = try await AccountClient.update(paths, id: record.account.id,
                        input: updateRequest(record, name: name, note: note, percentages: percentages))
                } else {
                    saved = try await AccountClient.create(paths, input: AccountCreateRequest(
                        name: name, accountType: draft.accountType, balanceSheetRole: draft.role,
                        trackingMode: draft.tracking, defaultCurrency: draft.currency,
                        institutionId: draft.institutionID, groupId: draft.groupID, note: note,
                        openedOn: draft.openedOn.flatMap { options.calendar?.label($0) }, initialAmount: initialAmount,
                        includeInNetWorth: draft.includeInNetWorth, includeInPortfolio: combination.includeInPortfolio,
                        includeInLiquidAssets: combination.includeInLiquidAssets, ownerIds: draft.ownerIDs,
                        ownershipPercentages: percentages
                    ))
                }
                didSave(saved)
                dismiss()
            } catch {
                presentFailure(error)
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
            name: name, accountType: draft.accountType, institutionId: draft.institutionID, groupId: draft.groupID, note: note,
            institutionIdSet: draft.institutionID != account.institutionId,
            groupIdSet: draft.groupID != account.groupId, noteSet: note != account.note,
            includeInNetWorth: draft.includeInNetWorth, ownerIds: ownersChanged ? draft.ownerIDs : nil,
            ownershipPercentages: ownersChanged ? percentages : nil, ownership: nil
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
