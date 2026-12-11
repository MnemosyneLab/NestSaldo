import AppKit
import SwiftUI

extension AppLocalization {
    func performance(_ key: String, _ arguments: String...) -> String {
        let template = catalog("catalog.returnAnalysis." + key)
        return arguments.isEmpty ? template : String(format: template, locale: locale, arguments: arguments)
    }

    func performanceLabel(_ family: String, _ code: String, fallback: String) -> String {
        let key = "catalog.returnAnalysis." + family + "." + code
        let label = catalog(key)
        return label == key ? fallback : label
    }

    func performanceRate(_ ratio: String?) -> String {
        guard let ratio else { return text(.notAvailableMark) }
        return MoneyText.ratio(ratio, strings: self, signed: true)
    }

    func performanceCoverage(_ rated: Int, _ total: Int) -> String {
        catalog("catalog.calendar.coverage", count(rated), count(total))
    }

    func performanceAmountStatus(_ status: String) -> String {
        switch status {
        case "complete": text(.complete)
        case "partial": text(.knownAmount)
        default: text(.unavailable)
        }
    }

    func performanceRateReason(_ code: String?, rated: Int, total: Int) -> String {
        if let code {
            return performanceLabel("rateReason", code, fallback: performance("rateUnavailable"))
        }
        if total > 0, rated < total { return performance("rateReason.insufficient_rate_coverage") }
        return performance("rateUnavailable")
    }
}

@MainActor
final class ReturnAnalysisNavigation: ObservableObject {
    func captureVisit() -> NavigationVisit {
        return NavigationVisit(.analysis(.returns, self.query),
            owner: self, snapshot: VisitSnapshot(self, \.query, \.mode, \.trendDisplay, \.month, \.yearView,
                                        \.selectedDay, \.trendDay, \.contribution, \.shortcut, \.scrollID))
    }

    enum Mode: String, CaseIterable {
        case period, calendar
    }

    struct Handoff {
        let query: AssetChangesQuery
        var returnType: String?
    }

    struct VersionedSummary {
        let revision: Int
        let result: ReturnAnalysisCalendarResult
    }

    @Published var context: ReturnAnalysisContext?
    @Published var query = AssetChangesQuery(from: "", to: "")
    @Published var mode = Mode.period
    @Published var trendDisplay = "cumulative_amount"
    @Published var month = ""
    @Published var yearView = false
    @Published var selectedDay: String?
    @Published var trendDay: String?
    @Published var contribution = ReturnContributionSelection()
    @Published var shortcut: String?
    @Published var scrollID: String?
    @Published private(set) var hasAppliedRange = false
    @Published var summaryRevision = 0
    @Published var summaryRead = KeyedRead<AssetChangesQuery, Int, VersionedSummary>()
    @Published var trendRead = KeyedRead<ReturnAnalysisTrend.Query, Int, ReturnAnalysisTrendResult>()
    @Published var contributionRead = KeyedRead<ReturnAnalysisContribution.Request, Int, ReturnAnalysisContributionResult>()
    @Published var periodSources: ReturnAnalysisPeriodSources?

    private var paths: LedgerPaths?
    private var pendingAccount: AssetChangesQuery?
    private var pending: Handoff?

    var scopeReady: Bool { query.scopeKind == "household" || query.scopeId != nil }

    var calendarQuery: AssetChangesQuery { query.calendarScope }

    var readyQuery: AssetChangesQuery? {
        guard let catalog = context?.catalog, scopeReady,
              !query.from.isEmpty, query.from >= catalog.originDate, query.from <= query.to,
              query.to <= catalog.lastClosedDate else { return nil }
        return query
    }

    func prepare(_ paths: LedgerPaths) {
        guard self.paths != paths else { return }
        self.paths = paths
        context = nil
        summaryRead = .init()
        trendRead = .init()
        contributionRead = .init()
        periodSources = nil
        query = pendingAccount ?? AssetChangesQuery(from: "", to: "")
        mode = .period
        trendDisplay = "cumulative_amount"
        month = ""
        yearView = false
        selectedDay = nil
        trendDay = nil
        contribution = ReturnContributionSelection()
        shortcut = nil
        scrollID = nil
        hasAppliedRange = false
    }

    func update(_ refreshed: ReturnAnalysisContext) {
        context = refreshed
        if let pendingAccount {
            self.pendingAccount = nil
            if let instrument = pendingAccount.instrumentId {
                openInstrument(instrument)
            } else if let account = pendingAccount.scopeId {
                openAccount(account, range: pendingAccount.range)
            }
            return
        }
        if let pending {
            self.pending = nil
            apply(pending)
            return
        }
        if query.from.isEmpty, !hasAppliedRange { setRange(refreshed.catalog.defaultRange) }
        if month.isEmpty { month = query.to.isEmpty ? refreshed.defaultMonth : String(query.to.prefix(7)) }
    }

