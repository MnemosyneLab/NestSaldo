import SwiftUI

extension AppLocalization {
    func history(_ key: String, _ arguments: String...) -> String {
        let template = catalog("catalog.history." + key)
        return arguments.isEmpty ? template : String(format: template, locale: locale, arguments: arguments)
    }

    func historyLabel(_ family: String, _ code: String, fallback: String = "unavailable") -> String {
        let key = "catalog.history." + family + "." + code
        let value = catalog(key)
        return value == key ? history(fallback) : value
    }
}

@MainActor
final class WealthHistoryNavigation: ObservableObject {
    enum Dimension: String, CaseIterable {
        case byClass, byCurrency
    }

    struct Category: Equatable {
        let dimension: Dimension
        let role, key: String

        func matches(_ row: WealthHistoryRow) -> Bool {
            row.role == role && [row.left, row.right].compactMap { $0 }.contains {
                (dimension == .byClass ? $0.assetClass : $0.currency) == key
            }
        }
    }

    @Published var context: WealthHistoryContext?
    @Published var day: String?
    @Published var comparison: String?
    @Published var range: WealthHistoryRange?
    @Published var dimension = Dimension.byClass
    @Published var category: Category?
    @Published var role = "asset"
    @Published var expanded: Set<String> = []
    @Published var changesOnly = false
    @Published var scrollID: String?
    @Published var canReturnToChanges = false

    private var ledger: LedgerPaths?
    private var pendingChanges: (day: String, range: WealthHistoryRange)?
    private var pendingOverview: (day: String, range: WealthHistoryRange?)?

    var request: WealthHistoryRequest? {
        day.map { .init(date: $0, compareTo: $0 == "current" ? nil : comparison) }
    }

    func prepare(_ paths: LedgerPaths) {
        guard ledger != paths else { return }
        ledger = paths
        context = nil
        day = nil
        comparison = nil
        range = nil
        dimension = .byClass
        category = nil
        role = "asset"
        expanded = []
        changesOnly = false
        scrollID = nil
        canReturnToChanges = pendingChanges != nil
    }

    func setContext(_ updated: WealthHistoryContext) {
        context = updated
        let days = updated.closedDays
        if day != "current", day.map({ days?.contains($0) == true }) != true {
            day = updated.defaultDate ?? "current"
        }
        if let comparison, comparison != "current", days?.contains(comparison) != true {
            self.comparison = nil
        }
        if let pendingChanges {
            self.pendingChanges = nil
            applyChanges(pendingChanges.day, range: pendingChanges.range, context: updated)
        }
        if let pendingOverview {
            self.pendingOverview = nil
            applyOverview(pendingOverview.day, range: pendingOverview.range, context: updated)
        }
        if let range, days?.contains(range.from) == true, days?.contains(range.to) == true { return }
        range = updated.defaultRange
    }

    func openFromChanges(_ day: String, range: WealthHistoryRange) {
        pendingOverview = nil
        canReturnToChanges = true
        if let context, context.closedDays?.contains(day) == true {
            applyChanges(day, range: range, context: context)
        } else {
            pendingChanges = (day, range)
        }
    }

    func openFromOverview(_ day: String, range: WealthHistoryRange?) {
        pendingChanges = nil
        pendingOverview = nil
        canReturnToChanges = false
        if let context, day == "current" || context.closedDays?.contains(day) == true {
            applyOverview(day, range: range, context: context)
        } else {
            pendingOverview = (day, range)
        }
    }

    private func applyOverview(_ day: String, range: WealthHistoryRange?, context: WealthHistoryContext) {
        let bounds = context.closedDays
        if let bounds, let endpoint = day == "current" ? bounds.upperBound : (bounds.contains(day) ? day : nil) {
            let start = max(bounds.lowerBound, range?.from ?? endpoint)
            let end = min(bounds.upperBound, range?.to ?? endpoint)
            let clipped = start <= end ? WealthHistoryRange(from: start, to: end) : .init(from: endpoint, to: endpoint)
            applyChanges(endpoint, range: clipped, context: context)
        }
        if day == "current" {
            self.day = day
            comparison = nil
            category = nil
            scrollID = "history-date-controls"
        }
    }

    private func applyChanges(_ day: String, range: WealthHistoryRange, context: WealthHistoryContext) {
        guard let bounds = context.closedDays, bounds.contains(day) else { return }
        self.day = day
        comparison = nil
        category = nil
        scrollID = "history-date-controls"

        // The history plot is bounded to its own Go-supplied ceiling. A wider
        // report still opens its selected endpoint without altering that report.
        let calendar = LedgerCalendar(timeZone: .gmt)
        if bounds.contains(range.from), bounds.contains(range.to),
           let first = calendar.day(range.from), let last = calendar.day(range.to),
           let distance = calendar.calendar.dateComponents([.day], from: first, to: last).day,
           (0..<context.maxSeriesDays).contains(distance) {
            self.range = range
        } else if let dates = context.dates, let reference = dates.day(day),
                  let first = dates.day(bounds.lowerBound), let window = dates.ending(on: reference, days: context.maxSeriesDays) {
            self.range = .init(from: dates.label(max(first, window.start)), to: day)
        }
    }

    func selectDay(_ date: String) {
        day = date
    }

    func swapDays() {
        guard let comparison, comparison != "current", let day, day != "current" else { return }
        self.comparison = day
        self.day = comparison
    }
}

