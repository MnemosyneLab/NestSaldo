import SwiftUI

@MainActor
final class OverviewNavigation: ObservableObject {
    func captureVisit() -> NavigationVisit {
        return NavigationVisit(.page(.overview), owner: self, snapshot: VisitSnapshot(self,
            \.trendSelection, \.selectedDay, \.trendTable,
            \.allocationTable, \.allocationNode, \.composition, \.breakdown, \.scrollOffset))
    }

    enum State {
        case unconfigured, loading, empty, loaded(Overview), failed(LedgerFailure)
    }

    enum TrendStatus {
        case loading, failed, ready(OverviewTrendResult)

        var result: OverviewTrendResult? {
            guard case let .ready(result) = self else { return nil }
            return result
        }
    }

    private struct TrendRequest: Equatable {
        let paths: LedgerPaths
        let selection: OverviewTrendSelection
        let id = UUID()
    }

    @Published private(set) var state: State = .loading
    @Published private(set) var refreshing = false
    @Published private(set) var refreshFailed = false
    @Published private(set) var operating: OverviewOperatingSummary?
    @Published private(set) var operatingFailed = false
    @Published var trendSelection = OverviewTrendSelection.initial {
        didSet {
            guard oldValue != trendSelection else { return }
            selectedDay = nil
            loadTrend(loadedPaths)
        }
    }
    @Published var selectedDay: String?
    @Published var trendTable = false
    @Published var allocationTable = false
    @Published var allocationNode: String?
    @Published var composition = OverviewCompositionSide.assets
    @Published var breakdown = OverviewBreakdownDimension.institution
    var scrollOffset: CGFloat = 0

    @Published private var trendState: (request: TrendRequest, status: TrendStatus)?
    private let readOverview: (LedgerPaths) async throws -> Overview
    private let readTrend: (LedgerPaths, Overview, ClosedRange<String>?, String) async throws -> NetWorthTrend
    private var loadedPaths: LedgerPaths?
    private var overviewRequest: UUID?
    private var read: Task<Void, Never>?
    private(set) var trendRead: Task<Void, Never>?
    private var operatingRead: Task<Void, Never>?

    init(readOverview: @escaping (LedgerPaths) async throws -> Overview = BridgeClient.loadOverview,
         readTrend: @escaping (LedgerPaths, Overview, ClosedRange<String>?, String) async throws -> NetWorthTrend = BridgeClient.loadOverviewTrend) {
        self.readOverview = readOverview
        self.readTrend = readTrend
    }

    @discardableResult
    func load(_ paths: LedgerPaths?) -> Task<Void, Never>? {
        read?.cancel()
        overviewRequest = nil
        invalidateTrend()
        guard let paths else {
            loadedPaths = nil
            refreshing = false
            state = .unconfigured
            return nil
        }
        if let loadedPaths, loadedPaths != paths {
            trendSelection = .initial
            selectedDay = nil
            allocationNode = nil
            scrollOffset = 0
            operating = nil
            operatingFailed = false
            state = .loading
        }
        loadedPaths = paths
        if case .loaded = state {
            refreshing = true
        } else {
            refreshing = false
            state = .loading
        }
        refreshFailed = false
        let request = UUID()
        overviewRequest = request
        read = Task {
            do {
                let overview = try await readOverview(paths)
                guard !Task.isCancelled, overviewRequest == request else { return }
                state = overview.accountCount == 0 ? .empty : .loaded(overview)
            } catch {
                guard !Task.isCancelled, overviewRequest == request else { return }
                if case .loaded = state {
                    refreshFailed = true
                } else {
                    state = .failed(error as? LedgerFailure ?? .invalidResponse)
                }
            }
            refreshing = false
            loadTrend(paths)
        }
        return read
    }

    func loadTrend(_ paths: LedgerPaths?) {
        guard paths == loadedPaths else { return }
        invalidateTrend()
        guard let paths, overviewRequest != nil, !refreshing, case .loaded(let overview) = state else { return }
        let request = TrendRequest(paths: paths, selection: trendSelection)
        trendState = (request, .loading)
        trendRead = Task {
            let status: TrendStatus
            do {
                let trend = try await readTrend(paths, overview, request.selection.range, request.selection.shortcut ?? "1m")
                status = .ready(OverviewTrendResult(id: request.id, trend: trend))
            } catch {
                status = .failed
            }
            guard !Task.isCancelled, trendState?.request == request, loadedPaths == paths,
                  trendSelection == request.selection else { return }
            trendState = (request, status)
        }
    }

    func trendStatus(for paths: LedgerPaths?) -> TrendStatus {
        guard let paths, let trendState, trendState.request.paths == paths,
              trendState.request.selection == trendSelection else { return .loading }
        return trendState.status
    }