    func openAccount(_ id: String, range: WealthHistoryRange?) {
        pending = nil
        let scoped = AssetChangesQuery.account(id, range: range, context: context?.catalog)
        apply(.init(query: scoped))
        contribution = ReturnContributionSelection()
        hasAppliedRange = !scoped.from.isEmpty
        if context == nil { pendingAccount = scoped }
    }

    func openInstrument(_ id: String) {
        pending = nil
        let dates = context?.catalog.defaultRange
        let scoped = AssetChangesQuery(from: dates?.from ?? "", to: dates?.to ?? "", instrumentId: id)
        apply(.init(query: scoped))
        contribution = ReturnContributionSelection()
        hasAppliedRange = dates != nil
        if context == nil { pendingAccount = scoped }
    }

    func open(_ handoff: Handoff) {
        pendingAccount = nil
        if context != nil { apply(handoff) }
        else { pending = handoff }
    }

    private func apply(_ handoff: Handoff) {
        query = handoff.query
        hasAppliedRange = true
        month = String(handoff.query.to.prefix(7))
        shortcut = nil
        selectedDay = nil
        trendDay = nil
        mode = .period
        if let returnType = handoff.returnType {
            contribution.returnType = returnType
            contribution.row = nil
            scrollID = "return-contribution"
        } else {
            scrollID = "return-heading"
        }
    }

    func setRange(_ range: WealthHistoryRange?) {
        var next = query
        next.from = range?.from ?? ""
        next.to = range?.to ?? ""
        query = next
    }

    func changeToolbarRange(_ range: WealthHistoryRange?) {
        hasAppliedRange = range != nil
        setRange(range ?? context?.catalog.defaultRange)
    }

    func analyzeCalendarPeriod(_ range: WealthHistoryRange) {
        hasAppliedRange = true
        setRange(range)
        shortcut = nil
        mode = .period
        scrollID = "return-heading"
    }

    func showCalendarMonth(_ cursor: String) {
        month = cursor
        selectedDay = nil
    }

    func reset() {
        hasAppliedRange = false
        query = AssetChangesQuery(from: context?.catalog.defaultFrom ?? "", to: context?.catalog.defaultTo ?? "")
        shortcut = nil
    }
}

struct ReturnAnalysisScreen: View {
    let paths: LedgerPaths?
    let strings: AppLocalization
    let weekStart: String
    @ObservedObject var navigation: ReturnAnalysisNavigation
    let openAssetChanges: (AssetChangesQuery) -> Void
    let openLedger: (ReturnAnalysisContributionItem.HistoryHint) -> Void
    let openMaintenance: (WealthHistoryRange) -> Void

    private struct SummaryRequest: Equatable {
        let query: AssetChangesQuery?
        let revision: Int
    }

    private struct DayInspection: Identifiable {
        let date: String
        let query: AssetChangesQuery

        var id: String { date }
    }

    @Environment(\.themePalette) private var palette
    @State private var contextFailed = false
    @State private var calendarBounds = ReturnCalendarTask.Read<ReturnAnalysisCalendarBounds>()
    @State private var calendarGrid = ReturnCalendarTask.Read<ReturnCalendarPage>()
    @State private var calendarSummary = ReturnCalendarTask.Read<ReturnAnalysisCalendarResult>()
    @State private var gridAttemptedForBounds: ReturnCalendarTask?
    @State private var boundsRetry = 0
    @State private var gridRetry = 0
    @State private var summaryRetry = 0
    @State private var revision = 0
    @State private var loading = false
    @State private var filtersOpen = false
    @State private var dayInspection: DayInspection?
    @State private var pendingAssetChange: AssetChangesQuery?

    private var summaryRevision: Int { navigation.summaryRevision }

    private var summaryRequest: SummaryRequest {
        .init(query: navigation.mode == .period ? navigation.readyQuery : nil, revision: summaryRevision)
    }

    private var currentCalendarCursor: String {
        guard let context = navigation.context else { return navigation.month }
        return navigation.month.isEmpty ? context.defaultMonth : navigation.month
    }

    private var calendarRequest: ReturnCalendarRequest? {
        guard let paths, let context = navigation.context, navigation.mode == .calendar,
              navigation.scopeReady, context.catalog.originDate <= context.catalog.lastClosedDate else { return nil }
        return ReturnCalendarRequest(paths: paths, query: navigation.calendarQuery,
                                     cursor: currentCalendarCursor,
                                     weekStart: weekStart == "sunday" ? "sunday" : "monday",
                                     yearView: navigation.yearView)
    }