struct WealthHistoryScreen: View {
    let paths: LedgerPaths?
    let strings: AppLocalization
    @ObservedObject var navigation: WealthHistoryNavigation
    @Environment(\.themePalette) private var palette
    let openLedger: (String, String?, LedgerDayRange) -> Void
    let openAccount: (String) -> Void
    let openInstrument: (String) -> Void
    let openMaintenance: (MarketTarget?, String, WealthHistoryRange) -> Void
    let openAssetChanges: (WealthHistoryRange, String?) -> Void
    let returnToChanges: () -> Void

    private struct OverviewQuery: Equatable {
        let request: WealthHistoryRequest?
        let revision: Int
    }

    private struct SeriesQuery: Equatable {
        let range: WealthHistoryRange?
        let revision: Int
    }

    private struct Inspection: Identifiable {
        let row: WealthHistoryRow
        let result: WealthHistoryOverview
        var id: String { row.id }
    }

    @State private var overview: WealthHistoryOverview?
    @State private var series: WealthHistorySeries?
    @State private var loadedRequest: WealthHistoryRequest?
    @State private var loadedRange: WealthHistoryRange?
    @State private var contextError: Error?
    @State private var overviewError: Error?
    @State private var seriesError: Error?
    @State private var revision = 0
    @State private var detailRevision = 0
    @State private var seriesRevision = 0
    @State private var inspection: Inspection?
    @State private var afterInspection: (() -> Void)?
    @State private var editingDate = false
    @State private var editingComparison = false
    @State private var draftDay: Date?
    @State private var refreshing = false

    private var visibleOverview: WealthHistoryOverview? {
        loadedRequest == navigation.request ? overview : nil
    }

    private var visibleSeries: WealthHistorySeries? {
        loadedRange == navigation.range ? series : nil
    }

    var body: some View {
        Group {
            if let paths {
                page
                    .task(id: revision) { await loadContext(paths) }
                    .task(id: OverviewQuery(request: navigation.request, revision: detailRevision)) {
                        await loadOverview(paths, navigation.request)
                    }
                    .task(id: SeriesQuery(range: navigation.range, revision: seriesRevision)) {
                        await loadSeries(paths, navigation.range)
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .externalMCPLedgerChanged)) { _ in revision += 1 }
                    .onChange(of: navigation.dimension) { navigation.category = nil }
                    .onChange(of: navigation.comparison != nil && navigation.day != "current") { _, comparing in
                        if !comparing {
                            navigation.role = "asset"
                            if navigation.category?.role == "liability" { navigation.category = nil }
                        }
                    }
            } else {
                ProductStateView(title: strings.text(.ledgerUnconfigured), symbol: "folder",
                                 detail: strings.text(.ledgerUnconfiguredDetail)) {}
            }
        }
        .toolbar {
            if let context = navigation.context {
                ToolbarItemGroup(placement: .primaryAction) {
                    if let dates = context.dates, let bounds = calendarBounds(context, dates: dates) {
                        LedgerDateRangePicker(title: strings.history("trendRange"), selection: chartRange(dates), dates: dates,
                                              referenceDay: bounds.upperBound, strings: strings, accessibilityID: "history-range",
                                              allowedDays: bounds,
                                              rangeHint: strings.history("rangeLimit", strings.count(context.maxSeriesDays)),
                                              maximumDays: context.maxSeriesDays)
                    }
                    Menu {
                        Picker(strings.history("compositionDimension"), selection: $navigation.dimension) {
                            dimensionControls
                        }
                        if navigation.comparison != nil, navigation.day != "current" {
                            Toggle(strings.history("changesOnly"), isOn: $navigation.changesOnly)
                        }
                        if navigation.category != nil {
                            Button(strings.history("clearCategory")) { navigation.category = nil }
                        }
                        if let range = navigation.range {
                            Button(strings.asset("openPeriodChanges")) { openAssetChanges(range, nil) }
                                .accessibilityIdentifier("wealth-history-open-asset-changes")
                        }
                    } label: {
                        Label(strings.history("filters"), systemImage: "line.3.horizontal.decrease")
                    }
                    .help(strings.history("filters"))
                    .accessibilityIdentifier("history-filters")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { revision += 1 } label: {
                    Label(strings.history("refresh"), systemImage: "arrow.clockwise")
                }
                .help(strings.history("refresh"))
                .disabled(paths == nil || refreshing)
                .accessibilityIdentifier("history-refresh")
            }
        }
        .sheet(item: $inspection, onDismiss: {
            let action = afterInspection
            afterInspection = nil
            action?()
        }) { selection in
            inspector(selection)
        }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let contextError {
                    failure(contextError, title: "contextError") { revision += 1 }
                }
                if let context = navigation.context {
                    if navigation.canReturnToChanges {
                        Button(action: returnToChanges) {
                            Label(strings.asset("backToChanges"), systemImage: "chevron.left")
                        }
                        .buttonStyle(.link)
                        .accessibilityIdentifier("wealth-history-back-to-changes")
                    }
                    dateControls(context)
                    summary
                    trend(context)
                    if let visibleOverview {
                        if let value = visibleOverview.reconciliation, visibleOverview.right?.current == false {
                            reconciliation(value, currency: visibleOverview.left.currency)
                        }
                        composition(visibleOverview)
                        accounts(visibleOverview)
                    }
                } else if contextError == nil {
                    ProgressView(strings.history("loading")).frame(maxWidth: .infinity, minHeight: 160)
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(MainPageLayout.inset)
        }
        .scrollPosition(id: $navigation.scrollID, anchor: .top)
        .accessibilityIdentifier("wealth-history-page")
    }

