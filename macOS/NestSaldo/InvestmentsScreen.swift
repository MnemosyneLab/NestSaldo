import SwiftUI

extension AppLocalization {
    func investment(_ key: String, _ arguments: String...) -> String {
        let token = "catalog.investment." + key
        let template = catalog(token)
        return arguments.isEmpty ? template : String(format: template, locale: locale, arguments: arguments)
    }

    func investmentLabel(_ category: String, _ key: String) -> String {
        let token = "catalog.investment." + category + "." + key
        let value = catalog(token)
        return value == token ? investment("other") : value
    }
}

@MainActor
final class InvestmentNavigation: ObservableObject {
    func captureVisit() -> NavigationVisit {
        return NavigationVisit(.investment(self.selectedID, self.accountID, self.viewTab),
            owner: self, snapshot: VisitSnapshot(self, \.selectedID, \.accountID, \.search, \.includeClosed,
                                        \.sort, \.detailTab, \.range, \.scrollID, \.viewTab, \.catalogSearch, \.showArchivedInstruments, \.performancePeriod,
                                        \.portfolioRange, \.portfolioShortcut, \.portfolioDay, \.portfolioScrollID))
    }

    enum ViewTab: String, CaseIterable { case holdings, instruments, portfolio }
    enum DetailTab: String, CaseIterable { case holdings, prices, activity }

    @Published var viewTab = ViewTab.holdings
    @Published var catalogSearch = ""
    @Published var showArchivedInstruments = false
    @Published var portfolioRange: ClosedRange<String>?
    @Published var portfolioShortcut: String? = "1m"
    @Published var portfolioDay: String?
    @Published var portfolioScrollID: String?
    @Published var sort = InvestmentSort.value
    @Published var detailTab = DetailTab.holdings
    @Published var range = "1y"
    @Published var performancePeriod = InstrumentPerformancePeriod.month
    @Published var selectedID: String?
    @Published var accountID: String?
    @Published var search = ""
    @Published var includeClosed = false
    @Published var scrollID: String?

    func open(instrumentID: String, accountID: String?, fromAccount: Bool = false) {
        self.accountID = accountID
        if fromAccount || viewTab == .portfolio { viewTab = .holdings }
        selectedID = instrumentID
    }

    func open(accountID: String) {
        self.accountID = accountID
        viewTab = .holdings
        selectedID = nil
    }
}

struct InvestmentsScreen: View {
    let paths: LedgerPaths?
    let strings: AppLocalization
    @ObservedObject var navigation: InvestmentNavigation
    let openAccount: (String) -> Void
    let openLedger: (String, String?) -> Void
    let selectInstrument: (String) -> Void
    @Environment(\.themePalette) private var palette


    private struct DetailQuery: Equatable {
        let id: String?
        let section: InvestmentClient.DetailSection
        let revision: Int
    }

    private struct PriceQuery: Equatable {
        let id: String
        let range: String
        let revision, retry: Int
    }

    private struct Entry: Identifiable {
        let id = UUID()
        var instrumentID: String?
        var accountID: String?
        var holdingID: String?
        var activity: InvestmentEntryOperation?
    }

    @State private var options: LedgerFormContext?
    @State private var holdings = InvestmentHoldingsRead<InvestmentPage>()
    @State private var chosen: (query: DetailQuery, detail: InvestmentDetail)?
    @State private var activity: [LedgerActivity]?
    @State private var detailFailed = false
    @State private var activityFailed = false
    @State private var revision = 0
    @State private var activityRevision = 0
    @State private var rawPricesOpen = false
    @State private var priceRetry = 0
    @State private var loadedPrices: (query: PriceQuery, detail: InvestmentDetail)?
    @State private var failedPrices: PriceQuery?

    private struct FilterDraft {
        var search = ""
        var accountID: String?
        var includeClosed = false
        var sort = InvestmentSort.value
    }

    @State private var filterDraft = FilterDraft()
    @State private var filtersOpen = false
    @State private var catalog: InstrumentCatalog?
    @State private var catalogFailed = false
    @State private var instrumentSheet: InstrumentSheet?
    @State private var creatingAccount = false
    @State private var archiveTarget: LedgerInstrument?
    @State private var archiveBusy = false
    @State private var catalogMessage: String?
    @State private var catalogWriteFailed = false
    @State private var entry: Entry?
    @State private var tableSortOrder: [KeyPathComparator<InvestmentRow>] = []
    @State private var tableMeasurements = TableMeasurements()

    private struct TableMeasurementKey: Equatable {
        let query: InvestmentHoldingsQuery
        let search: String
        let locale: Locale
        let decimalSeparator: String
        let groupingSeparator: String
    }

    private final class TableMeasurements {
        var key: TableMeasurementKey?
        var widths: [CGFloat] = []
    }

    private var query: InvestmentHoldingsQuery {
        .init(accountID: navigation.accountID, includeClosed: navigation.includeClosed, revision: revision)
    }
    private var page: InvestmentPage? { holdings.value(for: query) }
    private var detailQuery: DetailQuery {
        DetailQuery(id: navigation.viewTab == .portfolio ? nil : navigation.selectedID,
                    section: navigation.viewTab == .instruments ? .position : .instrument, revision: revision)
    }
    private var selection: InvestmentDetail? {
        let query = detailQuery
        guard let chosen, chosen.query.id == query.id, chosen.query.section == query.section else { return nil }
        return chosen.detail
    }

