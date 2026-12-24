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
        selection[kind] = entry?.id
    }

    func keepRestoredDetail(_ restored: DirectoryEntry, replacing archived: DirectoryEntry, kind: DirectoryKind) {
        guard details[kind]?.matches(archived) == true else { return }
        details[kind] = Detail(id: restored.id, archived: restored.archived)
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

    private static let detailLayout = ListDetailLayout.detailSidebar(width: 400, minimumListWidth: 460)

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

    var body: some View {
        Group {
            if let paths {
                ListDetailView(layout: Self.detailLayout, accessibilityID: "directory-detail") { _ in
                    listSurface(paths)
                } detail: { compact in
                    detailSurface(paths: paths, compact: compact)
                }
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
        .mainPage(strings: strings, back: detailBack, hasActions: currentData != nil) {
            if currentData != nil { addButton.disabled(mutating) }
        }
    }

    private var detailBack: PageBackAction? {
        guard let data = currentData,
              let route = navigation.details[navigation.kind],
              data.entries.contains(where: route.matches) else { return nil }
        return PageBackAction(title: strings.directory("back." + navigation.kind.rawValue), id: "directory-back",
                              belowWidth: Self.detailLayout.splitWidth, closesOnEscape: true,
                              replacesPageActions: true, splitCloseID: "directory-detail-close") {
            visitDetail(nil)
        }
    }

    private func listSurface(_ paths: LedgerPaths) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            GlassSegmentedPicker(title: strings.text(.directory), selection: $navigation.kind,
                                 options: DirectoryKind.allCases, accessibilityID: "directory-kind") {
                strings.directory("kind." + $0.rawValue)
            }
            .disabled(mutating)
            .mainPageColumn()
            feedback.mainPageColumn()
            if let data = currentData {
                list(data, paths: paths)
            } else if read.failed(for: scope.scope, revision: revision) {
                ProductStateView(title: strings.directory("loadError"), symbol: "exclamationmark.triangle",
                                 detail: strings.directory("retryHint"), titleID: "directory-load-error") {
                    Button(strings.text(.retry)) { revision += 1 }
                }
            } else {
                ProgressView(strings.text(.ledgerLoading)).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.vertical, MainPageLayout.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func detailSurface(paths: LedgerPaths, compact: Bool) -> some View {
        if let data = currentData,
           let route = navigation.details[navigation.kind],
           let entry = data.entries.first(where: route.matches) {
            VStack(alignment: .leading, spacing: 12) {
                if compact { feedback }
                detail(entry: entry, paths: paths)
            }
            .padding(MainPageLayout.inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder private var feedback: some View {
        if let actionError {
            let message = directoryFailureText(actionError, strings: strings, fallback: "updateError")
            InlineErrorBanner(message: message)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(message)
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
        return VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack { search.frame(minWidth: 175); archiveFilter }
                VStack(alignment: .leading, spacing: 8) {
                    search
                    archiveFilter
                }
            }
            .disabled(mutating)
            .mainPageColumn()
            if rows.isEmpty {
                ProductStateView(title: strings.directory(matcher.terms.isEmpty ? "empty" : "noMatches"),
                                 symbol: matcher.terms.isEmpty ? emptySymbol : "magnifyingglass",
                                 detail: matcher.terms.isEmpty ? strings.directory("empty." + navigation.kind.rawValue) : strings.directory("searchHint")) {
                    if !matcher.terms.isEmpty {
                        Button(strings.directory("clearSearch")) { navigation.queries[navigation.kind] = "" }
                    } else if !includeArchived.wrappedValue {
                        Button(strings.directory("showArchived")) { navigation.archiveFilters[navigation.kind] = true }
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, entry in
                            directoryRow(entry, index: index, total: rows.count, paths: paths)
                        }
                    }
                    .padding(.vertical, 2)
                    .mainPageColumn()
                }
                .scrollEdgeEffectStyle(.hard, for: .top)
                .accessibilityIdentifier("directory-list")
            }
        }
    }

    private func directoryRow(_ entry: DirectoryEntry, index: Int, total: Int, paths: LedgerPaths) -> some View {
        let isSelected = navigation.details[navigation.kind]?.matches(entry) == true
        return Button {
            visitDetail(entry)
        } label: {
            HStack(spacing: 9) {
                EntityIcon(artwork: DirectoryIcons.directoryArtwork(entry, kind: navigation.kind))
                Text(entry.name).lineLimit(2)
                Spacer(minLength: 8)
                if let type = entry.institutionType {
                    Text(strings.directory("type." + type)).foregroundStyle(.secondary).font(.callout)
                }
                if entry.archived { archivedBadge }
                Image(systemName: "chevron.forward")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .interactiveRow(cornerRadius: 6)
            .themedSelection(isSelected, cornerRadius: 6)
            .alternatingDataRow(index, showsDivider: index < total - 1)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            actions(entry, paths: paths, showDetails: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("directory-row-" + entry.id)
    }

    private var search: some View {
        InlineSearchField(placeholder: strings.directory("search"), text: query,
                          clearLabel: strings.catalog("catalog.clear"), accessibilityID: "directory-search")
    }
    private var emptySymbol: String {
        switch navigation.kind {
        case .member: "person.2"
        case .institution: "building.columns"
        case .group: "folder"
        }
    }
    private var archiveFilter: some View {
        Toggle(strings.directory("showArchived"), isOn: includeArchived)
            .accessibilityIdentifier("directory-show-archived")
    }
    private var addButton: some View {
        Button { form = DirectoryForm(existing: nil) } label: {
            PageActionLabel(title: strings.directory("add." + navigation.kind.rawValue), symbol: "plus")
        }
        .help(strings.directory("add." + navigation.kind.rawValue))
        .accessibilityIdentifier("directory-add")
    }
    private var archivedBadge: some View {
        StatusBadge(label: strings.directory("archived"), symbol: "archivebox", tone: .neutral).font(.caption)
    }

    private func detail(entry: DirectoryEntry, paths: LedgerPaths) -> some View {
        VerticalScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SectionPanel {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            EntityIcon(artwork: DirectoryIcons.directoryArtwork(entry, kind: navigation.kind), size: 38)
                            Text(entry.name).font(.title3.weight(.semibold))
                        }
                        if let type = entry.institutionType {
                            LabeledContent(strings.directory("institutionType"), value: strings.directory("type." + type))
                        }
                        if entry.archived { archivedBadge }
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
        .scrollEdgeEffectStyle(.hard, for: .top)
    }

    @ViewBuilder private func actions(_ entry: DirectoryEntry, paths: LedgerPaths, showDetails: Bool) -> some View {
        if showDetails {
            Button { visitDetail(entry) } label: {
                Label(strings.directory("details"), systemImage: "info.circle")
            }
        }
        Button { form = DirectoryForm(existing: entry) } label: {
            Label(strings.directory("edit"), systemImage: "pencil")
        }
        .accessibilityIdentifier("directory-detail-edit")
        Button(role: entry.archived ? nil : .destructive) { archiveOrRestore(entry, paths: paths) } label: {
            Label(strings.directory(entry.archived ? "restore" : "archive"),
                  systemImage: entry.archived ? "arrow.uturn.backward" : "archivebox")
        }
        .accessibilityIdentifier("directory-detail-archive-restore")
    }

    private func archiveOrRestore(_ entry: DirectoryEntry, paths: LedgerPaths) {
        guard !mutating else { return }
        if entry.archived { changeArchive(entry, paths: paths) }
        else { archiveTarget = entry }
    }

    private func changeArchive(_ entry: DirectoryEntry, paths: LedgerPaths) {
        guard !mutating else { return }
        let kind = navigation.kind
        mutating = true
        notice = nil
        actionError = nil
        Task { @MainActor in
            defer { mutating = false }
            do {
                let saved = try await DirectoryClient.setArchived(paths: paths, kind: kind, id: entry.id, archived: !entry.archived)
                let restoredPage = entry.archived && scope.kind == kind ? currentData?.replacingEntry(saved) : nil
                if entry.archived {
                    navigation.keepRestoredDetail(saved, replacing: entry, kind: kind)
                }
                updated(entry.archived ? "restoredNotice" : "archivedNotice", name: saved.name)
                if let restoredPage {
                    // Keep the detail on screen with the committed entry while the list reloads.
                    let ticket = read.begin(scope.scope, revision: revision, retainingValue: false)
                    read.finish(ticket, value: restoredPage)
                }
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
        let hasCurrentValue = read.hasValue(for: request.scope, revision: request.revision)
        let ticket = read.begin(request.scope, revision: request.revision, retainingValue: hasCurrentValue)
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
                        VStack(spacing: 0) {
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
