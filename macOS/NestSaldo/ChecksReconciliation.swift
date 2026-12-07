import SwiftUI

struct ChecksReconciliation: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    @ObservedObject var navigation: ChecksNavigation
    let detailBack: PageBackAction?
    let visit: (ChecksRoute) -> Void
    let openLedger: (String, String) -> Void
    @State private var historyOpen = true

    var body: some View {
        ListDetailView(layout: .workspace, back: detailBack, accessibilityID: "tasks-session-detail") { _ in
            list
        } detail: { compact in
            detail.padding(.leading, compact ? 0 : 12)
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
                    if active.isEmpty { Text(strings.checks("noOpenSessions")).foregroundStyle(.secondary) }
                    ForEach(active) { row($0) }
                }
            }

            SectionPanel {
                DisclosureGroup(isExpanded: $historyOpen) {
                    Picker(strings.checks("status"), selection: $navigation.sessionFilter) {
                        Text(strings.checks("all")).tag(SessionFilter.all)
                        ForEach(SessionFilter.allCases.dropFirst(), id: \.self) { status in
                            Text(strings.reconciliation("status." + status.rawValue)).tag(status)
                        }
                    }
                    .fixedSize()
                    .accessibilityIdentifier("tasks-session-status")
                    .onChange(of: navigation.sessionFilter) { navigation.sessionPage = 0 }

                    let filtered = scoped.filter {
                        navigation.sessionFilter == .all || navigation.sessionFilter.rawValue == $0.status
                    }
                    let page = min(navigation.sessionPage, max(0, (filtered.count - 1) / 20))
                    if filtered.isEmpty {
                        Text(strings.reconciliation("empty")).foregroundStyle(.secondary)
                    }
                    ForEach(filtered.dropFirst(page * 20).prefix(20)) { row($0, historicalList: true) }
                    if filtered.count > 20 {
                        ChecksPager(strings: strings, previous: page > 0, next: (page + 1) * 20 < filtered.count,
                                    moveBack: { navigation.sessionPage = page - 1 },
                                    moveForward: { navigation.sessionPage = page + 1 })
                    }
                } label: {
                    heading(strings.reconciliation("history"))
                }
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
        let status = strings.reconciliation("status." + value.status)
        let selected = navigation.route.sessionID == value.id
        return Button { select(value.id) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.medium).lineLimit(2)
                HStack {
                    Text(date).monospacedDigit()
                    Spacer(minLength: 4)
                    Text(status)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .themedSelection(selected)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(names.isEmpty ? title : names.joined(separator: " · "))
        .accessibilityLabel([title, date, status].joined(separator: ", "))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier((historicalList ? "tasks-session-history-" : "tasks-session-open-") + value.id)
        .id((historicalList ? "history-" : "open-") + value.id)
    }

    @ViewBuilder private var detail: some View {
        if let id = navigation.route.sessionID {
            ChecksSessionDetail(paths: paths, strings: strings, id: id, preferredAccount: navigation.route.accountID,
                                navigation: navigation, openLedger: openLedger)
                .id(id)
        } else {
            SectionPanel {
                Label(strings.checks("selectSession"), systemImage: "checklist")
                    .foregroundStyle(.secondary)
            }
        }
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

    @State private var read = ChecksRead<ReconciliationSession>.idle
    @State private var links: [ReconciliationLinkRecord] = []
    @State private var changes: [ReconciliationChange] = []
    @State private var historyFailed = false
    @State private var selectedAccount: String?
    @State private var editAccount: LedgerAccountRecord?
    @State private var accountChoices: [String: ReconciliationAccountChoice] = [:]
    @State private var context: AccountFormContext?
    @State private var revision = 0
    @State private var working = false
    @State private var issue: String?

    var body: some View {
        ChecksReadPanel(read: read, strings: strings, retry: { revision += 1 }) { session in
            sessionSummary(session)
            let accounts = session.accounts ?? []
            if let account = accounts.first(where: { $0.accountId == selectedAccount }) ?? accounts.first {
                SectionPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(strings.text(.accounts)).font(.headline).accessibilityAddTraits(.isHeader)
                            Spacer(minLength: 6)
                            if accounts.count > 1 {
                                EntitySearchPicker(title: strings.text(.accounts),
                                                   options: accounts.map(accountOption), selection: $selectedAccount,
                                                   strings: strings, accessibilityID: "tasks-session-account",
                                                   searchPrompt: strings.checks("searchAccounts"), allowsClearing: false,
                                                   optionArtwork: { choice in accountArtwork(choice.id) })
                                    .frame(maxWidth: 280, alignment: .trailing)
                            }
                        }
                        accountSummary(account, showsName: accounts.count == 1)
                        Button(strings.checks(session.status == "completed" ? "inspect" : "continue"),
                               systemImage: "checklist") { openEditor(account.accountId) }
                            .buttonStyle(.borderedProminent)
                            .disabled(working || !read.isReady)
                            .accessibilityIdentifier("tasks-session-continue")
                        if let issue { Label(issue, systemImage: "exclamationmark.circle") }
                    }
                }
                relatedChanges(account)
            }
            if historyFailed {
                Label(strings.checks("historyUnavailable"), systemImage: "exclamationmark.circle")
                Button(strings.text(.retry)) { revision += 1 }
            }
        }
        .task(id: revision) { await load() }
        .sheet(item: $editAccount) { record in
            if let context {
                AccountReconciliationSheet(paths: paths, record: record, options: context,
                                           strings: strings, initialSessionID: id) {
                    navigation.refresh(.reconciliation)
                    revision += 1
                }
            }
        }
    }

    private func sessionSummary(_ session: ReconciliationSession) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(strings.reconciliation("title")).font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    StatusBadge(label: strings.reconciliation("status." + session.status),
                                symbol: session.status == "completed" ? "checkmark.circle" : "clock",
                                tone: session.status == "completed" ? .success : .neutral)
                }
                DetailFactRow(label: strings.checks("started")) { Text(strings.accountDate(session.startedAt)).monospacedDigit() }
                if let date = session.completedAt.nonempty {
                    DetailFactRow(label: strings.checks("completed")) { Text(strings.accountDate(date)).monospacedDigit() }
                }
                if let context {
                    DetailFactRow(label: strings.checks("timezone")) { Text(context.timezone) }
                }
                if session.partial {
                    StatusBadge(label: strings.reconciliation("partial"), symbol: "minus.circle", tone: .warning)
                }
                if !session.note.isEmpty { Text(session.note).textSelection(.enabled) }
                if let note = session.closingNote.nonempty { Text(note).textSelection(.enabled) }
            }
        }
    }

    @ViewBuilder
    private func relatedChanges(_ account: ReconciliationSession.CheckedAccount) -> some View {
        let linked = links.filter { $0.accountId == account.accountId }
        let linkedActivityIDs = Set(linked.filter { $0.family == "activity" }.map(\.operationId))
        let linkedOperationIDs = Set(linked.map(\.operationId))
        let other = changes.filter { change in
            guard change.accountId == account.accountId else { return false }
            if change.afterCompletion { return true }
            if let id = change.evidence?.activityId { return !linkedActivityIDs.contains(id) }
            return !linkedOperationIDs.contains(change.factId)
        }
        if !linked.isEmpty || !other.isEmpty {
            SectionPanel {
                DisclosureGroup {
                    if !linked.isEmpty {
                        Text(strings.checks("evidenceLinks")).font(.subheadline.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        AlternatingRows(linked.sorted {
                            ($0.evidence?.committed?.effectiveAt ?? "", $0.id) >
                            ($1.evidence?.committed?.effectiveAt ?? "", $1.id)
                        }) { link in
                            linkedRow(link, account: account)
                        }
                    }
                    changeRows(other.filter { !$0.afterCompletion }, heading: strings.checks("duringSession"))
                    changeRows(other.filter(\.afterCompletion), heading: strings.checks("afterCompletion"))
                } label: {
                    Text(strings.checks("linkedChanges"))
                }
                .disclosureIdentifier("tasks-related-changes")
            }
            .id(account.accountId)
        }
    }

    private func linkedRow(_ link: ReconciliationLinkRecord, account: ReconciliationSession.CheckedAccount) -> some View {
        let committed = link.evidence?.committed
        let item = account.items?.first { $0.id == link.itemId }
        let activity = link.family == "activity" ? link.operationId : nil
        let title = activity != nil
            ? committed?.kind.map { strings.ledgerLabel("kind", $0) } ?? strings.checks("openActivity")
            : strings.checks("linkedProduct")
        let effects = committed?.effects ?? []
        let amounts = effects.filter { $0.accountId == account.accountId }.compactMap(\.money)
        let amount = amounts.count == 1 ? amounts.first.map { MoneyText.audit($0, strings: strings) } : nil
        let detail = [item.map(itemTitle), amount].compactMap { $0 }.joined(separator: " · ")
        return eventRow(title: title, date: committed?.effectiveAt, detail: detail.isEmpty ? nil : detail,
                        account: account.accountId, activity: activity,
                        accessibilityID: "tasks-linked-activity-" + link.operationId)
    }

    @ViewBuilder
    private func changeRows(_ changes: [ReconciliationChange], heading: String) -> some View {
        if !changes.isEmpty {
            Text(heading).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            // Several effects of the same transaction can affect this account.
            let groups = Dictionary(grouping: changes) { $0.evidence?.activityId ?? $0.id }
            let rows = groups.values.compactMap { group in
                group.first.map { (change: $0, count: group.count) }
            }.sorted { ($0.change.effectiveAt, $0.change.id) > ($1.change.effectiveAt, $1.change.id) }
            ForEach(rows, id: \.change.id) { row in
                let change = row.change
                let evidence = change.evidence
                let activity = evidence?.activityId
                let amount = row.count == 1 ? changeAmount(evidence) : nil
                let title = activity == nil ? changeTitle(change) : evidence?.kind.map { strings.ledgerLabel("kind", $0) }
                    ?? strings.text(.ledgerActivity)
                let detail = evidence?.productName ?? evidence?.instrumentName ?? amount
                eventRow(title: title, date: change.effectiveAt, detail: detail,
                         account: change.accountId, activity: activity, accessibilityID: "tasks-change-" + change.factId)
            }
        }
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
    private func eventRow(title: String, date: String?, detail: String?, account: String, activity: String?,
                          accessibilityID: String) -> some View {
        let row = HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.medium))
                let context = [detail, date.nonempty.map(strings.accountDate)].compactMap { $0 }.joined(separator: " · ")
                if !context.isEmpty { Text(context).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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
            : item.label
    }

    private func accountOption(_ account: ReconciliationSession.CheckedAccount) -> EntitySearchOption {
        let choice = accountChoices[account.accountId]
        let type = choice.map { strings.account("type." + $0.accountType) }
            ?? account.mode.map { strings.account("tracking." + $0) }
        let detail = [choice?.institutionName, type, account.currency].compactMap { $0 }.joined(separator: " · ")
        return EntitySearchOption(id: account.accountId, title: account.name, detail: detail)
    }

    private func accountArtwork(_ id: String) -> EntityIcon.Artwork {
        accountChoices[id]?.artwork ?? DirectoryIcons.accountArtwork("", type: "", usesTypeIcon: false)
    }

    private func accountSummary(_ account: ReconciliationSession.CheckedAccount, showsName: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsName {
                HStack(spacing: 8) {
                    EntityIcon(artwork: accountArtwork(account.accountId), size: 22)
                    Text(account.name).font(.headline)
                }
            }
            LabeledContent(strings.reconciliation("lastSuccess"),
                           value: account.priorSuccessfulAt.nonempty.map(strings.accountDate) ?? strings.reconciliation("never"))
            Text(strings.reconciliation("counts", strings.count(account.counts.confirmed), strings.count(account.counts.pending),
                                        strings.count(account.counts.skipped), strings.count(account.counts.unresolved)))
                .font(.callout).foregroundStyle(.secondary)
            if account.inventoryCoverageGap == true {
                Label(strings.reconciliation("coverage"), systemImage: "exclamationmark.triangle")
            }
            AlternatingRows(account.items ?? []) { item in
                DetailFactRow(label: itemTitle(item)) {
                    Text(strings.reconciliation(item.recheckRequired && item.outcome == "pending"
                                                ? "recheck" : "outcome." + item.outcome))
                }
            }
        }
    }

    private func load() async {
        let previous = read.value
        read = .loading(previous)
        do {
            let session: ReconciliationSession = try await AccountService.call(paths, .reconciliation, "detail", AccountService.ID(id: id))
            guard !Task.isCancelled else { return }
            read = .ready(session)
            if selectedAccount == nil || session.account(selectedAccount ?? "") == nil {
                selectedAccount = preferredAccount.flatMap { session.account($0)?.accountId } ?? session.accounts?.first?.accountId
            }
        } catch {
            if !Task.isCancelled { read = .failed(previous) }
            return
        }

        async let choices: [ReconciliationAccountChoice]? = try? AccountService.call(
            paths, .reconciliation, "account_choices", ReconciliationAccountChoice.Request(includeArchived: true))
        do {
            async let options = AccountClient.options(paths)
            async let links: [ReconciliationLinkRecord] = AccountService.call(paths, .reconciliation, "links", AccountService.ID(id: id))
            async let changes: [ReconciliationChange] = AccountService.call(paths, .reconciliation, "changes",
                                                                              ChangeRequest(id: id, accountId: ""))
            let result = try await (options, links, changes)
            guard !Task.isCancelled else { return }
            (context, self.links, self.changes) = (result.0, result.1, result.2)
            historyFailed = false
        } catch {
            if !Task.isCancelled { historyFailed = true }
        }
        if let choices = await choices, !Task.isCancelled {
            accountChoices = Dictionary(uniqueKeysWithValues: choices.map { ($0.id, $0) })
        }
    }

    private struct ChangeRequest: Encodable, Sendable { let id, accountId: String }

    private func openEditor(_ id: String) {
        guard !working else { return }
        working = true
        issue = nil
        Task {
            defer { working = false }
            do {
                async let account = AccountClient.detail(paths, id: id)
                if context == nil { context = try await AccountClient.options(paths) }
                editAccount = try await account.record
            } catch {
                issue = AccountService.error(error, strings: strings)
            }
        }
    }
}