    private func dateControls(_ context: WealthHistoryContext) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    primaryDateControls(context)
                    Spacer(minLength: 8)
                    comparisonControls(context)
                }
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 7) { primaryDateControls(context) }
                    HStack(spacing: 7) { comparisonControls(context) }
                }
            }
            if context.closedDays == nil {
                Text(strings.history("noClosed")).font(.callout).foregroundStyle(.secondary)
            }
        }
        .id("history-date-controls")
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func primaryDateControls(_ context: WealthHistoryContext) -> some View {
        if let days = context.closedDays {
            if let dates = context.dates {
                Button { stepDay(-1, context: context, dates: dates) } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(navigation.day == days.lowerBound)
                .help(strings.history("previousDay"))
                .accessibilityLabel(strings.history("previousDay"))
                .accessibilityIdentifier("history-previous-day")

                Button {
                    draftDay = navigation.day.flatMap(dates.day) ?? dates.day(context.lastClosedDate)
                    editingDate = true
                } label: {
                    Label(dateLabel(navigation.day, context: context), systemImage: "calendar")
                }
                .accessibilityLabel(strings.history("valuationDay"))
                .accessibilityValue(dateLabel(navigation.day, context: context))
                .accessibilityIdentifier("history-selected-day")
                .popover(isPresented: $editingDate, arrowEdge: .bottom) {
                    datePopover(context, dates: dates, compare: false)
                }

                Button { stepDay(1, context: context, dates: dates) } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(navigation.day == "current")
                .help(strings.history("nextDay"))
                .accessibilityLabel(strings.history("nextDay"))
                .accessibilityIdentifier("history-next-day")
            }
            Button(strings.history("today")) { navigation.selectDay("current") }
                .disabled(navigation.day == "current")
                .accessibilityIdentifier("history-today")
        } else {
            Label(dateLabel("current", context: context), systemImage: "calendar")
                .font(.headline)
        }
    }

    @ViewBuilder
    private func comparisonControls(_ context: WealthHistoryContext) -> some View {
        if let dates = context.dates, context.closedDays != nil, navigation.day != "current" {
            Menu {
                Button(strings.history("compareDate")) {
                    draftDay = navigation.comparison.flatMap(dates.day) ?? navigation.day.flatMap(dates.day)
                        ?? dates.day(context.lastClosedDate)
                    editingComparison = true
                }
                Button(strings.history("today")) { navigation.comparison = "current" }
                if navigation.comparison != nil {
                    Button(strings.history("removeComparison")) { navigation.comparison = nil }
                }
            } label: {
                Label(navigation.comparison.map { dateLabel($0, context: context) } ?? strings.history("compare"),
                      systemImage: "calendar.badge.plus")
            }
            .accessibilityLabel(strings.history("compare"))
            .accessibilityValue(navigation.comparison.map { dateLabel($0, context: context) } ?? "")
            .accessibilityIdentifier("history-comparison")
            .popover(isPresented: $editingComparison, arrowEdge: .bottom) {
                datePopover(context, dates: dates, compare: true)
            }
            if let comparison = navigation.comparison, comparison != "current" {
                Button { navigation.swapDays() } label: { Image(systemName: "arrow.left.arrow.right") }
                    .help(strings.history("swapDays"))
                    .accessibilityLabel(strings.history("swapDays"))
                    .accessibilityIdentifier("history-swap-days")
            }
        }
    }

    private func datePopover(_ context: WealthHistoryContext, dates: LedgerCalendar, compare: Bool) -> some View {
        let bounds = calendarBounds(context, dates: dates)
        return VStack(alignment: .leading, spacing: 9) {
            if let bounds {
                let selected = Binding<Date> {
                    draftDay ?? bounds.upperBound
                } set: { date in
                    draftDay = date
                }
                LedgerCivilDateField(title: strings.history(compare ? "compareDate" : "valuationDay"), date: selected,
                                     bounds: bounds, dates: dates, locale: strings.locale,
                                     accessibilityID: compare ? "history-comparison-picker" : "history-date-picker")
                HStack {
                    Button(strings.history("firstDay")) { draftDay = bounds.lowerBound }
                    Spacer()
                    if let defaultDate = context.defaultDate.flatMap(dates.day) {
                        Button(strings.history("monthEnd")) { draftDay = defaultDate }
                    }
                    Button(strings.history("latestDay")) { draftDay = bounds.upperBound }
                }
                HStack {
                    Spacer()
                    Button(strings.history("done")) {
                        chooseDate(dates.label(selected.wrappedValue), comparing: compare)
                        editingComparison = false
                        editingDate = false
                    }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("history-date-done")
                }
            }
        }
        .padding(14)
        .environment(\.calendar, dates.calendar)
        .environment(\.timeZone, dates.calendar.timeZone)
    }

    @ViewBuilder
    private var summary: some View {
        if let result = visibleOverview {
            SectionPanel {
                VStack(alignment: .leading, spacing: 12) {
                    daySummary(result.left, snapshot: result.leftSnapshot, result: result)
                    if let comparison = result.right {
                        Divider()
                        daySummary(comparison, snapshot: result.rightSnapshot, result: result)
                        if let change = result.change {
                            changes(change, estimated: result.estimatedChange, left: result.left, right: comparison)
                        }
                    }
                    if let overviewError {
                        failure(overviewError, title: "dayError") { detailRevision += 1 }
                    }
                }
            }
            .id("history-summary")
            .accessibilityIdentifier("history-summary")
        } else if let overviewError {
            failure(overviewError, title: "dayError") { detailRevision += 1 }
        } else {
            ProgressView(strings.history("readingDay")).frame(maxWidth: .infinity, minHeight: 122)
        }
    }

    private func daySummary(_ day: WealthHistoryDay, snapshot: WealthHistorySnapshot?, result: WealthHistoryOverview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    dayHeading(day, result: result)
                    Spacer(minLength: 12)
                    coverageBadge(day.displayValuation.netWorth, current: day.current)
                }
                VStack(alignment: .leading, spacing: 5) {
                    dayHeading(day, result: result)
                    coverageBadge(day.displayValuation.netWorth, current: day.current)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 22) {
                    summaryMetrics(day, large: true)
                }
                VStack(alignment: .leading, spacing: 8) {
                    summaryMetrics(day, large: false)
                }
            }
            if let snapshot { snapshotDetails(snapshot, timezone: result.timezone) }
        }
    }

    private func dayHeading(_ day: WealthHistoryDay, result: WealthHistoryOverview) -> some View {
        let date = day.date
        return VStack(alignment: .leading, spacing: 2) {
            Text(strings.history(day.current ? "currentTitle" : "closedTitle", strings.civilDate(date)))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(strings.historyTime(day.cutoffAt, timezone: result.timezone))
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(day.current ? "history-current-cutoff" : "history-closed-cutoff")
        }
    }

    @ViewBuilder
    private func summaryMetrics(_ day: WealthHistoryDay, large: Bool) -> some View {
        ForEach(WealthHistoryMetric.allCases) { metric in
            let value = metric.coverage(in: day.displayValuation)
            let amount = historyAmount(metric.amount(in: day.totals), valuation: value, currency: day.currency)
            if large {
                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.history(metric.titleKey)).font(.callout).foregroundStyle(.secondary)
                    Text(amount).font((metric == .netWorth ? Font.title2 : .title3).weight(.semibold)).monospacedDigit()
                        .fixedSize(horizontal: true, vertical: false)
                    if let qualifier = qualifier(value, metric: metric) {
                        Text(qualifier).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("history-total-" + metric.rawValue)
            } else {
                LabeledContent(strings.history(metric.titleKey)) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(amount).font(.headline.monospacedDigit())
                        if let qualifier = qualifier(value, metric: metric) {
                            Text(qualifier).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("history-total-" + metric.rawValue)
            }
        }
    }

    @ViewBuilder
    private func trend(_ context: WealthHistoryContext) -> some View {
        if let visibleSeries {
            WealthHistoryTrend(series: visibleSeries, selectedDay: Binding {
                navigation.day == "current" ? nil : navigation.day
            } set: { day in
                if let day { navigation.selectDay(day) }
            }, strings: strings)
            .id("history-trend")
            if let seriesError { failure(seriesError, title: "seriesError") { seriesRevision += 1 } }
        } else if let seriesError {
            failure(seriesError, title: "seriesError") { seriesRevision += 1 }
        } else if context.closedDays != nil {
            ProgressView(strings.history("readingTrend")).frame(maxWidth: .infinity, minHeight: 160)
        }
    }

    private func changes(_ change: WealthHistoryTotals, estimated: WealthHistoryTotals?,
                         left: WealthHistoryDay, right: WealthHistoryDay) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(strings.history("difference")).font(.subheadline.weight(.semibold))
            ForEach(WealthHistoryMetric.allCases) { metric in
                let strictAmount = metric.amount(in: change)
                let estimate = estimated.flatMap { metric.amount(in: $0) }
                LabeledContent(strings.history(metric.titleKey)) {
                    if let amount = strictAmount ?? estimate {
                        HStack {
                            if strictAmount == nil || left.current || right.current ||
                                isEstimated(metric.coverage(in: left.displayValuation)) ||
                                isEstimated(metric.coverage(in: right.displayValuation)) {
                                Text(strings.text(.provisional)).font(.caption).foregroundStyle(.secondary)
                            }
                            if metric == .liabilities {
                                Text(formatted(amount, currency: left.currency)).monospacedDigit()
                            } else {
                                ChangeText(value: Money(amount: amount, currency: left.currency), strings: strings)
                            }
                        }
                    } else {
                        Text(strings.text(.notAvailableMark)).accessibilityLabel(strings.text(.unavailable))
                    }
                }
            }
        }
        .font(.callout)
        .accessibilityIdentifier("history-comparison-difference")
    }

    private func reconciliation(_ value: WealthHistoryReconciliation, currency: String) -> some View {
        SectionPanel {
            DisclosureGroup(strings.history("explanation")) {
                VStack(alignment: .leading, spacing: 7) {
                    LabeledContent(strings.history("explained"), value: formatted(value.supported, currency: currency))
                    LabeledContent(strings.history("unexplained"), value: formatted(value.residual, currency: currency))
                    ForEach(value.contributions) { item in
                        LabeledContent(strings.historyLabel("contribution", item.key, fallback: "otherContribution"),
                                       value: formatted(item.amount, currency: currency))
                    }
                    if !value.reasons.isEmpty {
                        Text(strings.history(value.status == "partial" ? "explanationPartial" : "explanationUnavailable"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 7)
            }
            .accessibilityIdentifier("history-difference-explanation")
        }
        .id("history-explanation")
    }

    private func composition(_ result: WealthHistoryOverview) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                Text(strings.history("composition")).font(.headline).accessibilityAddTraits(.isHeader)
                if result.right != nil {
                    Picker(strings.history("compositionScope"), selection: $navigation.role) {
                        Text(strings.history("assets")).tag("asset")
                        Text(strings.history("liabilities")).tag("liability")
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .accessibilityLabel(strings.history("compositionScope"))
                    .accessibilityIdentifier("history-composition-scope")
                    .onChange(of: navigation.role) { navigation.category = nil }
                }
                Picker(strings.history("compositionDimension"), selection: $navigation.dimension) {
                    dimensionControls
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .accessibilityLabel(strings.history("compositionDimension"))
                .accessibilityIdentifier("history-composition-dimension")

                if result.right != nil {
                    let categories = result.categories?.filter { $0.role == navigation.role && $0.dimension == navigation.dimension.rawValue } ?? []
                    if categories.isEmpty { noComposition }
                    ForEach(categories, id: \.key) { item in
                        let name = categoryName(item.key)
                        let before = categoryValue(item.left, currency: result.left.currency)
                        let after = categoryValue(item.right, currency: result.right?.currency ?? result.left.currency)
                        let change = item.amountChange.map { strings.history("amountDifference", formatted($0, currency: result.left.currency)) }
                        let shares = item.shareChangePp.map { strings.history("percentagePoints", $0) }
                        categoryButton(name: name, key: item.key, role: item.role, detail: strings.history("twoValues", before, after),
                                       secondary: [change, shares].compactMap { $0 }.joined(separator: " · "))
                    }
                } else {
                    let day = result.left
                    let allocations = (navigation.dimension == .byClass ? day.byClass : day.byCurrency) ?? []
                    if !day.complete {
                        Text(strings.history("compositionPartial")).foregroundStyle(.secondary).font(.callout)
                    }
                    if allocations.isEmpty { noComposition }
                    ForEach(allocations) { allocation in
                        categoryButton(name: categoryName(allocation.key), key: allocation.key, role: "asset",
                                       detail: formatted(allocation.amount, currency: day.currency),
                                       secondary: MoneyText.percentage(allocation.share, strings: strings))
                    }
                }
            }
        }
        .id("history-composition")
    }

    private var noComposition: some View {
        Text(strings.history("noComposition")).font(.callout).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var dimensionControls: some View {
        ForEach(WealthHistoryNavigation.Dimension.allCases, id: \.self) { dimension in
            Text(strings.history(dimension.rawValue)).tag(dimension)
        }
    }

    private func categoryButton(name: String, key: String, role: String, detail: String, secondary: String) -> some View {
        let filter = WealthHistoryNavigation.Category(dimension: navigation.dimension, role: role, key: key)
        let selected = navigation.category == filter
        return Button {
            navigation.category = selected ? nil : filter
            if !selected {
                navigation.scrollID = "history-accounts"
            }
        } label: {
            HStack(alignment: .firstTextBaseline) {
                Text(name)
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(detail).monospacedDigit()
                    if !secondary.isEmpty {
                        Text(secondary).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Image(systemName: selected ? "checkmark" : "chevron.right")
                    .font(.caption).foregroundStyle(selected ? palette.accent : .secondary)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("history-category-" + key)
    }

    private func accounts(_ result: WealthHistoryOverview) -> some View {
        let rows = result.rows ?? []
        let children = Dictionary(grouping: rows.filter { !$0.parentKey.isEmpty }, by: \.parentKey)
        let accounts = rows.filter { row in
            guard row.kind == "account", result.right == nil || !navigation.changesOnly || row.changed else { return false }
            guard let category = navigation.category else { return true }
            return children[row.id]?.contains(where: category.matches) == true
        }
        return SectionPanel {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(strings.history("accounts")).font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if result.right != nil {
                        Toggle(strings.history("changesOnly"), isOn: $navigation.changesOnly)
                            .accessibilityIdentifier("history-changes-only")
                    }
                }
                if let category = navigation.category {
                    HStack {
                        Text(strings.history("filteredBy", categoryName(category.key)))
                        Spacer()
                        Button(strings.history("clearCategory")) { navigation.category = nil }
                            .accessibilityIdentifier("history-clear-category")
                    }
                    .font(.callout)
                    Text(strings.history("filterHint")).font(.caption).foregroundStyle(.secondary)
                }
                if accounts.isEmpty {
                    Text(strings.history("noAccounts")).foregroundStyle(.secondary).font(.callout)
                }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(accounts) { account in
                        let members = (children[account.id] ?? []).filter { child in
                            (navigation.category?.matches(child) ?? true) &&
                                (result.right == nil || !navigation.changesOnly || child.changed)
                        }
                        let expanded = navigation.expanded.contains(account.id)
                        Divider()
                        HStack(spacing: 7) {
                            if !members.isEmpty {
                                Button {
                                    if expanded { navigation.expanded.remove(account.id) }
                                    else { navigation.expanded.insert(account.id) }
                                } label: {
                                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                        .frame(width: 28, height: 32)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(strings.history(expanded ? "collapseAccount" : "expandAccount", account.name))
                                .accessibilityIdentifier("history-expand-" + account.accountId)
                            }
                            accountRow(account, result: result, child: false)
                        }
                        if expanded {
                            ForEach(members) { row in
                                Divider().padding(.leading, 35)
                                accountRow(row, result: result, child: true).padding(.leading, 35)
                            }
                        }
                    }
                }
            }
        }
        .id("history-accounts")
        .accessibilityIdentifier("history-accounts")
    }

    private func accountRow(_ row: WealthHistoryRow, result: WealthHistoryOverview, child: Bool) -> some View {
        Button {
            inspection = Inspection(row: row, result: result)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                if !child {
                    Image(systemName: row.role == "liability" ? "creditcard" : "building.columns")
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(rowLabel(row)).fontWeight(child ? .regular : .semibold)
                    if !child {
                        Text(strings.history(row.role == "liability" ? "roleLiability" : "roleAsset"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .truncationMode(.tail)
                .help(rowLabel(row))
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 3) {
                    let left = cellValue(row.left, currency: result.left.currency)
                    let right = result.right.map { cellValue(row.right, currency: $0.currency) }
                    Text(right.map { strings.history("twoValues", left, $0) } ?? left)
                        .monospacedDigit()
                    if let change = row.baseChange ?? row.estimatedBaseChange {
                        let exact = formatted(change, currency: result.left.currency)
                        Text(row.baseChange == nil ? strings.history("estimatedDifference", exact) : strings.history("amountDifference", exact))
                            .foregroundStyle(.secondary).font(.caption).monospacedDigit()
                    }
                }
                Image(systemName: "info.circle").font(.callout).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("history-row-" + row.id)
    }

    private func rowLabel(_ row: WealthHistoryRow) -> String {
        switch row.kind {
        case "balance": strings.history("recordedBalance")
        case "cash": strings.history("currencyCash", row.name)
        default: row.name
        }
    }

    private func inspector(_ inspection: Inspection) -> some View {
        let row = inspection.row
        let result = inspection.result
        return VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: rowLabel(row), subtitle: strings.history("evidence")) {
                Button(strings.history("done")) { self.inspection = nil }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("history-inspector-close")
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    cellDetails(row.left, row: row, day: result.left, result: result)
                    if let right = result.right {
                        Divider()
                        cellDetails(row.right, row: row, day: right, result: result)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack { inspectorActions(row, result: result) }
                VStack(alignment: .leading, spacing: 7) { inspectorActions(row, result: result) }
            }
            .padding(16)
        }
        .frame(minWidth: 340, idealWidth: 520, maxWidth: 580, minHeight: 310, idealHeight: 505, maxHeight: 580)
        .accessibilityIdentifier("history-inspector")
    }

    private func cellDetails(_ cell: WealthHistoryCell?, row: WealthHistoryRow, day: WealthHistoryDay,
                             result: WealthHistoryOverview) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            dayHeading(day, result: result)
            if let cell {
                LabeledContent(strings.history("rowStatus"), value: cellStatus(cell))
                LabeledContent(strings.history("baseAmount"), value: cellValue(cell, currency: day.currency))
                if let native = cell.nativeAmount, !cell.currency.isEmpty {
                    LabeledContent(strings.history("nativeAmount"), value: formatted(native, currency: cell.currency))
                }
                if let quantity = cell.quantity { LabeledContent(strings.history("quantity"), value: MoneyText.quantity(quantity, strings: strings)).help(quantity) }
                if !cell.valueSourceAt.isEmpty {
                    LabeledContent(strings.history(cell.manual ? "manualValueDate" : "valueDate"),
                                   value: strings.historyTime(cell.valueSourceAt, timezone: result.timezone))
                }
                if let price = cell.price { evidence(price, kind: "priceEvidence", timezone: result.timezone) }
                if let fx = cell.fx { evidence(fx, kind: "fxEvidence", timezone: result.timezone) }
                let gaps = uniqueGaps(cell.missingDetails ?? [])
                if !gaps.isEmpty {
                    Divider()
                    ForEach(gaps.indices, id: \.self) { index in
                        let gap = gaps[index]
                        let label = gapLabel(gap, row: row)
                        HStack(alignment: .firstTextBaseline) {
                            StatusBadge(label: label, symbol: "exclamationmark.circle", tone: .warning)
                            Spacer(minLength: 5)
                            Button(strings.history("openMaintenance")) {
                                let date = day.date
                                handoff { openMaintenance(gap.target, row.name, .init(from: date, to: date)) }
                            }
                            .accessibilityIdentifier("history-open-maintenance-" + gap.kind)
                        }
                    }
                }
            } else {
                Text(strings.history("status.absent")).foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
    }

    private func evidence(_ item: WealthHistoryEvidence, kind: String, timezone: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(strings.history(kind)).font(.subheadline.weight(.semibold))
            if let value = item.value {
                let display = if !item.currency.isEmpty {
                    MoneyText.unitPrice(value, currency: item.currency, strings: strings)
                } else if !item.baseCurrency.isEmpty && !item.quoteCurrency.isEmpty {
                    MoneyText.exchangeRate(value, base: item.baseCurrency, quote: item.quoteCurrency, strings: strings)
                } else {
                    MoneyText.rate(value, strings: strings)
                }
                LabeledContent(strings.history("observedValue"), value: display).help(value)
            }
            if !item.marketDate.isEmpty {
                LabeledContent(strings.history("marketDate"), value: strings.civilDate(item.marketDate))
            }
            if !item.effectiveAt.isEmpty {
                LabeledContent(strings.history("effectiveAt"), value: strings.historyTime(item.effectiveAt, timezone: timezone))
            }
            if let fetched = item.fetchedAt {
                LabeledContent(strings.history("retrievedAt"), value: strings.historyTime(fetched, timezone: timezone))
            }
            if !item.source.isEmpty {
                LabeledContent(strings.history("source"), value: strings.historyLabel("source", item.source, fallback: "sourceOther"))
            }
            if item.closedCarry == true || item.freshness != "fresh" && !item.freshness.isEmpty {
                LabeledContent(strings.history("basis"), value: strings.historyLabel("basis", item.closedCarry == true ? "carried" : item.freshness,
                                                                                    fallback: "estimate"))
            }
        }
        .font(.callout)
        .padding(.top, 4)
    }

    @ViewBuilder
    private func inspectorActions(_ row: WealthHistoryRow, result: WealthHistoryOverview) -> some View {
        if let range = activityRange(result) {
            Button(strings.history("openLedger")) {
                handoff { openLedger(row.accountId, row.instrumentId.isEmpty ? nil : row.instrumentId, range) }
            }
            .accessibilityIdentifier("history-open-ledger")
        }
        Button(strings.history("openAccount")) { handoff { openAccount(row.accountId) } }
            .accessibilityIdentifier("history-open-account")
        if !row.instrumentId.isEmpty {
            Button(strings.history("openInstrument")) { handoff { openInstrument(row.instrumentId) } }
                .accessibilityIdentifier("history-open-instrument")
        }
        if let range = activityRange(result), let dates = navigation.context?.dates, !result.left.current {
            Button(strings.asset("openAccountChanges")) {
                let period = WealthHistoryRange(from: dates.label(range.start), to: dates.label(range.end))
                handoff { openAssetChanges(period, row.accountId) }
            }
            .accessibilityIdentifier("wealth-history-account-changes")
        }
    }

    private func snapshotDetails(_ snapshot: WealthHistorySnapshot, timezone: String) -> some View {
        DisclosureGroup(strings.history("snapshot")) {
            VStack(alignment: .leading, spacing: 6) {
                Text(strings.history(snapshot.status == "needs_rebuild" ? "snapshotDirty" : "snapshotReady"))
                    .foregroundStyle(.secondary)
                LabeledContent(strings.history("snapshotRevision"), value: strings.count(snapshot.revision))
                LabeledContent(strings.history("snapshotCalculated"), value: strings.historyTime(snapshot.calculatedAt, timezone: timezone))
                LabeledContent(strings.history("snapshotMissing"), value: strings.count(snapshot.missingCount))
                ForEach(WealthHistoryMetric.allCases) { metric in
                    LabeledContent(strings.history(metric.titleKey), value: formatted(metric.amount(in: snapshot.totals), currency: snapshot.currency))
                        .monospacedDigit()
                }
            }
            .font(.callout)
            .padding(.top, 6)
        }
        .font(.caption)
        .accessibilityIdentifier("history-stored-snapshot")
    }

    private func historyAmount(_ strict: String?, valuation: Valuation, currency: String) -> String {
        if let total = valuation.total { return formatted(strict ?? total.amount, currency: currency) }
        return formatted(valuation.knownSubtotal?.amount, currency: currency)
    }

    private func qualifier(_ value: Valuation, metric: WealthHistoryMetric) -> String? {
        if value.amount == nil { return strings.text(.unavailable) }
        if value.total == nil { return metric == .netWorth ? strings.history("trendKnownContribution") : strings.text(.knownAmount) }
        if isEstimated(value) { return strings.history("estimate") }
        return nil
    }

    private func isEstimated(_ value: Valuation) -> Bool {
        value.quality.coverage != "verified" || (value.quality.carriedCount ?? 0) > 0
    }

    private func coverageBadge(_ value: Valuation, current: Bool) -> some View {
        let missing = value.quality.unpricedCount
        let quality: (label: String, symbol: String, tone: ProductTone)
        if missing > 0 {
            quality = (strings.history("coverageMissing", strings.count(missing)), "exclamationmark.circle", .warning)
        } else if value.total == nil {
            quality = (strings.history("coverageUnavailable"), "exclamationmark.circle", .warning)
        } else if current || isEstimated(value) {
            quality = (strings.history("estimate"), "clock", .neutral)
        } else {
            quality = (strings.history("coverageComplete"), "checkmark.circle", .success)
        }
        return StatusBadge(label: quality.label, symbol: quality.symbol, tone: quality.tone)
            .font(.caption)
            .accessibilityIdentifier("history-coverage")
    }

    private func cellValue(_ cell: WealthHistoryCell?, currency: String) -> String {
        guard let cell else { return strings.history("status.absent") }
        guard let valuation = cell.displayValuation else { return formatted(cell.baseAmount, currency: currency) }
        let amount = historyAmount(cell.baseAmount, valuation: valuation, currency: currency)
        if let marker = qualifier(valuation, metric: .assets) {
            return strings.history("qualifiedAmount", amount, marker)
        }
        return amount
    }

    private func cellStatus(_ cell: WealthHistoryCell) -> String {
        let status = strings.historyLabel("status", cell.status)
        return cell.included ? status : strings.history("qualifiedAmount", status, strings.history("status.excluded"))
    }

    private func categoryName(_ key: String) -> String {
        if navigation.dimension == .byCurrency { return key }
        switch key {
        case "credit_card", "loan", "other_liability":
            return strings.historyLabel("category", key)
        default:
            return strings.text(AssetComposition.Path(assetClass: key, institutionId: "", institutionName: "",
                                                      accountId: "", accountName: "", amount: "").classLabel)
        }
    }

    private func categoryValue(_ value: WealthHistoryCategory.Cell, currency: String) -> String {
        if let amount = value.amount {
            let valueText = formatted(amount, currency: currency)
            return value.share.map { strings.history("qualifiedAmount", valueText, MoneyText.percentage($0, strings: strings)) } ?? valueText
        }
        if let known = value.knownAmount {
            return strings.history("qualifiedAmount", formatted(known, currency: currency), strings.text(.knownAmount))
        }
        return strings.historyLabel("status", value.status)
    }

    private func formatted(_ amount: String?, currency: String) -> String {
        amount.map { MoneyText.format($0, currency: currency, strings: strings) } ?? strings.text(.notAvailableMark)
    }

    private func gapLabel(_ gap: WealthHistoryMissing, row: WealthHistoryRow) -> String {
        let pair = [gap.baseCurrency, gap.quoteCurrency].filter { !$0.isEmpty }.joined(separator: "/")
        switch gap.kind {
        case "instrument_price": return strings.text(.priceMissing, row.name)
        case "fx_rate": return strings.text(.fxMissing, row.name, pair)
        case "account_value": return strings.text(.balanceMissing, row.name)
        default: return strings.text(.valuationMissing, row.name)
        }
    }

    private func uniqueGaps(_ entries: [WealthHistoryMissing]) -> [WealthHistoryMissing] {
        var keys: Set<[String]> = []
        return entries.filter { keys.insert([$0.kind, $0.instrumentId, $0.baseCurrency, $0.quoteCurrency]).inserted }
    }

    private func activityRange(_ result: WealthHistoryOverview) -> LedgerDayRange? {
        guard let dates = navigation.context?.dates else { return nil }
        let left = result.left.date
        let right: String
        if let comparison = result.right {
            right = comparison.current ? result.lastClosedDate : comparison.date
        } else {
            right = left
        }
        guard let start = dates.day(min(left, right)), let end = dates.day(max(left, right)) else { return nil }
        return dates.range(start: start, end: end)
    }

    private func handoff(_ action: @escaping () -> Void) {
        afterInspection = action
        inspection = nil
    }

    private func dateLabel(_ date: String?, context: WealthHistoryContext) -> String {
        if date == "current" { return strings.history("todayDate", strings.civilDate(context.today)) }
        return date.map(strings.civilDate) ?? strings.history("valuationDay")
    }

    private func chooseDate(_ label: String, comparing: Bool) {
        if comparing { navigation.comparison = label }
        else { navigation.selectDay(label) }
    }

    private func stepDay(_ direction: Int, context: WealthHistoryContext, dates: LedgerCalendar) {
        guard let day = navigation.day else { return }
        let label = day == "current" ? context.today : day
        guard let selected = dates.day(label),
              let date = dates.calendar.date(byAdding: .day, value: direction, to: selected) else { return }
        let adjacent = dates.label(date)
        if adjacent == context.today {
            navigation.selectDay("current")
        } else if context.closedDays?.contains(adjacent) == true {
            navigation.selectDay(adjacent)
        }
    }

    private func calendarBounds(_ context: WealthHistoryContext, dates: LedgerCalendar) -> ClosedRange<Date>? {
        guard let closed = context.closedDays, let start = dates.day(closed.lowerBound), let end = dates.day(closed.upperBound),
              start <= end else { return nil }
        return start...end
    }

    private func chartRange(_ dates: LedgerCalendar) -> Binding<LedgerDayRange?> {
        Binding {
            guard let chosen = navigation.range,
                  let from = dates.day(chosen.from), let to = dates.day(chosen.to) else { return nil }
            return dates.range(start: from, end: to)
        } set: { chosen in
            if let chosen {
                navigation.range = .init(from: dates.label(chosen.start), to: dates.label(chosen.end))
            } else {
                navigation.range = navigation.context?.defaultRange
            }
        }
    }

    private func failure(_ error: Error, title: String, retry: @escaping () -> Void) -> some View {
        let code: String?
        if case let LedgerFailure.backend(problem) = error { code = problem }
        else { code = (error as? LedgerFieldFailure)?.code }
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Label(strings.history(title), systemImage: "exclamationmark.circle").font(.callout.weight(.semibold))
                if code == "invalid_change_time" || code == "historical_series_budget" {
                    Text(strings.history(code == "invalid_change_time" ? "rangeRule" : "rangeBudget"))
                        .foregroundStyle(.secondary).font(.caption)
                }
            }
            Spacer()
            Button(strings.text(.retry), action: retry)
        }
        .padding(10)
        .accessibilityIdentifier("history-" + title)
    }

    private func loadContext(_ paths: LedgerPaths) async {
        navigation.prepare(paths)
        contextError = nil
        refreshing = true
        defer { if !Task.isCancelled { refreshing = false } }
        do {
            let context = try await WealthHistoryClient.context(paths)
            try Task.checkCancellation()
            navigation.setContext(context)
            detailRevision += 1
            seriesRevision += 1
        } catch {
            if !Task.isCancelled { contextError = error }
        }
    }

    private func loadOverview(_ paths: LedgerPaths, _ query: WealthHistoryRequest?) async {
        guard let query, navigation.context != nil else { return }
        overviewError = nil
        do {
            let result = try await WealthHistoryClient.overview(paths, query)
            try Task.checkCancellation()
            guard navigation.request == query else { return }
            overview = result
            loadedRequest = query
        } catch {
            if !Task.isCancelled, navigation.request == query { overviewError = error }
        }
    }

    private func loadSeries(_ paths: LedgerPaths, _ query: WealthHistoryRange?) async {
        guard let query, navigation.context != nil else { return }
        seriesError = nil
        do {
            let result = try await WealthHistoryClient.series(paths, query)
            try Task.checkCancellation()
            guard navigation.range == query else { return }
            series = result
            loadedRange = query
        } catch {
            if !Task.isCancelled, navigation.range == query { seriesError = error }
        }
    }
}