    func isCurrentTrend(_ result: OverviewTrendResult, for paths: LedgerPaths?) -> Bool {
        trendStatus(for: paths).result?.id == result.id
    }

    private func invalidateTrend() {
        trendRead?.cancel()
        trendRead = nil
        trendState = nil
    }

    func loadOperating(_ paths: LedgerPaths) {
        operatingRead?.cancel()
        operatingFailed = false
        operatingRead = Task {
            do {
                let value = try await BridgeClient.loadOverviewOperatingSummary(paths: paths)
                guard !Task.isCancelled else { return }
                operating = value
            } catch {
                guard !Task.isCancelled else { return }
                operating = nil
                operatingFailed = true
            }
        }
    }

    func cancel() {
        read?.cancel()
        overviewRequest = nil
        invalidateTrend()
        operatingRead?.cancel()
        refreshing = false
    }
}

struct OverviewTrendResult {
    let id: UUID
    let trend: NetWorthTrend

    var range: WealthHistoryRange? {
        guard let from = trend.startDate, let to = trend.endDate else { return nil }
        return WealthHistoryRange(from: from, to: to)
    }

    func historyDay(selection: String?) -> String? {
        if let point = trend.points.first(where: { $0.localDate == selection }) {
            return point.current == true ? "current" : point.localDate
        }
        guard let end = trend.endDate else { return nil }
        return end == trend.currentDate ? "current" : end
    }

    func dayGap(selection: String?) -> WealthHistoryRange? {
        guard let point = trend.points.first(where: { $0.localDate == selection }),
              point.current != true, point.verifiedAmount == nil else { return nil }
        return .init(from: point.localDate, to: point.localDate)
    }

    var periodGaps: WealthHistoryRange? {
        guard let missing = trend.historicalCoverage?.missingDays, missing > 0,
              let first = trend.points.first(where: { $0.current != true }),
              let last = trend.points.last(where: { $0.current != true }) else { return nil }
        return .init(from: first.localDate, to: last.localDate)
    }

    func rows(_ strings: AppLocalization) -> [FinancialChartRow] {
        trend.chartPoints.map {
            FinancialChartRow(id: $0.id, label: strings.civilDate($0.id), amount: $0.row.amount, state: $0.row.state)
        }
    }
}

enum OverviewTrendSelection: Equatable {
    case preset(String)
    case dates(ClosedRange<String>, shortcut: String?)

    static let initial = Self.preset("1m")

    var range: ClosedRange<String>? {
        guard case .dates(let range, _) = self else { return nil }
        return range
    }

    var shortcut: String? {
        switch self {
        case let .preset(key): key
        case let .dates(_, shortcut): shortcut
        }
    }
}

enum OverviewBreakdownDimension: String, CaseIterable {
    case institution, accountType, member, group

    func items(_ overview: Overview) -> [OverviewBreakdown] {
        switch self {
        case .institution: overview.byInstitution
        case .accountType: overview.byAccountType
        case .member: overview.byMember
        case .group: overview.byGroup
        }
    }

    func filter(_ key: String) -> LedgerAccountFilter? {
        guard !key.isEmpty, key != "unassigned" else { return nil }
        switch self {
        case .institution: return LedgerAccountFilter(institutionId: key)
        case .accountType: return LedgerAccountFilter(accountType: key)
        case .member: return LedgerAccountFilter(memberId: key)
        case .group: return LedgerAccountFilter(groupId: key)
        }
    }

    @MainActor
    func artwork(for item: OverviewBreakdown) -> EntityIcon.Artwork {
        let key = item.iconKey ?? ""
        switch self {
        case .institution:
            return DirectoryIcons.institutionArtwork(key, id: item.key, automaticType: item.institutionIconType)
        case .accountType: return DirectoryIcons.accountArtwork(key, type: item.key, usesTypeIcon: true)
        case .member: return DirectoryIcons.artwork(key, kind: .directory(.member, id: item.key))
        case .group: return DirectoryIcons.artwork(key, kind: .directory(.group, id: item.key))
        }
    }
}

private struct OverviewDashboardScroll<Content: View>: View {
    @Binding private var offset: CGFloat
    @State private var position: ScrollPosition
    let content: Content

    init(offset: Binding<CGFloat>, @ViewBuilder content: () -> Content) {
        _offset = offset
        _position = State(initialValue: ScrollPosition(y: offset.wrappedValue))
        self.content = content()
    }

    var body: some View {
        ScrollView { content }
            .scrollPosition($position)
            .onPixelScroll($position) { observation in
                if case .user(let value) = observation { offset = value }
            }
            .scrollEdgeEffectStyle(.hard, for: .top)
            .accessibilityIdentifier("overview-scroll")
    }
}

