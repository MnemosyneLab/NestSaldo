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
    @State private var summaryRead = KeyedRead<AssetChangesQuery, Int, ReturnAnalysisCalendarResult>()
    @State private var revision = 0
    @State private var summaryRevision = 0
    @State private var loading = false
    @State private var filtersOpen = false
    @State private var dayInspection: DayInspection?
    @State private var pendingAssetChange: AssetChangesQuery?

    private var summaryRequest: SummaryRequest { .init(query: navigation.readyQuery, revision: summaryRevision) }

    var body: some View {
        Group {
            if let paths {
                content(paths)
                    .task(id: revision) { await loadContext(paths) }
                    .task(id: summaryRequest) {
                        await loadSummary(paths, summaryRequest)
                    }
                    .onLedgerInvalidation(paths, scope: .reports) { revision += 1 }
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
                        if let loadedSummary = summaryRead.retainedValue(for: query) {
                            overview(loadedSummary, query: query)
                        } else if !summaryRead.failed(for: query, revision: summaryRevision) {
                            ProgressView(strings.performance("loading")).frame(maxWidth: .infinity, minHeight: 115)
                        }
                        if summaryRead.failed(for: query, revision: summaryRevision) {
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

    private func rangePicker(_ context: ReturnAnalysisContext) -> some View {
        let catalog = context.catalog
        let source = navigation.mode == .trend ? context.trendPresets : catalog.presets ?? []
        return ClosedLedgerPeriodControl(context: catalog, range: navigation.query.range, presets: source,
                                         strings: strings, accessibilityID: "return-analysis-range",
                                         selectedShortcut: $navigation.shortcut, presetTitle: { preset in
            strings.performanceLabel("preset", preset.key, fallback:
                strings.assetLabel("preset", preset.key, fallback: strings.assetPeriod(preset.range)))
        }, apply: navigation.changeToolbarRange)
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
        return SectionPanel(style: .prominent) {
            VStack(alignment: .leading, spacing: 11) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(strings.performance("periodResult")).font(.headline).accessibilityAddTraits(.isHeader)
                            coverageBadge(statusCode, tone: tone)
                        }
                        Spacer(minLength: 8)
                        HStack(spacing: 6) { summaryActions(result, query: query) }
                            .controlSize(.small)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(strings.performance("periodResult")).font(.headline).accessibilityAddTraits(.isHeader)
                            Spacer(minLength: 8)
                            coverageBadge(statusCode, tone: tone)
                        }
                        HStack(spacing: 6) { summaryActions(result, query: query) }
                            .controlSize(.small)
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
                SectionPanel(style: .inset) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(strings.performance("openingAndClosing"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 16) {
                                investedValueCell(strings.performance("beginning"),
                                                  value: strings.assetAmount(summary.beginningInvestedValue),
                                                  id: "return-analysis-invested-beginning")
                                Divider().frame(height: 20)
                                investedValueCell(strings.performance("ending"),
                                                  value: strings.assetAmount(summary.endingInvestedValue),
                                                  id: "return-analysis-invested-ending")
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                investedValueCell(strings.performance("beginning"),
                                                  value: strings.assetAmount(summary.beginningInvestedValue),
                                                  id: "return-analysis-invested-beginning")
                                investedValueCell(strings.performance("ending"),
                                                  value: strings.assetAmount(summary.endingInvestedValue),
                                                  id: "return-analysis-invested-ending")
                            }
                        }
                    }
                }
                if navigation.mode == .calendar, let contributors = result.topContributors, !contributors.isEmpty {
                    SectionPanel(style: .inset) {
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 2) {
                                AlternatingRows(contributors) { contributor in
                                    let label = navigation.context?.catalog.instrumentName(contributor.key) ??
                                        (contributor.key == "cash" ? strings.asset("cash") : contributor.label)
                                    DetailFactRow(label: label) { strings.signedChangeAmount(contributor.amount) }
                                }
                            }
                            .font(.callout).monospacedDigit()
                            .padding(.top, 4)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(strings.performance("contributors"))
                                    .font(.callout.weight(.medium))
                                Spacer(minLength: 8)
                                Text(strings.count(contributors.count))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .disclosureIdentifier("return-analysis-contributors")
                    }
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
                                useAmountHierarchy: Bool = false, tone: ProductTone? = nil) -> some View {
        let amountView = Group {
            if useAmountHierarchy {
                FinancialAmountText(
                    formatted: value,
                    decimalSeparator: strings.decimalSeparator,
                    size: 28,
                    weight: .semibold,
                    tone: tone
                )
            } else {
                Text(value)
                    .font(.financialAmount(size: 28, weight: .semibold))
                    .financialValueTone(tone)
            }
        }
        .help(help ?? detail ?? name)
        return SectionPanel(style: .inset) {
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

    private func investedValueCell(_ label: String, value: String, id: String) -> some View {
        DetailFactRow(label: label) {
            Text(value).font(.callout.weight(.medium)).monospacedDigit().textSelection(.enabled)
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
            summaryRevision += 1
        } catch {
            if !Task.isCancelled { contextFailed = true }
        }
    }

    private func loadSummary(_ paths: LedgerPaths, _ request: SummaryRequest) async {
        guard let query = request.query, request == summaryRequest, !Task.isCancelled else { return }
        let ticket = summaryRead.begin(query, revision: request.revision, retainingValue: true)
        do {
            let result = try await ReturnAnalysisClient.calendar(paths, query, cursor: String(query.to.prefix(7)))
            guard !Task.isCancelled, request == summaryRequest else { return }
            summaryRead.finish(ticket, value: result)
        } catch {
            guard !Task.isCancelled, request == summaryRequest else { return }
            summaryRead.fail(ticket, error: error)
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
