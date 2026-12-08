import AppKit
import SwiftUI

private struct DirectoryScope: Equatable {
    let kind: DirectoryKind
    let includeArchived: Bool
}

private struct DirectoryQuery: Equatable {
    let scope: DirectoryScope
    let revision: Int

    var kind: DirectoryKind { scope.kind }
    var includeArchived: Bool { scope.includeArchived }
}

private struct DirectoryForm: Identifiable {
    let id = UUID()
    let existing: DirectoryEntry?
}

@MainActor
final class DirectoryNavigation: ObservableObject {
    func captureVisit() -> NavigationVisit {
        return NavigationVisit(.directory(self.kind, self.details[self.kind]?.id),
            owner: self, snapshot: VisitSnapshot(self, \.kind, \.queries, \.selection, \.archiveFilters, \.details))
    }

    @Published var kind: DirectoryKind = .member
    @Published var queries: [DirectoryKind: String] = [:]
    @Published var archiveFilters: [DirectoryKind: Bool] = [:]
    @Published var selection: [DirectoryKind: String] = [:]
    @Published var details: [DirectoryKind: Detail] = [:]

    struct Detail {
        let id: String
        let archived: Bool

        func matches(_ entry: DirectoryEntry) -> Bool { entry.id == id && entry.archived == archived }
    }

    func open(_ entry: DirectoryEntry?) {
        details[kind] = entry.map { Detail(id: $0.id, archived: $0.archived) }
        if let entry { selection[kind] = entry.id }
    }

    func validateDetail(kind: DirectoryKind, entries: [DirectoryEntry]) {
        guard let detail = details[kind], !entries.contains(where: detail.matches) else { return }
        details[kind] = nil
    }
}

struct DirectoryScreen: View {
    let paths: LedgerPaths?
    let strings: AppLocalization
    let openAccount: (String) -> Void
    @ObservedObject var navigation: DirectoryNavigation
    @State private var read = KeyedRead<DirectoryScope, Int, DirectoryPageData>()
    @State private var revision = 0
    let visitDetail: (DirectoryEntry?) -> Void
    @State private var form: DirectoryForm?
    @State private var archiveTarget: DirectoryEntry?
    @State private var mutating = false
    @State private var actionError: Error?
    @State private var notice: String?
    @State private var noticeName = ""
    @State private var pendingExternalRefresh = false
    private var editing: Bool { form != nil || archiveTarget != nil || mutating }

    private var scope: DirectoryQuery {
        DirectoryQuery(scope: DirectoryScope(kind: navigation.kind, includeArchived: navigation.archiveFilters[navigation.kind] ?? false),
                       revision: revision)
    }
    private var currentData: DirectoryPageData? { read.value(for: scope.scope, revision: revision) }
    private var query: Binding<String> {
        Binding(get: { navigation.queries[navigation.kind] ?? "" }, set: { navigation.queries[navigation.kind] = $0 })
    }
    private var includeArchived: Binding<Bool> {
        Binding(get: { navigation.archiveFilters[navigation.kind] ?? false }, set: { navigation.archiveFilters[navigation.kind] = $0 })
    }
    private var selected: Binding<String?> {
        Binding(get: { navigation.selection[navigation.kind] }, set: { navigation.selection[navigation.kind] = $0 })
    }