    var body: some View {
        Group {
            if let paths {
                VStack(alignment: .leading, spacing: 0) {
                    ListDetailListControls {
                        GlassSegmentedPicker(title: strings.text(.investmentAssets), selection: viewTab,
                                             options: InvestmentNavigation.ViewTab.allCases,
                                             accessibilityID: "investment-views") { strings.investment($0.rawValue) }
                            .mainPageColumn()
                            .padding(.top, MainPageLayout.inset)
                    }
                    if navigation.viewTab == .portfolio {
                        InvestmentPortfolioView(paths: paths, navigation: navigation, revision: revision,
                                                strings: strings, openAccount: openAccount)
                            .padding(.top, 12)
                    } else {
                        ListDetailView(layout: .workspace, accessibilityID: "investment-detail") { width in
                            if navigation.viewTab == .holdings {
                                investments(compact: width < MainPageLayout.compactWidth)
                            } else {
                                instrumentCatalog
                            }
                        } detail: { _ in
                            instrumentDetail
                        }
                    }
                }
                .task(id: query) { [query] in await load(paths, query: query) }
                .task(id: revision) { await loadCatalog(paths) }
                .task(id: detailQuery) { [detailQuery] in await loadDetail(paths, query: detailQuery) }
                .task(id: [navigation.selectedID ?? "", navigation.detailTab.rawValue, String(activityRevision), String(revision)]) {
                    if navigation.detailTab == .activity, let id = navigation.selectedID { await loadActivity(paths, instrumentID: id) }
                }
                .onLedgerInvalidation(paths, scope: [.investments, .activity, .accounts]) { revision += 1 }
                .task(id: catalogMessage) {
                    guard catalogMessage != nil, !catalogWriteFailed else { return }
                    try? await Task.sleep(for: .seconds(3.5))
                    if !Task.isCancelled { catalogMessage = nil }
                }
                .sheet(item: $entry) { request in
                    if let options {
                        InvestmentEntryEditor(paths: paths, options: options, accountID: request.accountID,
                                              instrumentID: request.instrumentID, holdingID: request.holdingID,
                                              suggestedOperation: request.activity, strings: strings) { _ in
                            entry = nil
                            revision += 1
                        }
                    }
                }
                .sheet(isPresented: $creatingAccount) {
                    NewAccountSheet(paths: paths, strings: strings, suggestedType: "brokerage") { _ in
                        creatingAccount = false
                        revision += 1
                    }
                }
                .sheet(item: $instrumentSheet) { sheet in
                    if let catalog, let options {
                        switch sheet {
                        case .new, .edit:
                            InstrumentEditor(paths: paths, options: options, catalog: catalog, instrument: sheet.instrument,
                                             strings: strings) { saved in
                                instrumentSheet = nil
                                catalogMessage = strings.investment("instrument.saved")
                                catalogWriteFailed = false
                                if sheet.instrument == nil, navigation.viewTab == .holdings { showInstrument(saved.id) }
                                revision += 1
                            }
                        case let .closure(instrument):
                            InstrumentClosureSheet(paths: paths, instrument: instrument, options: options,
                                                   marketTimezones: catalog.marketTimezones, strings: strings)
                        }
                    }
                }
                .alert(strings.investment(archiveTarget?.archivedAt == nil ? "instrument.archiveTitle" : "instrument.restoreTitle"),
                       isPresented: Binding(get: { archiveTarget != nil }, set: { if !$0 { archiveTarget = nil } }),
                       presenting: archiveTarget) { target in
                    Button(strings.catalog("catalog.cancel"), role: .cancel) {}
                    Button(strings.directory(target.archivedAt == nil ? "archive" : "restore"),
                           role: target.archivedAt == nil ? .destructive : nil) {
                        Task { await archive(paths, target) }
                    }
                } message: { target in
                    Text(target.displayName)
                }
            } else {
                ProductStateView(title: strings.text(.ledgerUnconfigured), symbol: "folder",
                                 detail: strings.text(.ledgerUnconfiguredDetail)) {}
            }
        }
        .mainPage(strings: strings, back: detailBack,
                  filters: navigation.selectedID != nil || navigation.viewTab != .holdings ? [] : appliedFilters,
                  clearFilters: clearFilters, hasActions: hasPageActions) {
            if paths != nil {
                if navigation.selectedID != nil {
                    if let selection, selection.instrument.archivedAt == nil, selection.instrument.managedProductId == nil {
                        recordInstrument(selection.instrument.id)
                    }
                    if let instrument = selection?.instrument, instrument.managedProductId == nil {
                        PageActionMenu(title: strings.investment("instruments"), symbol: "ellipsis.circle") {
                            instrumentActions(instrument)
                        }
                        .disabled(catalog == nil || options == nil || archiveBusy)
                        .accessibilityIdentifier("investment-detail-management")
                    }
                } else if navigation.viewTab == .holdings {
                    filterButton
                    recordButton
                } else if navigation.viewTab == .instruments {
                    Button { instrumentSheet = .new } label: {
                        PageActionLabel(title: strings.investment("newInstrument"), symbol: "plus")
                    }
                    .disabled(options == nil || catalog == nil)
                    .accessibilityIdentifier("investments-new-instrument")
                }
            }
        }
    }

    private var hasPageActions: Bool {
        guard paths != nil else { return false }
        if navigation.selectedID != nil {
            return selection != nil && selection?.instrument.managedProductId == nil
        }
        return navigation.viewTab == .holdings || navigation.viewTab == .instruments
    }

