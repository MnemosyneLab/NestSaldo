import SwiftUI

@MainActor
final class OverviewNavigation: ObservableObject {
    enum State {
        case unconfigured, loading, empty, loaded(OverviewPage), failed(LedgerFailure)
    }

    @Published private(set) var state: State = .loading
    @Published private(set) var refreshing = false
    @Published private(set) var refreshFailed = false
    @Published private(set) var operating: OverviewOperatingSummary?
    @Published private(set) var operatingFailed = false
    @Published var range: ClosedRange<String>?
    @Published var shortcut: String? = "1m"
    @Published var selectedDay: String?
    @Published var trendTable = false
    @Published var grain = OverviewGrain.daily
    @Published var allocationExpanded = false
    @Published var allocationTable = false
    @Published var allocationNode: String?
    @Published var composition = OverviewCompositionSide.assets
    @Published var breakdown = OverviewBreakdownDimension.institution
    @Published var scrollSection: String?

    private var loadedPaths: LedgerPaths?
    private var read: Task<Void, Never>?
    private var operatingRead: Task<Void, Never>?

    func load(_ paths: LedgerPaths?) {
        read?.cancel()
        guard let paths else {
            state = .unconfigured
            return
        }
        if let loadedPaths, loadedPaths != paths {
            range = nil
            shortcut = "1m"
            selectedDay = nil
            allocationNode = nil
            scrollSection = nil
            operating = nil
            operatingFailed = false
            state = .loading
        }
        loadedPaths = paths
        if case .loaded = state {
            refreshing = true
        } else {
            state = .loading
        }
        refreshFailed = false
        let request = range
        read = Task {
            defer { if !Task.isCancelled { refreshing = false } }
            do {
                let page = try await BridgeClient.load(paths: paths, range: request)
                guard !Task.isCancelled else { return }
                state = page.overview.accountCount == 0 ? .empty : .loaded(page)
            } catch {
                guard !Task.isCancelled else { return }
                if case .loaded = state {
                    refreshFailed = true
                } else {
                    state = .failed(error as? LedgerFailure ?? .invalidResponse)
                }
            }
        }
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
        operatingRead?.cancel()
        refreshing = false
    }
}

enum OverviewGrain: String, CaseIterable {
    case daily, weekly, monthly
}

enum OverviewCompositionSide: String, CaseIterable {
    case assets, liabilities

    var title: AppText { self == .assets ? .assets : .liabilities }

    func items(_ overview: Overview) -> [OverviewBreakdown] {
        self == .assets ? overview.assetsByType : overview.liabilitiesByType
    }

    func value(_ overview: Overview) -> Valuation {
        self == .assets ? overview.displayValuation.assets : overview.displayValuation.liabilities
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
}

struct OverviewScreen: View {
    let paths: LedgerPaths?
    let strings: AppLocalization
    @ObservedObject var navigation: OverviewNavigation
    let openAccount: (String) -> Void
    let openAccounts: (LedgerAccountFilter) -> Void
    let openInvestments: (String) -> Void
    let openWealthHistory: (String?, WealthHistoryRange?) -> Void
    let openMaintenance: (MarketTarget?, WealthHistoryRange?) -> Void
    let openLedger: (String?, String?, String?) -> Void

    @Environment(\.colorScheme) private var scheme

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
        .task(id: navigation.range) { navigation.load(paths) }
        .onReceive(NotificationCenter.default.publisher(for: .externalMCPLedgerChanged)) { _ in refresh() }
        .onDisappear { navigation.cancel() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    refresh()
                } label: {
                    Label(copy("refresh"), systemImage: "arrow.clockwise")
                }
                .help(copy("refresh"))
                .disabled(navigation.refreshing || paths == nil)
                .accessibilityIdentifier("overview-refresh")
            }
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

