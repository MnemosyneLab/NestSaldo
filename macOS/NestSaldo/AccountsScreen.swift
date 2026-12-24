import SwiftUI

extension AppLocalization {
    func accountTracking(_ tracking: String, type: String) -> String {
        account("tracking." + (tracking == "holdings" && type == "cash_on_hand" ? "multiCurrencyCash" : tracking))
    }
}

extension LedgerAccountRow {
    func memberShare(for id: String?, ownerName: (String) -> String?, strings: AppLocalization) -> (label: String, amount: Money?)? {
        guard let id, !account.archived, let share = ownership.first(where: { $0.memberId == id }) else { return nil }
        let percentage = MoneyText.basisPoints(share.shareBps, strings: strings)
        let label = strings.account("memberShare", ownerName(id) ?? strings.account("member"), percentage)
        return (label, memberBaseValue)
    }

    func listValuationStatus(memberFiltered: Bool, strings: AppLocalization) -> String? {
        guard !account.archived, !complete else { return nil }
        guard displayValue?.value != nil || baseValue != nil else { return strings.text(.unavailable) }
        return memberFiltered ? strings.account("incompleteValuation") : strings.text(.partial)
    }
}

@MainActor
final class AccountsNavigation: ObservableObject {
    func captureVisit() -> NavigationVisit {
        return NavigationVisit(.accounts(self.selectedID, self.filter),
            owner: self, snapshot: VisitSnapshot(self, \.selectedID, \.firstVisibleID, \.query,
                                        \.filter, \.groupByInstitution, \.openedDirectly, \.detailScrollID))
    }

    @Published var selectedID: String?
    @Published var firstVisibleID: String?
    @Published var detailScrollID: String?
    @Published var query = ""
    @Published var filter = LedgerAccountFilter()
    @Published var groupByInstitution = true
    @Published var openedDirectly = false

    func open(_ id: String, directly: Bool = false) {
        if selectedID != id {
            detailScrollID = nil
        }
        selectedID = id
        openedDirectly = directly
    }
}

struct AccountsScreen: View {
    let paths: LedgerPaths?
    let strings: AppLocalization
    @ObservedObject var navigation: AccountsNavigation
    let openLedger: (String, String?) -> Void
    let openReconciliation: (String, String?) -> Void
    let openAnalysis: (String, Bool) -> Void
    let openInstrument: (String, String) -> Void
    let openInvestments: (String) -> Void
    let selectAccount: (String, String) -> Void
    let showAccountList: () -> Void

    private struct Query: Equatable {
        let filter: LedgerAccountFilter
        let revision: Int
    }

    private struct GroupQuery: Equatable {
        let list: Query
        let visibleIDs: [String]
    }

    private struct DetailQuery: Equatable {
        let id: String?
        let revision: Int
    }

    private struct Editor: Identifiable {
        let id = UUID()
        let record: LedgerAccountRecord?
    }

    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var scheme
    @State private var detailWidth: CGFloat = 760
    @State private var posting: LedgerPostingRequest?
    @State private var postingOptions: LedgerFormContext?
    @State private var postingOptionsFailed = false
    private static let cashHistoryLimit = 10
    @State private var cashHistory: [AccountHistoryRow]?
    @State private var cashHistoryHasMore = false
    @State private var cashHistoryFailed = false
    @State private var positionsRead = KeyedRead<String, Int, [InvestmentRow]>()
    @State private var options: AccountFormContext?
    @State private var listRead = KeyedRead<LedgerAccountFilter, Int, LedgerAccountList>()
    @State private var matchedList: LedgerAccountList?
    @State private var matchedQuery: GroupQuery?
    @State private var groupingFailed = false
    @State private var detail: LedgerAccountDetail?
    @State private var detailFailed = false
    @State private var revision = 0
    @State private var filtersOpen = false
    @State private var filterDraft = LedgerAccountFilter()
    @State private var editor: Editor?
    @State private var archiveTarget: LedgerAccount?
    @State private var archiving = false
    @State private var archiveIssue: String?

    private var listQuery: Query { Query(filter: navigation.filter, revision: revision) }
    private var detailQuery: DetailQuery { DetailQuery(id: navigation.selectedID, revision: revision) }
    private var list: LedgerAccountList? { listRead.retainedValue(for: navigation.filter) }
    private var listFailed: Bool { listRead.failed(for: navigation.filter, revision: revision) }
    private var rows: [LedgerAccountRow] { list?.rows ?? [] }
    private var outsideSelection: Bool {
        guard list != nil, let id = navigation.selectedID else { return false }
        return !visibleRows.contains { $0.id == id }
    }

    private var marketHoldingsQuery: DetailQuery {
        let account = selection?.record.account
        return DetailQuery(id: account.flatMap { InvestmentEntryEditor.isInvestmentAccount($0) ? $0.id : nil },
                           revision: revision)
    }

    private var cashHistoryQuery: DetailQuery {
        DetailQuery(id: selection?.record.account.id, revision: revision)
    }