    var body: some View {
        Group {
            if let paths {
                VStack(alignment: .leading, spacing: 14) {
                    Text(strings.directory("description")).font(.subheadline).foregroundStyle(.secondary)
                    GlassSegmentedPicker(title: strings.text(.directory), selection: $navigation.kind,
                                         options: DirectoryKind.allCases, accessibilityID: "directory-kind") {
                        strings.directory("kind." + $0.rawValue)
                    }
                    .disabled(mutating)
                    feedback
                    if let data = currentData {
                        if let route = navigation.details[navigation.kind], let entry = data.entries.first(where: route.matches) {
                            detail(entry: entry, paths: paths)
                        } else {
                            list(data, paths: paths)
                        }
                    } else if read.failed(for: scope.scope, revision: revision) {
                        ProductStateView(title: strings.directory("loadError"), symbol: "exclamationmark.triangle",
                                         detail: strings.directory("retryHint"), titleID: "directory-load-error") {
                            Button(strings.text(.retry)) { revision += 1 }
                        }
                    } else {
                        ProgressView(strings.text(.ledgerLoading)).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .padding(MainPageLayout.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .task(id: scope) { [scope] in await load(paths: paths, scope: scope) }
                .onLedgerInvalidation(paths, scope: .directory) {
                    if editing { pendingExternalRefresh = true } else { revision += 1 }
                }
                .onChange(of: editing) {
                    if !editing && pendingExternalRefresh {
                        pendingExternalRefresh = false
                        revision += 1
                    }
                }
                .onChange(of: navigation.kind) {
                    notice = nil
                    actionError = nil
                }
                .sheet(item: $form) { form in
                    if let data = currentData {
                        DirectoryEditor(paths: paths, kind: navigation.kind, existing: form.existing, data: data, strings: strings) { entry in
                            navigation.selection[navigation.kind] = entry.id
                            updated(form.existing == nil ? "created" : "saved", name: entry.name)
                        }
                    }
                }
                .alert(strings.directory("archiveTitle"), isPresented: Binding(
                    get: { archiveTarget != nil }, set: { if !$0 { archiveTarget = nil } }
                ), presenting: archiveTarget) { entry in
                    Button(strings.directory("cancel"), role: .cancel) {}
                    Button(strings.directory("archive"), role: .destructive) { changeArchive(entry, paths: paths) }
                        .accessibilityIdentifier("directory-confirm-archive")
                } message: { entry in
                    Text(strings.directory("archivePrompt", entry.name))
                }
            } else {
                ProductStateView(title: strings.text(.ledgerUnconfigured), symbol: "folder",
                                 detail: strings.text(.ledgerUnconfiguredDetail), titleID: "directory-unconfigured") {}
            }
        }
        .mainPage(strings: strings, back: detailBack) {}
    }

    private var detailBack: PageBackAction? {
        guard navigation.details[navigation.kind] != nil else { return nil }
        return PageBackAction(title: strings.directory("back." + navigation.kind.rawValue), id: "directory-back") {
            visitDetail(nil)
        }
    }

    @ViewBuilder private var feedback: some View {
        if let actionError {
            Label(directoryFailureText(actionError, strings: strings, fallback: "updateError"),
                  systemImage: "exclamationmark.circle")
                .foregroundStyle(.red)
                .accessibilityIdentifier("directory-action-error")
        } else if let notice {
            StatusBadge(label: strings.directory(notice, noticeName), symbol: "checkmark.circle", tone: .success)
                .font(.callout)
                .accessibilityIdentifier("directory-notice")
        }
    }

    private func list(_ data: DirectoryPageData, paths: LedgerPaths) -> some View {
        let matcher = SearchMatcher(navigation.queries[navigation.kind] ?? "", locale: strings.locale,
                                    mode: .phrase, ignoresWidth: true)
        let rows = data.entries.filter { matcher.matches([$0.name]) }
        let active = rows.first { $0.id == selected.wrappedValue }
        return VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack { search.frame(minWidth: 175); archiveFilter; addButton.fixedSize() }
                VStack(alignment: .leading, spacing: 8) {
                    search
                    HStack { archiveFilter; Spacer(); addButton }
                }
            }
            .disabled(mutating)
            if rows.isEmpty {
                ProductStateView(title: strings.directory(matcher.terms.isEmpty ? "empty" : "noMatches"), symbol: "person.2",
                                 detail: matcher.terms.isEmpty ? strings.directory("empty." + navigation.kind.rawValue) : strings.directory("searchHint")) {
                    if !matcher.terms.isEmpty {
                        Button(strings.directory("clearSearch")) { navigation.queries[navigation.kind] = "" }
                    } else if !includeArchived.wrappedValue {
                        Button(strings.directory("showArchived")) { navigation.archiveFilters[navigation.kind] = true }
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                List(rows, selection: selected) { entry in
                    let isSelected = entry.id == active?.id
                    HStack(spacing: 9) {
                        EntityIcon(artwork: DirectoryIcons.directoryArtwork(entry, kind: navigation.kind))
                        Text(entry.name).lineLimit(2)
                        Spacer()
                        if let type = entry.institutionType {
                            Text(strings.directory("type." + type)).foregroundStyle(.secondary).font(.callout)
                        }
                        if entry.archived { archivedBadge }
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 5)
                    .padding(.horizontal, 6)
                    .themedSelection(isSelected)
                    .background {
                        if isSelected {
                            DirectorySelectionAppearance().accessibilityHidden(true).allowsHitTesting(false)
                        }
                    }
                    .tag(entry.id)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("directory-row-" + entry.id)
                }
                .listStyle(.inset)
                // Match the empty stripes to a standard icon row, including its insets.
                .environment(\.defaultMinListRowHeight, 44)
                .alternatingRowBackgrounds(.enabled)
                .contextMenu(forSelectionType: String.self) { ids in
                    if let entry = rows.first(where: { ids.contains($0.id) }) {
                        actions(entry, paths: paths, showDetails: true)
                    }
                } primaryAction: { ids in
                    if let entry = rows.first(where: { ids.contains($0.id) }) { visitDetail(entry) }
                }
                .accessibilityIdentifier("directory-list")
                HStack {
                    Button(strings.directory("details")) { if let active { visitDetail(active) } }
                        .accessibilityIdentifier("directory-details")
                    Button(strings.directory("edit")) { if let active { form = DirectoryForm(existing: active) } }
                        .accessibilityIdentifier("directory-edit")
                    Button(strings.directory(active?.archived == true ? "restore" : "archive")) {
                        if let active { archiveOrRestore(active, paths: paths) }
                    }
                    .accessibilityIdentifier("directory-archive-restore")
                }
                .disabled(active == nil || mutating)
            }
        }
    }

    private var search: some View {
        InlineSearchField(placeholder: strings.directory("search"), text: query,
                          clearLabel: strings.catalog("catalog.clear"), accessibilityID: "directory-search")
    }
    private var archiveFilter: some View {
        Toggle(strings.directory("showArchived"), isOn: includeArchived)
            .accessibilityIdentifier("directory-show-archived")
    }
    private var addButton: some View {
        Button { form = DirectoryForm(existing: nil) } label: {
            Label(strings.directory("add." + navigation.kind.rawValue), systemImage: "plus")
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("directory-add")
    }
    private var archivedBadge: some View {
        StatusBadge(label: strings.directory("archived"), symbol: "archivebox", tone: .neutral).font(.caption)
    }

    private func detail(entry: DirectoryEntry, paths: LedgerPaths) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SectionPanel {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            EntityIcon(artwork: DirectoryIcons.directoryArtwork(entry, kind: navigation.kind))
                            Text(entry.name).font(.title3.weight(.semibold))
                        }
                        if let type = entry.institutionType {
                            LabeledContent(strings.directory("institutionType"), value: strings.directory("type." + type))
                        }
                        if entry.archived { archivedBadge } else {
                            StatusBadge(label: strings.directory("active"), symbol: "checkmark.circle", tone: .success)
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack { actions(entry, paths: paths, showDetails: false) }
                            VStack(alignment: .leading) { actions(entry, paths: paths, showDetails: false) }
                        }
                            .disabled(mutating)
                    }
                }
                if navigation.kind == .institution {
                    DirectoryInstitutionAccounts(paths: paths, id: entry.id, strings: strings, openAccount: openAccount)
                        .id(entry.id)
                }
            }
        }
    }

    @ViewBuilder private func actions(_ entry: DirectoryEntry, paths: LedgerPaths, showDetails: Bool) -> some View {
        if showDetails {
            Button(strings.directory("details")) { visitDetail(entry) }
        }
        Button(strings.directory("edit")) { form = DirectoryForm(existing: entry) }
            .accessibilityIdentifier("directory-detail-edit")
        Button(strings.directory(entry.archived ? "restore" : "archive")) { archiveOrRestore(entry, paths: paths) }
            .accessibilityIdentifier("directory-detail-archive-restore")
    }

    private func archiveOrRestore(_ entry: DirectoryEntry, paths: LedgerPaths) {
        guard !mutating else { return }
        if entry.archived { changeArchive(entry, paths: paths) }
        else { archiveTarget = entry }
    }

    private func changeArchive(_ entry: DirectoryEntry, paths: LedgerPaths) {
        guard !mutating else { return }
        mutating = true
        notice = nil
        actionError = nil
        Task { @MainActor in
            defer { mutating = false }
            do {
                _ = try await DirectoryClient.setArchived(paths: paths, kind: navigation.kind, id: entry.id, archived: !entry.archived)
                updated(entry.archived ? "restoredNotice" : "archivedNotice", name: entry.name)
            } catch {
                actionError = error
            }
        }
    }

    private func updated(_ message: String, name: String) {
        actionError = nil
        notice = message
        noticeName = name
        pendingExternalRefresh = false
        revision += 1
    }

    private func load(paths: LedgerPaths, scope request: DirectoryQuery) async {
        guard !Task.isCancelled, scope == request else { return }
        let ticket = read.begin(request.scope, revision: request.revision, retainingValue: false)
        do {
            let result = try await DirectoryClient.list(paths: paths, kind: request.kind, includeArchived: request.includeArchived)
            guard !Task.isCancelled, scope == request else { return }
            read.finish(ticket, value: result)
            navigation.validateDetail(kind: request.kind, entries: result.entries)
        } catch {
            guard !Task.isCancelled, scope == request else { return }
            read.finish(ticket, value: nil)
        }
    }
}