struct OverviewScreen: View {
    @Environment(\.themePalette) private var palette
    @State private var dashboardWidth: CGFloat = MainPageLayout.maximumWidth
    let paths: LedgerPaths?
    let strings: AppLocalization
    @ObservedObject var navigation: OverviewNavigation
    let openAccount: (String) -> Void
    let openAccounts: (LedgerAccountFilter) -> Void
    let openInvestments: (String) -> Void
    let openWealthHistory: (String?, WealthHistoryRange?) -> Void
    let openMaintenance: (MarketTarget?, WealthHistoryRange?) -> Void
    let openLedger: (String?, String?, String?) -> Void
    @ObservedObject var checks: ChecksNavigation
    let openChecks: (ChecksRoute) -> Void


    var body: some View {
        Group {
            switch navigation.state {
            case .unconfigured:
                ProductStateView(title: strings.text(.ledgerUnconfigured), symbol: "folder",
                                 detail: strings.text(.ledgerUnconfiguredDetail), titleID: "overview-unconfigured") {}
            case .loading:
                ProgressView(strings.text(.ledgerLoading)).accessibilityIdentifier("overview-loading")
            case .empty:
                ProductStateView(title: strings.text(.ledgerEmpty), symbol: "tray",
                                 detail: strings.text(.ledgerEmptyDetail), titleID: "overview-empty") {
                    Button(strings.text(.accounts)) { openAccounts(LedgerAccountFilter()) }
                        .accessibilityIdentifier("overview-open-accounts")
                }
#if DEBUG
                .task { await QAWindowCapture.captureIfRequested(suffix: "overview-empty") }
#endif
            case .failed(let failure):
                ProductStateView(title: strings.text(failure.title), symbol: "exclamationmark.triangle",
                                 detail: strings.text(failure.detail), titleID: "overview-error-title") {
                    Button(strings.text(.retry)) { navigation.load(paths) }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("overview-retry")
                }
            case .loaded(let page):
                dashboard(page)
#if DEBUG
                    .task { await QAWindowCapture.captureIfRequested() }
#endif
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: paths) { navigation.load(paths) }
        .onLedgerInvalidation(paths, scope: [.reports, .checks]) { refresh() }
        .onDisappear { navigation.cancel() }
        .mainPage(strings: strings) {
            PageRefreshButton(title: copy("refresh"), id: "overview-refresh") { refresh() }
                .disabled(navigation.refreshing || paths == nil)
        }
    }

    private func refresh() {
        navigation.load(paths)
        if let paths, case .loaded = navigation.state { navigation.loadOperating(paths) }
    }

    private func copy(_ key: String, _ arguments: String...) -> String {
        let template = strings.catalog("catalog.overview." + key)
        return arguments.isEmpty ? template : String(format: template, locale: strings.locale, arguments: arguments)
    }

    private func dashboard(_ overview: Overview) -> some View {
        let status = navigation.trendStatus(for: paths)
        let hasLowerRight = navigation.operating != nil || navigation.operatingFailed || !(overview.recentActivities ?? []).isEmpty
        return OverviewDashboardScroll(offset: $navigation.scrollOffset) {
            // Keep the seven dashboard sections measured as a disclosure changes height.
            VStack(alignment: .leading, spacing: 16) {
                summary(overview, trend: status.result?.trend)
                trend(overview, status: status)
                composition(overview)
                allocation(overview)
                if dashboardWidth >= 920 && hasLowerRight {
                    HStack(alignment: .top, spacing: 16) {
                        breakdown(overview)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        VStack(alignment: .leading, spacing: 16) {
                            operatingSummary
                            recent(overview)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                } else {
                    breakdown(overview)
                    operatingSummary
                    recent(overview)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(MainPageLayout.inset)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { dashboardWidth = $0 }
        }
        .task { if let paths { navigation.loadOperating(paths) } }
    }

    private func summary(_ overview: Overview, trend: NetWorthTrend?) -> some View {
        let valuation = overview.displayValuation
        return SectionPanel(style: .prominent) {
            VStack(alignment: .leading, spacing: 14) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .financialAmountCenter, spacing: 28) {
                        metric(.netWorth, valuation.netWorth, id: "net-worth", prominent: true)
                            .fixedSize(horizontal: true, vertical: false)
                        periodChange(trend)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        metric(.netWorth, valuation.netWorth, id: "net-worth", prominent: true)
                        periodChange(trend)
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        SectionPanel(style: .inset) {
                            metric(.assets, valuation.assets, id: "assets")
                                .frame(maxHeight: .infinity, alignment: .topLeading)
                        }
                        .frame(minWidth: 110)
                        SectionPanel(style: .inset) {
                            metric(.liabilities, valuation.liabilities, id: "liabilities")
                                .frame(maxHeight: .infinity, alignment: .topLeading)
                        }
                        .frame(minWidth: 110)
                        SectionPanel(style: .inset) {
                            completeness(overview)
                                .frame(maxHeight: .infinity, alignment: .topLeading)
                        }
                        .frame(minWidth: 140)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 10) {
                            SectionPanel(style: .inset) {
                                metric(.assets, valuation.assets, id: "assets")
                                    .frame(maxHeight: .infinity, alignment: .topLeading)
                            }
                            SectionPanel(style: .inset) {
                                metric(.liabilities, valuation.liabilities, id: "liabilities")
                                    .frame(maxHeight: .infinity, alignment: .topLeading)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        SectionPanel(style: .inset) {
                            completeness(overview)
                        }
                    }
                }
                if let date = overview.oldestCarriedMarketDate {
                    Label(copy("carriedFrom", strings.civilDate(date)), systemImage: "clock.arrow.circlepath")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Divider().opacity(0.6)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 14) { dates(overview) }
                    VStack(alignment: .leading, spacing: 6) { dates(overview) }
                }
                if navigation.refreshing {
                    Label(copy("updating"), systemImage: "arrow.trianglehead.clockwise")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("overview-updating-valuation")
                } else if navigation.refreshFailed {
                    HStack {
                        Text(copy("priorResult")).font(.caption).foregroundStyle(.secondary)
                        Button(strings.text(.retry)) { navigation.load(paths) }
                    }
                }
                if !overview.missingInputs.isEmpty {
                    Divider().opacity(0.6)
                    attention(overview)
                }
            }
        }
    }

    private func metric(_ title: AppText, _ value: Valuation, id: String, prominent: Bool = false) -> some View {
        MetricCard(title: strings.text(title), value: value, id: id, prominent: prominent, strings: strings,
                   tone: title == .liabilities && value.amount != nil ? .loss : nil,
                   showsProvisionalQualifier: false)
    }

    private func completeness(_ overview: Overview) -> some View {
        ValuationQualityView(quality: overview.displayValuation.netWorth.quality, complete: overview.complete, strings: strings) {
            openMaintenance(nil, nil)
        }
    }

    private func periodChange(_ trend: NetWorthTrend?) -> some View {
        let value = trend?.change ?? trend?.estimatedChange
        return VStack(alignment: .leading, spacing: 4) {
            Text(copy(trend?.change == nil && value != nil ? "estimatedChange" : "periodChange"))
                .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            FinancialAmountText(
                formatted: value?.display(strings) ?? strings.text(.notAvailableMark),
                decimalSeparator: strings.decimalSeparator,
                size: 22,
                weight: .semibold,
                tone: MoneyText.changeTone(value)
            )
            .alignmentGuide(.financialAmountCenter) { $0[VerticalAlignment.center] }
            .accessibilityIdentifier("overview-period-change")
            if let trend, let from = trend.startDate, let to = trend.endDate {
                Text(dateLabel(from, to)).font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("overview-period-dates")
                if value == nil {
                    Text(copy(trend.summaryReason == "missing_boundary" ? "missingBoundary" : "insufficientHistory"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func dates(_ overview: Overview) -> some View {
        let day = overview.valuationReadDate.map(strings.civilDate) ?? strings.text(.notAvailableMark)
        let tooltip = overview.valuationReadAt.flatMap { stamp in
            overview.valuationTimezone.map { copy("valuationReadAt", strings.historyTime(stamp, timezone: $0)) }
        }
        ReferenceDateLabel(label: copy("todayEstimate"), value: day, id: "valuation-date", strings: strings)
            .help(tooltip ?? day)
        ReferenceDateLabel(label: strings.text(.priceDate), value: overview.priceReferenceDates?.label(strings) ?? strings.text(.notAvailableMark),
                           id: "price-date", strings: strings)
        ReferenceDateLabel(label: strings.text(.fxDate), value: overview.fxReferenceDates?.label(strings) ?? strings.text(.notAvailableMark),
                           id: "fx-date", strings: strings)
    }

    private func attention(_ overview: Overview) -> some View {
        let day = overview.valuationReadDate.map { WealthHistoryRange(from: $0, to: $0) }
        return VStack(alignment: .leading, spacing: 7) {
            Label(copy("attention"), systemImage: "exclamationmark.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.textTone(.warning))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("missing-inputs")
            ForEach(Array(overview.missingInputs.prefix(3).enumerated()), id: \.offset) { index, input in
                let target = marketTarget(input)
                Button {
                    if input.kind == "account_value", let id = input.accountId, !id.isEmpty {
                        openAccount(id)
                    } else {
                        openMaintenance(target, day)
                    }
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(input.description(strings))
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.forward").font(.caption2)
                    }
                    .font(.callout)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("overview-attention-\(index)")
            }
            Button(copy("allGaps")) { openMaintenance(nil, nil) }
                .font(.caption)
                .accessibilityIdentifier("overview-all-gaps")
        }
    }

    private func marketTarget(_ input: MissingInput) -> MarketTarget? {
        switch input.kind {
        case "instrument_price":
            return input.instrumentId.map { .instrument($0) }
        case "fx_rate":
            guard let base = input.baseCurrency, let quote = input.quoteCurrency else { return nil }
            return .fx(base, quote)
        default:
            return nil
        }
    }

    private func trend(_ overview: Overview, status: OverviewNavigation.TrendStatus) -> some View {
        let result = status.result
        let trend = result?.trend
        let points = trend?.chartPoints ?? []
        let pointRecords = Dictionary(uniqueKeysWithValues: (trend?.points ?? []).map { ($0.localDate, $0) })
        let rows = result?.rows(strings) ?? []
        return ChartPanel(title: strings.text(.trend), subtitle: coverageLabel(trend), rows: rows, strings: strings,
                          suppliedSelection: $navigation.selectedDay, suppliedDisclosure: $navigation.trendTable,
                          itemHeading: strings.text(.chartDate), amountHeading: strings.text(.netWorth),
                          dataColumns: trendColumns(rows, pointRecords),
                          headerControls: AnyView(
                              ViewThatFits(in: .horizontal) {
                                  HStack(spacing: 8) {
                                      trendShortcuts(overview)
                                      rangePicker(overview)
                                  }
                                  VStack(alignment: .trailing, spacing: 8) {
                                      rangePicker(overview)
                                      trendShortcuts(overview)
                                  }
                              }
                          ),
                          canCopyData: { result.map { navigation.isCurrentTrend($0, for: paths) } ?? false }) { selection in
            switch status {
            case .loading:
                ProgressView(strings.text(.ledgerLoading))
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .accessibilityIdentifier("overview-trend-loading")
            case .failed:
                HStack {
                    Text(copy("trendError")).font(.callout)
                    Button(strings.text(.retry)) { navigation.loadTrend(paths) }
                        .accessibilityIdentifier("overview-trend-retry")
                }
                .accessibilityIdentifier("overview-trend-error")
            case .ready(let result):
                if let dates = result.trend.dateDomain {
                    if points.contains(where: { $0.row.coordinate != nil }) {
                        DailyTrendChart(points: points, dates: dates, valueTitle: strings.text(.netWorth),
                                        accessibilityTitle: strings.text(.trendCurrency, overview.currency),
                                        strings: strings, selection: selection,
                                        connections: DailyChartConnection.make(daily: points, shown: points))
                    } else {
                        Label(strings.text(.trendEmpty), systemImage: "chart.xyaxis.line")
                            .foregroundStyle(.secondary).padding(.vertical, 22)
                            .accessibilityIdentifier("trend-unavailable")
                    }
                    let hasGaps = points.contains { $0.row.coordinate == nil } || zip(points, points.dropFirst()).contains {
                        ChartCivilDay.calendar.date(byAdding: .day, value: 1, to: $0.date) != $1.date
                    }
                    let captions = VStack(alignment: .leading, spacing: 4) {
                        Text(hasGaps ? copy("trendUnavailableGaps") : copy("valuesInCurrency", overview.currency))
                            .font(.caption).foregroundStyle(.secondary)
                            .accessibilityIdentifier("trend-caption")
                        if points.contains(where: { $0.row.state == .provisional && $0.row.coordinate != nil }) {
                            Label(copy("trendProvisionalLinks"), systemImage: "diamond.fill")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 12) {
                            captions
                            Spacer(minLength: 8)
                            trendActions(result, selection: selection)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            captions
                            trendActions(result, selection: selection)
                        }
                    }
                } else {
                    trendActions(result, selection: selection)
                }
            }
        }
    }

    private func trendActions(_ result: OverviewTrendResult, selection: Binding<String?>) -> some View {
        HStack {
            Button {
                guard navigation.isCurrentTrend(result, for: paths) else { return }
                openWealthHistory(result.historyDay(selection: selection.wrappedValue), result.range)
            } label: {
                Label(strings.text(.wealthHistory), systemImage: "calendar")
            }
            .accessibilityIdentifier("overview-open-wealth-history")
            if result.dayGap(selection: selection.wrappedValue) != nil {
                Button(copy("dayGap")) {
                    guard navigation.isCurrentTrend(result, for: paths),
                          let day = result.dayGap(selection: selection.wrappedValue) else { return }
                    openMaintenance(nil, day)
                }
                .accessibilityIdentifier("overview-day-gap")
            }
            if let range = result.periodGaps {
                Button(copy("periodGaps")) {
                    guard navigation.isCurrentTrend(result, for: paths) else { return }
                    openMaintenance(nil, range)
                }
                .accessibilityIdentifier("overview-period-gaps")
            }
        }
    }

    @ViewBuilder
    private func trendShortcuts(_ overview: Overview) -> some View {
        let featured = Set(["1w", "1m", "3m", "6m", "1y"])
        let presets = (overview.trendPresets ?? []).map(\.key).filter { featured.contains($0) }
        if !presets.isEmpty {
            let selectedPreset = Binding {
                guard case let .preset(key) = navigation.trendSelection else { return "" }
                return key
            } set: { key in
                if presets.contains(key) { navigation.trendSelection = .preset(key) }
            }
            let key = selectedPreset.wrappedValue
            let unselectedLabel = key.isEmpty ? strings.catalog("catalog.maintenance.market.custom") : copy("preset." + key)
            GlassSegmentedPicker(title: strings.catalog("catalog.inputQuickRanges"), selection: selectedPreset,
                                 options: presets, accessibilityID: "overview-preset",
                                 unselectedLabel: unselectedLabel) {
                copy("preset." + $0)
            }
        }
    }

    @ViewBuilder
    private func rangePicker(_ overview: Overview) -> some View {
        if let zone = overview.valuationTimezone.flatMap(TimeZone.init(identifier:)),
           let current = overview.valuationReadDate, let origin = overview.historyOriginDate {
            let dates = LedgerCalendar(timeZone: zone)
            if let min = dates.day(origin), let max = dates.day(current), min <= max {
                let presets = shortcuts(overview, dates: dates)
                let selection = Binding<LedgerDayRange?> {
                    switch navigation.trendSelection {
                    case let .preset(key):
                        if let preset = presets.first(where: { $0.id == key }) { return preset.range }
                        guard let range = navigation.trendStatus(for: paths).result?.range,
                              let from = dates.day(range.from), let to = dates.day(range.to) else { return nil }
                        return dates.range(start: from, end: to)
                    case let .dates(range, _):
                        guard let from = dates.day(range.lowerBound), let to = dates.day(range.upperBound) else { return nil }
                        return dates.range(start: from, end: to)
                    }
                } set: { range in
                    if let range {
                        navigation.trendSelection = .dates(dates.label(range.start)...dates.label(range.end), shortcut: nil)
                    } else {
                        navigation.trendSelection = .initial
                    }
                }
                let selectedShortcut = Binding {
                    navigation.trendSelection.shortcut
                } set: { key in
                    guard case let .dates(range, _) = navigation.trendSelection else { return }
                    if let key, let preset = presets.first(where: { $0.id == key }),
                       range.lowerBound == dates.label(preset.range.start), range.upperBound == dates.label(preset.range.end) {
                        navigation.trendSelection = .preset(key)
                    } else {
                        navigation.trendSelection = .dates(range, shortcut: key)
                    }
                }
                LedgerDateRangePicker(title: copy("trendRange"), selection: selection, dates: dates,
                                      referenceDay: max, strings: strings, accessibilityID: "overview-range",
                                      allowedDays: min...max, shortcuts: presets,
                                      selectedShortcut: selectedShortcut, glass: true)
            }
        }
    }

    private func shortcuts(_ overview: Overview, dates: LedgerCalendar) -> [LedgerDateRangePicker.Shortcut] {
        (overview.trendPresets ?? []).compactMap { preset in
            guard let start = dates.day(preset.from), let end = dates.day(preset.to),
                  let range = dates.range(start: start, end: end) else { return nil }
            let width: LedgerPeriodWidth? = switch preset.key {
            case "1d": .days(1)
            case "1w": .days(7)
            case "1m": .months(1)
            case "3m": .months(3)
            case "6m": .months(6)
            case "1y": .months(12)
            case "all": .entireHistory
            default: nil
            }
            return .init(id: preset.key, title: copy("preset." + preset.key), range: range, width: width)
        }
    }

    private func trendColumns(_ rows: [FinancialChartRow], _ points: [String: NetWorthTrend.Point])
        -> [ChartDataColumn] {
        [
            .init(title: strings.text(.assets), values: Dictionary(uniqueKeysWithValues: rows.compactMap { row in
                points[row.id].map { (row.id, trendAmountText($0.displayValuation.assets)) }
            })),
            .init(title: strings.text(.liabilities), values: Dictionary(uniqueKeysWithValues: rows.compactMap { row in
                points[row.id].map { (row.id, trendAmountText($0.displayValuation.liabilities)) }
            })),
        ]
    }

    private func trendAmountText(_ valuation: Valuation) -> String {
        valuation.amount?.display(strings) ?? strings.text(.notAvailableMark)
    }

    private func coverageLabel(_ trend: NetWorthTrend?) -> String? {
        guard let coverage = trend?.historicalCoverage else { return nil }
        return coverage.totalDays == 0 ? copy("noClosedDays") :
            copy("closedCoverage", strings.count(coverage.valuedDays), strings.count(coverage.totalDays))
    }

    private func dateLabel(_ from: String, _ to: String) -> String {
        return from == to ? strings.civilDate(from) : strings.text(.dateRange, strings.civilDate(from), strings.civilDate(to))
    }

    private func composition(_ overview: Overview) -> some View {
        OverviewComposition(overview: overview, strings: strings, side: $navigation.composition)
    }

    private func allocation(_ overview: Overview) -> some View {
        OverviewAllocation(overview: overview, strings: strings, tableExpanded: $navigation.allocationTable,
                           selected: $navigation.allocationNode,
                           openAccount: openAccount, openInvestments: openInvestments)
    }

    private func breakdown(_ overview: Overview) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 11) {
                ChartHeader(title: copy("breakdowns"), subtitle: copy("assetsByHint")) {
                    GlassSegmentedPicker(title: copy("breakdowns"), selection: $navigation.breakdown,
                                         options: OverviewBreakdownDimension.allCases,
                                         accessibilityID: "overview-breakdown-dimension") {
                        copy("by." + $0.rawValue)
                    }
                }
                let dimension = navigation.breakdown
                let items = dimension.items(overview)
                let seriesIndices = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.id, $0.offset) })
                let values = items.compactMap { breakdownCoordinate($0) }
                let lower = min(0, values.min() ?? 0)
                let upper = lower < 0 ? max(0, values.max() ?? 0) : values.reduce(0, +)
                if items.isEmpty {
                    Text(strings.text(.compositionEmpty)).foregroundStyle(.secondary)
                }
                VStack(spacing: 2) {
                    AlternatingRows(items) { item in
                        let label = breakdownLabel(item, dimension: dimension)
                        let artwork = dimension.artwork(for: item)
                        let color = palette.donutSeries(seriesIndices[item.id, default: 0])
                        let coordinate = breakdownCoordinate(item)
                        let bar = lower < upper ? coordinate.map { (zero: -lower / (upper - lower),
                                                                     end: ($0 - lower) / (upper - lower)) } : nil
                        let filter = dimension.filter(item.key)
                        let row = breakdownRow(label, item, overview.currency, artwork: artwork, color: color,
                                               bar: bar, hasLink: filter != nil)
                        if let filter {
                            Button { openAccounts(filter) } label: {
                                row.interactiveRow(cornerRadius: 8)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("overview-breakdown-\(item.id)")
                        } else {
                            row
                        }
                    }
                }
            }
        }
    }

    private func breakdownLabel(_ item: OverviewBreakdown, dimension: OverviewBreakdownDimension) -> String {
        if dimension == .accountType {
            let label = strings.account("type." + item.key)
            return label == "catalog.account.type." + item.key ? strings.text(.assetOther) : label
        }
        if item.key.isEmpty || item.key == "unassigned" {
            return dimension == .institution ? strings.text(.unassignedInstitution) : copy("unassignedGroup")
        }
        return item.label
    }

    private func breakdownCoordinate(_ item: OverviewBreakdown) -> Double? {
        guard item.hasKnownValue != false, let value = Double(item.amount), value.isFinite else { return nil }
        return value
    }

    private func breakdownRow(_ label: String, _ item: OverviewBreakdown, _ currency: String,
                              artwork: EntityIcon.Artwork, color: Color,
                              bar: (zero: Double, end: Double)?, hasLink: Bool) -> some View {
        let hasValue = item.hasKnownValue != false
        let unavailable = strings.text(.notAvailableMark)
        let amount = hasValue ? MoneyText.format(item.amount, currency: currency, strings: strings) : unavailable
        let share = MoneyText.basisPoints(item.shareBps, strings: strings)
        let qualifier: AppText? = !hasValue ? .unavailable : (item.missingCount ?? 0) > 0 ? .knownAmount : nil
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                EntityIcon(artwork: artwork, size: 24)
                Text(label).lineLimit(1).help(label)
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(amount).monospacedDigit().fixedSize()
                    if let qualifier { Text(strings.text(qualifier)).font(.caption).foregroundStyle(.secondary) }
                }
                Text(hasValue ? share : unavailable)
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .frame(minWidth: 48, alignment: .trailing)
                if hasLink { Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.secondary) }
            }
            if let bar {
                GeometryReader { geometry in
                    let width = geometry.size.width
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        Capsule()
                            .fill(color.opacity(qualifier == nil ? 1 : 0.60))
                            .frame(width: width * abs(bar.end - bar.zero))
                            .offset(x: width * min(bar.end, bar.zero))
                        if bar.zero > 0 && bar.zero < 1 {
                            Rectangle().fill(palette.chartNeutral).frame(width: 1)
                                .offset(x: width * bar.zero)
                        }
                    }
                }
                .frame(height: 6)
                .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }

    private func recent(_ overview: Overview) -> some View {
        let activities = overview.recentActivities ?? []
        let names = recentActivityNames(overview)
        let timeZone = overview.valuationTimezone.flatMap(TimeZone.init(identifier:))
        let timeStrings = timeZone.map(strings.withTimeZone) ?? strings
        return SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(copy("recent")).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(strings.text(.ledgerActivity)) { openLedger(nil, nil, nil) }
                        .controlSize(.small)
                        .accessibilityIdentifier("overview-open-ledger")
                }
                if activities.isEmpty {
                    Text(copy("noRecent")).foregroundStyle(.secondary)
                }
                ForEach(LedgerActivity.days(activities), id: \.date) { day in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(strings.civilDate(day.date))
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .accessibilityAddTraits(.isHeader)
                        VStack(spacing: 2) {
                            AlternatingRows(day.activities) { item in
                                let presentation = LedgerActivityPresentation(activity: item, names: names, strings: strings)
                                Button {
                                    openLedger(item.id, item.effectiveLocalDate, overview.valuationTimezone)
                                } label: {
                                    HStack(spacing: 10) {
                                        LedgerActivityIcon(artwork: presentation.artwork)
                                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(presentation.sentence).fixedSize(horizontal: false, vertical: true)
                                                if let reason = presentation.reason {
                                                    Text(reason).font(.caption).foregroundStyle(.secondary)
                                                }
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            Text(timeStrings.accountTime(item.effectiveAt))
                                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                                            Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                    .interactiveRow(cornerRadius: 7)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("overview-recent-activity-" + item.id)
                            }
                        }
                    }
                }
            }
        }
    }

    private func recentActivityNames(_ overview: Overview) -> LedgerActivityNames {
        let accounts = overview.accountLabels ?? []
        let instruments = overview.instrumentLabels ?? []
        let holdings = overview.holdingLabels ?? []
        var names = LedgerActivityNames()
        names.accounts = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.name) })
        names.instruments = Dictionary(uniqueKeysWithValues: instruments.compactMap { item in
            compactInstrumentName(shortName: item.shortName, name: item.name, symbol: item.symbol).map { (item.id, $0) }
        })
        for holding in holdings {
            guard let id = holding.id else { continue }
            names.holdingAccounts[id] = holding.accountId
            names.holdingInstruments[id] = holding.instrumentId
        }
        names.liabilities = Set(accounts.filter { $0.balanceSheetRole == "liability" }.map(\.id))
        names.creditCards = Set(accounts.filter { $0.accountType == "credit_card" }.map(\.id))
        return names
    }

    @ViewBuilder
    private var operatingSummary: some View {
        if let value = navigation.operating {
            SectionPanel {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(copy("operatingSummary")).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 8)
                        Text(dateLabel(value.upcoming.windowStartOn, value.upcoming.windowEndOn))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    let upcoming = value.upcoming
                    let links = [
                        (copy("attentionCount", strings.count(upcoming.attention)), UpcomingFilter.attention),
                        (copy("checks", strings.count(upcoming.dataChecks)), .checks),
                        (copy("scheduledCount", strings.count(upcoming.scheduled)), .scheduled),
                    ]
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 8)], spacing: 8) {
                        upcomingLinks(links)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("overview-upcoming-counts")
                    if upcoming.completeness != "complete" {
                        StatusBadge(label: strings.text(.partial), symbol: "exclamationmark.circle", tone: .warning)
                            .font(.caption)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 8)], spacing: 8) {
                        reviewLinks
                    }
                    .accessibilityElement(children: .contain)
                }
                .accessibilityIdentifier("overview-operating-summary")
            }
        } else if navigation.operatingFailed, let paths {
            HStack {
                Text(copy("operatingUnavailable")).font(.callout).foregroundStyle(.secondary)
                Button(strings.text(.retry)) { navigation.loadOperating(paths) }
            }
        }
    }

    private func operatingChip(_ title: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return HStack(spacing: 6) {
            Text(title)
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Image(systemName: "chevron.forward")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.insetSurface, in: shape)
        .overlay {
            shape.strokeBorder(palette.panelBorder, lineWidth: palette.increasedContrast ? 1 : 0.5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .interactiveRow(cornerRadius: 9)
        .contentShape(shape)
    }

    private func upcomingLinks(_ links: [(String, UpcomingFilter)]) -> some View {
        ForEach(links, id: \.1) { title, filter in
            Button {
                openChecks(.init(section: .upcoming, upcomingFilter: filter))
            } label: {
                operatingChip(title)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("overview-checks-upcoming-" + filter.rawValue)
        }
    }

    @ViewBuilder private var reviewLinks: some View {
        ForEach([ChecksSection.reconciliation, .review], id: \.self) { section in
            let title = strings.checks(section.rawValue)
            let label = checks.count(section).map { strings.checks("withCount", title, strings.count($0)) } ?? title
            Button {
                openChecks(.init(section: section))
            } label: {
                operatingChip(label)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("overview-checks-" + section.rawValue)
        }
    }
}