    private var groupQuery: GroupQuery? {
        guard navigation.groupByInstitution, list != nil, !searchMatcher.terms.isEmpty else { return nil }
        let matches = visibleRows
        guard !matches.isEmpty, matches.count != rows.count else { return nil }
        return GroupQuery(list: listQuery, visibleIDs: matches.map(\.id))
    }

    private var displayedList: LedgerAccountList? {
        guard let groupQuery else { return list }
        return groupQuery == matchedQuery ? matchedList : nil
    }

    private var selection: LedgerAccountDetail? {
        detail?.record.account.id == navigation.selectedID ? detail : nil
    }

    var body: some View {
        Group {
            if let paths {
                ListDetailView(layout: .workspace, accessibilityID: "account-detail") { _ in
                    listPane
                } detail: { _ in
                    detailPane
                }
                .task(id: listQuery) { await readList(paths, query: listQuery) }
                .task(id: detailQuery) { await readDetail(paths, query: detailQuery) }
                .task(id: marketHoldingsQuery) { await readPositions(paths, query: marketHoldingsQuery) }
                .task(id: cashHistoryQuery) { await readCashHistory(paths, query: cashHistoryQuery) }
                .task(id: revision) { await readPostingOptions(paths) }
                .task(id: groupQuery) {
                    if let groupQuery { await readSearchGroups(paths, query: groupQuery) }
                }
                .onChange(of: navigation.query) { navigation.openedDirectly = false }
                .onChange(of: navigation.filter) { navigation.openedDirectly = false }
                .onLedgerInvalidation(paths, scope: [.accounts, .activity, .investments, .directory]) {
                    revision += 1
                }
                .sheet(item: $posting) { request in
                    if let postingOptions {
                        LedgerPostingEditor(paths: paths, options: postingOptions, request: request, strings: strings) { _ in
                            afterPosting()
                        }
                    }
                }
                .sheet(item: $editor) { request in
                    if let options {
                        AccountEditor(paths: paths, options: options, record: request.record, strings: strings,
                                      referenceAdded: { self.options?.include($0, kind: $1) }) {
                            editor = nil
                            navigation.open($0.account.id, directly: true)
                            revision += 1
                        }
                    }
                }
                .confirmationDialog(
                    strings.account(archiveTarget?.archived == true ? "restore.title" : "archive.title"),
                    isPresented: Binding(get: { archiveTarget != nil }, set: { if !$0 { archiveTarget = nil } }),
                    titleVisibility: .visible, presenting: archiveTarget
                ) { account in
                    Button(strings.account(account.archived ? "restore" : "archive"),
                           role: account.archived ? nil : .destructive) { changeArchive(account, paths: paths) }
                        .accessibilityIdentifier("account-archive-confirm")
                    Button(strings.catalog("catalog.cancel"), role: .cancel) { archiveTarget = nil }
                } message: { account in
                    Text(strings.account(account.archived ? "restore.message" : "archive.message", account.name))
                }
            } else {
                ProductStateView(title: strings.text(.ledgerUnconfigured), symbol: "folder",
                                 detail: strings.text(.ledgerUnconfiguredDetail)) {}
            }
        }
        .mainPage(strings: strings, back: detailBack, filters: appliedFilters, clearFilters: clearFilters,
                  hasActions: paths != nil) {
            if paths != nil {
                PageFilterButton(strings: strings, count: appliedFilters.count, id: "accounts-filters") {
                    filterDraft = navigation.filter
                    filtersOpen = true
                }
                .popover(isPresented: $filtersOpen, arrowEdge: .bottom) { filterPane }
                Button { editor = Editor(record: nil) } label: {
                    PageActionLabel(title: strings.account("new"), symbol: "plus")
                }
                .disabled(options == nil)
                .help(strings.account("new"))
                .accessibilityIdentifier("accounts-new")
            }
        }
    }

    private var detailBack: PageBackAction? {
        guard navigation.selectedID != nil else { return nil }
        return PageBackAction(title: strings.catalog("catalog.closeDetail"), id: "account-detail-back",
                              belowWidth: ListDetailLayout.workspace.splitWidth, closesOnEscape: true,
                              replacesPageActions: true, splitCloseID: "account-detail-close", action: showAccountList)
    }

    private var searchMatcher: SearchMatcher { SearchMatcher(navigation.query, locale: strings.locale) }

    private var orderedRows: [LedgerAccountRow] {
        guard let list else { return rows }
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        var ordered: [LedgerAccountRow] = []
        var seen = Set<String>()
        for group in list.groups {
            for id in group.accountIds {
                if let row = byID[id], seen.insert(id).inserted {
                    ordered.append(row)
                }
            }
        }
        for row in rows where seen.insert(row.id).inserted {
            ordered.append(row)
        }
        return ordered
    }

    private var visibleRows: [LedgerAccountRow] {
        let source = orderedRows
        let matcher = searchMatcher
        guard !matcher.terms.isEmpty else { return source }
        return source.filter { row in
            let owners = row.ownership.compactMap { ownerName($0.memberId) }
            let words = [row.account.name, row.institutionName, row.groupName,
                         strings.account("type." + row.account.accountType), row.account.defaultCurrency]
                .compactMap { $0 } + owners
            return matcher.matches(words)
        }
    }