    private func dashboard(_ page: OverviewPage) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                summary(page).id("overview-summary")
                trend(page).id("overview-trend")
                composition(page.overview).id("overview-composition")
                allocation(page.overview).id("overview-allocation")
                breakdown(page.overview).id("overview-breakdown")
                operatingSummary.id("overview-operating")
                recent(page.overview).id("overview-recent")
            }
            .scrollTargetLayout()
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .frame(maxWidth: 1140)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition(id: $navigation.scrollSection)
        .scrollEdgeEffectStyle(.hard, for: .top)
        .accessibilityIdentifier("overview-scroll")
        .task { if let paths { navigation.loadOperating(paths) } }
    }

    private func summary(_ page: OverviewPage) -> some View {
        let overview = page.overview
        let valuation = overview.displayValuation
        return SectionPanel {
            VStack(alignment: .leading, spacing: 14) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 18) {
                        metric(.netWorth, valuation.netWorth, id: "net-worth", prominent: true).frame(minWidth: 210)
                        periodChange(page.trend).frame(minWidth: 210, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        metric(.netWorth, valuation.netWorth, id: "net-worth", prominent: true)
                        periodChange(page.trend)
                    }
                }
                if let date = overview.oldestCarriedMarketDate {
                    Text(copy("carriedFrom", strings.civilDate(date)))
                        .font(.caption).foregroundStyle(.secondary)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        metric(.assets, valuation.assets, id: "assets").frame(minWidth: 110)
                        metric(.liabilities, valuation.liabilities, id: "liabilities").frame(minWidth: 110)
                        completeness(overview).frame(minWidth: 140)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 12) {
                            metric(.assets, valuation.assets, id: "assets")
                            metric(.liabilities, valuation.liabilities, id: "liabilities")
                        }
                        completeness(overview)
                    }
                }
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 14) { dates(overview) }
                    VStack(alignment: .leading, spacing: 6) { dates(overview) }
                }
                if navigation.refreshing {
                    Label(copy("updating"), systemImage: "arrow.trianglehead.clockwise")
                        .font(.caption).foregroundStyle(.secondary)
                } else if navigation.refreshFailed {
                    HStack {
                        Text(copy("priorResult")).font(.caption).foregroundStyle(.secondary)
                        Button(strings.text(.retry)) { navigation.load(paths) }
                    }
                }
                if !overview.missingInputs.isEmpty {
                    Divider()
                    attention(overview)
                }
            }
        }
    }

    private func metric(_ title: AppText, _ value: Valuation, id: String, prominent: Bool = false) -> some View {
        MetricCard(title: strings.text(title), value: value, id: id, prominent: prominent, strings: strings)
    }

    private func completeness(_ overview: Overview) -> some View {
        ValuationQualityView(quality: overview.displayValuation.netWorth.quality, complete: overview.complete, strings: strings)
    }

    private func periodChange(_ trend: NetWorthTrend?) -> some View {
        let value = trend?.change ?? trend?.estimatedChange
        return VStack(alignment: .leading, spacing: 4) {
            Text(copy(trend?.change == nil && value != nil ? "estimatedChange" : "periodChange"))
                .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            Text(value?.display(strings) ?? strings.text(.notAvailableMark))
                .font(.title2.weight(.semibold)).monospacedDigit()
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
                .foregroundStyle(ProductTone.warning.color(in: scheme))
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

    private func trend(_ page: OverviewPage) -> some View {
        let trend = page.trend
        let all = trend?.chartPoints ?? []
        let shown = plotPoints(trend, daily: all)
        let pointRecords = Dictionary(uniqueKeysWithValues: (trend?.points ?? []).map { ($0.localDate, $0) })
        let rows = shown.map {
            FinancialChartRow(id: $0.id, label: strings.civilDate($0.id), amount: $0.row.amount, state: $0.row.state)
        }
        return ChartPanel(title: strings.text(.trend), subtitle: coverageLabel(trend), rows: rows, strings: strings,
                          suppliedSelection: $navigation.selectedDay, suppliedDisclosure: $navigation.trendTable,
                          itemHeading: strings.text(.chartDate), amountHeading: strings.text(.netWorth), formatsMoney: true,
                          dataColumns: trendColumns(rows, pointRecords)) { selection in
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    rangePicker(page)
                    Spacer(minLength: 0)
                    grainPicker.fixedSize()
                }
                VStack(alignment: .leading, spacing: 8) {
                    rangePicker(page)
                    grainPicker
                }
            }
            if page.trendFailed {
                HStack {
                    Text(copy("trendError")).font(.callout)
                    Button(strings.text(.retry)) { navigation.load(paths) }
                }
            } else if let dates = trend?.dateDomain {
                if shown.contains(where: { $0.row.coordinate != nil }) {
                    DailyTrendChart(points: shown, dates: dates, valueTitle: strings.text(.netWorth),
                                    accessibilityTitle: strings.text(.trendCurrency, page.overview.currency),
                                    strings: strings, selection: selection, formatsAxis: true)
                } else {
                    Label(strings.text(.trendEmpty), systemImage: "chart.xyaxis.line")
                        .foregroundStyle(.secondary).padding(.vertical, 22)
                        .accessibilityIdentifier("trend-unavailable")
                }
                Text(all.contains(where: { $0.row.coordinate == nil }) ? strings.text(.trendGaps) :
                     copy("valuesInCurrency", page.overview.currency))
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("trend-caption")
                if all.contains(where: { $0.row.state == .provisional && $0.row.coordinate != nil }) {
                    Label(strings.catalog("catalog.charts.provisionalLegend"), systemImage: "diamond.fill")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let id = selection.wrappedValue, let point = pointRecords[id] {
                    pointDetails(point, timezone: trend?.valuationTimezone)
                }
            }
            HStack {
                Button {
                    let selected = selection.wrappedValue.flatMap { pointRecords[$0] }
                    let defaultDay = trend.flatMap { $0.endDate == $0.currentDate ? "current" : $0.endDate }
                    openWealthHistory(selected.map { $0.current == true ? "current" : $0.localDate } ?? defaultDay, trendRange(trend))
                } label: {
                    Label(strings.text(.wealthHistory), systemImage: "calendar")
                }
                .accessibilityIdentifier("overview-open-wealth-history")
                if let range = closedTrendRange(trend), let gaps = trend?.historicalCoverage?.missingDays, gaps > 0 {
                    Button(copy("periodGaps")) { openMaintenance(nil, range) }
                        .accessibilityIdentifier("overview-period-gaps")
                }
            }
        }
    }

    private var grainPicker: some View {
        Picker(copy("grain"), selection: $navigation.grain) {
            ForEach(OverviewGrain.allCases, id: \.self) { grain in
                Text(copy(grain.rawValue)).tag(grain)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel(copy("grain"))
        .accessibilityIdentifier("overview-grain")
    }

    @ViewBuilder
    private func rangePicker(_ page: OverviewPage) -> some View {
        let overview = page.overview
        if let zone = overview.valuationTimezone.flatMap(TimeZone.init(identifier:)),
           let current = overview.valuationReadDate, let origin = overview.historyOriginDate {
            let dates = LedgerCalendar(timeZone: zone)
            if let min = dates.day(origin), let max = dates.day(current), min <= max {
                let selection = Binding<LedgerDayRange?> {
                    let picked = navigation.range
                    if let from = (picked?.lowerBound ?? page.trend?.startDate).flatMap(dates.day),
                       let to = (picked?.upperBound ?? page.trend?.endDate).flatMap(dates.day) {
                        return dates.range(start: from, end: to)
                    }
                    return nil
                } set: { range in
                    navigation.range = range.map { dates.label($0.start)...dates.label($0.end) }
                }
                LedgerDateRangePicker(title: copy("trendRange"), selection: selection, dates: dates,
                                      referenceDay: max, strings: strings, accessibilityID: "overview-range",
                                      allowedDays: min...max, shortcuts: shortcuts(overview, dates: dates),
                                      selectedShortcut: Binding(get: { navigation.range == nil ? "1m" : navigation.shortcut },
                                                                set: { navigation.shortcut = $0 }))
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

    private func plotPoints(_ trend: NetWorthTrend?, daily: [DailyChartPoint]) -> [DailyChartPoint] {
        guard let trend else { return daily }
        let chosen: [String]? = switch navigation.grain {
        case .daily: nil
        case .weekly: trend.weeklyDates
        case .monthly: trend.monthlyDates
        }
        guard let chosen else { return daily }
        let dates = Set(chosen)
        let dailySelection = navigation.selectedDay
        return daily.filter { dates.contains($0.id) || $0.id == trend.currentDate || $0.id == dailySelection || $0.row.coordinate == nil }
    }

    private func trendColumns(_ rows: [FinancialChartRow], _ points: [String: NetWorthTrend.Point])
        -> [ChartDataColumn] {
        [
            .init(title: strings.text(.assets), values: Dictionary(uniqueKeysWithValues: rows.compactMap { row in
                points[row.id].map { (row.id, valuationText($0.displayValuation.assets)) }
            })),
            .init(title: strings.text(.liabilities), values: Dictionary(uniqueKeysWithValues: rows.compactMap { row in
                points[row.id].map { (row.id, valuationText($0.displayValuation.liabilities)) }
            })),
        ]
    }

    private func pointDetails(_ point: NetWorthTrend.Point, timezone: String?) -> some View {
        let state: String = switch (point.current == true, point.status) {
        case (true, _): copy("todayEstimate")
        case (false, "complete") where point.verifiedAmount != nil: copy("closedSnapshot")
        case (false, "missing"): copy("missingSnapshot")
        default: copy("unverifiedSnapshot")
        }
        return VStack(alignment: .leading, spacing: 6) {
            Label(state, systemImage: point.current == true ? "clock" : "calendar")
                .font(.caption.weight(.medium))
                .accessibilityIdentifier("overview-trend-selected-status")
                .help(point.cutoffAt.flatMap { cutoff in timezone.map { strings.historyTime(cutoff, timezone: $0) } } ?? state)
            HStack(spacing: 14) {
                amountDetail(.assets, point.displayValuation.assets)
                amountDetail(.liabilities, point.displayValuation.liabilities)
            }
            if point.current != true && point.verifiedAmount == nil {
                Button(copy("dayGap")) {
                    openMaintenance(nil, WealthHistoryRange(from: point.localDate, to: point.localDate))
                }
                .accessibilityIdentifier("overview-day-gap")
            }
        }
    }

    private func amountDetail(_ key: AppText, _ value: Valuation) -> some View {
        LabeledContent(strings.text(key), value: valuationText(value))
            .monospacedDigit()
            .font(.caption)
    }

    private func valuationText(_ value: Valuation) -> String {
        guard let amount = value.amount else { return strings.text(.notAvailableMark) }
        let formatted = amount.display(strings)
        if let qualifier = value.qualifier {
            return strings.text(.joinedDetails, formatted, strings.text(qualifier))
        }
        return formatted
    }

    private func trendRange(_ trend: NetWorthTrend?) -> WealthHistoryRange? {
        guard let from = trend?.startDate, let to = trend?.endDate else { return nil }
        return WealthHistoryRange(from: from, to: to)
    }

    private func closedTrendRange(_ trend: NetWorthTrend?) -> WealthHistoryRange? {
        guard let points = trend?.points,
              let first = points.first(where: { $0.current != true }),
              let last = points.last(where: { $0.current != true }) else { return nil }
        return WealthHistoryRange(from: first.localDate, to: last.localDate)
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
        OverviewAllocation(overview: overview, strings: strings, expanded: $navigation.allocationExpanded,
                           tableExpanded: $navigation.allocationTable, selected: $navigation.allocationNode,
                           openAccount: openAccount, openInvestments: openInvestments)
    }

    private func breakdown(_ overview: Overview) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 11) {
                Text(copy("breakdowns")).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Picker(copy("breakdowns"), selection: $navigation.breakdown) {
                    ForEach(OverviewBreakdownDimension.allCases, id: \.self) { dimension in
                        Text(copy("by." + dimension.rawValue)).tag(dimension)
                    }
                }
                .labelsHidden()
                .accessibilityIdentifier("overview-breakdown-dimension")
                Text(copy("assetsByHint")).font(.caption).foregroundStyle(.secondary)
                let items = navigation.breakdown.items(overview)
                if items.isEmpty {
                    Text(strings.text(.compositionEmpty)).foregroundStyle(.secondary)
                }
                ForEach(items) { item in
                    let label = breakdownLabel(item, dimension: navigation.breakdown)
                    if let filter = navigation.breakdown.filter(item.key) {
                        Button { openAccounts(filter) } label: {
                            breakdownRow(label, item, overview.currency, hasLink: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("overview-breakdown-\(item.id)")
                    } else {
                        breakdownRow(label, item, overview.currency, hasLink: false)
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

    private func breakdownRow(_ label: String, _ item: OverviewBreakdown, _ currency: String, hasLink: Bool) -> some View {
        let hasValue = item.hasKnownValue != false
        let unavailable = strings.text(.notAvailableMark)
        let amount = hasValue ? MoneyText.format(item.amount, currency: currency, strings: strings) : unavailable
        let share = (Decimal(item.shareBps) / 10_000).formatted(.percent.precision(.fractionLength(0...2)).locale(strings.locale))
        let qualifier: AppText? = !hasValue ? .unavailable : (item.missingCount ?? 0) > 0 ? .knownAmount : nil
        return HStack(spacing: 8) {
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
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func recent(_ overview: Overview) -> some View {
        let activities = overview.recentActivities ?? []
        let labels = Dictionary(uniqueKeysWithValues: (overview.accountLabels ?? []).map { ($0.id, $0.name) })
        return SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(copy("recent")).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(strings.text(.ledgerActivity)) { openLedger(nil, nil, nil) }
                        .accessibilityIdentifier("overview-open-ledger")
                }
                if activities.isEmpty {
                    Text(copy("noRecent")).foregroundStyle(.secondary)
                }
                ForEach(activities) { item in
                    let name = activityAccounts(item, labels: labels)
                    Button {
                        openLedger(item.id, item.effectiveLocalDate, overview.valuationTimezone)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(strings.ledgerLabel("kind", item.kind)).lineLimit(1)
                                if !name.isEmpty { Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(name) }
                            }
                            Spacer()
                            Text(strings.civilDate(item.effectiveLocalDate)).font(.caption).monospacedDigit()
                            Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var operatingSummary: some View {
        if let value = navigation.operating {
            SectionPanel {
                VStack(alignment: .leading, spacing: 8) {
                    Text(copy("operatingSummary")).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    ForEach(value.liquidity) { bucket in
                        let key = bucket.horizonOn == value.localDate ? copy("liquidityToday") :
                            copy("liquidityLater", strings.civilDate(bucket.horizonOn))
                        let amount = bucket.fullUnreserved ?? bucket.knownUnreservedSubtotal
                        let qualifier: AppText? = amount == nil ? .unavailable :
                            bucket.fullUnreserved == nil ? .knownAmount :
                            bucket.status == "complete" ? nil : .provisional
                        LabeledContent(key) {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(amount?.display(strings) ?? strings.text(.notAvailableMark)).monospacedDigit()
                                if let qualifier { Text(strings.text(qualifier)).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Divider()
                    Text(dateLabel(value.upcoming.windowStartOn, value.upcoming.windowEndOn))
                        .font(.caption).foregroundStyle(.secondary)
                    let upcoming = value.upcoming
                    Text([
                        copy("attentionCount", strings.count(upcoming.attention)),
                        copy("checks", strings.count(upcoming.dataChecks)),
                        copy("scheduledCount", strings.count(upcoming.scheduled)),
                    ].joined(separator: " · "))
                    .font(.callout)
                    .accessibilityIdentifier("overview-upcoming-counts")
                    if upcoming.completeness != "complete" {
                        Label(strings.text(.partial), systemImage: "exclamationmark.circle").font(.caption)
                    }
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

    private func activityAccounts(_ item: Overview.RecentActivity, labels: [String: String]) -> String {
        let names = item.effects.compactMap { $0.accountId.flatMap { labels[$0] } }
        return Array(Set(names)).sorted().joined(separator: " · ")
    }
}