// Keep the native table's selection, keyboard navigation and menu actions.
// Supply the selection drawing in the row so it follows the app palette.
private struct DirectorySelectionAppearance: NSViewRepresentable {
    func makeNSView(context: Context) -> SelectionView { SelectionView() }
    func updateNSView(_ view: SelectionView, context: Context) { view.applyToTable() }

    final class SelectionView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyToTable()
        }

        func applyToTable() {
            var ancestor = superview
            while let view = ancestor {
                if let table = view as? NSTableView {
                    table.selectionHighlightStyle = .none
                    return
                }
                ancestor = view.superview
            }
        }
    }
}

private struct DirectoryInstitutionAccounts: View {
    let paths: LedgerPaths
    let id: String
    let strings: AppLocalization
    let openAccount: (String) -> Void
    @State private var accounts: [DirectoryAccount]?
    @State private var failed = false
    @State private var revision = 0

    var body: some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 9) {
                Text(strings.directory("institutionAccounts")).font(.headline)
                if let accounts {
                    if accounts.isEmpty {
                        Text(strings.directory("noAccounts")).foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 2) {
                            AlternatingRows(accounts, interactive: true) { account in
                                Button {
                                    openAccount(account.id)
                                } label: {
                                    HStack {
                                        Text(account.name)
                                        if account.archived {
                                            Text(strings.directory("archived")).foregroundStyle(.secondary).font(.caption)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.forward")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .accessibilityHidden(true)
                                    }
                                    .padding(.vertical, 3)
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("directory-account-" + account.id)
                            }
                        }
                    }
                } else if failed {
                    Text(strings.directory("accountsError")).foregroundStyle(.secondary)
                    Button(strings.text(.retry)) { revision += 1 }
                } else { ProgressView(strings.text(.ledgerLoading)).controlSize(.small) }
            }
        }
        .task(id: revision) {
            failed = false
            do {
                let result = try await DirectoryClient.accounts(paths: paths, institutionID: id)
                if !Task.isCancelled { accounts = result }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}