struct ChecksReconciliationStart: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    let sessions: [ReconciliationSession]
    let didStart: (ReconciliationSession) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var accounts: [ReconciliationAccountChoice]?
    @State private var search = ""
    @State private var selection: Set<String> = []
    @State private var note = ""
    @State private var preview: ReconciliationPreview?
    @State private var issue: String?
    @State private var busy = false
    @State private var uncertain = false

    private var overlap: Bool {
        sessions.contains { $0.status != "completed" && !selection.isDisjoint(with: $0.accountIds ?? []) }
    }

    private func matching(_ accounts: [ReconciliationAccountChoice]) -> [ReconciliationAccountChoice] {
        let options = accounts.map {
            EntitySearchOption(id: $0.id, title: $0.name, detail: $0.subtitle(strings))
        }
        let visible = Set(EntitySearchOption.matches(search, in: options, locale: strings.locale).map(\.id))
        return accounts.filter { visible.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(strings.reconciliation("start")).font(.title2.weight(.semibold))
            if preview == nil, let accounts, !accounts.isEmpty {
                TextField(strings.checks("searchAccounts"), text: $search)
                    .disabled(busy)
                    .accessibilityIdentifier("tasks-start-search")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let preview {
                        Text(strings.checks("startReview")).font(.headline)
                        ForEach(preview.result.accounts ?? [], id: \.accountId) { account in
                            LabeledContent {
                                Text(account.priorSuccessfulAt.nonempty.map(strings.accountDate) ?? strings.reconciliation("never"))
                            } label: {
                                HStack(spacing: 8) {
                                    EntityIcon(artwork: accounts?.first { $0.id == account.accountId }?.artwork
                                               ?? DirectoryIcons.accountArtwork("", type: "", usesTypeIcon: false), size: 22)
                                    Text(account.name)
                                }
                            }
                        }
                    } else if let accounts {
                        Text(strings.checks(accounts.isEmpty ? "noEligibleAccounts" : "pickAccounts"))
                            .foregroundStyle(.secondary)
                        if !accounts.isEmpty {
                            let matches = matching(accounts)
                            if matches.isEmpty {
                                ContentUnavailableView.search(text: search)
                            }
                            ForEach(matches) { row in
                                Toggle(isOn: Binding(get: { selection.contains(row.id) }, set: { selected in
                                    if selected { selection.insert(row.id) } else { selection.remove(row.id) }
                                })) {
                                    HStack(spacing: 8) {
                                        EntityIcon(artwork: row.artwork, size: 24)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(row.name)
                                            Text(row.subtitle(strings)).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .toggleStyle(.checkbox)
                                .disabled(selection.count >= 100 && !selection.contains(row.id))
                                .accessibilityLabel(row.name)
                                .accessibilityHint(row.subtitle(strings))
                                .accessibilityIdentifier("tasks-account-choice-" + row.id)
                            }
                        }
                        TextField(strings.reconciliation("note"), text: $note)
                            .accessibilityIdentifier("tasks-start-note")
                    } else if busy {
                        ProgressView(strings.text(.ledgerLoading)).controlSize(.small)
                    }
                    if overlap {
                        Label(strings.checks("overlap"), systemImage: "exclamationmark.triangle").font(.callout)
                    }
                    if let issue {
                        Label(issue, systemImage: "exclamationmark.circle")
                            .accessibilityIdentifier("tasks-start-error")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(busy)

            HStack {
                Button(strings.catalog("catalog.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(busy || uncertain)
                if preview != nil {
                    Button(strings.reconciliation("back")) { preview = nil; issue = nil }
                        .disabled(busy || uncertain)
                }
                Spacer()
                if !selection.isEmpty {
                    Text(strings.checks("selectedAccounts", strings.count(selection.count)))
                        .font(.callout).foregroundStyle(.secondary)
                }
                if accounts == nil && !busy {
                    Button(strings.text(.retry)) { load() }
                }
                Button(strings.ledger(preview == nil ? "entry.preview" : (uncertain ? "entry.retryConfirm" : "entry.confirm"))) {
                    if let preview { confirm(preview) } else { makePreview() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(busy || selection.isEmpty || selection.count > 100)
                .accessibilityIdentifier(preview == nil ? "tasks-start-preview" : "tasks-start-confirm")
            }
        }
        .padding(20)
        .frame(minWidth: 350, idealWidth: 490, minHeight: 380, idealHeight: 475, alignment: .topLeading)
        .interactiveDismissDisabled(busy || uncertain)
        .onAppear { load() }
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

    func subtitle(_ strings: AppLocalization) -> String {
        [institutionName, strings.account("type." + accountType), currency]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

struct ChecksPager: View {
    let strings: AppLocalization
    let previous, next: Bool
    let moveBack, moveForward: () -> Void

    var body: some View {
        HStack {
            Button(strings.checks("previous"), systemImage: "chevron.left", action: moveBack).disabled(!previous)
            Button(strings.checks("next"), systemImage: "chevron.right", action: moveForward).disabled(!next)
        }
    }
}

private extension Optional where Wrapped == String {
    var nonempty: String? { flatMap { $0.isEmpty ? nil : $0 } }
}