    private var listPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            InlineSearchField(placeholder: strings.account("search"), text: $navigation.query,
                              clearLabel: strings.catalog("catalog.clear"), accessibilityID: "accounts-inline-search")
                .mainPageColumn()

            HStack(alignment: .center, spacing: 8) {
                Toggle(strings.account("groupByInstitution"), isOn: $navigation.groupByInstitution)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .accessibilityIdentifier("accounts-group-by-institution")
                Spacer(minLength: 4)
                if displayedList != nil {
                    Text(strings.count(visibleRows.count))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .mainPageColumn()

            if listFailed || (groupQuery != nil && groupingFailed) {
                ProductStateView(title: strings.account("listError"), symbol: "exclamationmark.triangle",
                                 detail: strings.account("retryDetail"), titleID: "accounts-error") {
                    Button(strings.text(.retry)) { revision += 1 }
                }
            } else if displayedList == nil {
                ProgressView(strings.account("loading")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleRows.isEmpty {
                ProductStateView(
                    title: strings.account(rows.isEmpty && appliedFilters.isEmpty ? "empty" : "noMatches"),
                    symbol: "tray", detail: strings.account(appliedFilters.isEmpty && rows.isEmpty ? "empty.detail" : "noMatches.detail"),
                    titleID: "accounts-empty"
                ) {}
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if navigation.groupByInstitution, let displayedList {
                            let byID = Dictionary(uniqueKeysWithValues: displayedList.rows.map { ($0.id, $0) })
                            ForEach(displayedList.groups) { group in
                                let members = group.accountIds.compactMap { byID[$0] }
                                if !members.isEmpty {
                                    accountListCard(members) {
                                        groupHeading(group)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 9)
                                            .background(DataTableStyle.headerBackground(scheme: scheme))
                                        Rectangle()
                                            .fill(DataTableStyle.headerDivider(scheme: scheme, increasedContrast: palette.increasedContrast))
                                            .frame(height: 0.5)
                                            .accessibilityHidden(true)
                                    }
                                }
                            }
                        } else {
                            accountListCard(visibleRows) {}
                        }
                    }
                    .scrollTargetLayout()
                    .mainPageColumn()
                }
                .scrollEdgeEffectStyle(.hard, for: .top)
                .scrollPosition(id: $navigation.firstVisibleID)
                .accessibilityIdentifier("accounts-list")
            }
        }
        .padding(.vertical, MainPageLayout.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
#if DEBUG
        .task { await QAWindowCapture.captureIfRequested(suffix: "accounts") }
#endif
    }

    private func accountListCard<Header: View>(_ rows: [LedgerAccountRow], @ViewBuilder header: () -> Header) -> some View {
        let heading = header()
        return DataTableCard {
            VStack(spacing: 0) {
                heading
                LazyVStack(spacing: 2) {
                    ForEach(rows) { row in accountRow(row).id(row.id) }
                }
                .padding(6)
            }
        }
    }

