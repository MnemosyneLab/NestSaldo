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
                                        \.trendDay, \.contribution, \.shortcut, \.scrollID))
    }

    enum Mode: String, CaseIterable {
        case calendar, trend, contribution
    }

    struct Handoff {
        let query: AssetChangesQuery
        var returnType: String?
    }

    @Published var context: ReturnAnalysisContext?
    @Published var query = AssetChangesQuery(from: "", to: "")
    @Published var mode = Mode.calendar
    @Published var trendDisplay = "cumulative_amount"
    @Published var month = ""
    @Published var yearView = false
    @Published var selectedDay: String?
    @Published var trendDay: String?
    @Published var contribution = ReturnContributionSelection()
    @Published var shortcut: String?
    @Published var scrollID: String?
    @Published private(set) var hasAppliedRange = false

    private var paths: LedgerPaths?
    private var pendingAccount: AssetChangesQuery?
    private var pending: Handoff?

    var scopeReady: Bool { query.scopeKind == "household" || query.scopeId != nil }

    var calendarQuery: AssetChangesQuery {
        guard !hasAppliedRange else { return query }
        var scope = query
        scope.from = ""
        scope.to = ""
        return scope
    }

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
        query = pendingAccount ?? AssetChangesQuery(from: "", to: "")
        mode = .calendar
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
        if query.from.isEmpty, !hasAppliedRange, mode != .calendar { setRange(refreshed.catalog.defaultRange) }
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
        if let returnType = handoff.returnType {
            contribution.returnType = returnType
            contribution.row = nil
            mode = .contribution
        } else {
            mode = .trend
        }
        scrollID = "return-heading"
    }

    func setRange(_ range: WealthHistoryRange?, synchronizeMonth: Bool = true) {
        var next = query
        next.from = range?.from ?? ""
        next.to = range?.to ?? ""
        guard next != query else { return }
        query = next
        guard synchronizeMonth else { return }
        if let range {
            month = String(range.to.prefix(7))
        } else if let context {
            month = context.defaultMonth
        }
    }

    func changeToolbarRange(_ range: WealthHistoryRange?) {
        hasAppliedRange = range != nil
        setRange(range ?? context?.catalog.defaultRange)
    }

    func selectCalendarRange(_ range: WealthHistoryRange) {
        hasAppliedRange = true
        setRange(range, synchronizeMonth: false)
        shortcut = nil
    }

    func showCalendarRange(_ range: WealthHistoryRange?) {
        guard !hasAppliedRange else { return }
        setRange(range, synchronizeMonth: false)
    }

    func leaveCalendar() {
        if query.from.isEmpty, !hasAppliedRange { setRange(context?.catalog.defaultRange) }
        if !query.from.isEmpty { hasAppliedRange = true }
    }

    func reset() {
        hasAppliedRange = false
        query = AssetChangesQuery(from: context?.catalog.defaultFrom ?? "", to: context?.catalog.defaultTo ?? "")
        month = context?.defaultMonth ?? ""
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

    @State private var contextFailed = false
    @State private var summaryFailed = false
    @State private var loadedSummary: ReturnAnalysisCalendarResult?
    @State private var summaryQuery: AssetChangesQuery?
    @State private var revision = 0
    @State private var summaryRevision = 0
    @State private var loading = false
    @State private var filtersOpen = false
    @State private var dayInspection: DayInspection?
    @State private var pendingAssetChange: AssetChangesQuery?

    var body: some View {
        Group {
            if let paths {
                content(paths)
                    .task(id: revision) { await loadContext(paths) }
                    .task(id: SummaryRequest(query: navigation.readyQuery, revision: summaryRevision)) {
                        await loadSummary(paths, navigation.readyQuery)
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .externalMCPLedgerChanged)) { _ in revision += 1 }
                    .onChange(of: navigation.mode) { previous, _ in
                        if previous == .calendar { navigation.leaveCalendar() }
                    }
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
                rangePicker(context)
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
                    heading(context.catalog)
                    if let query = navigation.readyQuery {
                        if summaryQuery == query, let loadedSummary {
                            overview(loadedSummary, query: query)
                        } else if !summaryFailed {
                            ProgressView(strings.performance("loading")).frame(maxWidth: .infinity, minHeight: 115)
                        }
                        if summaryFailed {
                            ReturnAnalysisRetry(title: strings.performance("summaryError"), strings: strings) { summaryRevision += 1 }
                        }
                    }
                    if navigation.scopeReady && context.catalog.originDate <= context.catalog.lastClosedDate {
                        modePicker
                        if navigation.mode == .calendar {
                            ReturnAnalysisCalendar(paths: paths, query: navigation.calendarQuery, strings: strings, context: context,
                                                   revision: summaryRevision, weekStart: weekStart,
                                                   month: $navigation.month, yearView: $navigation.yearView,
                                                   selectedDay: $navigation.selectedDay,
                                                   applyRange: navigation.selectCalendarRange, displayRange: navigation.showCalendarRange,
                                                   openDay: { date, query in openDay(date, query) })
                        } else if let query = navigation.readyQuery {
                            individualView(paths, query: query, context: context)
                        } else {
                            empty(context.catalog)
                        }
                    } else {
                        empty(context.catalog)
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

    private func heading(_ catalog: AssetChangesContext) -> some View {
        let query = navigation.query
        return VStack(alignment: .leading, spacing: 5) {
            if !query.from.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text(strings.assetPeriod(query.range)).font(.headline)
                        .accessibilityIdentifier("return-analysis-period")
                    Spacer(minLength: 5)
                    Text(strings.asset("closedPeriod"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(scopeDescription(query, catalog: catalog)).font(.callout).foregroundStyle(.secondary)
                .accessibilityIdentifier("return-analysis-scope")
        }
        .id("return-heading")
    }

    private func scopeDescription(_ query: AssetChangesQuery, catalog: AssetChangesContext) -> String {
        let scope = switch query.scopeKind {
        case "account": query.scopeId.flatMap(catalog.accountName) ?? strings.asset("scope.account")
        case "instrument": query.scopeId.flatMap(catalog.instrumentName) ?? strings.asset("scope.instrument")
        default: strings.asset("scope.household")
        }
        let member = catalog.members.first(where: { $0.id == query.memberId })?.name
        let values = [
            scope, strings.performance(query.includeCash ? "cashIncluded" : "cashExcluded"),
            query.accountId.flatMap(catalog.accountName), query.instrumentId.flatMap(catalog.instrumentName),
            query.currency, query.assetClass.map(strings.assetClass), member,
        ]
        return values.compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private func rangePicker(_ context: ReturnAnalysisContext) -> some View {
        let catalog = context.catalog
        if let dates = catalog.calendar, let first = dates.day(catalog.originDate),
           let last = dates.day(catalog.lastClosedDate), first <= last {
            let range = Binding<LedgerDayRange?> {
                catalog.localRange(navigation.query.range)
            } set: { value in
                navigation.changeToolbarRange(value.map { .init(from: dates.label($0.start), to: dates.label($0.end)) })
            }
            let source = navigation.mode == .trend ? context.trendPresets : catalog.presets ?? []
            let shortcuts: [LedgerDateRangePicker.Shortcut] = source.compactMap { preset in
                guard let period = catalog.localRange(preset.range) else { return nil }
                let title = strings.performanceLabel("preset", preset.key, fallback:
                    strings.assetLabel("preset", preset.key, fallback: strings.assetPeriod(preset.range)))
                return .init(id: preset.key, title: title, range: period, width: preset.width)
            }
            LedgerDateRangePicker(title: strings.asset("period"), selection: range, dates: dates, referenceDay: last,
                                  strings: strings, accessibilityID: "return-analysis-range",
                                  allowedDays: first...last, maximumDays: catalog.maxDays, shortcuts: shortcuts,
                                  selectedShortcut: $navigation.shortcut)
        }
    }

    private var modePicker: some View {
        GlassSegmentedPicker(title: strings.performance("view"), selection: $navigation.mode,
                             options: ReturnAnalysisNavigation.Mode.allCases, accessibilityID: "return-analysis-mode") {
            strings.performance("mode." + $0.rawValue)
        }
        .id("return-views")
    }

    @ViewBuilder
    private func individualView(_ paths: LedgerPaths, query: AssetChangesQuery, context: ReturnAnalysisContext) -> some View {
        switch navigation.mode {
        case .trend:
            ReturnAnalysisTrend(paths: paths, query: query, strings: strings, revision: summaryRevision,
                                display: $navigation.trendDisplay, selectedDay: $navigation.trendDay,
                                openDay: { openDay($0, query) })
        case .contribution:
            ReturnAnalysisContribution(paths: paths, query: query, strings: strings, catalog: context.catalog,
                                       revision: summaryRevision, selection: $navigation.contribution,
                                       openLedger: openLedger)
        case .calendar:
            EmptyView()
        }
    }

    private func overview(_ result: ReturnAnalysisCalendarResult, query: AssetChangesQuery) -> some View {
        let summary = result.summary
        let verified = result.status == "ok" && summary.amountStatus == "complete" &&
            summary.returnRate != nil && summary.ratedDays == summary.totalDays
        let tone: ProductTone = verified ? .success : .warning
        let statusCode = verified ? "ok" : summary.returnAmount == nil ? "unavailable" : "partial"
        let amountDetail = summary.amountStatus == "complete" ? nil : strings.performanceAmountStatus(summary.amountStatus)
        let rateDetail = summary.returnRate == nil
            ? strings.performanceRateReason(summary.rateMissingReason ?? result.rateMissingReason, rated: summary.ratedDays, total: summary.totalDays)
            : (summary.ratedDays < summary.totalDays ? strings.performance("linkedRatedDays") : nil)
        return SectionPanel {
            VStack(alignment: .leading, spacing: 11) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(strings.performance("periodResult")).font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 8)
                        coverageBadge(statusCode, tone: tone)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(strings.performance("periodResult")).font(.headline).accessibilityAddTraits(.isHeader)
                        coverageBadge(statusCode, tone: tone)
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 24) {
                        headlineMetric(strings.performance("returnRate"), strings.performanceRate(summary.returnRate),
                                       help: summary.returnRate, detail: rateDetail, id: "rate",
                                       tone: MoneyText.changeTone(for: summary.returnRate))
                        headlineMetric(strings.performance("returnAmount"), strings.assetAmount(summary.returnAmount, signed: true, style: .compact),
                                       help: summary.returnAmount?.exactDescription, detail: amountDetail, id: "amount",
                                       copyAmount: summary.returnAmount,
                                       font: .financialAmount(.title2), tone: MoneyText.changeTone(summary.returnAmount))
                    }
                    VStack(alignment: .leading, spacing: 9) {
                        compactMetric(strings.performance("returnRate"), strings.performanceRate(summary.returnRate),
                                      help: summary.returnRate, detail: rateDetail, id: "rate",
                                      tone: MoneyText.changeTone(for: summary.returnRate))
                        compactMetric(strings.performance("returnAmount"), strings.assetAmount(summary.returnAmount, signed: true, style: .compact),
                                      help: summary.returnAmount?.exactDescription, detail: amountDetail, id: "amount",
                                      tone: MoneyText.changeTone(summary.returnAmount))
                    }
                }
                HStack(spacing: 6) {
                    Text(strings.performanceCoverage(summary.ratedDays, summary.totalDays))
                    Spacer(minLength: 6)
                    if !result.currency.isEmpty {
                        Text(strings.performance(result.valuation == "native" ? "nativeValuation" : "baseValuation", result.currency))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("return-analysis-coverage")
                if let days = summary.missingValuationDays, days > 0 {
                    Label(strings.performance("missingDays", strings.count(days)), systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let days = summary.amountWithoutRateDays, days > 0 {
                    Text(strings.performance("unratedDays", strings.count(days)))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if result.valuationForced != nil {
                    Text(strings.performance("forcedValuation")).font(.caption).foregroundStyle(.secondary)
                }
                DisclosureGroup(strings.performance("openingAndClosing")) {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent(strings.performance("beginning"), value: strings.assetAmount(summary.beginningInvestedValue))
                            .accessibilityIdentifier("return-analysis-invested-beginning")
                        LabeledContent(strings.performance("ending"), value: strings.assetAmount(summary.endingInvestedValue))
                            .accessibilityIdentifier("return-analysis-invested-ending")
                    }
                    .font(.callout).monospacedDigit()
                    .padding(.top, 5)
                }
                .font(.callout)
                .disclosureIdentifier("return-analysis-invested-values")
                if navigation.mode == .calendar, let contributors = result.topContributors, !contributors.isEmpty {
                    DisclosureGroup(strings.performance("contributors")) {
                        VStack(alignment: .leading, spacing: 6) {
                            AlternatingRows(contributors) { contributor in
                                let label = navigation.context?.catalog.instrumentName(contributor.key) ??
                                    (contributor.key == "cash" ? strings.asset("cash") : contributor.label)
                                DetailFactRow(label: label) { strings.signedChangeAmount(contributor.amount) }
                            }
                        }
                        .font(.callout).monospacedDigit()
                        .padding(.top, 5)
                    }
                    .font(.callout)
                }
                ViewThatFits(in: .horizontal) {
                    HStack { summaryActions(result, query: query) }
                    VStack(alignment: .leading, spacing: 6) { summaryActions(result, query: query) }
                }
            }
        }
        .id("return-analysis-summary")
        .accessibilityIdentifier("return-analysis-summary")
    }

    private func coverageBadge(_ status: String, tone: ProductTone) -> some View {
        StatusBadge(label: strings.performance("status." + status),
                    symbol: status == "ok" ? "checkmark.circle" : "exclamationmark.circle", tone: tone)
            .font(.caption)
    }

    @ViewBuilder
    private func summaryActions(_ result: ReturnAnalysisCalendarResult, query: AssetChangesQuery) -> some View {
        Button {
            openAssetChanges(query)
        } label: {
            Label(strings.performance("viewAssetChanges"), systemImage: "arrow.left.arrow.right")
        }
        .accessibilityIdentifier("return-analysis-to-asset")
        if result.summary.missingValuationDays ?? 0 > 0 {
            Button(strings.asset("reviewData")) { openMaintenance(query.range) }
                .accessibilityIdentifier("return-analysis-to-maintenance")
        }
    }

    private func headlineMetric(_ name: String, _ value: String, help: String?, detail: String?, id: String, copyAmount: Money? = nil,
                                font: Font = .title2.weight(.semibold).monospacedDigit(), tone: ProductTone? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.callout).foregroundStyle(.secondary)
            let amount = Text(value).font(font).financialValueTone(tone)
                .help(help ?? detail ?? name)
            if let copyAmount {
                amount.contextMenu {
                    Button(strings.catalog("catalog.charts.copyData")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(copyAmount.exactDescription, forType: .string)
                    }
                }
            } else {
                amount.textSelection(.enabled)
            }
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("return-analysis-" + id)
    }

    private func compactMetric(_ name: String, _ value: String, help: String?, detail: String?, id: String,
                               tone: ProductTone? = nil) -> some View {
        LabeledContent {
            Text(value).font(.headline).monospacedDigit().financialValueTone(tone).help(help ?? detail ?? name)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .accessibilityIdentifier("return-analysis-" + id)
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
            summaryRevision += 1
        } catch {
            if !Task.isCancelled { contextFailed = true }
        }
    }

    private func loadSummary(_ paths: LedgerPaths, _ query: AssetChangesQuery?) async {
        summaryFailed = false
        guard let query else { return }
        do {
            let result = try await ReturnAnalysisClient.calendar(paths, query, cursor: String(query.to.prefix(7)))
            try Task.checkCancellation()
            guard query == navigation.readyQuery else { return }
            loadedSummary = result
            summaryQuery = query
        } catch {
            if !Task.isCancelled, query == navigation.readyQuery { summaryFailed = true }
        }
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

struct ReturnDayInspector: View {
    let paths: LedgerPaths
    let query: AssetChangesQuery
    let date: String
    let strings: AppLocalization
    let catalog: AssetChangesContext
    let openChanges: () -> Void
    let dismiss: () -> Void

    @State private var day: ReturnAnalysisDay?
    @State private var failed = false
    @State private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: strings.civilDate(date), subtitle: strings.performance("dayDetail")) {
                Button(strings.history("done"), action: dismiss)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("return-day-close")
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    if let day {
                        evidence(day)
                    } else if failed {
                        ReturnAnalysisRetry(title: strings.performance("dayError"), strings: strings) { revision += 1 }
                    } else {
                        ProgressView(strings.performance("loading"))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            Divider()
            Button(action: openChanges) {
                Label(strings.performance("viewDayChanges"), systemImage: "arrow.left.arrow.right")
            }
            .padding(16)
            .accessibilityIdentifier("return-day-to-asset")
        }
        .frame(minWidth: 340, idealWidth: 500, maxWidth: 565,
               minHeight: 310, idealHeight: 490, maxHeight: 585, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("return-day-inspector")
        .task(id: revision) { await load() }
    }

    @ViewBuilder
    private func evidence(_ day: ReturnAnalysisDay) -> some View {
        DetailFactRow(label: strings.performance("returnAmount")) {
            strings.signedChangeAmount(day.returnAmount)
                .accessibilityIdentifier("return-day-amount")
        }
        .padding(.horizontal, 5)
        if day.amountStatus != "complete" {
            Text(strings.performanceAmountStatus(day.amountStatus)).font(.caption).foregroundStyle(.secondary)
        }
        DetailFactRow(label: strings.performance("dailyRate")) {
            Text(strings.performanceRate(day.returnRate)).monospacedDigit()
                .financialValueTone(MoneyText.changeTone(for: day.returnRate))
                .help(day.returnRate ?? strings.text(.unavailable))
                .accessibilityIdentifier("return-day-rate")
        }
        .padding(.horizontal, 5)
        if day.returnRate == nil {
            Text(strings.performanceRateReason(day.rateMissingReason, rated: day.ratedDays, total: day.totalDays))
                .font(.caption).foregroundStyle(.secondary)
        }
        Text(strings.performanceCoverage(day.ratedDays, day.totalDays))
            .font(.caption).foregroundStyle(.secondary)
        if !day.currency.isEmpty {
            Text(strings.performance(day.valuation == "native" ? "nativeValuation" : "baseValuation", day.currency))
                .font(.caption).foregroundStyle(.secondary)
        }
        if day.valuationForced != nil {
            Text(strings.performance("forcedValuation")).font(.caption).foregroundStyle(.secondary)
        }
        Divider()
        Group {
            DetailFactRow(label: strings.performance("beginning")) {
                Text(strings.assetAmount(day.beginningInvestedValue))
            }
            DetailFactRow(label: strings.performance("ending")) {
                Text(strings.assetAmount(day.endingInvestedValue))
            }
        }
        .monospacedDigit()
        .padding(.horizontal, 5)
        if let components = day.composition, !components.isEmpty {
            Text(strings.performance("components")).font(.headline).accessibilityAddTraits(.isHeader)
            AlternatingRows(components) { value in
                let label = strings.performanceLabel("component", value.component, fallback: strings.performance("otherComponent"))
                DetailFactRow(label: label) { strings.signedChangeAmount(value.amount).monospacedDigit() }
            }
        }
        if let contributors = day.contributors, !contributors.isEmpty {
            Text(strings.performance("contributors")).font(.headline).accessibilityAddTraits(.isHeader)
            AlternatingRows(contributors) { value in
                let fallback = value.key == "cash" ? strings.asset("cash") : value.label
                let label = catalog.instrumentName(value.key) ?? catalog.accountName(value.key) ?? fallback
                DetailFactRow(label: label) { strings.signedChangeAmount(value.amount).monospacedDigit() }
            }
        }
        if let issues = day.issues, !issues.isEmpty {
            Text(strings.performance("issues")).font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(issues.indices, id: \.self) { idx in
                Label(strings.performanceLabel("status", issues[idx].status, fallback: strings.performance("rateUnavailable")),
                      systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
            }
        }
    }

    private func load() async {
        failed = false
        do {
            let result = try await ReturnAnalysisClient.day(paths, query, date: date)
            try Task.checkCancellation()
            day = result
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
