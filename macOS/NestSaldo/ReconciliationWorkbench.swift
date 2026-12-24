import SwiftUI

struct ReconciliationWorkbench: View {
    let paths: LedgerPaths
    let options: AccountFormContext
    let strings: AppLocalization
    var initialSessionID: String? = nil
    var scopedRecord: LedgerAccountRecord? = nil
    var preferredAccount: String? = nil
    @Binding var selections: [String: String]
    var relatedChanges: ((ReconciliationSession.CheckedAccount) -> AnyView)? = nil
    let didChange: () -> Void

    private enum Editor: Equatable {
        case start, finish, item(String), adjust(String)
    }

    private enum Review {
        case session(ReconciliationPreview)
        case quickCheck(ReconciliationPreview, itemID: String)
        case adjustment(ReconciliationAdjustmentPreview)

        var isQuickCheck: Bool {
            if case .quickCheck = self { return true }
            return false
        }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mainPageGutter) private var mainPageGutter
    @State private var summary: ReconciliationSummary?
    @State private var session: ReconciliationSession?
    @State private var accountChoices: [String: ReconciliationAccountChoice] = [:]
    @State private var stale = false
    @State private var editor: Editor?
    @State private var review: Review?
    @State private var busy = false
    @State private var uncertain = false
    @State private var issue: String?
    @State private var note = ""
    @State private var reference = ""
    @State private var referenceAmount = ""
    @State private var date: Date?
    @State private var includesTime = false
    @State private var sourceTime = LedgerLocalTime.midnight
    @State private var outcome = "confirmed"
    @State private var allowPartial = false
    @State private var balance = ""
    @State private var cost = ""
    @State private var correction: Correction?
    @State private var ledgerOptions: LedgerFormContext?
    @State private var accountPickerOpen = false
    @State private var reveal: ChecklistDestination?
    @State private var expandedAttempts: Set<String> = []
    @FocusState private var focus: WorkspaceFocus?
    @AccessibilityFocusState(for: .voiceOver) private var spokenFocus: WorkspaceFocus?

    private enum WorkspaceFocus: Hashable {
        case quick(String), details(String), accountHeading, nextAccount, finish, finishReady, resume
    }

    private enum ChecklistDestination: Equatable {
        case item(String), completion, account

        var scrollID: String {
            switch self {
            case .item(let id): id
            case .completion: "reconciliation-completion"
            case .account: "reconciliation-top"
            }
        }
    }

    private struct Correction: Identifiable {
        enum Action {
            case ledger(LedgerEntryEditor.Kind), position(InvestmentEntryOperation, holdingID: String?), product(String)
        }
        let id = UUID()
        let action: Action
        let account: LedgerAccount
        let link: ReconciliationAdjustment.Link
    }

    private var checked: ReconciliationSession.CheckedAccount? {
        guard let session else { return nil }
        return session.account(session.selectedAccount(saved: selections[session.id], preferred: preferredAccount) ?? "")
    }

    private var choice: ReconciliationAccountChoice? { checked.flatMap { accountChoices[$0.accountId] } }
    private var liability: Bool { choice?.liability == true }
    private var active: Bool { session?.status == "in_progress" && choice?.archived == false && !stale }
    private var isSheet: Bool { scopedRecord != nil }
    private var isEditing: Bool { editor != nil || showsReview }

    private var showsReview: Bool {
        guard let review else { return false }
        return !review.isQuickCheck || uncertain
    }

    var body: some View {
        Group {
            if isSheet {
                workspace.padding(20)
                    .frame(minWidth: 410, idealWidth: 795, minHeight: 390, idealHeight: 640, alignment: .topLeading)
            } else {
                workspace
            }
        }
        .interactiveDismissDisabled(busy || uncertain || review != nil || accountPickerOpen)
        .task { await load() }
        .onLedgerInvalidation(paths, scope: [.activity, .checks]) {
            guard !busy, !uncertain else { return }
            if isEditing, session != nil {
                review = nil
                stale = true
                issue = strings.account("tools.changed")
            } else {
                Task { await load() }
            }
        }
        .onChange(of: preferredAccount) { _, id in
            if let id, session?.account(id) != nil, !isEditing && !busy { selectAccount(id) }
        }
        .sheet(item: $correction) { target in
            switch target.action {
            case .ledger(let kind):
                if let ledgerOptions {
                    LedgerEntryEditor(paths: paths, options: ledgerOptions, accountID: target.account.id,
                                      accountAction: kind, strings: strings, reconciliation: target.link) { _ in updated() }
                }
            case .position(let operation, let holdingID):
                if let ledgerOptions {
                    InvestmentEntryEditor(paths: paths, options: ledgerOptions, accountID: target.account.id, holdingID: holdingID,
                                          accountAction: operation, strings: strings, reconciliation: target.link) { _ in updated() }
                }
            case .product(let id):
                AccountProductSheet(paths: paths, account: target.account, options: options, selectedID: id,
                                    strings: strings, reconciliation: target.link, didChange: updated)
            }
        }
    }