    private var viewTab: Binding<InvestmentNavigation.ViewTab> {
        Binding(get: { navigation.viewTab }, set: { tab in
            guard tab != navigation.viewTab else { return }
            navigation.selectedID = nil
            navigation.viewTab = tab
        })
    }

    private var instrumentCatalog: some View {
        InstrumentCatalogView(catalog: catalog, failed: catalogFailed, feedback: catalogMessage,
                              writeFailed: catalogWriteFailed, dismissFeedback: { catalogMessage = nil },
                              query: $navigation.catalogSearch,
                              showArchived: $navigation.showArchivedInstruments, selectedID: navigation.selectedID, strings: strings,
                              retry: { revision += 1 }, open: showInstrument) { item in
            if item.managedProductId == nil {
                Menu {
                    instrumentActions(item)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(options == nil || archiveBusy)
                .accessibilityLabel(strings.investment("instrument.actions", item.displayName))
                .accessibilityIdentifier("instrument-row-actions")
            }
        }
        .padding(.bottom, MainPageLayout.inset)
        .padding(.top, 12)
    }

    @ViewBuilder
    private func instrumentActions(_ instrument: LedgerInstrument) -> some View {
        if instrument.archivedAt == nil {
            Button(strings.investment("instrument.edit")) { instrumentSheet = .edit(instrument) }
            Button(strings.investment("instrument.closure")) { instrumentSheet = .closure(instrument) }
        }
        Button(strings.directory(instrument.archivedAt == nil ? "archive" : "restore"),
               role: instrument.archivedAt == nil ? .destructive : nil) { archiveTarget = instrument }
    }

    private func loadCatalog(_ paths: LedgerPaths) async {
        catalogFailed = false
        do {
            let result = try await InvestmentClient.catalog(paths)
            if !Task.isCancelled { catalog = result }
        } catch {
            if !Task.isCancelled { catalogFailed = true }
        }
    }

    private func archive(_ paths: LedgerPaths, _ instrument: LedgerInstrument) async {
        guard !archiveBusy else { return }
        archiveBusy = true
        defer { archiveBusy = false }
        do {
            try await InvestmentClient.archiveInstrument(paths, instrumentID: instrument.id, archived: instrument.archivedAt == nil)
            catalogMessage = strings.directory(instrument.archivedAt == nil ? "archivedNotice" : "restoredNotice", instrument.displayName)
            catalogWriteFailed = false
            revision += 1
        } catch {
            catalogWriteFailed = true
            catalogMessage = strings.investment("saveError")
        }
    }

    private func investments(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let page {
                let rows = filteredRows(page.holdings)
                summary(page.summary)
                if !page.holdings.isEmpty || !navigation.search.isEmpty {
                    HStack(spacing: 12) {
                        InlineSearchField(placeholder: strings.investment("search"), text: $navigation.search,
                                          clearLabel: strings.catalog("catalog.clear"), accessibilityID: "investments-inline-search")
                            .frame(maxWidth: compact ? .infinity : 320)
                        if !compact { Spacer(minLength: 0) }
                    }
                }
                if rows.isEmpty {
                    emptyHoldings
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if compact {
                    compactRows(rows)
                } else {
                    table(rows, widths: tableWidths(rows))
                }
            } else if holdings.failed(for: query) {
                ProductStateView(title: strings.investment("failed"), symbol: "exclamationmark.triangle",
                                 detail: strings.investment("failed.detail"), titleID: "investments-error") {
                    Button(strings.text(.retry)) { revision += 1 }
                }
            } else {
                ProgressView(strings.investment("loading")).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .mainPageColumn()
        .padding(.bottom, MainPageLayout.inset)
        .padding(.top, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
#if DEBUG
        .task { await QAWindowCapture.captureIfRequested(suffix: "investments") }
#endif
    }

    private var detailBack: PageBackAction? {
        guard navigation.selectedID != nil else { return nil }
        return PageBackAction(title: strings.catalog("catalog.closeDetail"), id: "investment-detail-back",
                              belowWidth: ListDetailLayout.workspace.splitWidth, closesOnEscape: true,
                              splitCloseID: "investment-detail-close") {
            navigation.selectedID = nil
        }
    }

    private var availability: InvestmentEntryEditor.EntryAvailability {
        guard let options else { return .unavailable }
        return InvestmentEntryEditor.availability(options, accountID: navigation.accountID)
    }

    @ViewBuilder private var emptyHoldings: some View {
        if !appliedFilters.isEmpty {
            ProductStateView(title: strings.investment("noMatches"), symbol: "chart.pie",
                             detail: strings.investment("noMatches.detail"), titleID: "investments-empty") {
                Button(strings.catalog("catalog.clear")) { clearFilters() }
                    .accessibilityIdentifier("investments-clear-empty-filters")
            }
        } else if options == nil {
            PanelLoadingState(title: strings.investment("loading"))
        } else {
            let status = availability
            ProductStateView(title: strings.investment("empty"), symbol: "chart.pie",
                             detail: strings.investment(status.rawValue), titleID: "investments-empty") {
                switch status {
                case .needsAccount:
                    Button(strings.investment("createAccount")) { creatingAccount = true }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("investments-create-account")
                case .needsInstrument:
                    Button(strings.investment("newInstrument")) { instrumentSheet = .new }
                        .buttonStyle(.borderedProminent)
                        .disabled(catalog == nil)
                        .accessibilityIdentifier("investments-create-instrument")
                case .ready:
                    Button(strings.investment("entry.title")) { entry = Entry(accountID: navigation.accountID) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("investments-start-recording")
                case .unavailable:
                    EmptyView()
                }
            }
        }
    }

    private var recordButton: some View {
        let status = availability
        return PageActionMenu(title: strings.investment("add"), symbol: "plus") {
            if status == .needsAccount {
                Button(strings.investment("createAccount")) { creatingAccount = true }
                    .accessibilityIdentifier("investments-new-account")
            }
            Button(strings.investment("entry.title")) { entry = Entry(accountID: navigation.accountID) }
                .disabled(status != .ready)
                .accessibilityIdentifier("investments-record")
            Button(strings.investment("newInstrument")) { instrumentSheet = .new }
                .disabled(catalog == nil)
                .accessibilityIdentifier("investments-new-instrument")
        }
        .disabled(options == nil)
        .accessibilityIdentifier("investments-add")
    }

    @ViewBuilder private func recordInstrument(_ id: String) -> some View {
        let accountID = navigation.viewTab == .holdings ? navigation.accountID : nil
        let status = options.map { InvestmentEntryEditor.availability($0, accountID: accountID, instrumentID: id) }
        if status == .needsAccount {
            Button { creatingAccount = true } label: {
                PageActionLabel(title: strings.investment("createAccount"), symbol: "plus")
            }
            .accessibilityIdentifier("investment-detail-create-account")
        } else {
            Button { entry = Entry(instrumentID: id, accountID: accountID) } label: {
                PageActionLabel(title: strings.investment("entry.title"), symbol: "plus")
            }
            .disabled(status != .ready)
            .help(strings.investment(status == .ready ? "entry.title" : "empty.unavailable"))
            .accessibilityIdentifier("investment-detail-record")
        }
    }

    private var search: some View {
        TextField(strings.investment("search"), text: $filterDraft.search)
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("investments-search")
    }

    private var filterButton: some View {
        PageFilterButton(strings: strings, count: appliedFilters.count, id: "investments-filters") {
            filterDraft = FilterDraft(search: navigation.search, accountID: navigation.accountID,
                                      includeClosed: navigation.includeClosed, sort: navigation.sort)
            filtersOpen = true
        }
        .popover(isPresented: $filtersOpen, arrowEdge: .bottom) {
            FilterPopover(strings: strings, width: 270,
                          cancel: { filtersOpen = false }, apply: {
                navigation.accountID = filterDraft.accountID
                navigation.includeClosed = filterDraft.includeClosed
                if navigation.sort != filterDraft.sort {
                    navigation.sort = filterDraft.sort
                    tableSortOrder = []
                }
                filtersOpen = false
            }) {
                ResponsiveFormRows {
                    VStack(alignment: .leading, spacing: 9) {
                        if let options {
                            LabeledContent(strings.ledger("account")) {
                                EntitySearchPicker.account(title: strings.ledger("account"),
                                                           accounts: options.accounts.filter { $0.account.holdings },
                                                           selection: $filterDraft.accountID, strings: strings,
                                                           accessibilityID: "investments-account-filter",
                                                           emptySelectionTitle: strings.ledger("allAccounts"))
                            }
                        }
                        Toggle(strings.investment("showClosed"), isOn: $filterDraft.includeClosed)
                            .labeledContentStyle(.automatic)
                            .accessibilityIdentifier("investments-show-closed")
                        FormPickerRow(title: strings.investment("sort"), selection: $filterDraft.sort,
                                      options: InvestmentSort.allCases, accessibilityID: "investments-sort") {
                            strings.investment("sort." + $0.rawValue)
                        }
                    }
                }
            }
        }
    }

    private var appliedFilters: [AppliedPageFilter] {
        var result: [AppliedPageFilter] = []
        let search = navigation.search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !search.isEmpty {
            result.append(.init(id: "search", label: strings.catalog("catalog.pageFilter.search"), value: search) {
                navigation.search = ""
            })
        }
        if let id = navigation.accountID {
            let fallback = options?.accounts.first(where: { $0.account.id == id })?.account.name ?? strings.text(.unavailable)
            result.append(.init(id: "account", label: strings.ledger("account"),
                                value: options?.disambiguatedAccount(id, fallback: fallback) ?? fallback) {
                navigation.accountID = nil
            })
        }
        if navigation.includeClosed {
            result.append(.init(id: "closed", label: strings.investment("showClosed"),
                                value: strings.catalog("catalog.pageFilter.enabled")) { navigation.includeClosed = false })
        }
        return result
    }

    private func clearFilters() {
        navigation.search = ""
        navigation.accountID = nil
        navigation.includeClosed = false
    }

    private func filteredRows(_ holdings: [InvestmentRow]) -> [InvestmentRow] {
        let matcher = SearchMatcher(navigation.search, locale: strings.locale)
        let rows = holdings.filter { row in
            matcher.matches([row.name, row.shortName ?? "", row.symbol] + row.holdings.map(\.accountName))
        }
        if !tableSortOrder.isEmpty {
            return rows.sorted { first, second in
                for comparator in tableSortOrder {
                    let result = comparator.compare(first, second)
                    if result != .orderedSame { return result == .orderedAscending }
                }
                return InvestmentSort.name.precedes(first, second)
            }
        }
        return navigation.sort.ordered(rows)
    }

    private func summary(_ summary: InvestmentSummary) -> some View {
        SectionPanel(style: .prominent) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 18) {
                    summaryAmount(summary)
                    Spacer(minLength: 20)
                    summaryCoverage(summary)
                }
                VStack(alignment: .leading, spacing: 12) {
                    summaryAmount(summary)
                    summaryCoverage(summary)
                }
            }
        }
        .accessibilityIdentifier("investments-summary")
    }

    private func summaryAmount(_ summary: InvestmentSummary) -> some View {
        MetricCard(title: strings.investment("marketValue"), value: summary.valuation,
                   id: "investments-market-value", prominent: true, strings: strings)
    }

    private func summaryCoverage(_ summary: InvestmentSummary) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(strings.investment("summaryCounts", strings.count(summary.instrumentCount), strings.count(summary.positionCount)))
                .font(.caption).foregroundStyle(.secondary)
            if !summary.missingInputs.isEmpty {
                Text(strings.investment("missingCount", strings.count(summary.missingInputs.count)))
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("investments-missing")
            }
        }
    }