    private func groupHeading(_ group: LedgerAccountGroup) -> some View {
        HStack(alignment: .center, spacing: 8) {
            let name = group.institutionName ?? strings.account("noInstitution")
            if let options, let artwork = DirectoryIcons.institutionOptionArtwork(group.institutionId, in: options.institutions) {
                EntityIcon(artwork: artwork, size: 18)
            }
            Text(name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .help(name)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if group.activeCount > 0 {
                VStack(alignment: .trailing, spacing: 1) {
                    FinancialValueText(group.total ?? group.knownSubtotal, strings: strings, tone: .neutral,
                                       unavailable: strings.text(.unavailable))
                    if group.missingCount > 0 {
                        Text(strings.account("coverage", strings.count(group.activeCount - group.missingCount),
                                             strings.count(group.activeCount)))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text(strings.account("archived")).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("account-institution-" + group.id)
    }

    private func accountRow(_ row: LedgerAccountRow) -> some View {
        let selected = row.id == navigation.selectedID
        let artwork = DirectoryIcons.accountArtwork(row.displayIconKey, type: row.account.accountType,
                                                      institutionID: row.account.institutionId, institutionIconType: row.institutionIconType,
                                                      usesTypeIcon: row.usesTypeIcon == true)
        return Button {
            selectAccount(row.id, row.account.name)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    EntityIcon(artwork: artwork)
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        accountName(row).frame(maxWidth: .infinity, alignment: .leading)
                        accountAmount(row)
                    }
                }
                if isSharedMemberFilter(row) {
                    memberShare(row)
                        .padding(.leading, 34)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .interactiveRow(cornerRadius: 6)
            .themedSelection(selected, cornerRadius: 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("account-row-" + row.id)
    }

    private func isSharedMemberFilter(_ row: LedgerAccountRow) -> Bool {
        guard let memberID = navigation.filter.memberId, !row.account.archived,
              let share = row.ownership.first(where: { $0.memberId == memberID }) else { return false }
        return share.shareBps < 10_000
    }

    @ViewBuilder private func memberShare(_ row: LedgerAccountRow) -> some View {
        if let share = row.memberShare(for: navigation.filter.memberId, ownerName: ownerName, strings: strings) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(share.label)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                FinancialValueText(share.amount, strings: strings, role: .rowMedium,
                                   colorBySign: row.account.liability, unavailable: strings.text(.unavailable))
                    .fixedSize(horizontal: true, vertical: false)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("account-member-share-" + row.id)
        }
    }

    private func accountName(_ row: LedgerAccountRow) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.account.name).font(.callout.weight(.medium))
                .lineLimit(2).truncationMode(.middle).help(row.account.name)
                .accessibilityLabel(row.account.name)
            let type = strings.account("type." + row.account.accountType)
            Text(navigation.groupByInstitution ? type : (row.institutionName ?? type))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if !row.account.includeInNetWorth && !row.account.archived {
                Text(strings.account("excluded")).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func accountAmount(_ row: LedgerAccountRow) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            if row.account.archived {
                Text(strings.account("archived")).font(.caption).foregroundStyle(.secondary)
            } else {
                let liability = row.account.liability
                let native = row.displayValue?.value?.signedAccountValue(liability: liability)
                let base = row.baseValue?.signedAccountValue(liability: liability)
                let headline = native ?? base
                if isSharedMemberFilter(row) {
                    Text(strings.account("fullAmount")).font(.caption2).foregroundStyle(.secondary)
                }
                FinancialValueText(headline, strings: strings, role: .rowMedium,
                                   colorBySign: liability)
                if row.account.accountType == "credit_card", let headline {
                    Text(strings.ledger(MoneyText.cardBalanceKey(headline.amount)))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if let base, let native, base.currency != native.currency {
                    FinancialValueText(base, strings: strings, role: .captionRegular, tone: .neutral)
                }
                if let status = row.listValuationStatus(memberFiltered: navigation.filter.memberId != nil, strings: strings) {
                    Text(status)
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var appliedFilters: [AppliedPageFilter] {
        var result: [AppliedPageFilter] = []
        let search = navigation.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !search.isEmpty {
            result.append(.init(id: "search", label: strings.catalog("catalog.pageFilter.search"), value: search) {
                navigation.query = ""
            })
        }
        if navigation.filter.includeArchived {
            result.append(.init(id: "archived", label: strings.account("showArchived"),
                                value: strings.catalog("catalog.pageFilter.enabled")) { navigation.filter.includeArchived = false })
        }
        for (key, path, options) in [
            ("member", \LedgerAccountFilter.memberId, options?.members),
            ("institution", \LedgerAccountFilter.institutionId, options?.institutions),
            ("group", \LedgerAccountFilter.groupId, options?.groups),
        ] {
            if let id = navigation.filter[keyPath: path] {
                let name = options?.first(where: { $0.id == id })?.name ?? strings.text(.unavailable)
                result.append(.init(id: key, label: strings.account(key), value: name) {
                    navigation.filter[keyPath: path] = nil
                })
            }
        }
        if let type = navigation.filter.accountType {
            result.append(.init(id: "type", label: strings.account("type"), value: strings.account("type." + type)) {
                navigation.filter.accountType = nil
            })
        }
        if let scope = navigation.filter.ownershipScope {
            result.append(.init(id: "ownership", label: strings.account("ownership"), value: strings.account(scope)) {
                navigation.filter.ownershipScope = nil
            })
        }
        return result
    }

    private func clearFilters() {
        navigation.query = ""
        navigation.filter = LedgerAccountFilter()
    }

    private var filterPane: some View {
        FilterPopover(strings: strings, width: 290,
                      cancel: { filtersOpen = false }, apply: {
            navigation.filter = filterDraft
            filtersOpen = false
        }) {
            ResponsiveFormRows {
                VStack(alignment: .leading, spacing: 9) {
                    Toggle(strings.account("showArchived"), isOn: $filterDraft.includeArchived)
                        .labeledContentStyle(.automatic)
                        .accessibilityIdentifier("accounts-show-archived")
                    if let options {
                        filterEntity("member", kind: .member, entries: options.members, selection: $filterDraft.memberId)
                        filterEntity("institution", kind: .institution, entries: options.institutions, selection: $filterDraft.institutionId)
                        filterEntity("group", kind: .group, entries: options.groups, selection: $filterDraft.groupId)
                        FormPickerRow(title: strings.account("type"), selection: $filterDraft.accountType,
                                      options: [nil] + options.accountTypes.map(Optional.some), accessibilityID: "accounts-filter-type",
                                      optionImage: { type, appearance in
                                          type.flatMap { AccountTypeIcon.menuImage($0, appearance: appearance) }
                                      }) {
                            $0.map { strings.account("type." + $0) } ?? strings.account("all")
                        }
                        FormPickerRow(title: strings.account("ownership"), selection: $filterDraft.ownershipScope,
                                      options: [nil, "sole", "shared"], accessibilityID: "accounts-filter-ownership") {
                            strings.account($0 ?? "all")
                        }
                    }
                }
            }
        }
    }

    private func filterEntity(_ key: String, kind: DirectoryKind, entries: [DirectoryEntry], selection: Binding<String?>) -> some View {
        LabeledContent(strings.account(key)) {
            EntitySearchPicker.directory(title: strings.account(key), kind: kind, entries: entries,
                                         selection: selection, strings: strings, accessibilityID: "accounts-filter-" + key,
                                         emptySelectionTitle: strings.account("all"))
        }
    }

    private var detailPane: some View {
        VStack(spacing: 0) {
            if outsideSelection && !navigation.openedDirectly {
                ProductStateView(title: strings.account("outsideSelection"), symbol: "line.3.horizontal.decrease.circle",
                                 detail: strings.account("outsideSelection.detail"),
                                 titleID: "accounts-detail-outside") {}
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let selection {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if outsideSelection {
                            StatusBadge(label: strings.account("directOutside"), symbol: "arrow.turn.down.right",
                                        tone: .neutral)
                                .accessibilityIdentifier("account-direct-outside")
                        }
                        accountDetail(selection)
                    }
                    .padding(MainPageLayout.inset)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .scrollTargetLayout()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
                }
                .scrollEdgeEffectStyle(.hard, for: .top)
                .scrollPosition(id: $navigation.detailScrollID)
                .accessibilityIdentifier("account-detail")
#if DEBUG
                .task(id: selection.record.account.id) {
                    await QAWindowCapture.captureIfRequested(suffix: "account-detail")
                }
#endif
            } else if detailFailed {
                ProductStateView(title: strings.account("detailError"), symbol: "exclamationmark.triangle",
                                 detail: strings.account("retryDetail"), titleID: "account-detail-error") {
                    Button(strings.text(.retry)) { revision += 1 }
                }
            } else if navigation.selectedID != nil {
                ProgressView(strings.account("loading")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProductStateView(title: strings.account("choose"), symbol: "wallet.bifold",
                                 detail: strings.account("choose.detail")) {}
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func accountDetail(_ detail: LedgerAccountDetail) -> some View {
        let account = detail.record.account
        PageHeader(title: account.name, subtitle: [detail.record.institutionName,
                    strings.account("type." + account.accountType)].compactMap { $0 }.joined(separator: " · "),
                   artwork: DirectoryIcons.accountArtwork(detail.record)) {
            HStack(spacing: 8) {
                postingMenu(account)
                Menu {
                    Button(strings.text(.returnAnalysis)) { openAnalysis(account.id, true) }
                        .accessibilityIdentifier("account-returns")
                    Button(strings.text(.assetChanges)) { openAnalysis(account.id, false) }
                        .accessibilityIdentifier("account-asset-changes")
                    Button(strings.text(.ledgerActivity)) { openLedger(account.id, nil) }
                        .accessibilityIdentifier("account-ledger")
                    if account.holdings && account.accountType != "cash_on_hand" {
                        Button(strings.text(.investmentAssets)) { openInvestments(account.id) }
                            .accessibilityIdentifier("account-investments")
                    }
                    if !account.archived {
                        Divider()
                        Button(strings.account("edit")) { editor = Editor(record: detail.record) }
                            .disabled(options == nil)
                            .accessibilityIdentifier("account-edit")
                    }
                    Button(strings.account(account.archived ? "restore" : "archive"),
                           role: account.archived ? nil : .destructive) {
                        archiveIssue = nil
                        archiveTarget = account
                    }
                    .accessibilityIdentifier("account-archive")
                } label: {
                    Label(strings.account("actions"), systemImage: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(archiving)
                .accessibilityIdentifier("account-actions")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("account-detail-header")
        .id("account-heading")
        if archiving { ProgressView(strings.account("saving")).controlSize(.small) }
        if let archiveIssue {
            InlineErrorBanner(message: archiveIssue)
                .accessibilityIdentifier("account-action-error")
        }
        if account.archived {
            StatusBadge(label: strings.account("archived"), symbol: "archivebox", tone: .neutral)
        }
        if detailWidth >= 640, let paths, let options {
            HStack(alignment: .top, spacing: 14) {
                valuePanel(detail, fillHeight: true)
                    .id("account-value")
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                AccountReconciliationPanel(paths: paths, record: detail.record, options: options, revision: revision,
                                           strings: strings, didChange: refreshAccount, openWorkspace: openReconciliation,
                                           fillHeight: true)
                    .id("account-reconciliation-" + account.id)
                    .frame(minWidth: 240, maxWidth: 310, alignment: .topLeading)
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            valuePanel(detail).id("account-value")
            if let paths, let options {
                AccountReconciliationPanel(paths: paths, record: detail.record, options: options, revision: revision,
                                           strings: strings, didChange: refreshAccount, openWorkspace: openReconciliation)
                    .id("account-reconciliation-" + account.id)
            }
        }
        detailsPanel(detail)
        if let composition = detail.valuation?.composition, composition.status != "unsupported" {
            AccountCompositionPanel(composition: composition, chart: detail.compositionChart,
                                    valuationDate: detail.valuationDate, strings: strings)
                .id("account-composition-" + account.id)
        }
        if !detail.cashBalances.isEmpty {
            SectionPanel {
                VStack(alignment: .leading, spacing: 10) {
                    Text(strings.account("cashBalances")).font(.headline)
                    VStack(spacing: 6) {
                        ForEach(detail.cashBalances, id: \.amount.currency) { balance in
                            HStack(spacing: 10) {
                                CurrencyBadge(code: balance.amount.currency, size: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: balance.amount.currency)
                                        .font(.callout.weight(.medium))
                                    Text(strings.accountDate(balance.effectiveAt))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                FinancialValueText(balance.amount, strings: strings)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
            .id("account-cash")
        }
        if InvestmentEntryEditor.isInvestmentAccount(account) {
            holdingPanel(account.id)
            if let paths, let options {
                AccountProductsPanel(paths: paths, account: account, options: options, revision: revision,
                                     strings: strings, didChange: refreshAccount)
                    .id("account-products-" + account.id)
            }
        }
        cashHistoryPanel(account)
    }

    private func detailsPanel(_ detail: LedgerAccountDetail) -> some View {
        let account = detail.record.account
        let columns = [GridItem(.adaptive(minimum: 120, maximum: 220), spacing: 16, alignment: .topLeading)]
        return SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(strings.account("details")).font(.headline)
                    Spacer(minLength: 8)
                    if !account.includeInNetWorth {
                        StatusBadge(label: strings.account("excluded"), symbol: "eye.slash", tone: .neutral)
                            .font(.caption)
                    }
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                    detailFact(strings.account("tracking")) {
                        Text(strings.accountTracking(account.trackingMode, type: account.accountType))
                    }
                    detailFact(strings.account("currency")) {
                        CurrencyCodeLabel(code: account.defaultCurrency, locale: strings.locale)
                    }
                    if let name = detail.record.groupName {
                        detailFact(strings.account("group")) { Text(name) }
                    }
                    if let day = account.openedOn {
                        detailFact(strings.account("opened")) { Text(strings.civilDate(day)).monospacedDigit() }
                    }
                    if let day = account.closedOn {
                        detailFact(strings.account("closed")) { Text(strings.civilDate(day)).monospacedDigit() }
                    }
                    let ownersText = detail.record.ownership.compactMap { share -> String? in
                        guard let name = ownerName(share.memberId) else { return nil }
                        return "\(name) \(MoneyText.basisPoints(share.shareBps, strings: strings))"
                    }.joined(separator: " · ")
                    if !ownersText.isEmpty {
                        detailFact(strings.account("ownership")) {
                            Text(ownersText).monospacedDigit()
                        }
                    }
                }
                if let note = account.note, !note.isEmpty {
                    Divider().opacity(0.6)
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .id("account-info")
    }

    private func detailFact<Content: View>(_ label: String, @ViewBuilder value: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            value()
                .font(.callout.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func valuePanel(_ detail: LedgerAccountDetail, fillHeight: Bool = false) -> some View {
        SectionPanel(style: .prominent, fillHeight: fillHeight) {
            VStack(alignment: .leading, spacing: 10) {
                let valuation = detail.valuation
                let last = detail.record.latestValue
                let native = valuation?.displayValue?.value
                let account = detail.record.account
                let mainAmount = (valuation == nil ? last?.amount : native)?.signedAccountValue(liability: account.liability)
                let header = account.archived ? "recordedValue"
                    : account.trackingMode == "balance" ? "value" : "marketValue"
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(account.accountType == "credit_card" && mainAmount != nil
                         ? strings.ledger(MoneyText.cardBalanceKey(mainAmount?.amount ?? "0")) : strings.account(header))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    if let day = detail.valuationDate {
                        Text(strings.account("valuationDate", strings.civilDate(day)))
                            .font(.caption).foregroundStyle(.secondary)
                            .accessibilityIdentifier("account-valuation-date")
                    }
                }
                FinancialAmountText(
                    formatted: mainAmount?.display(strings) ?? strings.text(.unavailable),
                    decimalSeparator: strings.decimalSeparator,
                    size: 32,
                    weight: .semibold,
                    tone: account.liability ? MoneyText.changeTone(mainAmount) : nil
                )
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(mainAmount?.display(strings) ?? strings.text(.unavailable))
                .accessibilityIdentifier("account-native-value")
                .help(mainAmount?.exactDescription ?? strings.text(.unavailable))

                if let valuation {
                    if !valuation.complete || valuation.displayValue?.complete == false {
                        StatusBadge(label: strings.text(mainAmount == nil && valuation.baseValue == nil ? .unavailable : .partial),
                                    symbol: "exclamationmark.circle", tone: .warning)
                            .font(.caption.weight(.medium))
                            .accessibilityIdentifier("account-valuation-status")
                    }
                    ForEach(Array(valuation.missingInputs.enumerated()), id: \.offset) { _, input in
                        StatusBadge(label: input.description(strings), symbol: "exclamationmark.circle", tone: .warning)
                            .font(.caption)
                    }
                }

                let detailMemberShare: (label: String, amount: Money?)? = {
                    guard navigation.filter.memberId != nil, !account.archived,
                          let row = listRead.retainedValue(for: navigation.filter)?.rows.first(where: { $0.id == account.id }) else {
                        return nil
                    }
                    return row.memberShare(for: navigation.filter.memberId, ownerName: ownerName, strings: strings)
                }()

                let hasConverted = valuation.flatMap { val -> Bool in
                    guard let base = val.baseValue else { return false }
                    return base.currency != native?.currency || val.displayValue?.complete != val.complete
                } ?? false

                if detailMemberShare != nil || hasConverted || last != nil {
                    Divider().opacity(0.6)
                }

                if let share = detailMemberShare {
                    DetailFactRow(label: share.label) {
                        FinancialValueText(share.amount, strings: strings, colorBySign: account.liability,
                                           unavailable: strings.text(.unavailable))
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("account-detail-member-share")
                }

                if let valuation, let base = valuation.baseValue,
                   base.currency != native?.currency || valuation.displayValue?.complete != valuation.complete {
                    amountRow(strings.account("convertedValue"), amount: base.signedAccountValue(liability: account.liability),
                              id: "account-converted-value")
                }
                if let last {
                    let lastBalance = last.amount.signedAccountValue(liability: account.liability)
                    if mainAmount != nil && mainAmount != lastBalance {
                        amountRow(strings.account("recordedValue"), amount: lastBalance, id: "account-recorded-value")
                    }
                    Text(strings.account("lastRecordedAt", strings.accountDate(last.effectiveAt)))
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("account-value-date")
                }
            }
        }
    }

    private func amountRow(_ title: String, amount: Money?, id: String = "") -> some View {
        DetailFactRow(label: title) {
            FinancialValueText(amount, strings: strings, unavailable: strings.text(.unavailable))
                .accessibilityIdentifier(id)
        }
    }

    private func ownerName(_ id: String) -> String? {
        options?.members.first(where: { $0.id == id })?.name
    }

    @ViewBuilder private func postingMenu(_ account: LedgerAccount) -> some View {
        if !account.archived {
            if let postingOptions {
                let actions = LedgerPostingAction.available(in: postingOptions, accountID: account.id)
                if !actions.isEmpty {
                    Menu {
                        LedgerPostingMenu(actions: actions, strings: strings, identifierPrefix: "account-post-",
                                          cardPaymentOnly: LedgerPostingAction.cardPaymentOnly(in: postingOptions, accountID: account.id)) {
                            posting = LedgerPostingRequest(accountID: account.id, action: $0)
                        }
                    } label: {
                        Label(strings.ledger("entry.record"), systemImage: "plus")
                    }
                    .menuStyle(.borderedButton)
                    .tint(palette.controlTint)
                    .fixedSize()
                    .accessibilityIdentifier("account-record-activity")
                }
            } else if postingOptionsFailed {
                Button(strings.text(.retry), systemImage: "arrow.clockwise") { revision += 1 }
                    .help(strings.account("activityLoadFailed"))
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    @ViewBuilder private func holdingPanel(_ accountID: String) -> some View {
        if positionsRead.failed(for: accountID, revision: revision) {
            InlineErrorBanner(message: strings.account("positionLoadFailed"),
                              detail: strings.account("retryDetail"),
                              retryTitle: strings.text(.retry)) {
                revision += 1
            }
        } else if let positions = positionsRead.value(for: accountID, revision: revision), !positions.isEmpty {
            SectionPanel {
                VStack(alignment: .leading, spacing: 9) {
                    Text(strings.account("positions")).font(.headline)
                    VStack(spacing: 0) {
                        AlternatingRows(positions, interactive: true) { row in
                            Button {
                                openInstrument(row.instrumentId, accountID)
                            } label: {
                                HStack(spacing: 8) {
                                    EntityIcon(artwork: DirectoryIcons.instrumentTypeArtwork(row.type), size: 24)
                                    VStack(alignment: .leading) {
                                        Text(row.displayName).help(row.name)
                                        Text(MoneyText.quantity(row.amounts.quantity, strings: strings))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    FinancialValueText(row.amounts.currentValue, strings: strings,
                                                       unavailable: strings.text(.unavailable))
                                    Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("account-position-" + row.instrumentId)
                        }
                    }
                }
            }
            .id("account-positions")
            .accessibilityIdentifier("account-positions")
        }
    }

    private func cashHistoryPanel(_ account: LedgerAccount) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(account.holdings ? strings.account("cashHistory") : strings.text(.ledgerActivity))
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if cashHistoryHasMore {
                        Button(strings.text(.ledgerActivity)) { openLedger(account.id, nil) }
                            .buttonStyle(.link)
                            .controlSize(.small)
                            .accessibilityIdentifier("account-cash-history-more")
                    }
                }
                if cashHistoryFailed {
                    InlineErrorBanner(message: strings.account("activityLoadFailed"), retryTitle: strings.text(.retry)) {
                        revision += 1
                    }
                } else if let cashHistory {
                    if cashHistory.isEmpty {
                        PanelEmptyState(title: strings.account("cashHistoryEmpty"), symbol: "clock.arrow.circlepath")
                    } else {
                        AccountCashHistoryList(rows: cashHistory, strings: strings) { id in
                            openLedger(account.id, id)
                        }
                    }
                } else {
                    PanelLoadingState(title: strings.text(.ledgerLoading), minHeight: 68)
                }
            }
        }
        .accessibilityIdentifier("account-cash-history")
        .id("account-cash-history")
    }

    private func afterPosting() {
        posting = nil
        refreshAccount()
    }

    private func refreshAccount() { revision += 1 }

    private func readPostingOptions(_ paths: LedgerPaths) async {
        postingOptionsFailed = false
        do {
            let result = try await LedgerClient.options(paths)
            guard !Task.isCancelled else { return }
            postingOptions = result
        } catch {
            guard !Task.isCancelled else { return }
            postingOptions = nil
            postingOptionsFailed = true
        }
    }

    private func readPositions(_ paths: LedgerPaths, query: DetailQuery) async {
        guard !Task.isCancelled, marketHoldingsQuery == query, let id = query.id else { return }
        let ticket = positionsRead.begin(id, revision: query.revision, retainingValue: false)
        do {
            let result = try await InvestmentClient.list(paths, accountID: id)
            guard !Task.isCancelled, marketHoldingsQuery == query else { return }
            positionsRead.finish(ticket, value: InvestmentSort.value.ordered(result.holdings.filter { $0.managedProductId == nil }))
        } catch {
            guard !Task.isCancelled, marketHoldingsQuery == query else { return }
            positionsRead.fail(ticket, error: error)
        }
    }

    private func readCashHistory(_ paths: LedgerPaths, query: DetailQuery) async {
        cashHistory = nil
        cashHistoryHasMore = false
        cashHistoryFailed = false
        guard let id = query.id, let account = selection?.record.account else { return }
        do {
            let rows: [AccountHistoryRow]
            let hasMore: Bool
            if account.holdings {
                let result = try await AccountClient.cashHistory(paths, id: id, limit: Self.cashHistoryLimit + 1)
                rows = result.prefix(Self.cashHistoryLimit).map { AccountHistoryRow(observation: $0, strings: strings) }
                hasMore = result.count > Self.cashHistoryLimit
            } else {
                let page = try await LedgerClient.page(paths, filter: LedgerFilter(accountId: id, limit: Self.cashHistoryLimit + 1))
                let names = LedgerActivityNames(postingOptions)
                rows = page.activities.prefix(Self.cashHistoryLimit).map {
                    AccountHistoryRow(activity: $0, account: account, names: names, strings: strings)
                }
                hasMore = page.hasMore || page.activities.count > Self.cashHistoryLimit
            }
            guard !Task.isCancelled, cashHistoryQuery == query else { return }
            cashHistory = rows
            cashHistoryHasMore = hasMore
        } catch {
            guard !Task.isCancelled, cashHistoryQuery == query else { return }
            cashHistoryFailed = true
        }
    }

    private func readList(_ paths: LedgerPaths, query: Query) async {
        guard !Task.isCancelled, query == listQuery else { return }
        let ticket = listRead.begin(query.filter, revision: query.revision, retainingValue: true)
        do {
            let result = try await AccountClient.grouped(paths, filter: query.filter)
            let updatedOptions = options == nil || query.revision > 0 ? try await AccountClient.options(paths) : options
            guard !Task.isCancelled, query == listQuery else { return }
            options = updatedOptions
            listRead.finish(ticket, value: result)
        } catch {
            guard !Task.isCancelled, query == listQuery else { return }
            listRead.fail(ticket, error: error)
        }
    }

    private func readSearchGroups(_ paths: LedgerPaths, query: GroupQuery) async {
        groupingFailed = false
        do {
            try await Task.sleep(for: .milliseconds(150))
            let result = try await AccountClient.grouped(paths, filter: query.list.filter, visibleIDs: query.visibleIDs)
            guard !Task.isCancelled, groupQuery == query else { return }
            matchedList = result
            matchedQuery = query
        } catch {
            guard !Task.isCancelled, groupQuery == query else { return }
            groupingFailed = true
        }
    }

    private func readDetail(_ paths: LedgerPaths, query: DetailQuery) async {
        detailFailed = false
        guard let id = query.id else { detail = nil; return }
        do {
            let result = try await AccountClient.detail(paths, id: id)
            guard !Task.isCancelled, detailQuery == query else { return }
            detail = result
        } catch {
            guard !Task.isCancelled, detailQuery == query else { return }
            detail = nil
            detailFailed = true
        }
    }

    private func changeArchive(_ account: LedgerAccount, paths: LedgerPaths) {
        guard !archiving else { return }
        archiving = true
        archiveIssue = nil
        Task {
            defer { archiving = false }
            do {
                try await AccountClient.archive(paths, id: account.id, archived: !account.archived)
                revision += 1
            } catch {
                archiveIssue = strings.account("archive.failed")
            }
        }
    }
}
