import SwiftUI

struct ChecksReconciliation: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    @ObservedObject var navigation: ChecksNavigation
    let split: Bool
    let visit: (ChecksRoute) -> Void
    let openLedger: (String, String) -> Void
    @State private var historyOpen = true

    var body: some View {
        if split {
            HSplitView {
                list.frame(minWidth: 300, idealWidth: 345)
                detail.frame(minWidth: 345, maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.leading, 12)
            }
        } else if navigation.route.sessionID != nil {
            VStack(alignment: .leading, spacing: 12) {
                Button(strings.reconciliation("back"), systemImage: "chevron.left") { select(nil) }
                    .buttonStyle(.link)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("tasks-session-back")
                detail
            }
        } else {
            list
        }
    }

    private var list: some View {
        ChecksReadPanel(read: navigation.sessions, strings: strings, retry: { navigation.refresh(.reconciliation) },
                        scrollID: $navigation.sessionScrollID) { sessions in
            let scoped = sessions.filter { session in
                navigation.route.accountID.map { session.accountIds?.contains($0) == true } ?? true
            }
            let active = scoped.filter { $0.status == "in_progress" || $0.status == "paused" }
            Text(strings.checks("continueHeading")).font(.headline).accessibilityAddTraits(.isHeader)
            if active.isEmpty { Text(strings.checks("noOpenSessions")).foregroundStyle(.secondary) }
            AlternatingRows(active) { row($0) }

            Divider().padding(.vertical, 4)
            DisclosureGroup(strings.reconciliation("history"), isExpanded: $historyOpen) {
                Picker(strings.checks("status"), selection: $navigation.sessionFilter) {
                    Text(strings.checks("all")).tag(SessionFilter.all)
                    ForEach(SessionFilter.allCases.dropFirst(), id: \.self) { status in
                        Text(strings.reconciliation("status." + status.rawValue)).tag(status)
                    }
                }
                .accessibilityIdentifier("tasks-session-status")
            .onChange(of: navigation.sessionFilter) { navigation.sessionPage = 0 }

                let filtered = scoped.filter {
                    navigation.sessionFilter == .all || navigation.sessionFilter.rawValue == $0.status
                }
                let page = min(navigation.sessionPage, max(0, (filtered.count - 1) / 20))
                if filtered.isEmpty {
                    Text(strings.reconciliation("empty")).foregroundStyle(.secondary)
                }
                AlternatingRows(filtered.dropFirst(page * 20).prefix(20)) { row($0, historicalList: true) }
                if filtered.count > 20 {
                    ChecksPager(strings: strings, previous: page > 0, next: (page + 1) * 20 < filtered.count,
                                moveBack: { navigation.sessionPage = page - 1 },
                                moveForward: { navigation.sessionPage = page + 1 })
                }
            }
        }
    }

    private func row(_ value: ReconciliationSession, historicalList: Bool = false) -> some View {
        let names = value.accountNames ?? value.accounts?.map(\.name) ?? []
        let title = names.isEmpty ? strings.reconciliation("title") : names.joined(separator: " · ")
        let selected = navigation.route.sessionID == value.id
        return Button { select(value.id) } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).fontWeight(.medium)
                    Text(strings.accountDate(value.completedAt.nonempty ?? value.startedAt))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(strings.reconciliation("status." + value.status))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .themedSelection(selected)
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
            Text(strings.checks("selectSession"))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }

    private func select(_ id: String?) {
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
    @State private var editAccount: LedgerAccount?
    @State private var context: AccountFormContext?
    @State private var revision = 0
    @State private var working = false
    @State private var issue: String?

    var body: some View {
        ChecksReadPanel(read: read, strings: strings, retry: { revision += 1 }) { session in
            Text(strings.reconciliation("status." + session.status)).font(.headline)
            LabeledContent(strings.checks("started"), value: strings.accountDate(session.startedAt))
            if let date = session.completedAt.nonempty {
                LabeledContent(strings.checks("completed"), value: strings.accountDate(date))
            }
            if let context { LabeledContent(strings.checks("timezone"), value: context.timezone) }
            if session.partial {
                StatusBadge(label: strings.reconciliation("partial"), symbol: "minus.circle", tone: .warning)
            }
            if !session.note.isEmpty { Text(session.note).textSelection(.enabled) }
            if let note = session.closingNote.nonempty { Text(note).textSelection(.enabled) }

            let accounts = session.accounts ?? []
            if accounts.count > 1 {
                Picker(strings.text(.accounts), selection: $selectedAccount) {
                    ForEach(accounts, id: \.accountId) { account in
                        Text(account.name).tag(Optional(account.accountId))
                    }
                }
                .accessibilityIdentifier("tasks-session-account")
            }
            if let account = accounts.first(where: { $0.accountId == selectedAccount }) ?? accounts.first {
                accountSummary(account)
                Button(strings.checks(session.status == "completed" ? "inspect" : "continue"),
                       systemImage: "checklist") { openEditor(account.accountId) }
                    .buttonStyle(.borderedProminent)
                    .disabled(working || !read.isReady)
                    .accessibilityIdentifier("tasks-session-continue")
                if let issue { Label(issue, systemImage: "exclamationmark.circle") }
            }

            if historyFailed {
                Button(strings.text(.retry), systemImage: "exclamationmark.circle") { revision += 1 }
                    .help(strings.checks("historyUnavailable"))
            }
            if !links.isEmpty || !changes.isEmpty {
                DisclosureGroup(strings.checks("linkedChanges")) {
                    ForEach(links) { link in
                        if link.family == "activity" {
                            Button(strings.checks("openActivity"), systemImage: "arrow.up.right") {
                                openLedger(link.accountId, link.operationId)
                            }
                            .accessibilityIdentifier("tasks-linked-activity-" + link.operationId)
                        } else {
                            Text(strings.checks("linkedProduct")).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(changes) { change in
                        LabeledContent(strings.checks(change.afterCompletion ? "afterCompletion" : "duringSession"),
                                       value: strings.accountDate(change.effectiveAt))
                    }
                }
            }
        }
        .task(id: revision) { await load() }
        .sheet(item: $editAccount) { account in
            if let context {
                AccountReconciliationSheet(paths: paths, account: account, options: context,
                                           strings: strings, initialSessionID: id) {
                    navigation.refresh(.reconciliation)
                    revision += 1
                }
            }
        }
    }

    private func accountSummary(_ account: ReconciliationSession.CheckedAccount) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(account.name).font(.headline)
            LabeledContent(strings.reconciliation("lastSuccess"),
                           value: account.priorSuccessfulAt.nonempty.map(strings.accountDate) ?? strings.reconciliation("never"))
            Text(strings.reconciliation("counts", strings.count(account.counts.confirmed), strings.count(account.counts.pending),
                                        strings.count(account.counts.skipped), strings.count(account.counts.unresolved)))
                .font(.callout).foregroundStyle(.secondary)
            if account.inventoryCoverageGap == true {
                Label(strings.reconciliation("coverage"), systemImage: "exclamationmark.triangle")
            }
            AlternatingRows(account.items ?? []) { item in
                let title = ["scope", "balance", "cash"].contains(item.kind)
                    ? strings.reconciliation("kind." + item.kind) + (item.currency.map { " · " + $0 } ?? "")
                    : item.label
                LabeledContent(title, value: strings.reconciliation("outcome." + item.outcome))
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
                editAccount = try await account.record.account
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
    @State private var accounts: [LedgerAccountRow]?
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
        VStack(alignment: .leading, spacing: 14) {
            Text(strings.reconciliation("start")).font(.title2.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let preview {
                        Text(strings.checks("startReview")).font(.headline)
                        ForEach(preview.result.accounts ?? [], id: \.accountId) { account in
                            LabeledContent(account.name, value: account.priorSuccessfulAt.nonempty.map(strings.accountDate)
                                           ?? strings.reconciliation("never"))
                        }
                    } else if let accounts {
                        Text(strings.checks(accounts.isEmpty ? "noEligibleAccounts" : "pickAccounts"))
                            .foregroundStyle(.secondary)
                        ForEach(accounts) { row in
                            Toggle(isOn: Binding(get: { selection.contains(row.id) }, set: { selected in
                                if selected { selection.insert(row.id) } else { selection.remove(row.id) }
                            })) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.account.name)
                                    Text([row.institutionName, row.account.defaultCurrency].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("tasks-account-choice-" + row.id)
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
        .frame(minWidth: 350, idealWidth: 490, minHeight: 380, idealHeight: 475)
        .interactiveDismissDisabled(busy || uncertain)
        .onAppear { load() }
    }

    private func load() {
        run { accounts = try await AccountClient.list(paths, filter: .init()).filter { !$0.account.archived } }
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
