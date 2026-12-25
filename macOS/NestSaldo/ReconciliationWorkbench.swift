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

    enum Editor: Equatable {
        case start, finish, item(String), adjust(String)
    }

    enum Review {
        case session(ReconciliationPreview)
        case quickCheck(ReconciliationPreview, itemID: String)
        case adjustment(ReconciliationAdjustmentPreview)

        var isQuickCheck: Bool {
            if case .quickCheck = self { return true }
            return false
        }
    }

    @Environment(\.dismiss) var dismiss
    @Environment(\.themePalette) var palette
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.mainPageGutter) var mainPageGutter
    @State var summary: ReconciliationSummary?
    @State var session: ReconciliationSession?
    @State var accountChoices: [String: ReconciliationAccountChoice] = [:]
    @State var stale = false
    @State var editor: Editor?
    @State var review: Review?
    @State var busy = false
    @State var uncertain = false
    @State var issue: String?
    @State var note = ""
    @State var reference = ""
    @State var referenceAmount = ""
    @State var date: Date?
    @State var includesTime = false
    @State var sourceTime = LedgerLocalTime.midnight
    @State var outcome = "confirmed"
    @State var allowPartial = false
    @State var balance = ""
    @State var cost = ""
    @State var correction: Correction?
    @State var ledgerOptions: LedgerFormContext?
    @State var accountPickerOpen = false
    @State var reveal: ChecklistDestination?
    @State var expandedAttempts: Set<String> = []
    @FocusState var focus: WorkspaceFocus?
    @AccessibilityFocusState(for: .voiceOver) var spokenFocus: WorkspaceFocus?

    enum WorkspaceFocus: Hashable {
        case quick(String), details(String), accountHeading, nextAccount, finish, finishReady, resume
    }

    enum ChecklistDestination: Equatable {
        case item(String), completion, account

        var scrollID: String {
            switch self {
            case .item(let id): id
            case .completion: "reconciliation-completion"
            case .account: "reconciliation-top"
            }
        }
    }

    struct Correction: Identifiable {
        enum Action {
            case ledger(LedgerEntryEditor.Kind), position(InvestmentEntryOperation, holdingID: String?), product(String)
        }
        let id = UUID()
        let action: Action
        let account: LedgerAccount
        let link: ReconciliationAdjustment.Link
    }

    var checked: ReconciliationSession.CheckedAccount? {
        guard let session else { return nil }
        return session.account(session.selectedAccount(saved: selections[session.id], preferred: preferredAccount) ?? "")
    }

    var choice: ReconciliationAccountChoice? { checked.flatMap { accountChoices[$0.accountId] } }
    var liability: Bool { choice?.liability == true }
    var active: Bool { session?.status == "in_progress" && choice?.archived == false && !stale }
    var isSheet: Bool { scopedRecord != nil }
    var isEditing: Bool { editor != nil || showsReview }

    var showsReview: Bool {
        guard let review else { return false }
        return !review.isQuickCheck || uncertain
    }


    init(paths: LedgerPaths, options: AccountFormContext, strings: AppLocalization,
         initialSessionID: String? = nil, scopedRecord: LedgerAccountRecord? = nil,
         preferredAccount: String? = nil, selections: Binding<[String: String]>,
         relatedChanges: ((ReconciliationSession.CheckedAccount) -> AnyView)? = nil,
         didChange: @escaping () -> Void) {
        self.paths = paths
        self.options = options
        self.strings = strings
        self.initialSessionID = initialSessionID
        self.scopedRecord = scopedRecord
        self.preferredAccount = preferredAccount
        _selections = selections
        self.relatedChanges = relatedChanges
        self.didChange = didChange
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

    var workspace: some View {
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

    func sessionHeader(_ session: ReconciliationSession) -> some View {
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

    func finishButton(_ session: ReconciliationSession) -> some View {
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

    func workflowButton(_ key: String, subject: String? = nil, symbol: String? = nil, target: WorkspaceFocus,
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

    var selection: Binding<String?> {
        Binding(get: { checked?.accountId }, set: { if let id = $0 { selectAccount(id) } })
    }

    func accountRail(_ accounts: [ReconciliationSession.CheckedAccount]) -> some View {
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

    func accountPicker(_ accounts: [ReconciliationSession.CheckedAccount]) -> some View {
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

    func artwork(_ id: String) -> EntityIcon.Artwork {
        accountChoices[id]?.artwork ?? DirectoryIcons.accountArtwork("", type: "", usesTypeIcon: false)
    }

    func accountTitle(_ account: ReconciliationSession.CheckedAccount) -> String {
        accountChoices[account.accountId]?.displayName(account.name, among: accountChoices.values, strings: strings) ?? account.name
    }

    func accountDetail(_ account: ReconciliationSession.CheckedAccount) -> String {
        [accountChoices[account.accountId]?.subtitle(strings),
         strings.reconciliation("itemProgress", strings.count(account.counts.confirmed), strings.count(account.counts.total))]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    func statusLabel(_ account: ReconciliationSession.CheckedAccount) -> String {
        strings.reconciliation("progress." + account.progress.rawValue)
    }

    func statusSymbol(_ account: ReconciliationSession.CheckedAccount) -> String {
        switch account.progress {
        case .done: "checkmark.circle.fill"
        case .notStarted: "circle"
        case .working: "clock"
        case .attention: "exclamationmark.triangle"
        case .recheck: "arrow.clockwise.circle"
        }
    }

    func accountStatus(_ account: ReconciliationSession.CheckedAccount) -> some View {
        let tone: ProductTone = switch account.progress {
        case .done: .success
        case .attention, .recheck: .warning
        case .notStarted, .working: .neutral
        }
        return StatusBadge(label: statusLabel(account), symbol: statusSymbol(account), tone: tone, style: .inline)
            .font(.caption)
    }

    func checklist(ledgerDate: String?, inlinePage: Bool, showRail: Bool) -> some View {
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

    func focusTarget(for destination: ChecklistDestination, ledgerDate: String?) -> WorkspaceFocus? {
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

    func sessionList(_ summary: ReconciliationSummary) -> some View {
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

    func sessionRows(_ sessions: [ReconciliationSession]) -> some View {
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

    enum CheckGroup: String, CaseIterable {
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

    func sessionDetail(_ value: ReconciliationSession, ledgerDate: String?) -> some View {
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

    func completion(_ value: ReconciliationSession, account: ReconciliationSession.CheckedAccount) -> some View {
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

    func counts(_ value: ReconciliationCounts) -> some View {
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

    func itemRow(_ item: ReconciliationItem, ledgerDate: String?) -> some View {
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

    func itemPrimaryLine(_ item: ReconciliationItem) -> some View {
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

    func itemOutcomeBadge(_ item: ReconciliationItem) -> some View {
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
    func itemMetaLine(_ item: ReconciliationItem, hasAttempts: Bool) -> some View {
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

    func itemMetaParts(_ item: ReconciliationItem) -> [String] {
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

    func itemAttemptsList(_ attempts: [ReconciliationItem.Attempt], item: ReconciliationItem) -> some View {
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

    func differenceMenu(_ item: ReconciliationItem) -> some View {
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

}
