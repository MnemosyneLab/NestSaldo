import SwiftUI

extension AppLocalization {
    func accountTracking(_ tracking: String, type: String) -> String {
        account("tracking." + (tracking == "holdings" && type == "cash_on_hand" ? "multiCurrencyCash" : tracking))
    }
}

@MainActor
final class AccountsNavigation: ObservableObject {
    func captureVisit() -> NavigationVisit {
        return NavigationVisit(.accounts(self.selectedID, self.filter),
            owner: self, snapshot: VisitSnapshot(self, \.selectedID, \.firstVisibleID, \.query,
                                        \.filter, \.groupByInstitution, \.openedDirectly, \.detailScrollID, \.cashHistoryOpen))
    }

    @Published var selectedID: String?
    @Published var firstVisibleID: String?
    @Published var detailScrollID: String?
    @Published var cashHistoryOpen = false
    @Published var query = ""
    @Published var filter = LedgerAccountFilter()
    @Published var groupByInstitution = true
    @Published var openedDirectly = false

    func open(_ id: String, directly: Bool = false) {
        if selectedID != id {
            detailScrollID = nil
            cashHistoryOpen = false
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
    let openInstrument: (String) -> Void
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

    @State private var posting: LedgerPostingRequest?
    @State private var postingOptions: LedgerFormContext?
    @State private var postingOptionsFailed = false
    @State private var cashHistory: [AccountCashObservation]?
    @State private var cashHistoryFailed = false
    @State private var positions: [InvestmentRow]?
    @State private var positionsFailed = false
    @State private var options: AccountFormContext?
    @State private var list: LedgerAccountList?
    @State private var matchedList: LedgerAccountList?
    @State private var matchedQuery: GroupQuery?
    @State private var groupingFailed = false
    @State private var loadedFilter: LedgerAccountFilter?
    @State private var detail: LedgerAccountDetail?
    @State private var listFailed = false
    @State private var detailFailed = false
    @State private var revision = 0
    @State private var filtersOpen = false
    @State private var filterDraft = LedgerAccountFilter()
    @State private var searchDraft = ""
    @State private var editor: Editor?
    @State private var archiveTarget: LedgerAccount?
    @State private var archiving = false
    @State private var archiveIssue: String?

    private var listQuery: Query { Query(filter: navigation.filter, revision: revision) }
    private var detailQuery: DetailQuery { DetailQuery(id: navigation.selectedID, revision: revision) }
    private var rows: [LedgerAccountRow] { list?.rows ?? [] }
    private var outsideSelection: Bool {
        guard loadedFilter == navigation.filter, let id = navigation.selectedID else { return false }
        return !visibleRows.contains { $0.id == id }
    }

    private var marketHoldingsQuery: DetailQuery {
        let account = selection?.record.account
        return DetailQuery(id: account.flatMap { InvestmentEntryEditor.isInvestmentAccount($0) ? $0.id : nil },
                           revision: revision)
    }

    private var cashHistoryQuery: DetailQuery {
        DetailQuery(id: navigation.cashHistoryOpen && selection?.record.account.holdings == true ? navigation.selectedID : nil,
                    revision: revision)
    }

    private var groupQuery: GroupQuery? {
        guard navigation.groupByInstitution, loadedFilter == navigation.filter, !searchTerms.isEmpty,
              !visibleRows.isEmpty else { return nil }
        return GroupQuery(list: listQuery, visibleIDs: visibleRows.map(\.id))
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
                ListDetailView(layout: .workspace, back: detailBack, accessibilityID: "account-detail") { _ in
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
                .onReceive(NotificationCenter.default.publisher(for: .externalMCPLedgerChanged)) { _ in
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
                        AccountEditor(paths: paths, options: options, record: request.record, strings: strings) {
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
        .mainPage(strings: strings, back: detailBack, filters: appliedFilters, clearFilters: clearFilters) {
            if paths != nil {
                PageFilterButton(strings: strings, count: appliedFilters.count, id: "accounts-filters") {
                    filterDraft = navigation.filter
                    searchDraft = navigation.query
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

    private var searchTerms: [Substring] { navigation.query.split(whereSeparator: \.isWhitespace) }

    private var visibleRows: [LedgerAccountRow] {
        let terms = searchTerms
        guard !terms.isEmpty else { return rows }
        return rows.filter { row in
            let owners = row.ownership.compactMap { ownerName($0.memberId) }
            let words = [row.account.name, row.institutionName, row.groupName,
                         strings.account("type." + row.account.accountType), row.account.defaultCurrency]
                .compactMap { $0 } + owners
            return terms.allSatisfy { term in
                words.contains { $0.range(of: term, options: [.caseInsensitive, .diacriticInsensitive],
                                          locale: strings.locale) != nil }
            }
        }
    }

    private var listPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(strings.account("groupByInstitution"), isOn: $navigation.groupByInstitution)
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("accounts-group-by-institution")
            if listFailed || (groupQuery != nil && groupingFailed) {
                ProductStateView(title: strings.account("listError"), symbol: "exclamationmark.triangle",
                                 detail: strings.account("retryDetail"), titleID: "accounts-error") {
                    Button(strings.text(.retry)) { revision += 1 }
                }
            } else if loadedFilter != navigation.filter || displayedList == nil {
                ProgressView(strings.account("loading")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleRows.isEmpty {
                ProductStateView(
                    title: strings.account(rows.isEmpty && appliedFilters.isEmpty ? "empty" : "noMatches"),
                    symbol: "tray", detail: strings.account(appliedFilters.isEmpty && rows.isEmpty ? "empty.detail" : "noMatches.detail"),
                    titleID: "accounts-empty"
                ) {}
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        if navigation.groupByInstitution, let displayedList {
                            let byID = Dictionary(uniqueKeysWithValues: displayedList.rows.map { ($0.id, $0) })
                            ForEach(displayedList.groups) { group in
                                groupHeading(group)
                                    .padding(.top, 7)
                                ForEach(group.accountIds.compactMap { byID[$0] }.enumerated(), id: \.element.id) { index, row in
                                    accountRow(row).alternatingDataRow(index).id(row.id)
                                }
                            }
                        } else {
                            ForEach(visibleRows.enumerated(), id: \.element.id) { index, row in
                                accountRow(row).alternatingDataRow(index).id(row.id)
                            }
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollPosition(id: $navigation.firstVisibleID)
                .accessibilityIdentifier("accounts-list")
            }
        }
        .padding(MainPageLayout.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
#if DEBUG
        .task { await QAWindowCapture.captureIfRequested(suffix: "accounts") }
#endif
    }

    private func groupHeading(_ group: LedgerAccountGroup) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            let name = group.institutionName ?? strings.account("noInstitution")
            if let options, let artwork = DirectoryIcons.institutionOptionArtwork(group.institutionId, in: options.institutions) {
                EntityIcon(artwork: artwork, size: 18)
            }
            Text(name).font(.caption.weight(.semibold)).lineLimit(1).help(name)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            if group.activeCount > 0 {
                VStack(alignment: .trailing, spacing: 2) {
                    Text((group.total ?? group.knownSubtotal)?.display(strings) ?? strings.text(.unavailable))
                        .font(.caption.weight(.semibold)).monospacedDigit()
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
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 7))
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
            HStack(spacing: 8) {
                EntityIcon(artwork: artwork)
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    accountName(row).frame(maxWidth: .infinity, alignment: .leading)
                    accountAmount(row)
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .themedSelection(selected, cornerRadius: 8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("account-row-" + row.id)
    }

    private func accountName(_ row: LedgerAccountRow) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(row.account.name).font(.callout.weight(.medium))
                .lineLimit(2).truncationMode(.middle).help(row.account.name)
                .accessibilityLabel(row.account.name)
            let type = strings.account("type." + row.account.accountType)
            Text(navigation.groupByInstitution ? type : (row.institutionName ?? type))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func accountAmount(_ row: LedgerAccountRow) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            if row.account.archived {
                Text(strings.account("archived")).font(.caption).foregroundStyle(.secondary)
            } else {
                let liability = row.account.liability
                let native = row.displayValue?.value?.signedAccountValue(liability: liability)
                let base = row.baseValue?.signedAccountValue(liability: liability)
                let headline = native ?? base
                Text(headline?.display(strings) ?? strings.text(.notAvailableMark)).monospacedDigit()
                    .financialValueTone(liability ? MoneyText.changeTone(headline) : nil)
                if let base, let native, base.currency != native.currency {
                    Text(base.display(strings)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                if !row.complete {
                    Text(strings.text(headline == nil ? .unavailable : .partial))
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
        VStack(alignment: .leading, spacing: 12) {
            ResponsiveFormRows {
                VStack(alignment: .leading, spacing: 9) {
                    LabeledContent(strings.account("search")) {
                        TextField(strings.account("search"), text: $searchDraft)
                            .labelsHidden().accessibilityIdentifier("accounts-search")
                    }
                    Toggle(strings.account("showArchived"), isOn: $filterDraft.includeArchived)
                        .labeledContentStyle(.automatic)
                        .accessibilityIdentifier("accounts-show-archived")
                    if let options {
                        filterEntity("member", entries: options.members, selection: $filterDraft.memberId)
                        filterEntity("institution", entries: options.institutions, selection: $filterDraft.institutionId)
                        filterEntity("group", entries: options.groups, selection: $filterDraft.groupId)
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
            Divider()
            PageFilterFormActions(strings: strings, cancel: { filtersOpen = false }) {
                navigation.filter = filterDraft
                navigation.query = searchDraft
                filtersOpen = false
            }
        }
        .padding(14)
        .frame(width: 290)
    }

    private func filterEntity(_ key: String, entries: [DirectoryEntry], selection: Binding<String?>) -> some View {
        LabeledContent(strings.account(key)) {
            EntitySearchPicker(title: strings.account(key), options: entries.map {
                EntitySearchOption(id: $0.id, title: $0.name, detail: $0.archived ? strings.account("archived") : "")
            }, selection: selection, strings: strings, accessibilityID: "accounts-filter-" + key,
               emptySelectionTitle: strings.account("all"), optionArtwork: { option in
                DirectoryIcons.institutionOptionArtwork(option.id, in: entries)
            })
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
                }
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
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("account-detail-header")
        .id("account-heading")
        if archiving { ProgressView(strings.account("saving")).controlSize(.small) }
        if let archiveIssue {
            StatusBadge(label: archiveIssue, symbol: "exclamationmark.circle", tone: .loss)
                .accessibilityIdentifier("account-action-error")
        }
        if account.archived {
            StatusBadge(label: strings.account("archived"), symbol: "archivebox", tone: .neutral)
        }
        valuePanel(detail).id("account-value")
        postingMenu(account)
        if let paths, let options {
            AccountReconciliationPanel(paths: paths, record: detail.record, options: options, revision: revision,
                                       strings: strings, didChange: refreshAccount, openWorkspace: openReconciliation)
                .id("account-reconciliation-" + account.id)
        }
        if let composition = detail.valuation?.composition, composition.status != "unsupported" {
            AccountCompositionPanel(composition: composition, chart: detail.compositionChart,
                                    valuationDate: detail.valuationDate, strings: strings)
                .id("account-composition-" + account.id)
        }
        if !detail.cashBalances.isEmpty {
            SectionPanel {
                VStack(alignment: .leading, spacing: 9) {
                    Text(strings.account("cashBalances")).font(.headline)
                    ForEach(detail.cashBalances, id: \.amount.currency) { balance in
                        amountRow(balance.amount.currency, amount: balance.amount)
                        Text(strings.accountDate(balance.effectiveAt)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .id("account-cash")
        }
        if InvestmentEntryEditor.isInvestmentAccount(account) {
            holdingPanel
            if let paths, let options {
                AccountProductsPanel(paths: paths, account: account, options: options, revision: revision,
                                     strings: strings, didChange: refreshAccount)
                    .id("account-products-" + account.id)
            }
        }
        if account.holdings && (!detail.cashBalances.isEmpty || navigation.cashHistoryOpen) { cashHistoryPanel(account) }
        SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                Text(strings.account("details")).font(.headline)
                LabeledContent(strings.account("tracking"), value: strings.accountTracking(account.trackingMode, type: account.accountType))
                LabeledContent(strings.account("currency")) {
                    CurrencyCodeLabel(code: account.defaultCurrency, locale: strings.locale)
                }
                if let name = detail.record.groupName { LabeledContent(strings.account("group"), value: name) }
                if let day = account.openedOn { LabeledContent(strings.account("opened"), value: strings.civilDate(day)) }
                if let day = account.closedOn { LabeledContent(strings.account("closed"), value: strings.civilDate(day)) }
                ForEach(detail.record.ownership) { share in
                    if let name = ownerName(share.memberId) {
                        let text = MoneyText.basisPoints(share.shareBps, strings: strings)
                        LabeledContent(name, value: text).monospacedDigit()
                    }
                }
                if !account.includeInNetWorth { Text(strings.account("excluded")).foregroundStyle(.secondary) }
                if let note = account.note, !note.isEmpty {
                    Divider()
                    Text(note).textSelection(.enabled)
                }
            }
        }
        .id("account-info")
    }

    private func valuePanel(_ detail: LedgerAccountDetail) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                let valuation = detail.valuation
                let last = detail.record.latestValue
                let native = valuation?.displayValue?.value
                let account = detail.record.account
                let mainAmount = (valuation == nil ? last?.amount : native)?.signedAccountValue(liability: account.liability)
                let header = account.archived ? "recordedValue"
                    : account.trackingMode == "balance" ? "value" : "marketValue"
                Text(strings.account(header)).font(.headline)
                Text(mainAmount?.display(strings) ?? strings.text(.unavailable))
                    .font(.financialAmount(.title))
                    .financialValueTone(account.liability ? MoneyText.changeTone(mainAmount) : nil)
                    .accessibilityIdentifier("account-native-value")
                    .help(mainAmount?.exactDescription ?? strings.text(.unavailable))
                if let valuation {
                    if let day = detail.valuationDate {
                        Text(strings.account("valuationDate", strings.civilDate(day)))
                            .font(.caption).foregroundStyle(.secondary)
                            .accessibilityIdentifier("account-valuation-date")
                    }
                    if !valuation.complete || valuation.displayValue?.complete == false {
                        StatusBadge(label: strings.text(mainAmount == nil && valuation.baseValue == nil ? .unavailable : .partial),
                                    symbol: "exclamationmark.circle", tone: .warning)
                            .accessibilityIdentifier("account-valuation-status")
                    }
                    if let base = valuation.baseValue, base.currency != native?.currency || valuation.displayValue?.complete != valuation.complete {
                        amountRow(strings.account("convertedValue"), amount: base.signedAccountValue(liability: account.liability),
                                  partial: !valuation.complete, id: "account-converted-value")
                    }
                    ForEach(Array(valuation.missingInputs.enumerated()), id: \.offset) { _, input in
                        StatusBadge(label: input.description(strings), symbol: "exclamationmark.circle", tone: .warning)
                            .font(.caption)
                    }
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

    private func amountRow(_ title: String, amount: Money?, partial: Bool = false, id: String = "") -> some View {
        DetailFactRow(label: title) {
            VStack(alignment: .trailing, spacing: 3) {
                Text(amount?.display(strings) ?? strings.text(.unavailable))
                    .monospacedDigit()
                    .help(amount?.exactDescription ?? strings.text(.unavailable))
                    .accessibilityIdentifier(id)
                if partial && amount != nil {
                    Text(strings.text(.knownAmount)).font(.caption).foregroundStyle(.secondary)
                }
            }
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
                        LedgerPostingMenu(actions: actions, strings: strings, identifierPrefix: "account-post-") {
                            posting = LedgerPostingRequest(accountID: account.id, action: $0)
                        }
                    } label: {
                        Label(strings.ledger("entry.record"), systemImage: "plus")
                    }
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

    @ViewBuilder private var holdingPanel: some View {
        if positionsFailed {
            ProductStateView(title: strings.account("positionLoadFailed"), symbol: "exclamationmark.triangle",
                             detail: strings.account("retryDetail")) {
                Button(strings.text(.retry)) { revision += 1 }
            }
        } else if let positions, !positions.isEmpty {
            SectionPanel {
                VStack(alignment: .leading, spacing: 9) {
                    Text(strings.account("positions")).font(.headline)
                    AlternatingRows(positions) { row in
                        Button {
                            openInstrument(row.instrumentId)
                        } label: {
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading) {
                                    Text(row.displayName).help(row.name)
                                    Text(MoneyText.quantity(row.amounts.quantity, strings: strings))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(row.amounts.currentValue?.display(strings) ?? strings.text(.unavailable))
                                    .monospacedDigit()
                                    .help(row.amounts.currentValue?.exactDescription ?? strings.text(.unavailable))
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("account-position-" + row.instrumentId)
                    }
                }
            }
            .id("account-positions")
            .accessibilityIdentifier("account-positions")
        }
    }

    private func cashHistoryPanel(_ account: LedgerAccount) -> some View {
        SectionPanel {
            DisclosureGroup(isExpanded: $navigation.cashHistoryOpen) {
                VStack(alignment: .leading, spacing: 10) {
                    if cashHistoryFailed {
                        Button(strings.text(.retry), systemImage: "arrow.clockwise") { revision += 1 }
                            .help(strings.account("activityLoadFailed"))
                    } else if let cashHistory {
                        if cashHistory.isEmpty {
                            Text(strings.account("cashHistoryEmpty")).foregroundStyle(.secondary)
                        } else {
                            AccountCashHistoryList(rows: cashHistory, strings: strings) { id in
                                openLedger(account.id, id)
                            }
                        }
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.top, 5)
            } label: {
                Text(strings.account("cashHistory")).font(.headline)
            }
            .disclosureIdentifier("account-cash-history")
        }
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
        positions = nil
        positionsFailed = false
        guard let id = query.id else { return }
        do {
            let result = try await InvestmentClient.list(paths, accountID: id)
            guard !Task.isCancelled, marketHoldingsQuery == query else { return }
            positions = InvestmentSort.value.ordered(result.holdings.filter { $0.managedProductId == nil })
        } catch {
            guard !Task.isCancelled, marketHoldingsQuery == query else { return }
            positionsFailed = true
        }
    }

    private func readCashHistory(_ paths: LedgerPaths, query: DetailQuery) async {
        cashHistory = nil
        cashHistoryFailed = false
        guard let id = query.id else { return }
        do {
            let result = try await AccountClient.cashHistory(paths, id: id)
            guard !Task.isCancelled, cashHistoryQuery == query else { return }
            cashHistory = result
        } catch {
            guard !Task.isCancelled, cashHistoryQuery == query else { return }
            cashHistoryFailed = true
        }
    }

    private func readList(_ paths: LedgerPaths, query: Query) async {
        listFailed = false
        do {
            let result = try await AccountClient.grouped(paths, filter: query.filter)
            let updatedOptions = options == nil || query.revision > 0 ? try await AccountClient.options(paths) : options
            guard !Task.isCancelled else { return }
            options = updatedOptions
            list = result
            loadedFilter = query.filter
        } catch {
            guard !Task.isCancelled else { return }
            listFailed = true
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
            guard !Task.isCancelled, navigation.selectedID == id else { return }
            detail = result
        } catch {
            guard !Task.isCancelled else { return }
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

private struct AccountCashHistoryList: View {
    let rows: [AccountCashObservation]
    let strings: AppLocalization
    let openActivity: (String) -> Void

    @State private var compact = true

    private var changeLabel: String { strings.account("cashChange") }
    private var dateLabel: String { strings.catalog("catalog.inputDateTime") }
    private var balanceLabel: String { strings.account("cashBalanceAfter") }

    var body: some View {
        LazyVStack(spacing: 0) {
            if !compact {
                columns(linked: false) {
                    Text(strings.ledger("kind"))
                } change: {
                    Text(changeLabel)
                } date: {
                    Text(dateLabel)
                } balance: {
                    Text(balanceLabel)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .accessibilityHidden(true)
            }
            ForEach(rows.enumerated(), id: \.element.id) { index, row in
                record(row).alternatingDataRow(index)
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 540 } action: { compact = $0 }
        .accessibilityIdentifier("account-cash-history-list")
    }

    @ViewBuilder private func record(_ row: AccountCashObservation) -> some View {
        let title = row.title(strings)
        let note = row.activityNote ?? ""
        let date = strings.accountDate(row.effectiveAt)
        let change = row.change.map { MoneyText.audit($0, strings: strings, signed: true) }
        let balance = MoneyText.audit(row.amount, strings: strings)
        let label = [title, note, dateLabel + " " + date, changeLabel + " " + (change ?? strings.text(.unavailable)),
                     balanceLabel + " " + balance].filter { !$0.isEmpty }.joined(separator: ", ")
        let content = recordContent(row, title: title, note: note, date: date, change: change, balance: balance)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .contentShape(.rect)

        if let id = row.activityId {
            Button { openActivity(id) } label: { content }
                .buttonStyle(.plain)
                .accessibilityLabel(label)
                .accessibilityIdentifier("account-cash-activity-" + id)
        } else {
            content.accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityIdentifier("account-cash-observation-" + row.id)
        }
    }

    private func recordContent(_ row: AccountCashObservation, title: String, note: String, date: String,
                               change: String?, balance: String) -> some View {
        let linked = row.activityId != nil
        let dateText = Text(date)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .help(strings.account("lastRecordedAt", strings.accountDate(row.createdAt)))
        let changeText = amount(change ?? strings.text(.notAvailableMark), value: row.change,
                                tone: MoneyText.changeTone(row.change))
        let balanceText = amount(balance, value: row.amount)
        return Group {
            if compact {
                HStack(spacing: 10) {
                    LedgerActivityIcon(artwork: LedgerActivityArtwork.assetName(forKind: row.activityKind ?? "cash_balance"))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.callout.weight(.semibold))
                        dateText
                        noteText(note)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 3) {
                        changeText
                        Text(balanceLabel).font(.caption2).foregroundStyle(.secondary)
                        balanceText
                    }
                    rowAccessory(linked)
                }
            } else {
                columns(linked: linked) {
                    HStack(spacing: 8) {
                        LedgerActivityIcon(artwork: LedgerActivityArtwork.assetName(forKind: row.activityKind ?? "cash_balance"))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title).font(.callout.weight(.semibold))
                            noteText(note)
                        }
                    }
                } change: {
                    changeText
                } date: {
                    dateText
                } balance: {
                    balanceText
                }
            }
        }
    }

    private func columns<TypeCell: View, Change: View, DateCell: View, Balance: View>(
        linked: Bool, @ViewBuilder type: () -> TypeCell, @ViewBuilder change: () -> Change,
        @ViewBuilder date: () -> DateCell, @ViewBuilder balance: () -> Balance
    ) -> some View {
        HStack(spacing: 10) {
            type().frame(maxWidth: .infinity, alignment: .leading)
            change().frame(width: 116, alignment: .trailing)
            date().frame(width: 112, alignment: .trailing)
            balance().frame(width: 116, alignment: .trailing)
            rowAccessory(linked)
        }
    }

    private func rowAccessory(_ linked: Bool) -> some View {
        Image(systemName: "chevron.forward")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(width: 8)
            .opacity(linked ? 1 : 0)
            .accessibilityHidden(true)
    }

    @ViewBuilder private func noteText(_ note: String) -> some View {
        if !note.isEmpty {
            Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(note)
        }
    }

    private func amount(_ text: String, value: Money?, tone: ProductTone? = nil) -> some View {
        Text(text)
            .font(.callout.weight(.semibold).monospacedDigit())
            .financialValueTone(tone)
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .exactAmountHelp(value)
    }
}

private struct AccountCompositionPanel: View {
    enum Grouping: String, CaseIterable { case type, detail }

    let composition: LedgerAccountValuation.Composition
    let chart: AccountCompositionChart?
    let valuationDate: String?
    let strings: AppLocalization
    @State private var grouping = Grouping.type
    @State private var selection: String?

    var body: some View {
        let items = grouping == .type ? composition.types : composition.details
        let rows = items.map(row)
        let remainder = grouping == .type ? chart?.byType : chart?.byDetail
        let folded = Set(remainder?.keys ?? [])
        let other = remainder.map { item in
            FinancialChartRow(id: "account-composition:chart-other", label: strings.account("composition.other"),
                              amount: Money(amount: item.amountExact, currency: composition.currency),
                              state: item.missingCount > 0 ? .partial : .verified,
                              shareRatio: shareRatio(item.shareBps), shareBps: item.shareBps)
        }
        let plottedRows = rows.filter { !folded.contains($0.id) } + [other].compactMap { $0 }
        ChartPanel(title: strings.account("composition"), subtitle: valuationDate.map(strings.civilDate),
                   rows: rows, strings: strings,
                   suppliedSelection: $selection, dataColumns: columns(items), headerControls: AnyView(picker)) { selection in
            VStack(alignment: .leading, spacing: 8) {
                if let total = composition.totalExact {
                    let title = composition.complete ? strings.account("convertedValue") : strings.text(.knownAmount)
                    LabeledContent(title, value: MoneyText.format(total, currency: composition.currency, strings: strings))
                        .font(.callout).monospacedDigit()
                }
                if composition.missingCount > 0 {
                    Label(strings.account("composition.missing", strings.count(composition.missingCount)),
                          systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if composition.canPlot {
                    Text(strings.account("composition.basis")).font(.caption).foregroundStyle(.secondary)
                    CategoryDonutChart(rows: plottedRows, side: .assets, strings: strings, selection: Binding {
                        if let id = selection.wrappedValue, folded.contains(id) { return other?.id }
                        return selection.wrappedValue
                    } set: { selection.wrappedValue = $0 })
                    if other != nil {
                        Text(strings.account("composition.otherHint")).font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text(strings.account("composition.state." + composition.status))
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let id = selection.wrappedValue, let row = rows.first(where: { $0.id == id }) ?? (other?.id == id ? other : nil) {
                    let values = [row.hoverValue(strings), row.shareBps.map { MoneyText.basisPoints($0, strings: strings) },
                                  row.qualityText(strings)].compactMap { $0 }
                    LabeledContent(row.label, value: values.joined(separator: " · "))
                        .font(.caption).monospacedDigit()
                }
            }
        }
        .onChange(of: grouping) { selection = nil }
        .onChange(of: other?.id) { previous, current in
            if current == nil, selection == previous { selection = nil }
        }
        .accessibilityIdentifier("account-composition")
    }

    private var picker: some View {
        GlassSegmentedPicker(title: strings.account("composition"), selection: $grouping,
                             options: Grouping.allCases, accessibilityID: "account-composition-grouping") {
            strings.account("composition." + $0.rawValue)
        }
    }

    private func row(_ item: AccountCompositionItem) -> FinancialChartRow {
        let label: String
        if grouping == .detail {
            label = item.typeKey == "cash" ? strings.history("currencyCash", item.label) : item.label
        } else {
            label = switch item.typeKey {
            case "cash": strings.account("cashBalances")
            case "cash_like": strings.account("cashLike")
            case "unknown": strings.account("composition.unknown")
            default: strings.investment("type." + item.typeKey)
            }
        }
        let amount = item.baseAmountExact.map { Money(amount: $0, currency: composition.currency) } ?? item.baseAmount
        let state: ChartValueState = amount == nil ? .missing : item.missingCount > 0 ? .partial : .verified
        let share = composition.canPlot && amount != nil ? item.shareBps : nil
        return .init(id: item.id, label: label, amount: amount, state: state,
                     shareRatio: share.map(shareRatio), shareBps: share)
    }

    private func shareRatio(_ basisPoints: Int) -> String {
        NSDecimalNumber(decimal: Decimal(basisPoints) / 10_000).stringValue
    }

    private func columns(_ items: [AccountCompositionItem]) -> [ChartDataColumn] {
        let shares = items.compactMap { item -> (String, String)? in
            guard let bps = row(item).shareBps else { return nil }
            return (item.id, MoneyText.basisPoints(bps, strings: strings))
        }
        let original = items.compactMap { item -> (String, String)? in
            guard let amount = item.nativeAmount, let currency = item.nativeCurrency else { return nil }
            return (item.id, MoneyText.format(amount, currency: currency, strings: strings))
        }
        var columns = [ChartDataColumn(title: strings.catalog("catalog.overview.composition.share"),
                                       values: Dictionary(uniqueKeysWithValues: shares))]
        if grouping == .detail {
            columns.append(.init(title: strings.catalog("catalog.assetChanges.nativeCurrency"),
                                 values: Dictionary(uniqueKeysWithValues: original)))
        }
        return columns
    }
}