    private var workspace: some View {
        let inlinePage = !isSheet
        return VStack(alignment: .leading, spacing: 12) {
            if let session {
                sessionHeader(session)
                    .modifier(InlineMainPageColumn(active: inlinePage))
            } else if isSheet {
                Text(strings.reconciliation("title")).font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if let scopedRecord {
                    HStack(spacing: 8) {
                        EntityIcon(artwork: DirectoryIcons.accountArtwork(scopedRecord), size: 22)
                        Text(scopedRecord.account.name).foregroundStyle(.secondary)
                    }
                }
            }
            TimelineView(.everyMinute) { timeline in
                let ledgerDate = options.calendar?.label(timeline.date)
                GeometryReader { geometry in
                    let accounts = session?.accountWork ?? []
                    let showRail = accounts.count > 1 && !isEditing && geometry.size.width >= 650
                    HStack(alignment: .top, spacing: 12) {
                        if showRail {
                            accountRail(accounts).frame(width: 205)
                            Divider()
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            if accounts.count > 1 && !showRail && !isEditing {
                                accountPicker(accounts)
                                    .modifier(InlineMainPageColumn(active: inlinePage))
                            }
                            checklist(ledgerDate: ledgerDate, inlinePage: inlinePage, showRail: showRail)
                        }
                    }
                    .padding(.leading, inlinePage && showRail ? mainPageGutter + MainPageLayout.inset : 0)
                }
                .onChange(of: ledgerDate) { _, _ in
                    if let session, !busy, !isEditing, session.status == "in_progress" { show(session.id) }
                }
            }
            if let issue {
                InlineErrorBanner(message: issue)
                    .accessibilityIdentifier("account-reconciliation-error")
                    .modifier(InlineMainPageColumn(active: inlinePage))
            }
            if isSheet || isEditing || busy || stale || issue != nil {
                Divider()
                    .modifier(InlineMainPageColumn(active: inlinePage))
                footer
                    .modifier(InlineMainPageColumn(active: inlinePage))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func sessionHeader(_ session: ReconciliationSession) -> some View {
        let totalAccounts = max(1, session.accountWork.count)
        let doneAccounts = max(0, session.accountWork.count - session.affectedAccounts.count)
        let ledgerDate = options.calendar?.label(.now)
        return SectionPanel {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(strings.reconciliation("title")).font(.title3.weight(.semibold))
                                .accessibilityAddTraits(.isHeader)
                            StatusBadge(label: strings.reconciliation(session.displayStatusKey),
                                        symbol: session.partial ? "minus.circle" : session.status == "completed" ? "checkmark.circle" : "clock",
                                        tone: session.partial ? .warning : session.status == "completed" ? .success : .neutral)
                                .font(.caption)
                        }
                        if active, !isEditing, let ledgerDate {
                            Text(strings.reconciliation("quickDate", strings.civilDate(ledgerDate), options.timezone))
                                .font(.caption).foregroundStyle(.secondary)
                                .accessibilityIdentifier("account-reconciliation-quick-date")
                        }
                    }
                    Spacer(minLength: 6)
                    if session.status != "completed" { finishButton(session) }
                }
                HStack(spacing: 10) {
                    ProgressView(value: Double(doneAccounts), total: Double(totalAccounts))
                        .controlSize(.small)
                    Text(strings.reconciliation("accountProgress", strings.count(doneAccounts),
                                                strings.count(session.accountWork.count)))
                        .font(.caption.weight(.medium)).monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityIdentifier("account-reconciliation-account-progress")
                }
                counts(session.counts)
            }
        }
    }

    private func finishButton(_ session: ReconciliationSession) -> some View {
        Group {
            if session.readyToFinish {
                workflowButton("finish", symbol: "checkmark.circle", target: .finish) { begin(.finish) }
                    .buttonStyle(.borderedProminent)
            } else {
                workflowButton("finish", symbol: "checkmark.circle", target: .finish) { begin(.finish) }
                    .buttonStyle(.bordered)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .disabled(busy || stale || isEditing)
        .accessibilityIdentifier("account-reconciliation-finish")
    }

    private func workflowButton(_ key: String, subject: String? = nil, symbol: String? = nil, target: WorkspaceFocus,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if let symbol {
                Label(strings.reconciliation(key), systemImage: symbol)
            } else {
                Text(subject.map { strings.reconciliation(key, $0) } ?? strings.reconciliation(key))
                    .lineLimit(2)
            }
        }
        // These checklist actions support keyboard input even when macOS limits Tab navigation.
        .focusable(!busy && !stale, interactions: .edit)
        .focused($focus, equals: target)
        .accessibilityFocused($spokenFocus, equals: target)
        .onKeyPress(keys: [.space, .return], phases: .down) { key in
            guard key.modifiers.isEmpty, !busy, !stale else { return .ignored }
            action()
            return .handled
        }
    }

    private var selection: Binding<String?> {
        Binding(get: { checked?.accountId }, set: { if let id = $0 { selectAccount(id) } })
    }

    private func accountRail(_ accounts: [ReconciliationSession.CheckedAccount]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(strings.text(.accounts)).font(.headline).accessibilityAddTraits(.isHeader)
            List(selection: selection) {
                ForEach(accounts, id: \.accountId) { account in
                    HStack(alignment: .top, spacing: 8) {
                        EntityIcon(artwork: artwork(account.accountId), size: 23)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(account.name).font(.subheadline.weight(.medium))
                            Text(accountDetail(account)).font(.caption).foregroundStyle(.secondary)
                            accountStatus(account)
                        }
                    }
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("account-reconciliation-account-" + account.accountId)
                    .tag(account.accountId)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .accessibilityIdentifier("account-reconciliation-account-rail")
        }
        .disabled(busy)
    }

    private func accountPicker(_ accounts: [ReconciliationSession.CheckedAccount]) -> some View {
        EntitySearchPicker(title: strings.text(.accounts),
                           options: accounts.map { EntitySearchOption(id: $0.accountId, title: $0.name, detail: accountDetail($0)) },
                           selection: selection, strings: strings, accessibilityID: "tasks-session-account",
                           searchPrompt: strings.checks("searchAccounts"), allowsClearing: false,
                           optionArtwork: { artwork($0.id) },
                           optionStatus: { option in
                               session?.account(option.id).map { (statusLabel($0), statusSymbol($0)) }
                           },
                           presentation: $accountPickerOpen)
            .disabled(busy)
    }

    private func artwork(_ id: String) -> EntityIcon.Artwork {
        accountChoices[id]?.artwork ?? DirectoryIcons.accountArtwork("", type: "", usesTypeIcon: false)
    }

    private func accountTitle(_ account: ReconciliationSession.CheckedAccount) -> String {
        accountChoices[account.accountId]?.displayName(account.name, among: accountChoices.values, strings: strings) ?? account.name
    }

    private func accountDetail(_ account: ReconciliationSession.CheckedAccount) -> String {
        [accountChoices[account.accountId]?.subtitle(strings),
         strings.reconciliation("itemProgress", strings.count(account.counts.confirmed), strings.count(account.counts.total))]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func statusLabel(_ account: ReconciliationSession.CheckedAccount) -> String {
        strings.reconciliation("progress." + account.progress.rawValue)
    }

    private func statusSymbol(_ account: ReconciliationSession.CheckedAccount) -> String {
        switch account.progress {
        case .done: "checkmark.circle.fill"
        case .notStarted: "circle"
        case .working: "clock"
        case .attention: "exclamationmark.triangle"
        case .recheck: "arrow.clockwise.circle"
        }
    }

    private func accountStatus(_ account: ReconciliationSession.CheckedAccount) -> some View {
        let tone: ProductTone = switch account.progress {
        case .done: .success
        case .attention, .recheck: .warning
        case .notStarted, .working: .neutral
        }
        return StatusBadge(label: statusLabel(account), symbol: statusSymbol(account), tone: tone, style: .inline)
            .font(.caption)
    }

    private func checklist(ledgerDate: String?, inlinePage: Bool, showRail: Bool) -> some View {
        let railColumnMaxWidth = max(0, MainPageLayout.maximumWidth - 2 * MainPageLayout.inset - 205 - 25)
        return ScrollViewReader { scroll in
            VerticalScrollView(trailingPadding: inlinePage ? 0 : 5) {
                VStack(alignment: .leading, spacing: 12) {
                    Color.clear.frame(height: 0).id("reconciliation-top")
                    if let review, showsReview {
                        reviewContent(review)
                    } else if let editor {
                        form(editor)
                    } else if let session {
                        sessionDetail(session, ledgerDate: ledgerDate)
                    } else if let summary {
                        sessionList(summary)
                    } else if busy {
                        PanelLoadingState(title: strings.text(.ledgerLoading))
                    }
                }
                .frame(maxWidth: inlinePage && showRail ? railColumnMaxWidth : .infinity, alignment: .leading)
                .padding(.trailing, inlinePage && showRail ? MainPageLayout.inset : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(InlineMainPageColumn(active: inlinePage && !showRail))
            }
            .scrollEdgeEffectStyle(.hard, for: .top)
            .onChange(of: checked?.accountId) { _, _ in
                if reveal == nil { scroll.scrollTo(ChecklistDestination.account.scrollID, anchor: .top) }
            }
            .onChange(of: isEditing) { _, _ in
                if reveal == nil { scroll.scrollTo(ChecklistDestination.account.scrollID, anchor: .top) }
            }
            .task(id: busy || stale || isEditing ? nil : reveal) {
                guard !busy, !stale, !isEditing, let destination = reveal else { return }
                scroll.scrollTo(destination.scrollID, anchor: destination == .account ? .top : .center)
                // Wait until the rebuilt checklist has enabled its new focus target.
                await Task.yield()
                guard !Task.isCancelled, reveal == destination else { return }
                let target = focusTarget(for: destination, ledgerDate: ledgerDate)
                focus = target ?? (session?.status == "paused" ? .resume : .finish)
                spokenFocus = target ?? .accountHeading
                reveal = nil
            }
        }
    }

    private func focusTarget(for destination: ChecklistDestination, ledgerDate: String?) -> WorkspaceFocus? {
        switch destination {
        case .item(let id):
            guard active, let item = item(id) else { return nil }
            if let ledgerDate, session?.canQuickConfirm(item, on: ledgerDate) == true { return .quick(id) }
            return .details(id)
        case .completion:
            return session?.readyToFinish == true ? .finishReady : .nextAccount
        case .account:
            return nil
        }
    }

    private func sessionList(_ summary: ReconciliationSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if scopedRecord?.account.archived == false && !summary.sessions.contains(where: { $0.status != "completed" }) {
                Button(strings.reconciliation("start"), systemImage: "plus") { begin(.start) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("account-reconciliation-start")
            }
            if summary.sessions.isEmpty {
                PanelEmptyState(title: strings.reconciliation("empty"), symbol: "checkmark.circle")
            }
            sessionRows(summary.sessions)
        }
        .disabled(busy)
    }

    private func sessionRows(_ sessions: [ReconciliationSession]) -> some View {
        VStack(spacing: 0) {
            AlternatingRows(sessions, interactive: true) { value in
                Button {
                    show(value.id)
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            StatusBadge(label: strings.reconciliation(value.displayStatusKey),
                                        symbol: value.status == "completed" ? "checkmark.circle" : "clock",
                                        tone: value.partial || value.status == "paused" ? .warning :
                                            value.status == "completed" ? .success : .neutral)
                                .font(.caption)
                            Text(strings.accountDate(value.completedAt ?? value.startedAt))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.forward").foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("account-reconciliation-session-" + value.id)
            }
        }
    }

    private enum CheckGroup: String, CaseIterable {
        case balance, holdings, products, scope

        func includes(_ item: ReconciliationItem) -> Bool {
            switch self {
            case .balance: item.kind == "balance"
            case .holdings: ["cash", "holding"].contains(item.kind)
            case .products: item.kind == "product"
            case .scope: !["balance", "cash", "holding", "product"].contains(item.kind)
            }
        }
    }

    private func sessionDetail(_ value: ReconciliationSession, ledgerDate: String?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let checked {
                HStack(spacing: 8) {
                    EntityIcon(artwork: artwork(checked.accountId), size: 25)
                    Text(accountTitle(checked)).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        .accessibilityFocused($spokenFocus, equals: .accountHeading)
                        .accessibilityIdentifier("account-reconciliation-current-account")
                    Spacer(minLength: 6)
                    if value.status == "paused" {
                        workflowButton("resume", target: .resume) { request("resume", session: value) }
                            .accessibilityIdentifier("account-reconciliation-resume")
                    } else if value.status == "in_progress" {
                        Button(strings.reconciliation("pause")) { request("pause", session: value) }
                            .accessibilityIdentifier("account-reconciliation-pause")
                    }
                }
                LabeledContent(strings.reconciliation("lastSuccess"),
                               value: value.lastSuccessfulDate(for: checked).map(strings.accountDate) ?? strings.reconciliation("never"))
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("account-reconciliation-last-success")
                accountStatus(checked).font(.callout.weight(.medium))
                if checked.inventoryCoverageGap == true {
                    StatusBadge(label: strings.reconciliation("coverage"), symbol: "exclamationmark.circle", tone: .warning)
                }
                ForEach(CheckGroup.allCases, id: \.self) { group in
                    let items = (checked.items ?? []).filter(group.includes)
                    if !items.isEmpty {
                        SectionPanel {
                            VStack(alignment: .leading, spacing: 9) {
                                Text(strings.reconciliation("group." + group.rawValue))
                                    .font(.headline).accessibilityAddTraits(.isHeader)
                                VStack(spacing: 0) {
                                    AlternatingRows(items) { item in
                                        itemRow(item, ledgerDate: ledgerDate).id(item.id)
                                    }
                                }
                            }
                        }
                    }
                }
                if value.status != "completed" && checked.progress == .done {
                    completion(value, account: checked)
                        .id("reconciliation-completion")
                }
                if let relatedChanges { relatedChanges(checked) }
            }
            if let otherSessions = summary?.sessions.filter({ $0.id != value.id }), !otherSessions.isEmpty {
                DisclosureGroup(strings.reconciliation("history")) { sessionRows(otherSessions) }
                    .disclosureGroupStyle(FullWidthDisclosureStyle())
            }
            DisclosureGroup(strings.reconciliation("sessionDetails")) {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent(strings.checks("started"), value: strings.accountDate(value.startedAt))
                    if let date = value.completedAt {
                        LabeledContent(strings.checks("completed"), value: strings.accountDate(date))
                    }
                    LabeledContent(strings.checks("timezone"), value: options.timezone)
                    if !value.note.isEmpty { Text(value.note).textSelection(.enabled) }
                    if let note = value.closingNote, !note.isEmpty { Text(note).textSelection(.enabled) }
                }
                .font(.callout)
            }
            .disclosureGroupStyle(FullWidthDisclosureStyle())
        }
        .disabled(busy || stale)
    }

    private func completion(_ value: ReconciliationSession, account: ReconciliationSession.CheckedAccount) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            Label(strings.reconciliation("currentAccountDone"), systemImage: "checkmark.circle.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(palette.textTone(.success))
                .accessibilityAddTraits(.isHeader)
            if let next = value.nextUnfinished(after: account.accountId) {
                workflowButton("nextAccount", symbol: "arrow.right", target: .nextAccount) {
                    selectAccount(next)
                    let nextItem = value.account(next).flatMap { firstOutstandingCheck(in: orderedChecks($0)) }
                    reveal = nextItem.map { .item($0.id) } ?? .account
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("account-reconciliation-next-account")
            } else if value.readyToFinish {
                workflowButton("finish", target: .finishReady) { begin(.finish) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("account-reconciliation-finish-ready")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.pillBackground(.success), in: shape)
        .overlay {
            shape.strokeBorder(palette.pillBorder(.success), lineWidth: palette.increasedContrast ? 1 : 0.75)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func counts(_ value: ReconciliationCounts) -> some View {
        let pills: [(String, String, String, ProductTone)] = [
            (strings.reconciliation("outcome.confirmed"), strings.count(value.confirmed), "checkmark.circle", .success),
            (strings.reconciliation("outcome.pending"), strings.count(value.pending), "clock", .neutral),
            (strings.reconciliation("outcome.skipped"), strings.count(value.skipped), "forward", .neutral),
            (strings.reconciliation("outcome.unresolved"), strings.count(value.unresolved), "exclamationmark.circle", .loss),
        ].filter { _, count, _, _ in count != "0" }
        return Group {
            if pills.isEmpty {
                Text(strings.reconciliation("counts", strings.count(value.confirmed), strings.count(value.pending),
                                            strings.count(value.skipped), strings.count(value.unresolved)))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        ForEach(pills.indices, id: \.self) { index in
                            let pill = pills[index]
                            StatusBadge(label: "\(pill.0) \(pill.1)", symbol: pill.2, tone: pill.3)
                                .font(.caption)
                        }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 6)], alignment: .leading, spacing: 6) {
                        ForEach(pills.indices, id: \.self) { index in
                            let pill = pills[index]
                            StatusBadge(label: "\(pill.0) \(pill.1)", symbol: pill.2, tone: pill.3)
                                .font(.caption)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strings.reconciliation("counts", strings.count(value.confirmed), strings.count(value.pending),
                                                   strings.count(value.skipped), strings.count(value.unresolved)))
        .accessibilityIdentifier("account-reconciliation-counts")
    }

    private func itemRow(_ item: ReconciliationItem, ledgerDate: String?) -> some View {
        let attempts = item.attempts ?? []
        return VStack(alignment: .leading, spacing: 5) {
            itemPrimaryLine(item)
            itemMetaLine(item, hasAttempts: !attempts.isEmpty)
            if !item.note.isEmpty {
                Text(item.note).font(.caption).foregroundStyle(.secondary)
            }
            if !attempts.isEmpty, expandedAttempts.contains(item.id) {
                itemAttemptsList(attempts, item: item)
            }
            if active {
                let canQuickConfirm = ledgerDate.map { session?.canQuickConfirm(item, on: $0) == true } ?? false
                HStack {
                    if let ledgerDate, canQuickConfirm {
                        workflowButton("quickConfirm", target: .quick(item.id)) {
                            quickConfirm(item, asOfDate: ledgerDate)
                        }
                            .buttonStyle(.bordered)
                            .accessibilityLabel(strings.reconciliation("quickConfirmFor", itemLabel(item)))
                            .accessibilityHint(strings.reconciliation("quickDate", strings.civilDate(ledgerDate), options.timezone))
                            .accessibilityIdentifier("account-reconciliation-quick-" + item.id)
                    }
                    Group {
                        if canQuickConfirm {
                            workflowButton("checkDetails", symbol: "list.bullet.rectangle", target: .details(item.id)) {
                                begin(.item(item.id))
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                        } else {
                            workflowButton("checkDetails", target: .details(item.id)) { begin(.item(item.id)) }
                        }
                    }
                    .help(strings.reconciliation("checkDetails"))
                    .accessibilityLabel(strings.reconciliation("checkDetailsFor", itemLabel(item)))
                    .accessibilityIdentifier("account-reconciliation-check-" + item.id)
                    differenceMenu(item)
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 5)
    }

    private func itemPrimaryLine(_ item: ReconciliationItem) -> some View {
        let hasPrimaryValue = item.kind != "scope" && item.kind != "removed"
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(itemLabel(item))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .help(item.kind == "scope" ? strings.reconciliation("scopeHelp") : "")
                Spacer(minLength: 10)
                if hasPrimaryValue {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(strings.reconciliation(ledgerValueKey(item)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        FinancialValueText(display(item.value, item: item), help: item.value)
                    }
                }
                itemOutcomeBadge(item)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(itemLabel(item))
                        .font(.subheadline.weight(.semibold))
                        .help(item.kind == "scope" ? strings.reconciliation("scopeHelp") : "")
                    Spacer(minLength: 8)
                    itemOutcomeBadge(item)
                }
                if hasPrimaryValue {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(strings.reconciliation(ledgerValueKey(item)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        FinancialValueText(display(item.value, item: item), help: item.value)
                    }
                }
            }
        }
    }

    private func itemOutcomeBadge(_ item: ReconciliationItem) -> some View {
        let label = strings.reconciliation(item.recheckRequired ? "checkAgain" : "outcome." + item.outcome)
        let tone: ProductTone = if item.recheckRequired {
            .warning
        } else {
            switch item.outcome {
            case "confirmed": .success
            case "unresolved": .loss
            default: .neutral
            }
        }
        let symbol = if item.recheckRequired {
            "arrow.clockwise.circle"
        } else {
            switch item.outcome {
            case "confirmed": "checkmark.circle.fill"
            case "unresolved": "exclamationmark.circle.fill"
            case "skipped": "minus.circle"
            default: "circle"
            }
        }
        return HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.caption2)
                .accessibilityHidden(true)
            Text(label)
                .font(.caption.weight(.medium))
        }
        .foregroundStyle(palette.textTone(tone))
        .fixedSize()
    }

    @ViewBuilder
    private func itemMetaLine(_ item: ReconciliationItem, hasAttempts: Bool) -> some View {
        let metaParts = itemMetaParts(item)
        if !metaParts.isEmpty || item.archivedNonzero == true || hasAttempts {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    if !metaParts.isEmpty {
                        Text(metaParts.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    if item.archivedNonzero == true {
                        Label(strings.reconciliation("coverage"), systemImage: "archivebox")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if hasAttempts {
                    let isExpanded = expandedAttempts.contains(item.id)
                    Button {
                        if isExpanded {
                            expandedAttempts.remove(item.id)
                        } else {
                            expandedAttempts.insert(item.id)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.forward")
                                .font(.caption2.weight(.semibold))
                                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                                .animation(reduceMotion ? nil : .spring(duration: 0.2, bounce: 0), value: isExpanded)
                                .accessibilityHidden(true)
                            Text(strings.reconciliation("attempts"))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isExpanded ? .isSelected : [])
                    .accessibilityIdentifier("account-reconciliation-attempts-" + item.id)
                }
            }
        }
    }

    private func itemMetaParts(_ item: ReconciliationItem) -> [String] {
        var parts: [String] = []
        if let cost = item.cost, let currency = item.currency {
            parts.append("\(strings.reconciliation("unitCost")) \(MoneyText.audit(Money(amount: cost, currency: currency), strings: strings))")
        }
        if let reference = item.referenceValue, !reference.isEmpty {
            parts.append("\(strings.reconciliation(referenceValueKey(item))) \(display(reference, item: item))")
        }
        if !item.source.asOfDate.isEmpty {
            let zone = item.source.timezone.flatMap { $0 == options.timezone ? nil : $0 }
            let source = [strings.civilDate(item.source.asOfDate), item.source.asOfTime ?? "",
                          zone ?? "", item.source.reference]
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            if !source.isEmpty { parts.append(source) }
        }
        return parts
    }

    private func itemAttemptsList(_ attempts: [ReconciliationItem.Attempt], item: ReconciliationItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(attempts.enumerated().reversed()), id: \.offset) { _, attempt in
                let zone = attempt.source.timezone.flatMap { $0 == options.timezone ? nil : $0 }
                let evidence = [strings.accountDate(attempt.checkedAt), strings.reconciliation("outcome." + attempt.outcome),
                                attempt.source.asOfDate.isEmpty ? "" : strings.civilDate(attempt.source.asOfDate),
                                attempt.source.asOfTime ?? "", zone ?? "", attempt.source.reference,
                                item.kind == "scope" ? "" : attempt.value.map { display($0, item: item) } ?? "",
                                attempt.note]
                Text(evidence.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.leading, 8)
        .padding(.top, 2)
    }

    private func differenceMenu(_ item: ReconciliationItem) -> some View {
        Menu {
            if item.canAdjust {
                Button(strings.reconciliation("directAdjustment")) { begin(.adjust(item.id)) }
                    .accessibilityIdentifier("account-reconciliation-adjust-" + item.id)
            }
            if ["cash", "balance"].contains(item.kind) && !liability && choice?.trackingMode != "manual_value" {
                Menu(strings.reconciliation("missingTransaction")) {
                    Button(strings.ledger("kind.money_added")) { openCorrection(.ledger(.moneyIn), item: item) }
                    Button(strings.ledger("kind.money_removed")) { openCorrection(.ledger(.moneyOut), item: item) }
                }
            }
            if item.kind == "balance" && choice?.trackingMode == "manual_value" {
                Button(strings.ledger("kind.value_update")) { openCorrection(.ledger(.value), item: item) }
            }
            if choice?.trackingMode == "holdings" && !liability && choice?.accountType != "cash_on_hand" && (item.kind == "scope" || (item.kind == "holding" && item.archivedNonzero != true)) {
                Menu(strings.reconciliation("missingTransaction")) {
                    Button(strings.ledger("kind.buy")) {
                        openCorrection(.position(.buy, holdingID: item.holdingId), item: item)
                    }
                    Button(strings.ledger("kind.sell")) {
                        openCorrection(.position(.sell, holdingID: item.holdingId), item: item)
                    }
                }
                if item.kind == "scope" {
                    Button(strings.investment("entry.existing")) { openCorrection(.position(.existing, holdingID: nil), item: item) }
                }
            }
            if let id = item.productId, item.kind == "product" {
                Button(strings.product("title")) { openCorrection(.product(id), item: item) }
            }
            Divider()
            Button(strings.reconciliation("outcome.unresolved")) {
                begin(.item(item.id))
                outcome = "unresolved"
            }
        } label: {
            Label(strings.reconciliation("difference"), systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .help(strings.reconciliation("difference"))
        .accessibilityLabel(strings.reconciliation("differenceFor", itemLabel(item)))
        .accessibilityIdentifier("account-reconciliation-difference-" + item.id)
    }

    @ViewBuilder private func form(_ action: Editor) -> some View {
        ResponsiveFormRows {
            VStack(alignment: .leading, spacing: 10) {
                switch action {
                case .start:
                    Text(strings.reconciliation("start")).font(.headline)
                        .help(strings.reconciliation("startHelp"))
                case .finish:
                    Text(strings.reconciliation("finish")).font(.headline)
                    if let session {
                        if session.readyToFinish {
                            Label(strings.reconciliation("readyToFinish"), systemImage: "checkmark.circle.fill")
                                .foregroundStyle(palette.textTone(.success))
                        } else {
                            Text(strings.reconciliation("finishIncomplete")).foregroundStyle(.secondary)
                            finishIssues(session)
                            Toggle(strings.reconciliation("allowPartial"), isOn: $allowPartial)
                                .accessibilityIdentifier("account-reconciliation-partial")
                        }
                    }
                case .item(let id):
                    if let item = item(id) {
                        Text(itemLabel(item)).font(.headline)
                        FormPickerRow(title: strings.reconciliation("outcome"), selection: $outcome,
                                      options: ["confirmed", "unresolved", "skipped", "pending"],
                                      accessibilityID: "account-reconciliation-outcome") {
                            strings.reconciliation("outcome." + $0)
                        }
                        if outcome == "confirmed" {
                            if let calendar = options.calendar, let earliest = calendar.day("1900-01-01") {
                                let latest = calendar.singleDay(.now).start
                                LedgerDateField(title: strings.reconciliation("sourceDate"),
                                                date: Binding(get: { date ?? latest }, set: { date = $0 }),
                                                bounds: earliest...latest, dates: calendar, strings: strings,
                                                clock: { latest }, accessibilityID: "account-reconciliation-date")
                                Toggle(strings.checks("includeSourceTime"), isOn: $includesTime)
                                    .accessibilityIdentifier("account-reconciliation-with-source-time")
                                if includesTime {
                                    LedgerLocalTimeField(title: strings.checks("sourceTime"), time: $sourceTime,
                                                         precision: .second, strings: strings,
                                                         accessibilityID: "account-reconciliation-source-time")
                                    Text(options.timezone).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            textField("reference", $reference)
                            if item.canAdjust {
                                textField(referenceValueKey(item), $referenceAmount, identifier: "referenceAmount")
                                    .help(isCardBalance(item) ? strings.reconciliation("cardDebtHelp") :
                                          isLiabilityBalance(item) ? strings.reconciliation("owedReferenceHelp") : "")
                            }
                        }
                    }
                case .adjust(let id):
                    if let item = item(id) {
                        Text(itemLabel(item)).font(.headline)
                        LabeledContent(strings.reconciliation(ledgerValueKey(item)), value: display(item.value, item: item))
                            .monospacedDigit()
                        let target = item.kind == "holding" ? "targetQuantity" : "targetBalance"
                        let targetLabel = isCardBalance(item) ? "targetCardDebt" : isLiabilityBalance(item) ? "targetOwed" : target
                        textField(targetLabel, $balance, identifier: target)
                            .help(isCardBalance(item) ? strings.reconciliation("cardDebtHelp") :
                                  isLiabilityBalance(item) ? strings.reconciliation("owedTargetHelp") : "")
                        if item.kind == "holding" { textField("targetTotalCost", $cost, identifier: "cost") }
                    }
                }
                textField(noteRequired(for: action) ? "requiredNote" : "note", $note, identifier: "note")
            }
        }
        .disabled(busy)
    }

    private func noteRequired(for action: Editor) -> Bool {
        switch action {
        case .item: outcome == "skipped" || outcome == "unresolved"
        case .finish: session?.readyToFinish == false
        default: false
        }
    }

    private func textField(_ key: String, _ binding: Binding<String>, identifier: String? = nil) -> some View {
        let label = strings.reconciliation(key)
        return LabeledContent(label) {
            TextField(label, text: binding).labelsHidden()
                .accessibilityIdentifier("account-reconciliation-" + (identifier ?? key))
        }
    }

    @ViewBuilder private func reviewContent(_ review: Review) -> some View {
        Text(editor == .finish ? strings.reconciliation("finishReview") : strings.ledger("entry.previewTitle"))
            .font(.headline).accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("account-reconciliation-review")
        switch review {
        case .quickCheck(_, let itemID):
            if let item = item(itemID) {
                Text(itemLabel(item)).font(.subheadline.weight(.semibold))
            }
        case .session(let plan):
            Text(strings.reconciliation(plan.result.displayStatusKey))
                .accessibilityIdentifier("account-reconciliation-review-status")
            if editor == .finish {
                counts(plan.result.counts)
                finishResults(plan.result)
                if plan.result.partial { finishIssues(plan.result) }
            } else if let checked, let checked = plan.result.account(checked.accountId) {
                counts(checked.counts)
                if case .item(let key) = editor,
                   let checkedItem = checked.items?.first(where: { $0.id == key }) {
                    Text(itemLabel(checkedItem))
                    Text(strings.reconciliation("outcome." + checkedItem.outcome))
                    if let comparison = plan.comparison {
                        LabeledContent(strings.reconciliation(ledgerValueKey(checkedItem))) {
                            FinancialValueText(display(comparison.current, item: checkedItem), help: comparison.current)
                        }
                        LabeledContent(strings.reconciliation(referenceValueKey(checkedItem))) {
                            FinancialValueText(display(comparison.reference, item: checkedItem), help: comparison.reference)
                        }
                        LabeledContent(strings.ledger("entry.delta")) {
                            FinancialValueText(display(comparison.difference, item: checkedItem),
                                               tone: MoneyText.changeTone(for: comparison.difference),
                                               help: comparison.difference)
                        }
                    }
                    if !checkedItem.source.asOfDate.isEmpty {
                        Text([strings.civilDate(checkedItem.source.asOfDate), checkedItem.source.asOfTime ?? "",
                              checkedItem.source.timezone ?? "", checkedItem.source.reference]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !checkedItem.note.isEmpty { Text(checkedItem.note) }
                }
            }
            if let closing = plan.result.closingNote, !closing.isEmpty { Text(closing) }
        case .adjustment(let plan):
            Text(strings.reconciliation("directAdjustment")).font(.headline)
            SectionPanel(style: .inset) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array((plan.changes ?? []).enumerated()), id: \.offset) { _, change in
                        if let endpoints = change.review, !endpoints.isEmpty {
                            ForEach(Array(endpoints.enumerated()), id: \.offset) { _, endpoint in
                                let isOwed = liability && endpoint.target == "account_value"
                                let current = isOwed ? "ledgerOwed" : (endpoint.target == "holding_quantity" ? "quantity" : "ledgerValue")
                                let target = isOwed ? "targetOwed" : (endpoint.target == "holding_quantity" ? "targetQuantity" : "adjustmentTarget")
                                LabeledContent(strings.reconciliation(current)) {
                                    FinancialValueText(displayAdjustment(endpoint.before, endpoint, owed: isOwed), help: endpoint.before)
                                }
                                LabeledContent(strings.reconciliation(target)) {
                                    FinancialValueText(displayAdjustment(endpoint.after, endpoint, owed: isOwed), help: endpoint.after)
                                }
                                LabeledContent(strings.ledger("entry.delta")) {
                                    FinancialValueText(displayAdjustment(endpoint.delta, endpoint, owed: isOwed),
                                                       tone: MoneyText.changeTone(for: endpoint.delta), help: endpoint.delta)
                                }
                            }
                        }
                        ForEach(change.effects.filter { $0.target == "holding_cost" }) { effect in
                            if let money = effect.money {
                                let sign = effect.direction == "removed" ? "−" : effect.direction == "added" ? "+" : ""
                                LabeledContent(strings.reconciliation("cost")) {
                                    FinancialValueText(sign + MoneyText.audit(money, strings: strings), help: money.exactDescription)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func finishResults(_ value: ReconciliationSession) -> some View {
        SectionPanel {
            AlternatingRows(value.accountWork) { account in
                let progress = strings.reconciliation("itemProgress", strings.count(account.counts.confirmed),
                                                      strings.count(account.counts.total))
                LabeledContent {
                    VStack(alignment: .trailing, spacing: 2) {
                        accountStatus(account)
                        Text(progress).font(.caption).foregroundStyle(.secondary)
                    }
                } label: {
                    Text(accountTitle(account)).fontWeight(.medium)
                }
                .padding(.vertical, 3)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accountTitle(account))
                .accessibilityValue([statusLabel(account), progress].joined(separator: ", "))
                .accessibilityIdentifier("account-reconciliation-review-account-" + account.accountId)
            }
        }
    }

    private func finishIssues(_ value: ReconciliationSession) -> some View {
        ForEach(value.affectedAccounts, id: \.accountId) { account in
            SectionPanel {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(accountTitle(account)).font(.subheadline.weight(.semibold))
                        Spacer(minLength: 6)
                        Button(strings.reconciliation("reviewAccount")) { returnTo(account.accountId) }
                            .disabled(uncertain)
                    }
                    accountStatus(account).font(.caption)
                    ForEach((account.items ?? []).filter { $0.outcome != "confirmed" || $0.recheckRequired }) { item in
                        Button {
                            returnTo(account.accountId, itemID: item.id)
                        } label: {
                            HStack(spacing: 8) {
                                LabeledContent(itemLabel(item),
                                               value: strings.reconciliation(item.recheckRequired ? "checkAgain" : "outcome." + item.outcome))
                                Image(systemName: "chevron.forward")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .interactiveRow(cornerRadius: 6)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .disabled(uncertain)
                    }
                    if account.inventoryCoverageGap == true || session?.account(account.accountId)?.inventoryCoverageGap == true {
                        Text(strings.reconciliation("coverage")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func returnTo(_ accountID: String, itemID: String? = nil) {
        selectAccount(accountID)
        review = nil
        editor = nil
        issue = nil
        reveal = itemID.map { .item($0) } ?? .account
    }

    private func displayAdjustment(_ raw: String, _ endpoint: LedgerReview, owed: Bool) -> String {
        if endpoint.target == "holding_quantity" { return MoneyText.quantity(raw, strings: strings) }
        // Ledger reviews use signed account balances. Reconciliation displays
        // liabilities on the same owed basis as its editable target and evidence.
        let value = MoneyText.signedAccountValue(raw, liability: owed)
        return endpoint.currency.map { MoneyText.audit(Money(amount: value, currency: $0), strings: strings) } ?? value
    }

    private var footer: some View {
        HStack {
            if isEditing && !uncertain {
                Button(strings.reconciliation("back"), action: back)
                    .keyboardShortcut(.cancelAction).disabled(busy)
                    .accessibilityIdentifier("account-reconciliation-back")
            } else if isSheet {
                Button(strings.reconciliation("close")) { dismiss() }
                    .keyboardShortcut(accountPickerOpen ? nil : .cancelAction).disabled(busy || uncertain)
                    .accessibilityIdentifier("account-reconciliation-close")
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            if let review, showsReview {
                Button(confirmationTitle) { confirm(review) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(busy)
                    .accessibilityIdentifier("account-reconciliation-confirm")
            } else if let editor {
                Button(strings.ledger("entry.preview")) { preview(editor) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(busy || stale)
                    .accessibilityIdentifier("account-reconciliation-preview")
            }
            if stale || (session == nil && summary == nil && issue != nil) {
                Button(strings.text(.retry)) { Task { await load() } }.disabled(busy || uncertain)
            }
        }
    }

    private var confirmationTitle: String {
        if uncertain { return strings.ledger("entry.retryConfirm") }
        switch editor {
        case .start: return strings.reconciliation("start")
        case .finish: return strings.reconciliation("finishConfirm")
        case .item: return strings.checks("confirmCheck")
        default: return strings.ledger("entry.confirm")
        }
    }

    private func item(_ id: String) -> ReconciliationItem? { checked?.items?.first { $0.id == id } }

    private func itemLabel(_ item: ReconciliationItem) -> String {
        switch item.kind {
        case "scope", "balance", "cash": strings.reconciliation("kind." + item.kind) +
            (item.kind == "cash" ? " · " + (item.currency ?? "") : "")
        default: item.instrumentId.flatMap { session?.instrumentDisplayNames?[$0] } ?? item.label
        }
    }

    private func isLiabilityBalance(_ item: ReconciliationItem) -> Bool {
        liability && item.kind == "balance"
    }

    private func isCardBalance(_ item: ReconciliationItem) -> Bool {
        item.kind == "balance" && choice?.accountType == "credit_card"
    }

    private func ledgerValueKey(_ item: ReconciliationItem) -> String {
        if isCardBalance(item) { return "ledgerCardDebt" }
        if isLiabilityBalance(item) { return "ledgerOwed" }
        switch item.kind {
        case "holding": return "quantity"
        case "product": return "productPrincipal"
        default: return "ledgerValue"
        }
    }

    private func referenceValueKey(_ item: ReconciliationItem) -> String {
        if isCardBalance(item) { return "referenceCardDebt" }
        return isLiabilityBalance(item) ? "referenceOwed" : "referenceAmount"
    }

    private func display(_ raw: String?, item: ReconciliationItem) -> String {
        guard let raw, !raw.isEmpty else { return strings.text(.unavailable) }
        if item.kind == "holding" { return MoneyText.quantity(raw, precision: 16, strings: strings) }
        return item.currency.map { MoneyText.audit(Money(amount: raw, currency: $0), strings: strings) } ?? strings.text(.unavailable)
    }

    private func back() {
        issue = nil
        if review != nil { review = nil }
        else { editor = nil }
    }

    private func begin(_ value: Editor) {
        editor = value
        issue = nil
        note = ""
        reference = ""
        referenceAmount = ""
        date = nil
        includesTime = false
        sourceTime = options.calendar?.localTime(at: .now) ?? .midnight
        outcome = "confirmed"
        allowPartial = false
        balance = ""
        cost = ""
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            let choices: [ReconciliationAccountChoice] = try await AccountService.call(
                paths, .reconciliation, "account_choices", ReconciliationAccountChoice.Request(includeArchived: true))
            guard !Task.isCancelled else { return }
            accountChoices = Dictionary(uniqueKeysWithValues: choices.map { ($0.id, $0) })
            if let scopedRecord {
                summary = try await AccountService.call(paths, .reconciliation, "list", AccountService.ID(id: scopedRecord.id))
            }
            if let id = session?.id ?? initialSessionID ?? summary?.sessions.first(where: { $0.status != "completed" })?.id {
                try await readSession(id)
            }
        } catch {
            if !Task.isCancelled {
                stale = true
                issue = AccountService.error(error, strings: strings)
            }
        }
    }

    private func selectAccount(_ id: String) {
        guard let session, session.account(id) != nil else { return }
        selections[session.id] = id
    }

    private func fetchSession(_ id: String) async throws -> ReconciliationSession {
        try await AccountService.call(paths, .reconciliation, "workbench", AccountService.ID(id: id))
    }

    private func readSession(_ id: String) async throws {
        let result = try await fetchSession(id)
        try Task.checkCancellation()
        session = result
        stale = false
        if let id = result.selectedAccount(saved: selections[result.id], preferred: preferredAccount) {
            selectAccount(id)
        }
    }

    private func show(_ id: String) {
        run {
            do { try await readSession(id) }
            catch {
                stale = session?.id == id
                throw error
            }
        }
    }

    private func openCorrection(_ action: Correction.Action, item: ReconciliationItem) {
        guard let session, let checked else { return }
        let link = ReconciliationAdjustment.Link(sessionId: session.id, accountId: checked.accountId, itemId: item.id,
                                                  expectedRevision: session.revision, financialRevision: checked.financialRevision)
        run {
            let account = try await AccountClient.detail(paths, id: checked.accountId).record.account
            if case .product = action {} else { ledgerOptions = try await LedgerClient.options(paths) }
            correction = Correction(action: action, account: account, link: link)
        }
    }

    private func updated() {
        if let id = session?.id { show(id) }
        NotificationCenter.default.post(name: .taskChecksChanged, object: nil)
        didChange()
    }

    private func request(_ verb: String, session: ReconciliationSession) {
        submit(ReconciliationAction(action: verb, sessionId: session.id, expectedRevision: session.revision))
    }

    private func submit(_ command: ReconciliationAction) {
        run {
            let result: ReconciliationPreview = try await AccountService.call(paths, .reconciliation, "preview", command)
            review = .session(result)
        }
    }

    private func preview(_ operation: Editor) {
        if operation == .start, let scopedRecord {
            submit(ReconciliationAction(action: "start", accountIds: [scopedRecord.id], note: note))
            return
        }
        guard let session, let checked else { return }
        switch operation {
        case .start: break
        case .finish:
            submit(ReconciliationAction(action: "finish", sessionId: session.id, expectedRevision: session.revision,
                                        note: note, allowPartial: allowPartial))
        case .item(let id):
            let today = options.calendar?.label(.now) ?? options.today
            let source: ReconciliationSource? = outcome == "confirmed" ? .init(
                reference: reference.trimmingCharacters(in: .whitespacesAndNewlines),
                asOfDate: date.flatMap { options.calendar?.label($0) } ?? today,
                asOfTime: includesTime ? sourceTime.wireValue : nil
            ) : nil
            let raw = referenceAmount.trimmingCharacters(in: .whitespacesAndNewlines)
            var value: String?
            if source != nil, !raw.isEmpty {
                let codec = AccountService.decimalCodec(maximum: 16, signed: true, strings: strings)
                guard case .success(let normalized) = codec.parse(raw) else {
                    issue = strings.account("tools.error.referenceValue")
                    return
                }
                value = normalized
            }
            submit(ReconciliationAction(action: "check", sessionId: session.id, expectedRevision: session.revision,
                                        accountId: checked.accountId, itemId: id, financialRevision: checked.financialRevision,
                                        outcome: outcome, source: source, referenceComparable: source?.asOfDate == today && value != nil,
                                        referenceValue: value,
                                        note: note))
        case .adjust(let id):
            guard let item = item(id), let currency = item.currency else { return }
            let quantity = item.kind == "holding"
            let link = ReconciliationAdjustment.Link(sessionId: session.id, accountId: checked.accountId, itemId: id,
                                                      expectedRevision: session.revision, financialRevision: checked.financialRevision)
            let codec = AccountService.decimalCodec(maximum: quantity ? 8 : 4, signed: isCardBalance(item), strings: strings)
            guard case .success(let amount) = codec.parse(balance) else {
                issue = strings.account("tools.error.amount")
                return
            }
            var totalCost: String?
            if quantity {
                guard case .success(let exact) = AccountService.decimalCodec(strings: strings).parse(cost) else {
                    issue = strings.account("tools.error.amount")
                    return
                }
                totalCost = exact
            }
            let request = ReconciliationAdjustment(link: link, accountId: checked.accountId, holdingId: item.holdingId,
                                                  balance: quantity ? nil : amount, currency: currency,
                                                  quantity: quantity ? amount : nil,
                                                  totalCost: totalCost, note: note)
            run {
                let result: ReconciliationAdjustmentPreview = try await AccountService.call(paths, .reconciliation, "preview_adjustment", request)
                review = .adjustment(result)
            }
        }
    }

    private func quickConfirm(_ item: ReconciliationItem, asOfDate: String) {
        guard active, let session, let checked, session.canQuickConfirm(item, on: asOfDate) else { return }
        let action = ReconciliationAction(action: "check_today", sessionId: session.id, expectedRevision: session.revision,
                                          accountId: checked.accountId, itemId: item.id, financialRevision: item.financialRevision,
                                          outcome: "confirmed", source: .init(reference: "", asOfDate: asOfDate))
        run(confirming: true) {
            let plan: ReconciliationPreview = try await AccountService.call(paths, .reconciliation, "preview", action)
            let quick = Review.quickCheck(plan, itemID: item.id)
            review = quick
            try await commit(quick)
        }
    }

    private func confirm(_ review: Review) {
        run(confirming: true) { try await commit(review) }
    }

    private func commit(_ review: Review) async throws {
        let previousAccount = checked?.accountId
        let previousEditor = editor
        switch review {
        case .session(let plan):
            let receipt: ReconciliationSession = try await AccountService.call(
                paths, .reconciliation, "confirm", AccountService.ID(id: plan.planId))
            let refreshed = try await fetchVerifiedSession(receipt.id)
            try ReconciliationReceiptVerifier.verify(receipt: receipt, preview: plan.result, refreshed: refreshed,
                                                      closing: previousEditor == .finish)
            session = refreshed
        case .quickCheck(let plan, let itemID):
            let receipt: ReconciliationSession = try await AccountService.call(
                paths, .reconciliation, "confirm", AccountService.ID(id: plan.planId))
            guard let previousAccount else { throw ReconciliationReceiptVerifier.Failure.unverified }
            try await verifyQuickCheck(receipt: receipt, preview: plan.result, accountID: previousAccount, itemID: itemID)
        case .adjustment(let plan):
            let _: [LedgerPreview] = try await AccountService.call(paths, .reconciliation, "confirm_adjustment", AccountService.ID(id: plan.planId))
            if let id = session?.id { try await readSession(id) }
        }
        stale = false
        self.review = nil
        editor = nil
        uncertain = false
        if !review.isQuickCheck, let scopedRecord {
            if let latest: ReconciliationSummary = try? await AccountService.call(
                paths, .reconciliation, "list", AccountService.ID(id: scopedRecord.id)) {
                summary = latest
            }
        }
        if case .item(let itemID) = previousEditor, let previousAccount {
            advanceAfterCheck(accountID: previousAccount, itemID: itemID)
        }
        NotificationCenter.default.post(name: .taskChecksChanged, object: nil)
        didChange()
    }

    private func fetchVerifiedSession(_ id: String) async throws -> ReconciliationSession {
        do { return try await fetchSession(id) }
        catch { throw ReconciliationReceiptVerifier.Failure.unverified }
    }

    private func verifyQuickCheck(receipt: ReconciliationSession, preview: ReconciliationSession,
                                  accountID: String, itemID: String) async throws {
        let refreshed = try await fetchVerifiedSession(receipt.id)
        try ReconciliationReceiptVerifier.verifyQuickCheck(receipt: receipt, preview: preview, refreshed: refreshed,
                                                            accountID: accountID, itemID: itemID)
        session = refreshed
        advanceAfterCheck(accountID: accountID, itemID: itemID)
    }

    private func advanceAfterCheck(accountID: String, itemID: String) {
        guard let session, session.status == "in_progress", let account = session.account(accountID) else { return }
        if account.progress == .done {
            reveal = .completion
        } else {
            let items = orderedChecks(account)
            guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
            let remaining = Array(items.dropFirst(index + 1)) + items.prefix(index)
            let next = firstOutstandingCheck(in: remaining)
            reveal = .item(next?.id ?? itemID)
        }
    }

    private func orderedChecks(_ account: ReconciliationSession.CheckedAccount) -> [ReconciliationItem] {
        CheckGroup.allCases.flatMap { group in (account.items ?? []).filter(group.includes) }
    }

    private func firstOutstandingCheck(in items: [ReconciliationItem]) -> ReconciliationItem? {
        items.first { $0.outcome == "pending" } ?? items.first { $0.recheckRequired || $0.outcome != "confirmed" }
    }

    private func run(confirming: Bool = false, _ work: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do { try await work() }
            catch {
                if confirming && review != nil && !AccountService.canReviewAgain(error) {
                    uncertain = true
                } else if confirming || AccountService.canReviewAgain(error) {
                    uncertain = false
                    review = nil
                    if let id = session?.id {
                        do { try await readSession(id) }
                        catch { stale = true }
                    }
                }
                if uncertain, editor == .finish {
                    issue = strings.reconciliation("verifyFinish")
                } else if uncertain && review?.isQuickCheck == true {
                    issue = strings.reconciliation("verifyCheck")
                } else {
                    issue = AccountService.error(error, strings: strings)
                }
            }
        }
    }
}