    private var tableSelection: Binding<String?> {
        Binding(get: { navigation.selectedID }, set: { if let id = $0 { showInstrument(id) } })
    }

    private func tableWidths(_ rows: [InvestmentRow]) -> [CGFloat] {
        let key = TableMeasurementKey(query: query, search: navigation.search, locale: strings.locale,
                                      decimalSeparator: strings.decimalSeparator, groupingSeparator: strings.groupingSeparator)
        if tableMeasurements.key == key { return tableMeasurements.widths }
        let columns: [[String]] = [
            [strings.investment("instrument")],
            [strings.investment("quantity")] + rows.map { MoneyText.quantity($0.amounts.quantity, strings: strings) },
            [strings.investment("cost")] + rows.map { $0.amounts.totalCost?.display(strings) ?? strings.text(.notAvailableMark) },
            [strings.investment("marketValue")] + rows.map { $0.amounts.currentValue?.display(strings) ?? strings.text(.notAvailableMark) },
            [strings.investment("gain")] + rows.map { $0.amounts.unrealizedGain?.display(strings, signed: true) ?? strings.text(.notAvailableMark) },
            [strings.investment("weight")] + rows.map { weight($0) }
        ]
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let widths = columns.enumerated().map { index, values in
            max(index == 0 ? 180 : 72, values.map { ($0 as NSString).size(withAttributes: [.font: font]).width + 24 }.max() ?? 0)
        }
        tableMeasurements.key = key
        tableMeasurements.widths = widths
        return widths
    }

