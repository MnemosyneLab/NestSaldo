import SwiftUI

struct ChecksReconciliation: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    @ObservedObject var navigation: ChecksNavigation
    let visit: (ChecksRoute) -> Void
    let openLedger: (String, String) -> Void
    @State private var historyOpen = true

    var body: some View {
        let sessionOpen = navigation.route.sessionID != nil
        ZStack(alignment: .topLeading) {
            list
                .opacity(sessionOpen ? 0 : 1)
                .disabled(sessionOpen)
                .allowsHitTesting(!sessionOpen)
                .accessibilityHidden(sessionOpen)
            if let id = navigation.route.sessionID {
                ChecksSessionDetail(paths: paths, strings: strings, id: id, preferredAccount: navigation.route.accountID,
                                    navigation: navigation, openLedger: openLedger)
                    .id(id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("tasks-session-detail")
            }
        }
    }

    private var list: some View {
        ChecksReadPanel(read: navigation.sessions, strings: strings, retry: { navigation.refresh(.reconciliation) },
                        scrollID: $navigation.sessionScrollID) { sessions in
            let scoped = sessions.filter { session in
                navigation.route.accountID.map { session.accountIds?.contains($0) == true } ?? true
            }
            let active = scoped.filter { $0.status == "in_progress" || $0.status == "paused" }
            SectionPanel {
                VStack(alignment: .leading, spacing: 10) {
                    heading(strings.checks("continueHeading"))
                    if active.isEmpty {
                        PanelEmptyState(title: strings.checks("noOpenSessions"), symbol: "checkmark.circle", minHeight: 56)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(active.enumerated()), id: \.element.id) { index, session in
                                row(session)
                                    .alternatingDataRow(index, showsDivider: index < active.count - 1)
                            }
                        }
                    }
                }
            }

            SectionPanel {
                DisclosureGroup(isExpanded: $historyOpen) {
                    VStack(alignment: .leading, spacing: 8) {
                        GlassSegmentedPicker(title: strings.checks("status"), selection: $navigation.sessionFilter,
                                             options: SessionFilter.allCases, accessibilityID: "tasks-session-status") { status in
                            status == .all ? strings.checks("all") : strings.reconciliation("status." + status.rawValue)
                        }
                        .onChange(of: navigation.sessionFilter) { navigation.sessionPage = 0 }

                        let filtered = scoped.filter {
                            navigation.sessionFilter == .all || navigation.sessionFilter.rawValue == $0.status
                        }
                        let page = min(navigation.sessionPage, max(0, (filtered.count - 1) / 20))
                        if filtered.isEmpty {
                            let emptyTitle = switch navigation.sessionFilter {
                            case .all: strings.reconciliation("empty")
                            case .completed: strings.checks("noCompletedSessions")
                            default: strings.checks("noMatchingSessions")
                            }
                            PanelEmptyState(title: emptyTitle, symbol: "clock.arrow.circlepath", minHeight: 56)
                        } else {
                            let pageRows = Array(filtered.dropFirst(page * 20).prefix(20))
                            VStack(spacing: 0) {
                                ForEach(Array(pageRows.enumerated()), id: \.element.id) { index, session in
                                    row(session, historicalList: true)
                                        .alternatingDataRow(index, showsDivider: index < pageRows.count - 1)
                                }
                            }
                        }
                        if filtered.count > 20 {
                            ChecksPager(strings: strings, previous: page > 0, next: (page + 1) * 20 < filtered.count,
                                        pageNumber: page + 1,
                                        moveBack: { navigation.sessionPage = page - 1 },
                                        moveForward: { navigation.sessionPage = page + 1 })
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    heading(strings.reconciliation("history"))
                }
                .disclosureGroupStyle(FullWidthDisclosureStyle())
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
    }

    private func row(_ value: ReconciliationSession, historicalList: Bool = false) -> some View {
        let names = value.accountNames ?? value.accounts?.map(\.name) ?? []
        let scope = names.prefix(2).joined(separator: " · ")
        let title = if names.count > 2 {
            strings.checks("sessionScope", scope, strings.count(names.count - 2))
        } else {
            scope.isEmpty ? strings.reconciliation("title") : scope
        }
        let date = strings.accountDate(value.completedAt.nonempty ?? value.startedAt)
        let status = strings.reconciliation(value.displayStatusKey)
        let (tone, symbol): (ProductTone, String) = switch (value.status, value.partial) {
        case (_, true): (.warning, "exclamationmark.circle")
        case ("completed", _): (.success, "checkmark.circle")
        case ("paused", _): (.warning, "pause.circle")
        default: (.neutral, "clock")
        }
        let selected = navigation.route.sessionID == value.id
        return Button { select(value.id) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).fontWeight(.medium).lineLimit(2)
                    Text(date).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                StatusBadge(label: status, symbol: symbol, tone: tone).font(.caption)
                Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .interactiveRow(cornerRadius: 6)
            .themedSelection(selected, cornerRadius: 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(names.isEmpty ? title : names.joined(separator: " · "))
        .accessibilityLabel([title, date, status].joined(separator: ", "))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier((historicalList ? "tasks-session-history-" : "tasks-session-open-") + value.id)
        .id((historicalList ? "history-" : "open-") + value.id)
    }

    private func select(_ id: String) {
        var route = navigation.route
        route.sessionID = id
        visit(route)
    }
}

private struct ChecksSessionDetail: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    let id: String
    let preferredAccount: String?
    @ObservedObject var navigation: ChecksNavigation
    let openLedger: (String, String) -> Void

    @State private var links: [ReconciliationLinkRecord] = []
    @State private var changes: [ReconciliationChange] = []
    @State private var activities: [String: LedgerActivity] = [:]
    @State private var productActivities: [String: String] = [:]
    @State private var operationProductIDs: [String: [String]] = [:]
    @State private var productInstruments: [String: LedgerFormContext.Instrument] = [:]
    @State private var names = LedgerActivityNames()
    @State private var historyFailed = false
    @State private var context: AccountFormContext?
    @State private var optionsFailed = false
    @State private var revision = 0

    var body: some View {
        Group {
            if let context {
                ReconciliationWorkbench(paths: paths, options: context, strings: strings,
                                        initialSessionID: id, preferredAccount: preferredAccount,
                                        selections: $navigation.reconciliationSelection,
                                        relatedChanges: { account in AnyView(history(account)) }) {
                    navigation.refresh(.reconciliation)
                    revision += 1
                }
            } else if optionsFailed {
                ProductStateView(title: strings.checks("loadFailed"), symbol: "exclamationmark.triangle", detail: "") {
                    Button(strings.text(.retry)) { revision += 1 }
                }
                .mainPageColumn()
            } else {
                PanelLoadingState(title: strings.text(.ledgerLoading))
                    .mainPageColumn()
            }
        }
        .task(id: revision) { await loadHistory() }
    }

    @ViewBuilder private func history(_ account: ReconciliationSession.CheckedAccount) -> some View {
        relatedChanges(account)
        if historyFailed {
            InlineErrorBanner(message: strings.checks("historyUnavailable"), retryTitle: strings.text(.retry)) {
                revision += 1
            }
        }
    }

    @ViewBuilder
    private func relatedChanges(_ account: ReconciliationSession.CheckedAccount) -> some View {
        let linked = links.filter { $0.accountId == account.accountId }
        let linkedActivityIDs = Set(linked.compactMap(linkedActivityID))
        let linkedOperationIDs = Set(linked.map(\.operationId))
        let other = changes.filter { change in
            guard change.accountId == account.accountId else { return false }
            if change.afterCompletion { return true }
            if let id = changeActivityID(change) { return !linkedActivityIDs.contains(id) }
            return !linkedOperationIDs.contains(change.factId)
        }
        if !linked.isEmpty || !other.isEmpty {
            SectionPanel {
                DisclosureGroup {
                    if !linked.isEmpty {
                        Text(strings.checks("evidenceLinks")).font(.subheadline.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        VStack(spacing: 0) {
                            AlternatingRows(linked.sorted {
                                ($0.evidence?.committed?.effectiveAt ?? "", $0.id) >
                                ($1.evidence?.committed?.effectiveAt ?? "", $1.id)
                            }, interactive: true) { link in
                                linkedRow(link, account: account)
                            }
                        }
                    }
                    changeRows(other.filter { !$0.afterCompletion }, heading: strings.checks("duringSession"))
                    changeRows(other.filter(\.afterCompletion), heading: strings.checks("afterCompletion"))
                } label: {
                    Text(strings.checks("linkedChanges")).font(.headline)
                }
                .disclosureGroupStyle(FullWidthDisclosureStyle())
                .disclosureIdentifier("tasks-related-changes")
            }
            .id(account.accountId)
        }
    }

    private func linkedRow(_ link: ReconciliationLinkRecord, account: ReconciliationSession.CheckedAccount) -> some View {
        let committed = link.evidence?.committed
        let item = account.items?.first { $0.id == link.itemId }
        let activity = linkedActivityID(link)
        let presentation = activity.flatMap(activityPresentation)
        let title = if let presentation { presentation.title }
            else if activity != nil { strings.checks("openActivity") }
            else { strings.checks("linkedProduct") }
        let effects = committed?.effects ?? []
        let amounts = effects.filter { $0.accountId == account.accountId }.compactMap(\.money)
        let evidenceAmount = amounts.count == 1 ? amounts.first.map { MoneyText.audit($0, strings: strings) } : nil
        let amount = presentation == nil ? evidenceAmount : presentation?.accountChangeAmount(account.accountId)
        return eventRow(title: title, date: committed?.effectiveAt, detail: item.map(itemTitle), amount: amount,
                        account: account.accountId, activity: activity,
                        accessibilityID: "tasks-linked-activity-" + link.operationId)
    }

    private struct ChangeGroupRow: Identifiable {
        let change: ReconciliationChange
        let count: Int
        var id: String { change.id }
    }

    @ViewBuilder
    private func changeRows(_ changes: [ReconciliationChange], heading: String) -> some View {
        if !changes.isEmpty {
            Text(heading).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            // Several effects of the same transaction can affect this account.
            let groups = Dictionary(grouping: changes) { changeActivityID($0) ?? $0.id }
            let rows = groups.values.compactMap { group in
                (group.first { $0.evidence?.productName != nil } ?? group.first).map { ChangeGroupRow(change: $0, count: group.count) }
            }.sorted { ($0.change.effectiveAt, $0.change.id) > ($1.change.effectiveAt, $1.change.id) }
            VStack(spacing: 0) {
                AlternatingRows(rows, isInteractive: { changeActivityID($0.change) != nil }) { row in
                    let change = row.change
                    let evidence = change.evidence
                    let activity = changeActivityID(change)
                    let presentation = activity.flatMap(activityPresentation)
                    let amount = if let presentation { presentation.accountChangeAmount(change.accountId) }
                        else { row.count == 1 ? changeAmount(evidence) : nil }
                    let title = presentation?.title ?? (activity == nil ? changeTitle(change) : strings.text(.ledgerActivity))
                    eventRow(title: title, date: change.effectiveAt,
                             detail: changeInstrumentName(change, activityID: activity), amount: amount,
                             account: change.accountId, activity: activity, accessibilityID: "tasks-change-" + change.factId)
                }
            }
        }
    }

    private func linkedActivityID(_ link: ReconciliationLinkRecord) -> String? {
        if link.family == "activity" { return link.operationId }
        return productActivities[link.operationId].flatMap { activities[$0]?.id }
    }

    private func changeActivityID(_ change: ReconciliationChange) -> String? {
        change.evidence?.activityId ?? productActivities[change.factId].flatMap { activities[$0]?.id }
    }

    private func changeInstrumentName(_ change: ReconciliationChange, activityID: String?) -> String? {
        let evidence = change.evidence
        let fallback = evidence?.productName ?? evidence?.instrumentName
        switch change.family {
        case "instrument_scope":
            return names.instruments[change.factId] ?? fallback
        case "holdings":
            return names.holdingInstruments[change.factId].flatMap { names.instruments[$0] } ?? fallback
        case "product_contracts":
            return productInstruments[change.factId]?.displayName ?? fallback
        case "product_operation":
            let products = (operationProductIDs[change.factId] ?? []).compactMap { productInstruments[$0] }
            if products.count == 1 { return products[0].displayName ?? fallback }
            let matching = products.filter { $0.fullName == evidence?.productName }
            if matching.count == 1 { return matching[0].displayName ?? fallback }
            return activityID.flatMap { activities[$0]?.productContext?.instrumentId }.flatMap { names.instruments[$0] } ?? fallback
        default:
            return fallback
        }
    }

    private func activityPresentation(_ id: String) -> LedgerActivityPresentation? {
        activities[id].map { LedgerActivityPresentation(activity: $0, names: names, strings: strings) }
    }

    private func changeAmount(_ evidence: ReconciliationChange.Evidence?) -> String? {
        guard let amount = evidence?.amount, let currency = evidence?.currency else { return nil }
        return MoneyText.audit(Money(amount: amount, currency: currency), strings: strings)
    }

    private func changeTitle(_ change: ReconciliationChange) -> String {
        switch change.family {
        case "account_values": strings.reconciliation("kind.balance")
        case "account_cash_values": strings.reconciliation("kind.cash")
        case "accounts": strings.text(.accounts)
        case "holdings", "instrument_scope": strings.text(.investmentAssets)
        case "product_contracts", "product_operation", "product_policy": strings.checks("linkedProduct")
        default: strings.checks("accountChange")
        }
    }

    @ViewBuilder
    private func eventRow(title: String, date: String?, detail: String?, amount: String?, account: String, activity: String?,
                          accessibilityID: String) -> some View {
        let row = HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.medium))
                let context = [detail, date.nonempty.map(strings.accountDate)].compactMap { $0 }.joined(separator: " · ")
                if !context.isEmpty { Text(context).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let amount {
                Text(amount).font(.financialAmount(.callout)).multilineTextAlignment(.trailing)
            }
            if activity != nil {
                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 5)
        .contentShape(.rect)

        if let activity {
            Button { openLedger(account, activity) } label: { row }
                .buttonStyle(.plain)
                .help(strings.checks("openActivity"))
                .accessibilityIdentifier(accessibilityID)
        } else {
            row
        }
    }

    private func itemTitle(_ item: ReconciliationItem) -> String {
        ["scope", "balance", "cash"].contains(item.kind)
            ? strings.reconciliation("kind." + item.kind) + (item.currency.map { " · " + $0 } ?? "")
            : item.instrumentId.flatMap { names.instruments[$0] } ?? item.label
    }

    private func loadHistory() async {
        if context == nil {
            do {
                let value = try await AccountClient.options(paths)
                guard !Task.isCancelled else { return }
                context = value
                optionsFailed = false
            } catch {
                if !Task.isCancelled { optionsFailed = true }
                return
            }
        }
        do {
            async let history: History = AccountService.call(paths, .reconciliation, "history", AccountService.ID(id: id))
            async let options = LedgerClient.options(paths)
            let (result, ledgerOptions) = try await (history, options)
            guard !Task.isCancelled else { return }
            links = result.links ?? []
            changes = result.changes ?? []
            activities = result.activities
            productActivities = result.productActivities
            operationProductIDs = result.operationProductIds ?? [:]
            productInstruments = Dictionary(uniqueKeysWithValues: (ledgerOptions.instruments ?? []).compactMap { instrument in
                instrument.managedProductId.map { ($0, instrument) }
            })
            names = LedgerActivityNames(ledgerOptions)
            historyFailed = false
        } catch {
            if !Task.isCancelled { historyFailed = true }
        }
    }

    private struct History: Decodable, Sendable {
        let links: [ReconciliationLinkRecord]?
        let changes: [ReconciliationChange]?
        let activities: [String: LedgerActivity]
        let productActivities: [String: String]
        let operationProductIds: [String: [String]]?
    }

}

struct ChecksReconciliationStart: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    let sessions: [ReconciliationSession]
    let didStart: (ReconciliationSession) -> Void
    @Environment(\.dismiss) private var dismiss
    @AccessibilityFocusState private var issueFocused: Bool
    @State private var accounts: [ReconciliationAccountChoice]?
    @State private var selection: Set<String> = []
    @State private var note = ""
    @State private var preview: ReconciliationPreview?
    @State private var issue: String?
    @State private var busy = false
    @State private var uncertain = false

    private var overlap: Bool {
        sessions.contains { $0.status != "completed" && !selection.isDisjoint(with: $0.accountIds ?? []) }
    }

    var body: some View {
        EditorSheet(title: strings.reconciliation("start"), issueField: issue != nil ? "issue" : nil,
                    busy: busy, dismissLocked: busy || uncertain, preferredWidth: 490, scrollHeight: 400) {
            ResponsiveFormRows {
                VStack(alignment: .leading, spacing: 11) {
                    if let preview {
                        Text(strings.checks("startReview")).font(.headline)
                        SectionPanel(style: .inset) {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(preview.result.accountWork, id: \.accountId) { account in
                                    let choice = accounts?.first { $0.id == account.accountId }
                                    let title = choice?.displayName(account.name, among: accounts ?? [], strings: strings) ?? account.name
                                    let lastSuccess = account.priorSuccessfulAt.nonempty.map(strings.accountDate) ?? strings.reconciliation("never")
                                    LabeledContent {
                                        Text(lastSuccess).monospacedDigit()
                                    } label: {
                                        HStack(spacing: 8) {
                                            EntityIcon(artwork: choice?.artwork
                                                       ?? DirectoryIcons.accountArtwork("", type: "", usesTypeIcon: false), size: 22)
                                            Text(title)
                                        }
                                    }
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel(title)
                                    .accessibilityValue([strings.reconciliation("lastSuccess"), lastSuccess].joined(separator: ", "))
                                    .accessibilityIdentifier("tasks-start-review-account-" + account.accountId)
                                }
                            }
                        }
                    } else if let accounts {
                        Text(strings.checks(accounts.isEmpty ? "noEligibleAccounts" : "pickAccounts"))
                            .foregroundStyle(.secondary)
                        if !accounts.isEmpty {
                            LabeledContent(strings.text(.accounts)) {
                                EntitySearchPicker(title: strings.text(.accounts), options: accounts.map {
                                    EntitySearchOption(id: $0.id, title: $0.name, detail: $0.subtitle(strings))
                                }, selection: $selection, strings: strings, accessibilityID: "tasks-start-accounts",
                                                   searchPrompt: strings.checks("searchAccounts"), maximumSelections: 100,
                                                   selectionCountKey: "catalog.tasks.selectedAccounts",
                                                   optionArtwork: { option in
                                    accounts.first { $0.id == option.id }?.artwork
                                })
                            }
                        }
                        LabeledContent(strings.reconciliation("note")) {
                            TextField(strings.reconciliation("note"), text: $note)
                                .labelsHidden()
                                .accessibilityIdentifier("tasks-start-note")
                        }
                    } else if busy {
                        ProgressView(strings.text(.ledgerLoading)).controlSize(.small)
                    }
                    if overlap {
                        StatusBadge(label: strings.checks("overlap"), symbol: "exclamationmark.triangle", tone: .warning)
                            .font(.callout)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 4)
            }
        } banner: {
            if let issue {
                FormIssueBanner(message: issue, id: "tasks-start-error", focus: $issueFocused)
            }
        } footer: {
            HStack {
                Button(strings.catalog("catalog.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(busy || uncertain)
                if preview != nil {
                    Button(strings.reconciliation("back")) { preview = nil; issue = nil }
                        .disabled(busy || uncertain)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if preview != nil {
                    Text(strings.checks("selectedAccounts", strings.count(selection.count)))
                        .font(.callout).foregroundStyle(.secondary)
                }
                if accounts == nil && !busy {
                    Button(strings.text(.retry)) { load() }
                }
                Button(confirmationTitle) {
                    if let preview { confirm(preview) } else { makePreview() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(busy || selection.isEmpty || selection.count > 100)
                .accessibilityIdentifier(preview == nil ? "tasks-start-preview" : "tasks-start-confirm")
            }
        }
        .onAppear { load() }
    }

    private var confirmationTitle: String {
        if preview == nil { return strings.ledger("entry.preview") }
        if uncertain { return strings.ledger("entry.retryConfirm") }
        return strings.reconciliation("start")
    }

    private func load() {
        run {
            accounts = try await AccountService.call(paths, .reconciliation, "account_choices",
                                                      ReconciliationAccountChoice.Request(includeArchived: false))
        }
    }

    private func makePreview() {
        run {
            preview = try await AccountService.call(paths, .reconciliation, "preview",
                ReconciliationAction(action: "start", accountIds: selection.sorted(), note: note))
        }
    }

    private func confirm(_ preview: ReconciliationPreview) {
        run(confirming: true) {
            let session: ReconciliationSession = try await AccountService.call(paths, .reconciliation, "confirm",
                                                                                AccountService.ID(id: preview.planId))
            NotificationCenter.default.post(name: .taskChecksChanged, object: nil)
            uncertain = false
            dismiss()
            didStart(session)
        }
    }

    private func run(confirming: Bool = false, _ operation: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do { try await operation() }
            catch {
                if confirming {
                    uncertain = !AccountService.canReviewAgain(error)
                    if !uncertain { preview = nil }
                }
                issue = AccountService.error(error, strings: strings)
            }
        }
    }
}

extension ReconciliationAccountChoice {
    @MainActor var artwork: EntityIcon.Artwork {
        DirectoryIcons.accountArtwork(displayIconKey, type: accountType,
                                      institutionID: institutionId, institutionIconType: institutionIconType,
                                      usesTypeIcon: usesTypeIcon)
    }

    func displayName(_ recordedName: String, among choices: some Collection<ReconciliationAccountChoice>,
                     strings: AppLocalization) -> String {
        let duplicates = choices.filter { $0.id != id && $0.name == name }
        guard !duplicates.isEmpty else { return recordedName }
        let needsDetail = duplicates.contains { $0.institutionName == institutionName }
        return disambiguatedAccountName(recordedName, institution: needsDetail ? subtitle(strings) : institutionName,
                                        group: subtitle(strings), hasDuplicateName: true)
    }

    func subtitle(_ strings: AppLocalization) -> String {
        [institutionName, strings.account("type." + accountType), currency]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

struct ChecksPager: View {
    let strings: AppLocalization
    let previous, next: Bool
    var pageNumber: Int? = nil
    let moveBack, moveForward: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(strings.checks("previous"), systemImage: "chevron.left", action: moveBack).disabled(!previous)
            if let pageNumber {
                Text(strings.count(pageNumber))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
            Button(strings.checks("next"), systemImage: "chevron.right", action: moveForward).disabled(!next)
        }
    }
}

private extension Optional where Wrapped == String {
    var nonempty: String? { flatMap { $0.isEmpty ? nil : $0 } }
}