    private var boundsTask: ReturnCalendarTask? {
        calendarRequest.map { .init(request: $0, revision: summaryRevision, retry: boundsRetry) }
    }

    private var currentCalendarBounds: ReturnAnalysisCalendarBounds? {
        boundsTask?.value(in: calendarBounds)
    }

    private var calendarPeriodRange: WealthHistoryRange? {
        navigation.yearView ? currentCalendarBounds?.year : currentCalendarBounds?.month
    }

    private var gridTask: ReturnCalendarTask? {
        guard currentCalendarBounds != nil else { return nil }
        return calendarRequest.map { .init(request: $0, revision: summaryRevision, retry: gridRetry) }
    }

    private var calendarSummaryTask: ReturnCalendarTask? {
        // The bridge serializes reads. Give the first grid attempt the queue
        // before the summary, and keep the summary running during grid retries.
        guard !navigation.yearView, calendarPeriodRange != nil, let boundsTask,
              gridAttemptedForBounds == boundsTask else { return nil }
        return calendarRequest.map { .init(request: $0, revision: summaryRevision, retry: summaryRetry) }
    }

    private var visibleCalendarPage: ReturnCalendarPage? { gridTask?.value(in: calendarGrid) }

    private var visibleCalendarSummary: ReturnAnalysisCalendarResult? {
        navigation.yearView ? visibleCalendarPage?.grid : calendarSummaryTask?.value(in: calendarSummary)
    }

    var body: some View {
        Group {
            if let paths {
                content(paths)
                    .task(id: revision) { await loadContext(paths) }
                    .task(id: summaryRequest) {
                        await loadSummary(paths, summaryRequest)
                    }
                    .task(id: boundsTask) { [task = boundsTask] in
                        guard let task else { return }
                        await task.load($calendarBounds, current: { boundsTask }) {
                            let request = task.request
                            return try await ReturnAnalysisClient.calendarBounds(request.paths, request.query,
                                                                                cursor: request.cursor, weekStart: request.weekStart)
                        }
                    }
                    .task(id: gridTask) { [task = gridTask] in
                        guard let task, let boundsTask, let bounds = currentCalendarBounds else { return }
                        await task.load($calendarGrid, current: { gridTask }) {
                            try await loadCalendarGrid(task.request, bounds: bounds)
                        }
                        guard !Task.isCancelled, task == gridTask else { return }
                        gridAttemptedForBounds = boundsTask
                    }
                    .task(id: calendarSummaryTask) { [task = calendarSummaryTask] in
                        guard let task, let range = calendarPeriodRange else { return }
                        await task.load($calendarSummary, current: { calendarSummaryTask }) {
                            try await readCalendar(task.request, query: calendarQuery(task.request, range: range))
                        }
                    }
                    .onLedgerInvalidation(paths, scope: .reports) { revision += 1 }
                    .sheet(isPresented: $filtersOpen) {
                        if let context = navigation.context {
                            AssetChangesFilters(query: $navigation.query, context: context.catalog, strings: strings,
                                                reset: navigation.reset, done: { filtersOpen = false },
                                                cashTitle: strings.performance("includeCash"))
                        }
                    }
                    .sheet(item: $dayInspection, onDismiss: {
                        if let pendingAssetChange {
                            self.pendingAssetChange = nil
                            openAssetChanges(pendingAssetChange)
                        }
                    }) { day in
                        if let catalog = navigation.context?.catalog {
                            ReturnDayInspector(paths: paths, query: day.query, date: day.date, strings: strings, catalog: catalog,
                                               openChanges: {
                                                   var linked = day.query
                                                   linked.from = day.date
                                                   linked.to = day.date
                                                   pendingAssetChange = linked
                                                   dayInspection = nil
                                               }, dismiss: { dayInspection = nil })
                        }
                    }
            } else {
                ProductStateView(title: strings.text(.ledgerUnconfigured), symbol: "folder",
                                 detail: strings.text(.ledgerUnconfiguredDetail)) {}
            }
        }
        .mainPage(strings: strings, filters: appliedFilters, clearFilters: clearScopeFilters) {
            if let context = navigation.context {
                if navigation.mode == .period {
                    rangePicker(context)
                } else {
                    PageActionLayout { compact in
                        calendarToolbarControls(context, compact: compact)
                    }
                }
                PageFilterButton(strings: strings, count: appliedFilters.count, id: "return-analysis-filters") {
                    filtersOpen = true
                }
            }
            PageRefreshButton(title: strings.performance("refresh"), id: "return-analysis-refresh") { revision += 1 }
                .disabled(paths == nil || loading)
        }
    }