    private func table(_ rows: [InvestmentRow], widths: [CGFloat]) -> some View {
        DataTableCard {
            holdingsTable(rows, widths: widths)
        }
    }

    private func holdingsTable(_ rows: [InvestmentRow], widths: [CGFloat]) -> some View {
        Table(rows, selection: tableSelection, sortOrder: $tableSortOrder) {
            TableColumn(strings.investment("instrument"), value: \.displayName) { row in instrumentCell(row) }
                .width(min: widths[0], ideal: widths[0])
            TableColumn(strings.investment("quantity"), value: \.sortQuantity) { row in numberCell(MoneyText.quantity(row.amounts.quantity, strings: strings)).help(row.amounts.quantity) }
                .width(min: widths[1], ideal: widths[1])
            TableColumn(strings.investment("cost"), value: \.sortCost) { row in moneyCell(row.amounts.totalCost) }
                .width(min: widths[2], ideal: widths[2])
            TableColumn(strings.investment("marketValue"), value: \.sortValue) { row in moneyCell(row.amounts.currentValue) }
                .width(min: widths[3], ideal: widths[3])
            TableColumn(strings.investment("gain"), value: \.sortGain) { row in signedMoneyCell(row.amounts.unrealizedGain, style: .compact) }
                .width(min: widths[4], ideal: widths[4])
            TableColumn(strings.investment("weight"), value: \.sortWeight) { row in numberCell(weight(row)) }
                .width(min: widths[5], ideal: widths[5])
        }
        .scrollContentBackground(.hidden)
        .scrollEdgeEffectStyle(.hard, for: .top)
        .accessibilityIdentifier("investments-table")
    }

    private func compactRows(_ rows: [InvestmentRow]) -> some View {
        DataTableCard {
            VerticalScrollView(trailingPadding: 6) {
                LazyVStack(spacing: 2) {
                    ForEach(rows) { row in compactRow(row) }
                }
                .padding([.top, .leading, .bottom], 6)
                .scrollTargetLayout()
            }
            .scrollEdgeEffectStyle(.hard, for: .top)
            .scrollPosition(id: $navigation.scrollID)
            .accessibilityIdentifier("investments-compact-list")
        }
    }

    private func compactRow(_ row: InvestmentRow) -> some View {
        Button { showInstrument(row.id) } label: {
            HStack(spacing: 8) {
                instrumentCell(row)
                Spacer(minLength: 10)
                VStack(alignment: .trailing, spacing: 4) {
                    FinancialValueText(row.amounts.currentValue, strings: strings,
                                       unavailable: strings.text(.unavailable))
                        .lineLimit(1).minimumScaleFactor(0.7)
                    HStack(spacing: 6) {
                        Text(MoneyText.quantity(row.amounts.quantity, strings: strings))
                            .help(row.amounts.quantity)
                            .foregroundStyle(.secondary)
                        if let gain = row.amounts.unrealizedGain {
                            ChangeText(value: gain, strings: strings, style: .compact, role: .caption)
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }
                    .font(.caption)
                }
                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .interactiveRow(cornerRadius: 6)
            .themedSelection(navigation.selectedID == row.id, cornerRadius: 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(navigation.selectedID == row.id ? .isSelected : [])
        .accessibilityIdentifier("investment-row-" + row.id)
        .id(row.id)
    }

    private func instrumentCell(_ row: InvestmentRow) -> some View {
        let name = row.displayName
        let caption = [row.symbol == name ? "" : row.symbol, row.quoteCurrency]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        return HStack(spacing: 8) {
            EntityIcon(artwork: DirectoryIcons.instrumentTypeArtwork(row.type), size: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.callout.weight(.medium)).lineLimit(1).help(row.name)
                if row.archived || row.managedProductId != nil {
                    Text(strings.investment(row.archived ? "archived" : "managed")).font(.caption2).foregroundStyle(.secondary)
                } else if !caption.isEmpty {
                    Text(caption)
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func numberCell(_ text: String) -> some View {
        Text(text).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing).help(text)
    }

    private func moneyCell(_ value: Money?) -> some View {
        FinancialValueText(value, strings: strings, role: .body)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityLabel(value?.display(strings) ?? strings.text(.unavailable))
    }

    private func signedMoneyCell(_ value: Money?, style: MoneyText.Style = .full) -> some View {
        FinancialValueText(value, strings: strings, style: style, signed: true, role: .body, colorBySign: true)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityLabel(value?.display(strings, signed: true) ?? strings.text(.unavailable))
    }

    private func weight(_ row: InvestmentRow) -> String {
        guard let basis = row.weightBps else { return strings.text(.notAvailableMark) }
        return MoneyText.basisPoints(basis, strings: strings)
    }

    @ViewBuilder
    private var instrumentDetail: some View {
        if let selection {
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    detailHeader(selection)
                    if let catalogMessage, catalogWriteFailed {
                        InlineErrorBanner(message: catalogMessage)
                    }
                    GlassSegmentedPicker(title: strings.investment("detail"), selection: $navigation.detailTab,
                                         options: InvestmentNavigation.DetailTab.allCases,
                                         accessibilityID: "investment-detail-tabs") {
                        strings.investment($0.rawValue)
                    }
                    switch navigation.detailTab {
                    case .holdings: positions(selection)
                    case .prices: prices(selection)
                    case .activity: related(selection.instrument.id)
                    }
                }
                .padding(MainPageLayout.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollEdgeEffectStyle(.hard, for: .top)
            .accessibilityIdentifier("investment-detail")
#if DEBUG
            .task(id: selection.instrument.id) { await QAWindowCapture.captureIfRequested(suffix: "investment-detail") }
#endif
        } else if detailFailed {
            ProductStateView(title: strings.investment("failed"), symbol: "exclamationmark.triangle",
                             detail: strings.investment("failed.detail")) {
                Button(strings.text(.retry)) { revision += 1 }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func detailHeader(_ detail: InvestmentDetail) -> some View {
        let instrument = detail.instrument
        let subtitle = [instrument.symbol, instrument.quoteCurrency].compactMap { $0 }.joined(separator: " · ")
        let artwork = DirectoryIcons.instrumentArtwork(instrument.iconKey, type: instrument.type,
                                                       id: instrument.id, usesTypeIcon: instrument.usesTypeIcon)
        return PageHeader(title: instrument.displayName, subtitle: subtitle.isEmpty ? nil : subtitle, artwork: artwork) {}
            .help(instrument.name)
            .accessibilityIdentifier("investment-detail-name")
    }

    @ViewBuilder
    private func positions(_ detail: InvestmentDetail) -> some View {
        let position = navigation.viewTab == .holdings
            ? page?.holdings.first(where: { $0.id == detail.instrument.id })
            : detail.position
        if navigation.viewTab == .holdings && holdings.failed(for: query) {
            InlineErrorBanner(message: strings.investment("failed"), retryTitle: strings.text(.retry)) {
                revision += 1
            }
        } else if navigation.viewTab == .holdings && page == nil {
            PanelLoadingState(title: strings.investment("loading"), minHeight: 88)
        } else if let row = position, !row.holdings.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    positionSummary(row).frame(minWidth: 300, maxWidth: MainPageLayout.factsWidth)
                    holdingCards(detail, row: row).frame(minWidth: 300)
                }
                VStack(alignment: .leading, spacing: 14) {
                    positionSummary(row)
                    holdingCards(detail, row: row)
                }
            }
        } else {
            PanelEmptyState(title: strings.investment("noPositions"), symbol: "chart.pie")
                .accessibilityIdentifier("investment-no-positions")
        }
    }

    private func positionSummary(_ row: InvestmentRow) -> some View {
        SectionPanel(style: .prominent) {
            VStack(alignment: .leading, spacing: 10) {
                Text(strings.investment("holdings")).font(.headline).accessibilityAddTraits(.isHeader)
                FinancialAmountText(
                    formatted: row.amounts.currentValue?.display(strings) ?? strings.text(.unavailable),
                    decimalSeparator: strings.decimalSeparator,
                    size: 26,
                    weight: .semibold
                )
                .exactAmountHelp(row.amounts.currentValue)
                Divider().opacity(0.6)
                DetailFactRow(label: strings.investment("quantity")) {
                    numberCell(MoneyText.quantity(row.amounts.quantity, strings: strings)).help(row.amounts.quantity)
                }
                DetailFactRow(label: strings.investment("cost")) { moneyCell(row.amounts.totalCost) }
                DetailFactRow(label: strings.investment("gain")) { signedMoneyCell(row.amounts.unrealizedGain) }
                if row.amounts.valueMissingReason != nil {
                    StatusBadge(label: strings.investment(row.priceEvidence == nil ? "noQuote" : "valueUnavailable"),
                                symbol: "exclamationmark.circle", tone: .warning)
                }
                if row.amounts.costMissingReason != nil {
                    StatusBadge(label: strings.investment("costUnavailable"), symbol: "info.circle", tone: .warning)
                }
                if let evidence = row.priceEvidence {
                    let timestamp = evidence.effectiveDate.map(strings.civilDate) ?? evidence.quotedAt.map(strings.accountDate)
                    if let timestamp {
                        ReferenceDateLabel(label: strings.text(.priceDate), value: timestamp,
                                           id: "investment-price-reference-date", strings: strings)
                    }
                }
            }
        }
    }

    private func holdingCards(_ detail: InvestmentDetail, row: InvestmentRow) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(row.holdings) { holding in
                SectionPanel {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(alignment: .center, spacing: 8) {
                            let accountRecord = options?.accounts.first { $0.id == holding.accountId }
                            if let accountRecord {
                                EntityIcon(artwork: DirectoryIcons.accountArtwork(accountRecord), size: 22)
                            }
                            Button {
                                openAccount(holding.accountId)
                            } label: {
                                HStack(spacing: 4) {
                                    Text(options?.disambiguatedAccount(holding.accountId, fallback: holding.accountName) ?? holding.accountName)
                                        .fontWeight(.medium)
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("investment-account-" + holding.accountId)
                            Spacer(minLength: 0)
                            let actions = positionActions(holding, row: row)
                            if !actions.isEmpty {
                                Menu {
                                    ForEach(actions) { action in
                                        Button(action.label(strings)) {
                                            entry = Entry(instrumentID: row.id, accountID: holding.accountId,
                                                          holdingID: holding.id, activity: action)
                                        }
                                    }
                                } label: {
                                    Label(strings.investment("positionActions"), systemImage: "ellipsis.circle")
                                        .labelStyle(.iconOnly)
                                }
                                .menuStyle(.borderlessButton)
                                .help(strings.investment("positionActions"))
                                .accessibilityIdentifier("investment-position-actions-" + holding.id)
                            }
                        }
                        DetailFactRow(label: strings.investment("quantity")) {
                            numberCell(MoneyText.quantity(holding.amounts.quantity, strings: strings)).help(holding.amounts.quantity)
                        }
                        DetailFactRow(label: strings.investment("cost")) { moneyCell(holding.amounts.totalCost) }
                        DetailFactRow(label: strings.investment("marketValue")) { moneyCell(holding.amounts.currentValue) }
                        DetailFactRow(label: strings.investment("gain")) { signedMoneyCell(holding.amounts.unrealizedGain) }
                    }
                }
            }
        }
    }

    private func positionActions(_ holding: HoldingMember, row: InvestmentRow) -> [InvestmentEntryOperation] {
        guard let options, let account = options.accounts.first(where: { $0.id == holding.accountId }) else { return [] }
        return InvestmentEntryEditor.accountActions(account.account, options: options, instrumentID: row.id, holdingID: holding.id)
    }

    private func prices(_ detail: InvestmentDetail) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let paths {
                InstrumentPerformancePanel(paths: paths, instrument: detail.instrument, revision: revision,
                                           period: $navigation.performancePeriod, strings: strings)
                    .id(detail.instrument.id)
            }
            SectionPanel {
                DisclosureGroup(strings.investment("performance.raw"), isExpanded: $rawPricesOpen) {
                    if rawPricesOpen, let paths {
                        rawPrices(paths, instrumentID: detail.instrument.id)
                    }
                }
                .disclosureIdentifier("investment-raw-prices")
            }
        }
    }

    private func rawPrices(_ paths: LedgerPaths, instrumentID: String) -> some View {
        let query = PriceQuery(id: instrumentID, range: navigation.range, revision: revision, retry: priceRetry)
        return Group {
            if let loadedPrices, loadedPrices.query == query {
                let detail = loadedPrices.detail
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        latestQuote(detail).frame(minWidth: 300, maxWidth: MainPageLayout.factsWidth)
                        quoteHistory(detail).frame(minWidth: 300)
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        latestQuote(detail)
                        quoteHistory(detail)
                    }
                }
            } else if failedPrices == query {
                InlineErrorBanner(message: strings.investment("failed"), retryTitle: strings.text(.retry)) {
                    priceRetry += 1
                }
            } else {
                PanelLoadingState(title: strings.investment("loading"), minHeight: 68)
            }
        }
        .padding(.top, 8)
        .task(id: query) {
            guard loadedPrices?.query != query else { return }
            failedPrices = nil
            do {
                let detail = try await InvestmentClient.detail(paths, instrumentID: query.id, range: query.range, section: .prices)
                try Task.checkCancellation()
                loadedPrices = (query, detail)
            } catch {
                if !Task.isCancelled { failedPrices = query }
            }
        }
    }

    private func latestQuote(_ detail: InvestmentDetail) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            if let quote = detail.latestQuote {
                DetailFactRow(label: strings.investment("latestQuote")) {
                    FinancialValueText(MoneyText.unitPrice(quote.unitPrice, currency: quote.currency, strings: strings),
                                       role: .row, help: quote.unitPrice)
                }
                DetailFactRow(label: strings.investment("quotedOn")) {
                    Text(quote.effectiveDate.map(strings.civilDate) ?? strings.accountDate(quote.quotedAt))
                }
                DetailFactRow(label: strings.investment("quoteSource")) {
                    Text(strings.investmentLabel("quote", quote.sourceKind))
                }
                if quote.delayed {
                    StatusBadge(label: strings.investment("delayed"), symbol: "clock", tone: .warning)
                }
            } else {
                PanelEmptyState(title: strings.investment("noQuote"), symbol: "chart.line.uptrend.xyaxis", minHeight: 68)
                    .accessibilityIdentifier("investment-no-quote")
            }
        }
    }

    private func quoteHistory(_ detail: InvestmentDetail) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            GlassSegmentedPicker(title: strings.investment("quoteRange"), selection: $navigation.range,
                                 options: ["30d", "1y", "all"], accessibilityID: "investment-range") {
                strings.investment("range." + $0)
            }
            if detail.quoteSeries.points.isEmpty {
                PanelEmptyState(title: strings.investment("noQuoteHistory"), symbol: "clock.arrow.circlepath", minHeight: 68)
            } else {
                let quotes = Array(detail.quoteSeries.points.reversed())
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(quotes.enumerated()), id: \.offset) { index, quote in
                        DetailFactRow(label: quote.effectiveDate.map(strings.civilDate) ?? strings.accountDate(quote.quotedAt)) {
                            let currency = quote.currency ?? detail.instrument.quoteCurrency
                            FinancialValueText(MoneyText.unitPrice(quote.value, currency: currency, strings: strings),
                                               role: .row, help: quote.value)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                        .alternatingDataRow(index, showsDivider: index < quotes.count - 1)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func related(_ instrumentID: String) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .firstTextBaseline) {
                    Text(strings.text(.ledgerActivity)).font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(strings.investment("openLedger")) { openLedger(instrumentID, nil) }
                        .buttonStyle(.link)
                        .controlSize(.small)
                        .accessibilityIdentifier("investment-open-ledger")
                }
                if activityFailed {
                    InlineErrorBanner(message: strings.investment("failed"), retryTitle: strings.text(.retry)) {
                        activityRevision += 1
                    }
                } else if let activity {
                    if activity.isEmpty {
                        PanelEmptyState(title: strings.investment("noActivity"), symbol: "list.bullet.rectangle", minHeight: 68)
                    }
                    VStack(spacing: 0) {
                        AlternatingRows(activity, interactive: true) { item in
                            Button { openLedger(instrumentID, item.id) } label: {
                                let presentation = LedgerActivityPresentation(activity: item, names: LedgerActivityNames(options), strings: strings)
                                HStack(spacing: 8) {
                                    LedgerActivityIcon(artwork: presentation.artwork)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(presentation.title).font(.callout.weight(.semibold))
                                        Text(strings.civilDate(item.effectiveLocalDate))
                                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 8)
                                    relatedValues(presentation)
                                    Image(systemName: "chevron.forward")
                                        .font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
                                }
                                .padding(.vertical, 3)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("investment-activity-" + item.id)
                        }
                    }
                } else {
                    PanelLoadingState(title: strings.investment("loading"), minHeight: 68)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func relatedValues(_ presentation: LedgerActivityPresentation) -> some View {
        let values = presentation.listValues
        let item = presentation.activity
        let quantity = item.tradeDetail?.quantity ?? item.effects.first(where: { $0.quantity != nil })?.quantity
        VStack(alignment: .trailing, spacing: 3) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                FinancialValueText(value.value, role: .row, tone: value.tone, help: value.help)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            if let quantity, !presentation.monetaryListValues.isEmpty {
                Text(strings.text(.labeledValue, strings.investment("quantity"),
                                  MoneyText.quantity(quantity, strings: strings)))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .help(quantity)
            }
        }
    }

    private func showInstrument(_ id: String) {
        guard navigation.selectedID != id else { return }
        activity = nil
        selectInstrument(id)
    }

    private func load(_ paths: LedgerPaths, query: InvestmentHoldingsQuery) async {
        guard !Task.isCancelled, query == self.query else { return }
        let request = holdings.begin(query)
        do {
            let page = try await InvestmentClient.list(paths, accountID: query.accountID, includeClosed: query.includeClosed)
            try Task.checkCancellation()
            let options = options == nil || query.revision > 0 ? try await LedgerClient.options(paths) : options
            guard !Task.isCancelled, query == self.query else { return }
            self.options = options
            tableMeasurements.key = nil
            holdings.finish(request, value: page)
        } catch {
            guard !Task.isCancelled, query == self.query else { return }
            holdings.finish(request, value: nil)
        }
    }

    private func loadDetail(_ paths: LedgerPaths, query: DetailQuery) async {
        guard let id = query.id else { return }
        detailFailed = false
        do {
            let detail = try await InvestmentClient.detail(paths, instrumentID: id, section: query.section)
            guard !Task.isCancelled, detailQuery == query else { return }
            chosen = (query, detail)
        } catch {
            guard !Task.isCancelled, detailQuery == query else { return }
            chosen = nil
            detailFailed = true
        }
    }

    private func loadActivity(_ paths: LedgerPaths, instrumentID: String) async {
        activityFailed = false
        do {
            let page = try await LedgerClient.page(paths, filter: LedgerFilter(instrumentId: instrumentID, limit: 12))
            guard !Task.isCancelled, instrumentID == navigation.selectedID else { return }
            activity = page.activities
        } catch {
            if !Task.isCancelled { activityFailed = true }
        }
    }
}