    private var appliedFilters: [AppliedPageFilter] {
        guard let context = navigation.context?.catalog else { return [] }
        return analysisPageFilters($navigation.query, context: context, strings: strings, cashTitle: strings.performance("includeCash"))
    }

    private func clearScopeFilters() {
        navigation.query = AssetChangesQuery(from: navigation.query.from, to: navigation.query.to)
    }

    private func content(_ paths: LedgerPaths) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if contextFailed {
                    ReturnAnalysisRetry(title: strings.performance("calendarError"), strings: strings) { revision += 1 }
                }
                if let context = navigation.context {
                    topModeBar(context)
                    if navigation.mode == .period {
                        periodContent(paths, context: context)
                    } else {
                        calendarContent(context)
                    }
                } else if !contextFailed {
                    ProgressView(strings.performance("loading")).frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(MainPageLayout.inset)
        }
        .scrollPosition(id: $navigation.scrollID, anchor: .top)
        .accessibilityIdentifier("return-analysis-page")
    }

    @ViewBuilder
    private func periodContent(_ paths: LedgerPaths, context: ReturnAnalysisContext) -> some View {
        if let query = navigation.readyQuery {
            if let loadedSummary = navigation.summaryRead.retainedValue(for: query) {
                let sources = navigation.periodSources?.items(for: query, summaryRevision: loadedSummary.revision)
                overview(loadedSummary.result, title: strings.performance("periodResult"),
                         winLoss: nil, sources: sources)
            } else if !navigation.summaryRead.failed(for: query, revision: summaryRevision) {
                ProgressView(strings.performance("loading")).frame(maxWidth: .infinity, minHeight: 115)
            }
            if navigation.summaryRead.failed(for: query, revision: summaryRevision) {
                ReturnAnalysisRetry(title: strings.performance("summaryError"), strings: strings) { navigation.summaryRevision += 1 }
            }
            ReturnAnalysisTrend(paths: paths, query: query, strings: strings, revision: summaryRevision,
                                display: $navigation.trendDisplay, selectedDay: $navigation.trendDay,
                                read: $navigation.trendRead,
                                openDay: { openDay($0, query) },
                                onSources: { loadedQuery, loadedRevision, items in
                                    navigation.periodSources = ReturnAnalysisPeriodSources(query: loadedQuery, revision: loadedRevision, items: items)
                                })
            ReturnAnalysisContribution(paths: paths, query: query, strings: strings, catalog: context.catalog,
                                       revision: summaryRevision, selection: $navigation.contribution,
                                       read: $navigation.contributionRead,
                                       openLedger: openLedger)
        } else {
            empty(context.catalog)
        }
    }

    @ViewBuilder
    private func calendarContent(_ context: ReturnAnalysisContext) -> some View {
        if navigation.scopeReady && context.catalog.originDate <= context.catalog.lastClosedDate {
            if let periodSummary = visibleCalendarSummary {
                let periodTitle = ReturnCalendarPage.periodTitle(cursor: currentCalendarCursor,
                                                                 yearView: navigation.yearView, strings: strings)
                overview(periodSummary,
                         title: strings.performance("calendarSummaryTitle", periodTitle),
                         winLoss: calendarWinLoss(periodSummary), sources: nil)
            } else if !navigation.yearView && calendarPeriodRange != nil {
                SectionPanel {
                    if calendarSummaryTask?.failed(in: calendarSummary) == true {
                        ReturnAnalysisRetry(title: strings.performance("calendarSummaryLoadError"), strings: strings) {
                            summaryRetry += 1
                        }
                        .accessibilityIdentifier("return-calendar-summary-error")
                    } else {
                        ProgressView(strings.performance("loading"))
                            .accessibilityIdentifier("return-calendar-summary-loading")
                    }
                }
            }
            let failedBounds = boundsTask?.failed(in: calendarBounds) == true
            ReturnAnalysisCalendar(page: visibleCalendarPage,
                                   failed: failedBounds || gridTask?.failed(in: calendarGrid) == true,
                                   strings: strings, context: context,
                                   selectedDay: $navigation.selectedDay,
                                   showMonth: navigation.showCalendarMonth,
                                   exitYearView: { navigation.yearView = false },
                                   retry: {
                                       if failedBounds { boundsRetry += 1 }
                                       else { gridRetry += 1 }
                                   },
                                   openDay: { date, query in openDay(date, query) })
        } else {
            empty(context.catalog)
        }
    }

    private func calendarWinLoss(_ summary: ReturnAnalysisCalendarResult) -> String? {
        let items: [any ReturnAnalysisObservation] = navigation.yearView ? (summary.months ?? []) : (summary.cells ?? [])
        var positive = 0
        var negative = 0
        for item in items {
            guard let amount = item.returnAmount?.amount else { continue }
            let direction = MoneyText.direction(of: amount)
            if direction > 0 { positive += 1 }
            else if direction < 0 { negative += 1 }
        }
        guard positive + negative > 0 else { return nil }
        return strings.performance(navigation.yearView ? "calendarWinLossMonths" : "calendarWinLoss",
                                   strings.count(positive), strings.count(negative))
    }

    private func topModeBar(_ context: ReturnAnalysisContext) -> some View {
        let subtitle = modeSubtitle(context)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                modePicker.fixedSize()
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("return-analysis-scope")
                Spacer(minLength: 8)
                HStack(spacing: 6) { contextualActions(context) }
                    .controlSize(.small)
                    .fixedSize()
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    modePicker.fixedSize()
                    Spacer(minLength: 4)
                    HStack(spacing: 6) { contextualActions(context) }
                        .controlSize(.small)
                }
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("return-analysis-scope")
            }
        }
        .id("return-heading")
    }

    private func modeSubtitle(_ context: ReturnAnalysisContext) -> String {
        let base = scopeDescription(navigation.query, catalog: context.catalog)
        if navigation.mode == .calendar, let range = calendarPeriodRange {
            return base + " · " + strings.assetPeriod(range)
        }
        return base
    }

    @ViewBuilder
    private func contextualActions(_ context: ReturnAnalysisContext) -> some View {
        if navigation.mode == .period, let query = navigation.readyQuery {
            Button {
                openAssetChanges(query)
            } label: {
                Label(strings.performance("viewAssetChanges"), systemImage: "arrow.left.arrow.right")
            }
            .accessibilityIdentifier("return-analysis-to-asset")
            if let summary = navigation.summaryRead.retainedValue(for: query), (summary.result.summary.missingValuationDays ?? 0) > 0 {
                Button(strings.asset("reviewData")) { openMaintenance(query.range) }
                    .accessibilityIdentifier("return-analysis-to-maintenance")
            }
        } else if navigation.mode == .calendar {
            let period = calendarPeriodRange
            Button {
                if let period { navigation.analyzeCalendarPeriod(period) }
            } label: {
                Label(strings.performance(navigation.yearView ? "calendarAnalyzeYear" : "calendarAnalyzeMonth"),
                      systemImage: "chart.xyaxis.line")
            }
            .disabled(period == nil)
            .accessibilityIdentifier("return-calendar-use-period")
            if let period {
                Button {
                    var linked = navigation.query
                    linked.from = period.from
                    linked.to = period.to
                    openAssetChanges(linked)
                } label: {
                    Label(strings.performance("viewAssetChanges"), systemImage: "arrow.left.arrow.right")
                }
                .accessibilityIdentifier("return-analysis-to-asset")
            }
            if let period, let summary = visibleCalendarSummary,
               (summary.summary.missingValuationDays ?? 0) > 0 {
                Button(strings.asset("reviewData")) { openMaintenance(period) }
                    .accessibilityIdentifier("return-analysis-to-maintenance")
            }
        }
    }

    private func scopeDescription(_ query: AssetChangesQuery, catalog: AssetChangesContext) -> String {
        let scope = switch query.scopeKind {
        case "account": query.scopeId.flatMap(catalog.accountName) ?? strings.asset("scope.account")
        case "instrument": query.scopeId.flatMap(catalog.displayName(forInstrument:)) ?? strings.asset("scope.instrument")
        default: strings.asset("scope.household")
        }
        let member = catalog.members.first(where: { $0.id == query.memberId })?.name
        let values = [
            scope, strings.performance(query.includeCash ? "cashIncluded" : "cashExcluded"),
            query.accountId.flatMap(catalog.accountName), query.instrumentId.flatMap(catalog.displayName(forInstrument:)),
            query.currency, query.assetClass.map(strings.assetClass), member,
        ]
        return values.compactMap { $0 }.joined(separator: " · ")
    }

    private func rangePicker(_ context: ReturnAnalysisContext) -> some View {
        let catalog = context.catalog
        return ClosedLedgerPeriodControl(context: catalog, range: navigation.query.range, presets: catalog.presets ?? [],
                                         strings: strings, accessibilityID: "return-analysis-range",
                                         title: strings.performance("analysisRange"),
                                         selectedShortcut: $navigation.shortcut, presetTitle: { preset in
            strings.performanceLabel("preset", preset.key, fallback:
                strings.assetLabel("preset", preset.key, fallback: strings.assetPeriod(preset.range)))
        }, apply: navigation.changeToolbarRange)
    }

    @ViewBuilder
    private func calendarToolbarControls(_ context: ReturnAnalysisContext, compact: Bool) -> some View {
        let cursor = currentCalendarCursor
        let previous = boundsTask?.moveTarget(in: calendarBounds, forward: false)
        let next = boundsTask?.moveTarget(in: calendarBounds, forward: true)
        let title = ReturnCalendarPage.periodTitle(cursor: cursor, yearView: navigation.yearView, strings: strings)

        Button {
            if let target = boundsTask?.moveTarget(in: calendarBounds, forward: false) { navigation.showCalendarMonth(target) }
        } label: {
            PageActionLabel(title: strings.performance("calendarPrevious"), symbol: "chevron.left", iconOnly: true)
        }
        .disabled(previous == nil)
        .help(strings.performance("calendarPrevious"))
        .accessibilityIdentifier("return-calendar-previous")

        Text(title)
            .font(.callout.weight(.semibold))
            .monospacedDigit()
            .padding(.horizontal, 4)
            .accessibilityIdentifier("return-calendar-title")

        Button {
            if let target = boundsTask?.moveTarget(in: calendarBounds, forward: true) { navigation.showCalendarMonth(target) }
        } label: {
            PageActionLabel(title: strings.performance("calendarNext"), symbol: "chevron.right", iconOnly: true)
        }
        .disabled(next == nil)
        .help(strings.performance("calendarNext"))
        .accessibilityIdentifier("return-calendar-next")

        if !compact {
            Button(strings.performance("calendarToday")) {
                navigation.showCalendarMonth(context.defaultMonth)
            }
            .disabled(cursor == context.defaultMonth)
            .accessibilityIdentifier("return-calendar-today")
        }

        GlassSegmentedPicker(title: strings.performance("calendarPeriod"), selection: $navigation.yearView,
                             options: [false, true], accessibilityID: "return-calendar-period") {
            strings.catalog($0 ? "catalog.calendar.year" : "catalog.calendar.month")
        }
        .fixedSize()
    }

    private var modePicker: some View {
        GlassSegmentedPicker(title: strings.performance("view"), selection: $navigation.mode,
                             options: ReturnAnalysisNavigation.Mode.allCases, accessibilityID: "return-analysis-mode") {
            strings.performance("mode." + $0.rawValue)
        }
        .id("return-views")
    }

    private func overview(_ result: ReturnAnalysisCalendarResult, title: String,
                          winLoss: String?, sources: [ReturnAnalysisSource]?) -> some View {
        let summary = result.summary
        let verified = result.status == "ok" && summary.amountStatus == "complete" &&
            summary.returnRate != nil && summary.ratedDays == summary.totalDays
        let tone: ProductTone = verified ? .success : .warning
        let statusCode = verified ? "ok" : summary.returnAmount == nil ? "unavailable" : "partial"
        let amountDetail = summary.returnAmount == nil ? strings.text(.unavailable) : nil
        let rateDetail = summary.returnRate == nil
            ? strings.performanceRateReason(summary.rateMissingReason ?? result.rateMissingReason, rated: summary.ratedDays, total: summary.totalDays)
            : (summary.ratedDays < summary.totalDays ? strings.performance("linkedRatedDays") : nil)
        let endingValue = summary.endingInvestedValue ?? summary.estimatedEndingInvestedValue
        let endingProvisional = summary.endingInvestedValue == nil && summary.estimatedEndingInvestedValue != nil

        return SectionPanel(style: .prominent) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                    coverageBadge(statusCode, tone: tone)
                    Spacer(minLength: 8)
                    if let winLoss {
                        Text(winLoss)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .accessibilityIdentifier("return-calendar-win-loss")
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        headlineMetric(strings.performance("returnRate"), strings.performanceRate(summary.returnRate),
                                       help: summary.returnRate, detail: rateDetail, id: "rate",
                                       tone: MoneyText.changeTone(for: summary.returnRate))
                        headlineMetric(strings.performance("returnAmount"), strings.assetAmount(summary.returnAmount, signed: true, style: .compact),
                                       help: summary.returnAmount?.exactDescription, detail: amountDetail, id: "amount",
                                       copyAmount: summary.returnAmount,
                                       useAmountHierarchy: true, tone: MoneyText.changeTone(summary.returnAmount))
                        secondaryMetric(strings.performance("beginning"), money: summary.beginningInvestedValue,
                                        provisional: false, id: "return-analysis-invested-beginning")
                        secondaryMetric(strings.performance("ending"), money: endingValue,
                                        provisional: endingProvisional, id: "return-analysis-invested-ending")
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 10) {
                            headlineMetric(strings.performance("returnRate"), strings.performanceRate(summary.returnRate),
                                           help: summary.returnRate, detail: rateDetail, id: "rate",
                                           tone: MoneyText.changeTone(for: summary.returnRate))
                            headlineMetric(strings.performance("returnAmount"), strings.assetAmount(summary.returnAmount, signed: true, style: .compact),
                                           help: summary.returnAmount?.exactDescription, detail: amountDetail, id: "amount",
                                           copyAmount: summary.returnAmount,
                                           useAmountHierarchy: true, tone: MoneyText.changeTone(summary.returnAmount))
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        HStack(alignment: .top, spacing: 10) {
                            secondaryMetric(strings.performance("beginning"), money: summary.beginningInvestedValue,
                                            provisional: false, id: "return-analysis-invested-beginning")
                            secondaryMetric(strings.performance("ending"), money: endingValue,
                                            provisional: endingProvisional, id: "return-analysis-invested-ending")
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        compactMetric(strings.performance("returnRate"), strings.performanceRate(summary.returnRate),
                                      help: summary.returnRate, detail: rateDetail, id: "rate",
                                      tone: MoneyText.changeTone(for: summary.returnRate))
                        compactMetric(strings.performance("returnAmount"), strings.assetAmount(summary.returnAmount, signed: true, style: .compact),
                                      help: summary.returnAmount?.exactDescription, detail: amountDetail, id: "amount",
                                      tone: MoneyText.changeTone(summary.returnAmount))
                        compactInvestedRow(strings.performance("beginning"), money: summary.beginningInvestedValue,
                                           provisional: false, id: "return-analysis-invested-beginning")
                        compactInvestedRow(strings.performance("ending"), money: endingValue,
                                           provisional: endingProvisional, id: "return-analysis-invested-ending")
                    }
                }
                if let sources, !sources.isEmpty {
                    sourcesBar(sources)
                }
                if summary.ratedDays < summary.totalDays || result.valuationForced != nil || result.valuation == "native" {
                    HStack(spacing: 6) {
                        if summary.ratedDays < summary.totalDays {
                            Text(strings.performanceCoverage(summary.ratedDays, summary.totalDays))
                        }
                        Spacer(minLength: 6)
                        if !result.currency.isEmpty, result.valuationForced != nil || result.valuation == "native" {
                            Text(strings.performance(result.valuation == "native" ? "nativeValuation" : "baseValuation", result.currency))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("return-analysis-coverage")
                }
                if let days = summary.amountWithoutRateDays, days > 0 {
                    Text(strings.performance("unratedDays", strings.count(days)))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if result.valuationForced != nil {
                    Text(strings.performance("forcedValuation")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .id("return-analysis-summary")
        .accessibilityIdentifier("return-analysis-summary")
    }

    private func sourcesBar(_ sources: [ReturnAnalysisSource]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().opacity(0.6)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(strings.performance("sources"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    ForEach(sources) { source in
                        sourceChip(source)
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 6) {
                    ForEach(sources) { source in
                        sourceChip(source)
                    }
                }
            }
        }
        .accessibilityIdentifier("return-analysis-sources")
    }

    private func sourceChip(_ source: ReturnAnalysisSource) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(strings.performanceLabel("component", source.key, fallback: source.label))
                .font(.caption)
                .foregroundStyle(.secondary)
            strings.signedChangeAmount(source.amount, font: .financialAmount(.caption))
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func coverageBadge(_ status: String, tone: ProductTone) -> some View {
        if status != "ok" {
            StatusBadge(label: strings.performance("status." + status),
                        symbol: "exclamationmark.circle", tone: tone)
                .font(.caption)
        }
    }

    private func headlineMetric(_ name: String, _ value: String, help: String?, detail: String?, id: String, copyAmount: Money? = nil,
                                useAmountHierarchy: Bool = false, tone: ProductTone? = nil) -> some View {
        let amountView = Group {
            if useAmountHierarchy {
                FinancialAmountText(
                    formatted: value,
                    decimalSeparator: strings.decimalSeparator,
                    size: 26,
                    weight: .semibold,
                    tone: tone
                )
            } else {
                Text(value)
                    .font(.financialAmount(size: 26, weight: .semibold))
                    .financialValueTone(tone)
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .help(help ?? detail ?? name)
        return SectionPanel(style: .inset, fillHeight: true) {
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                if let copyAmount {
                    amountView.contextMenu {
                        Button(strings.catalog("catalog.charts.copyData")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(copyAmount.exactDescription, forType: .string)
                        }
                    }
                } else {
                    amountView.textSelection(.enabled)
                }
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("return-analysis-" + id)
    }

    private func secondaryMetric(_ label: String, money: Money?, provisional: Bool, id: String) -> some View {
        SectionPanel(style: .inset, fillHeight: true) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                FinancialAmountText(
                    formatted: strings.assetAmount(money),
                    decimalSeparator: strings.decimalSeparator,
                    size: 20,
                    weight: .semibold,
                    tone: nil
                )
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)
                if provisional {
                    Text(strings.text(.provisional))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    private func compactMetric(_ name: String, _ value: String, help: String?, detail: String?, id: String,
                               tone: ProductTone? = nil) -> some View {
        LabeledContent {
            Text(value).font(.financialAmount(.headline)).financialValueTone(tone).help(help ?? detail ?? name)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .accessibilityIdentifier("return-analysis-" + id)
    }

    private func compactInvestedRow(_ label: String, money: Money?, provisional: Bool, id: String) -> some View {
        DetailFactRow(label: label) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if provisional {
                    Text(strings.text(.provisional))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(strings.assetAmount(money))
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .textSelection(.enabled)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    private func empty(_ catalog: AssetChangesContext) -> some View {
        let emptyScope = !navigation.scopeReady
        let hasClosed = catalog.originDate <= catalog.lastClosedDate
        let detail = emptyScope ? strings.asset("chooseScopeHint") : hasClosed
            ? strings.performance("closedRangeHint") : strings.asset("firstDayHint")
        return ProductStateView(title: emptyScope ? strings.asset("chooseScope") : strings.performance("closedRange"),
                         symbol: emptyScope ? "line.3.horizontal.decrease.circle" : "calendar.badge.clock",
                         detail: detail) {
            if emptyScope { Button(strings.asset("filters")) { filtersOpen = true } }
        }
        .frame(maxWidth: .infinity, minHeight: 175)
        .accessibilityIdentifier("return-analysis-empty")
    }

    private func openDay(_ date: String, _ query: AssetChangesQuery) {
        let catalog = navigation.context?.catalog
        guard date >= query.from, date <= query.to, date <= (catalog?.lastClosedDate ?? "") else { return }
        navigation.selectedDay = date
        dayInspection = DayInspection(date: date, query: query)
    }

    private func loadContext(_ paths: LedgerPaths) async {
        navigation.prepare(paths)
        contextFailed = false
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let context = try await ReturnAnalysisClient.context(paths)
            try Task.checkCancellation()
            navigation.update(context)
            navigation.summaryRevision += 1
        } catch {
            if !Task.isCancelled { contextFailed = true }
        }
    }

    private func loadSummary(_ paths: LedgerPaths, _ request: SummaryRequest) async {
        guard let query = request.query, request == summaryRequest else { return }
        await ReportReadTask(scope: query, revision: request.revision, retry: 0).load($navigation.summaryRead) {
            let result = try await ReturnAnalysisClient.calendar(paths, query, cursor: String(query.to.prefix(7)))
            return ReturnAnalysisNavigation.VersionedSummary(revision: request.revision, result: result)
        }
    }

    private func loadCalendarGrid(_ request: ReturnCalendarRequest,
                                  bounds: ReturnAnalysisCalendarBounds) async throws -> ReturnCalendarPage {
        let query = (request.yearView ? bounds.year : bounds.grid).map { calendarQuery(request, range: $0) }
        let grid: ReturnAnalysisCalendarResult? = if let query { try await readCalendar(request, query: query) } else { nil }
        return ReturnCalendarPage(request: request, navigation: bounds, gridQuery: query, grid: grid)
    }

    private func calendarQuery(_ request: ReturnCalendarRequest, range: WealthHistoryRange) -> AssetChangesQuery {
        var query = request.query
        query.from = range.from
        query.to = range.to
        return query
    }

    private func readCalendar(_ request: ReturnCalendarRequest, query: AssetChangesQuery) async throws -> ReturnAnalysisCalendarResult {
        try await ReturnAnalysisClient.calendar(request.paths, query, cursor: "",
                                                granularity: request.yearView ? "month" : "day")
    }
}

struct ReturnAnalysisPeriodSources {
    let query: AssetChangesQuery
    let revision: Int
    let items: [ReturnAnalysisSource]

    func items(for query: AssetChangesQuery, summaryRevision: Int) -> [ReturnAnalysisSource]? {
        self.query == query && self.revision == summaryRevision ? items : nil
    }
}

struct ReturnAnalysisRetry: View {
    let title: String
    let strings: AppLocalization
    let retry: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Label(title, systemImage: "exclamationmark.circle").font(.callout.weight(.semibold))
            Spacer(minLength: 6)
            Button(strings.text(.retry), action: retry)
        }
        .padding(9)
    }
}
