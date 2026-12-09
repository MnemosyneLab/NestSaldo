import SwiftUI

extension AppLocalization {
    func asset(_ key: String, _ arguments: String...) -> String {
        let template = catalog("catalog.assetChanges." + key)
        return arguments.isEmpty ? template : String(format: template, locale: locale, arguments: arguments)
    }

    func assetLabel(_ family: String, _ code: String, fallback: String) -> String {
        let key = "catalog.assetChanges." + family + "." + code
        let label = catalog(key)
        return label == key ? fallback : label
    }

    func assetAmount(_ amount: Money?, signed: Bool = false, style: MoneyText.Style = .full) -> String {
        amount?.display(self, style: style, signed: signed) ?? text(.notAvailableMark)
    }

    @MainActor
    func signedChangeAmount(_ amount: Money?) -> some View {
        Text(assetAmount(amount, signed: true, style: .compact))
            .monospacedDigit()
            .financialValueTone(MoneyText.changeTone(amount))
            .help(amount?.exactDescription ?? text(.unavailable))
    }

    func assetPeriod(_ range: WealthHistoryRange) -> String {
        let start = civilDate(range.from)
        let end = civilDate(range.to)
        return range.from == range.to ? start : text(.dateRange, start, end)
    }

    func assetClass(_ key: String) -> String {
        let path = AssetComposition.Path(assetClass: key, institutionId: "", institutionName: "",
                                         accountId: "", accountName: "", amount: "")
        return assetLabel("class", key, fallback: text(path.classLabel))
    }
}

@MainActor
final class AssetChangesNavigation: ObservableObject {
    func captureVisit() -> NavigationVisit {
        return NavigationVisit(.analysis(.assetChanges, self.query),
            owner: self, snapshot: VisitSnapshot(self, \.query, \.mode, \.categoryType, \.metric, \.granularity,
                                        \.scrollID, \.selectedShortcut, \.preservesReturnsRange))
    }

    enum Mode: String, CaseIterable {
        case drivers, trend, categories, structure
    }

    @Published var query = AssetChangesQuery(from: "", to: "")
    @Published var context: AssetChangesContext?
    @Published var mode = Mode.drivers
    @Published var selectedDriver: String?
    @Published var selectedCategory: String?
    @Published var selectedPeriod: String?
    @Published var categoryType = "spending"
    @Published var metric = "net_worth"
    @Published var granularity = "day"
    @Published var scrollID: String?
    @Published var selectedShortcut: String?
    @Published var preservesReturnsRange = false

    private var paths: LedgerPaths?
    private var pendingAccount: AssetChangesQuery?
    private var pendingReturns: AssetChangesQuery?
    private var pendingHistory: (range: WealthHistoryRange, account: String?)?

    var usesFixedValuationCurrency: Bool { mode == .structure }

    var filterQuery: AssetChangesQuery {
        get {
            var displayed = query
            if usesFixedValuationCurrency { displayed.valuation = "base" }
            return displayed
        }
        set {
            var updated = newValue
            if usesFixedValuationCurrency { updated.valuation = query.valuation }
            query = updated
        }
    }

    var readyQuery: AssetChangesQuery? {
        guard let context, !query.from.isEmpty, query.from >= context.originDate,
              query.from <= query.to, query.to <= context.lastClosedDate,
              query.scopeKind == "household" || query.scopeId != nil else { return nil }
        return filterQuery
    }

    func prepare(_ paths: LedgerPaths) {
        guard self.paths != paths else { return }
        self.paths = paths
        context = nil
        query = pendingAccount ?? AssetChangesQuery(from: "", to: "")
        mode = .drivers
        selectedDriver = nil
        selectedCategory = nil
        selectedPeriod = nil
        scrollID = nil
        selectedShortcut = nil
        preservesReturnsRange = pendingReturns != nil
    }

    func setContext(_ context: AssetChangesContext) {
        self.context = context
        if let pendingAccount {
            self.pendingAccount = nil
            openAccount(pendingAccount.scopeId ?? "", range: pendingAccount.range)
        } else if let pendingReturns {
            self.pendingReturns = nil
            applyReturns(pendingReturns)
        } else if let pendingHistory {
            self.pendingHistory = nil
            applyHistory(pendingHistory.range, account: pendingHistory.account, context: context)
        } else if query.from.isEmpty || (!preservesReturnsRange &&
                  (query.from < context.originDate || query.to > context.lastClosedDate)) {
            setRange(context.defaultRange)
            selectedShortcut = nil
        }
    }

    func setRange(_ range: WealthHistoryRange?) {
        var updated = query
        updated.from = range?.from ?? ""
        updated.to = range?.to ?? ""
        if updated != query { query = updated }
    }

    func openAccount(_ id: String, range: WealthHistoryRange?) {
        pendingHistory = nil
        pendingReturns = nil
        preservesReturnsRange = false
        let scoped = AssetChangesQuery.account(id, range: range, context: context)
        query = scoped
        if context == nil { pendingAccount = scoped }
        mode = .drivers
        selectedDriver = nil
        selectedCategory = nil
        selectedPeriod = nil
        selectedShortcut = nil
        scrollID = "asset-changes-heading"
    }

    func openFromHistory(_ range: WealthHistoryRange, account: String?) {
        pendingAccount = nil
        if let context { applyHistory(range, account: account, context: context) }
        else { pendingHistory = (range, account) }
    }

    func openFromReturns(_ exactQuery: AssetChangesQuery) {
        pendingAccount = nil
        preservesReturnsRange = true
        if context == nil { pendingReturns = exactQuery }
        else { applyReturns(exactQuery) }
    }

    private func applyReturns(_ exactQuery: AssetChangesQuery) {
        query = exactQuery
        selectedShortcut = nil
        selectedDriver = nil
        mode = .drivers
        scrollID = "asset-changes-heading"
    }

    func clearFilters() {
        filterQuery = AssetChangesQuery(from: query.from, to: query.to)
    }

    func reset() {
        filterQuery = AssetChangesQuery(from: context?.defaultFrom ?? "", to: context?.defaultTo ?? "")
        selectedShortcut = nil
    }

    private func applyHistory(_ range: WealthHistoryRange, account: String?, context: AssetChangesContext) {
        let from = max(range.from, context.originDate)
        let to = min(range.to, context.lastClosedDate)
        let defaultRange = context.defaultRange
        var updated = AssetChangesQuery(from: from <= to ? from : defaultRange?.from ?? "",
                                        to: from <= to ? to : defaultRange?.to ?? "")
        if let account, context.accountName(account) != nil {
            updated.scopeKind = "account"
            updated.scopeId = account
        }
        query = updated
        selectedShortcut = nil
        mode = .drivers
    }
}

struct AssetChangesScreen: View {
    let paths: LedgerPaths?
    let strings: AppLocalization
    @ObservedObject var navigation: AssetChangesNavigation
    let openLedger: (AssetChangeDayLink, WealthHistoryRange) -> Void
    let openWealthHistory: (String, WealthHistoryRange) -> Void
    let openMaintenance: (WealthHistoryRange) -> Void
    let openReturns: (ReturnAnalysisNavigation.Handoff) -> Void

    private struct Request: Equatable {
        let query: AssetChangesQuery?
        let revision: Int
    }

    private struct Inspection: Identifiable {
        enum Detail {
            case driver(AssetChangeDriver)
            case category(AssetChangeDimension, String)
        }

        let detail: Detail
        let query: AssetChangesQuery

        var id: String {
            switch detail {
            case .driver(let value): "driver:" + value.id
            case .category(let value, let type): "category:" + type + ":" + value.id
            }
        }
    }

    @State private var contextError: Error?
    @State private var reportRead = KeyedRead<AssetChangesQuery, Int, AssetChangesSummary>()
    @State private var revision = 0
    @State private var reportRevision = 0
    @State private var loadingContext = false
    @State private var filtersOpen = false
    @State private var showsWaterfallData = false
    @State private var inspection: Inspection?
    @State private var afterSheet: (() -> Void)?

    private var visibleReport: AssetChangesSummary? {
        navigation.readyQuery.flatMap { reportRead.retainedValue(for: $0) }
    }

    private var reportError: (any Error)? {
        navigation.readyQuery.flatMap { reportRead.error(for: $0, revision: reportRevision) }
    }

    private var reportRequest: Request { .init(query: navigation.readyQuery, revision: reportRevision) }

    var body: some View {
        Group {
            if let paths {
                content(paths)
                    .task(id: revision) { await loadContext(paths) }
                    .task(id: reportRequest) {
                        await loadReport(paths, reportRequest)
                    }
                    .onLedgerInvalidation(paths, scope: .reports) { revision += 1 }
                    .sheet(isPresented: $filtersOpen) {
                        if let context = navigation.context {
                            AssetChangesFilters(query: $navigation.filterQuery, context: context, strings: strings,
                                                reset: navigation.reset, done: { filtersOpen = false },
                                                cashTitle: filterCashTitle, currencyTitle: filterCurrencyTitle,
                                                usesFixedValuationCurrency: navigation.usesFixedValuationCurrency)
                        }
                    }
                    .sheet(item: $inspection, onDismiss: {
                        let action = afterSheet
                        afterSheet = nil
                        action?()
                    }) { selection in
                        if let context = navigation.context {
                            inspector(selection, paths: paths, context: context)
                        }
                    }
            } else {
                ProductStateView(title: strings.text(.ledgerUnconfigured), symbol: "folder",
                                 detail: strings.text(.ledgerUnconfiguredDetail)) {}
            }
        }
        .mainPage(strings: strings, filters: appliedFilters, clearFilters: navigation.clearFilters) {
            if let context = navigation.context {
                rangePicker(context)
                PageFilterButton(strings: strings, count: appliedFilters.count, id: "asset-changes-filters") {
                    filtersOpen = true
                }
            }
            PageRefreshButton(title: strings.asset("refresh"), id: "asset-changes-refresh") { revision += 1 }
                .disabled(paths == nil || loadingContext)
        }
    }

    private var filterCashTitle: String? {
        navigation.usesFixedValuationCurrency ? strings.asset("structure.includeCash") : nil
    }

    private var filterCurrencyTitle: String? {
        navigation.usesFixedValuationCurrency ? strings.asset("structure.assetCurrency") : nil
    }

    private var appliedFilters: [AppliedPageFilter] {
        guard let context = navigation.context else { return [] }
        return analysisPageFilters($navigation.filterQuery, context: context, strings: strings,
                                   cashTitle: filterCashTitle, currencyTitle: filterCurrencyTitle)
    }

    private func content(_ paths: LedgerPaths) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let contextError {
                    failure(contextError, title: "calendarError") { revision += 1 }
                }
                if let context = navigation.context {
                    let query = navigation.filterQuery
                    heading(context, query: query)
                    if let valid = navigation.readyQuery {
                        if let visibleReport { summary(visibleReport, query: valid, context: context) }
                        if let reportError {
                            failure(reportError, title: "reportError") { reportRevision += 1 }
                        } else if visibleReport == nil {
                            ProgressView(strings.asset("loading")).frame(maxWidth: .infinity, minHeight: 130)
                        }
                        views(paths, query: valid, context: context)
                    } else {
                        let missingScope = query.scopeKind != "household" && query.scopeId == nil
                        let rangeHelp = context.originDate > context.lastClosedDate ? "firstDayHint" : "closedEmptyHint"
                        ProductStateView(title: strings.asset(missingScope ? "chooseScope" : "closedEmpty"),
                                         symbol: missingScope ? "line.3.horizontal.decrease.circle" : "calendar.badge.clock",
                                         detail: strings.asset(missingScope ? "chooseScopeHint" : rangeHelp)) {
                            if missingScope {
                                Button(strings.asset("filters")) { filtersOpen = true }
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 230)
                    }
                } else if contextError == nil {
                    ProgressView(strings.asset("loading")).frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(MainPageLayout.inset)
        }
        .scrollPosition(id: $navigation.scrollID, anchor: .top)
        .accessibilityIdentifier("asset-changes-page")
    }

    private func heading(_ context: AssetChangesContext, query: AssetChangesQuery) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                if !query.from.isEmpty {
                    Text(strings.assetPeriod(query.range))
                        .font(.headline)
                        .accessibilityIdentifier("asset-changes-period")
                }
                Spacer(minLength: 6)
                Text(strings.asset("closedPeriod"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(scopeDescription(query, context: context))
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("asset-changes-scope")
        }
        .id("asset-changes-heading")
    }

    private func scopeDescription(_ query: AssetChangesQuery, context: AssetChangesContext) -> String {
        let scope = switch query.scopeKind {
        case "account": query.scopeId.flatMap(context.accountName) ?? strings.asset("scope.account")
        case "instrument": query.scopeId.flatMap(context.instrumentName) ?? strings.asset("scope.instrument")
        default: strings.asset("scope.household")
        }
        let account = query.accountId.flatMap(context.accountName)
        let instrument = query.instrumentId.flatMap(context.instrumentName)
        let member = context.members.first(where: { $0.id == query.memberId })?.name
        let values = [
            scope,
            query.valuation == "base" ? strings.asset("baseCurrency", context.baseCurrency) : strings.asset("nativeCurrency"),
            navigation.mode == .structure ? strings.asset(query.includeCash ? "structure.cashIncluded" : "structure.cashExcluded") :
                navigation.mode == .trend && navigation.metric == "return_rate"
                    ? strings.asset(query.includeCash ? "cashIncluded" : "cashExcluded") : nil,
            account, instrument, query.currency, query.assetClass.map(strings.assetClass), member,
        ]
        return values.compactMap { $0 }.joined(separator: " · ")
    }

    private func rangePicker(_ context: AssetChangesContext) -> some View {
        ClosedLedgerPeriodControl(context: context, range: navigation.query.range, presets: context.presets ?? [],
                                  strings: strings, accessibilityID: "asset-changes-range",
                                  selectedShortcut: $navigation.selectedShortcut, presetTitle: { preset in
            strings.assetLabel("preset", preset.key, fallback: strings.assetPeriod(preset.range))
        }, apply: { navigation.setRange($0 ?? context.defaultRange) })
    }

    private func summary(_ report: AssetChangesSummary, query: AssetChangesQuery, context: AssetChangesContext) -> some View {
        let change = report.summary
        let basis = report.openingBasis == "starting_point" ? strings.asset("startingPoint") :
            report.openingDate.map(strings.civilDate) ?? strings.asset("openingBefore", strings.civilDate(query.from))
        let ending = report.to ?? query.to
        return SectionPanel(style: .prominent) {
            VStack(alignment: .leading, spacing: 11) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(strings.asset("summary")).font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 5)
                        coverage(report.status)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(strings.asset("summary")).font(.headline).accessibilityAddTraits(.isHeader)
                        coverage(report.status)
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        metric(strings.asset("beginning"), change.beginningValue, subtitle: basis, id: "beginning")
                        metric(strings.asset("ending"), change.endingValue, subtitle: strings.civilDate(ending), id: "ending")
                        metric(strings.asset("change"), change.change, showsChange: true, id: "change") {
                            changeRateSubtitle(change)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 9) {
                        compactMetric(strings.asset("beginning"), change.beginningValue, subtitle: basis, id: "beginning")
                        compactMetric(strings.asset("ending"), change.endingValue, subtitle: strings.civilDate(ending), id: "ending")
                        compactMetric(strings.asset("change"), change.change, showsChange: true, id: "change") {
                            changeRateSubtitle(change)
                        }
                    }
                }
                if report.valuationForced != nil {
                    Label(strings.asset("forcedBase", context.baseCurrency), systemImage: "arrow.left.arrow.right")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if report.status != "ok" {
                    Label(strings.asset("coverageMissingHint"), systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if report.residualIssueCount > 0 {
                    Label(strings.asset("residualCount", strings.count(report.residualIssueCount)), systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(.secondary)
                        .accessibilityIdentifier("asset-changes-residual-count")
                }
                ViewThatFits(in: .horizontal) {
                    HStack { summaryActions(report, query: query, ending: ending) }
                    VStack(alignment: .leading, spacing: 7) { summaryActions(report, query: query, ending: ending) }
                }
                .controlSize(.small)
            }
        }
        .id("asset-changes-summary")
        .accessibilityIdentifier("asset-changes-summary")
    }

    @ViewBuilder
    private func changeRateSubtitle(_ change: AssetChangeSnapshot) -> some View {
        let percent = ReturnCalendarValue(amount: nil, amountStatus: .unavailable, ratio: change.changeRate,
                                          ratedDays: 0, totalDays: 0).percentage
        if let percent {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(strings.asset("trendChangeRate"))
                    .foregroundStyle(.secondary)
                Text(MoneyText.percentage(percent, strings: strings))
                    .monospacedDigit()
                    .financialValueTone(MoneyText.changeTone(for: change.changeRate))
            }
            .font(.caption)
        } else if let reason = change.changeRateMissingReason, !reason.isEmpty {
            Text(strings.asset("trendChangeRate") + " · " + strings.assetLabel("rateReason", reason, fallback: strings.text(.unavailable)))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func summaryActions(_ report: AssetChangesSummary, query: AssetChangesQuery, ending: String) -> some View {
        Button {
            openWealthHistory(ending, query.range)
        } label: {
            Label(strings.asset("openClosingHistory"), systemImage: "calendar")
        }
        .accessibilityIdentifier("asset-changes-to-history")
        Button {
            openReturns(.init(query: query))
        } label: {
            Label(strings.performance("viewInvestmentReturns"), systemImage: "chart.xyaxis.line")
        }
        .accessibilityIdentifier("asset-changes-to-returns")
        if report.status != "ok" || report.residualIssueCount > 0 {
            Button(strings.asset("reviewData")) { openMaintenance(query.range) }
                .accessibilityIdentifier("asset-changes-to-maintenance")
        }
    }

    private func metric(_ label: String, _ amount: Money?, subtitle: String? = nil, showsChange: Bool = false,
                        prominent: Bool = false, id: String) -> some View {
        metric(label, amount, subtitle: subtitle, showsChange: showsChange, prominent: prominent, id: id) { EmptyView() }
    }

    private func metric<Subtitle: View>(_ label: String, _ amount: Money?, subtitle: String? = nil, showsChange: Bool = false,
                                        prominent: Bool = false, id: String, @ViewBuilder extraSubtitle: () -> Subtitle) -> some View {
        let extra = extraSubtitle()
        return SectionPanel(style: .inset, fillHeight: true) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                FinancialAmountText(
                    formatted: strings.assetAmount(amount, signed: showsChange, style: showsChange ? .compact : .full),
                    decimalSeparator: strings.decimalSeparator,
                    size: prominent ? 28 : 22,
                    weight: .semibold,
                    tone: showsChange ? MoneyText.changeTone(amount) : nil
                )
                .exactAmountHelp(showsChange ? amount : nil)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                extra
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("asset-changes-total-" + id)
    }

    private func compactMetric(_ label: String, _ value: Money?, subtitle: String? = nil,
                               showsChange: Bool = false, id: String) -> some View {
        compactMetric(label, value, subtitle: subtitle, showsChange: showsChange, id: id) { EmptyView() }
    }

    private func compactMetric<Subtitle: View>(_ label: String, _ value: Money?, subtitle: String? = nil,
                                               showsChange: Bool = false, id: String, @ViewBuilder extraSubtitle: () -> Subtitle) -> some View {
        let extra = extraSubtitle()
        return LabeledContent {
            Text(strings.assetAmount(value, signed: showsChange, style: showsChange ? .compact : .full))
                .font(.headline).monospacedDigit()
                .financialValueTone(showsChange ? MoneyText.changeTone(value) : nil)
                .exactAmountHelp(showsChange ? value : nil)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                extra
            }
        }
        .accessibilityIdentifier("asset-changes-total-" + id)
    }

    private func coverage(_ status: String) -> some View {
        StatusBadge(label: strings.assetLabel("status", status, fallback: strings.text(.unavailable)),
                    symbol: status == "ok" ? "checkmark.circle" : "exclamationmark.circle",
                    tone: status == "ok" ? .success : .warning)
            .font(.callout)
            .accessibilityIdentifier("asset-changes-coverage")
    }

    @ViewBuilder
    private func views(_ paths: LedgerPaths, query: AssetChangesQuery, context: AssetChangesContext) -> some View {
        GlassSegmentedPicker(title: strings.asset("view"), selection: $navigation.mode,
                             options: AssetChangesNavigation.Mode.allCases, accessibilityID: "asset-changes-mode") {
            strings.asset("mode." + $0.rawValue)
        }
        .id("asset-changes-views")

        switch navigation.mode {
        case .drivers:
            if let visibleReport {
                drivers(visibleReport, query: query)
            }
        case .trend:
            AssetChangesTrendView(paths: paths, query: query, strings: strings, context: context, revision: reportRevision,
                                  metric: $navigation.metric, granularity: $navigation.granularity,
                                  selectedPeriod: $navigation.selectedPeriod,
                                  openWealthDay: { openWealthHistory($0, query.range) },
                                  openMaintenance: { openMaintenance(query.range) })
        case .structure:
            AssetStructureView(paths: paths, query: query, strings: strings, revision: reportRevision,
                               openWealthDay: { openWealthHistory($0, query.range) })
        case .categories:
            AssetChangesCategoriesView(paths: paths, query: query, strings: strings, context: context, revision: reportRevision,
                                       categoryType: $navigation.categoryType, selectedCategory: $navigation.selectedCategory,
                                       openCategory: { row in
                                           navigation.selectedCategory = row.id
                                           inspection = Inspection(detail: .category(row, navigation.categoryType), query: query)
                                       }, openMaintenance: { openMaintenance(query.range) })
        }
    }

    private func drivers(_ report: AssetChangesSummary, query: AssetChangesQuery) -> some View {
        let groups = report.groups ?? []
        let rows = report.waterfall ?? []
        return SectionPanel {
            VStack(alignment: .leading, spacing: 12) {
                Text(strings.asset("attribution")).font(.headline).accessibilityAddTraits(.isHeader)
                if report.status != "ok" {
                    Text(strings.asset("knownContributions"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                if rows.isEmpty {
                    let verifiedZero = report.waterfallReconciles && report.summary.change.map { MoneyText.direction(of: $0.amount) == 0 } == true
                    Text(strings.asset(verifiedZero ? "noChange" : "noDrivers"))
                        .font(.callout).foregroundStyle(.secondary)
                        .accessibilityIdentifier("asset-changes-empty-drivers")
                } else if let steps = waterfallSteps(report, groups: groups) {
                    AssetWaterfallChart(plot: AssetWaterfallPlot(steps: steps, currency: report.summary.change?.currency ?? ""),
                                        strings: strings, selection: Binding {
                        navigation.selectedDriver
                    } set: { key in
                        guard let row = rows.first(where: { $0.key == key }) else { return }
                        openDriver(row, query: query)
                    }, selectable: { $0.kind == .change }, changeAmountStyle: .compact)
                    .accessibilityIdentifier("asset-changes-waterfall")
                    Divider().opacity(0.6)
                    DisclosureGroup(strings.catalog("catalog.charts.data"), isExpanded: $showsWaterfallData) {
                        let changes = Set(steps.filter(\.showsChange).map(\.id))
                        FinancialChartDataTable(rows: steps.map(\.row), strings: strings,
                                                colorBySign: { changes.contains($0.id) },
                                                amountStyle: { changes.contains($0.id) ? .compact : .full })
                    }
                    .disclosureIdentifier("asset-changes-waterfall-data-toggle")
                } else {
                    contributionRows(groups, rows: rows, query: query)
                }
                if let attributed = report.attributedTotal {
                    Divider().opacity(0.6)
                    driverTotal(strings.asset("attributedTotal"), amount: attributed, id: "asset-changes-attributed-total")
                }
                if let gap = report.attributionGap, shouldShowAttributionGap(gap) {
                    VStack(alignment: .leading, spacing: 5) {
                        driverTotal(strings.asset("attributionGap"), amount: gap, id: "asset-changes-unexplained-gap")
                        Text(strings.asset("attributionGapHint"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(8)
                    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 7))
                }
            }
        }
        .id("asset-changes-drivers")
    }

    private func shouldShowAttributionGap(_ gap: Money) -> Bool {
        guard let value = Decimal(string: gap.amount) else {
            return MoneyText.direction(of: gap.amount) != 0
        }
        let magnitude = value < 0 ? -value : value
        return magnitude >= Decimal(string: "0.01")!
    }

    private func waterfallSteps(_ report: AssetChangesSummary, groups: [AssetChangeGroup]) -> [AssetWaterfallStep]? {
        guard report.status == "ok", report.waterfallReconciles,
              let opening = report.summary.beginningValue, let closing = report.summary.endingValue,
              !groups.isEmpty else { return nil }
        var steps = [AssetWaterfallStep(kind: .opening,
            row: FinancialChartRow(id: "opening", label: strings.asset("beginning"), amount: opening))]
        for group in groups {
            steps += (group.rows ?? []).map { row in
                AssetWaterfallStep(kind: .change,
                                   row: FinancialChartRow(id: row.id, label: driverName(row), amount: row.amount))
            }
            steps.append(AssetWaterfallStep(kind: .groupSubtotal,
                                            row: FinancialChartRow(id: "group-" + group.id, label: groupName(group), amount: group.amount)))
        }
        steps.append(AssetWaterfallStep(kind: .closing,
                                        row: FinancialChartRow(id: "closing", label: strings.asset("ending"), amount: closing)))
        return steps
    }

    @ViewBuilder
    private func contributionRows(_ groups: [AssetChangeGroup], rows: [AssetChangeDriver], query: AssetChangesQuery) -> some View {
        if groups.isEmpty {
            VStack(spacing: 2) {
                AlternatingRows(rows, isSelected: { navigation.selectedDriver == $0.id }, interactive: true) {
                    driverRow($0, query: query)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        driverTotal(groupName(group), amount: group.amount, id: "asset-change-group-" + group.id)
                        VStack(spacing: 2) {
                            AlternatingRows(group.rows ?? [], isSelected: { navigation.selectedDriver == $0.id }, interactive: true) {
                                driverRow($0, query: query)
                            }
                        }
                    }
                }
            }
        }
    }

    private func driverTotal(_ label: String, amount: Money?, id: String) -> some View {
        LabeledContent(label) {
            strings.signedChangeAmount(amount)
        }
        .font(.callout.weight(.semibold))
        .accessibilityIdentifier(id)
    }

    private func driverRow(_ row: AssetChangeDriver, query: AssetChangesQuery) -> some View {
        let chosen = navigation.selectedDriver == row.id
        return Button {
            openDriver(row, query: query)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(driverName(row))
                Spacer(minLength: 8)
                strings.signedChangeAmount(row.amount)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("asset-change-driver-" + row.id)
    }

    private func openDriver(_ row: AssetChangeDriver, query: AssetChangesQuery) {
        navigation.selectedDriver = row.id
        inspection = Inspection(detail: .driver(row), query: query)
    }

    private func driverName(_ row: AssetChangeDriver) -> String {
        strings.assetLabel("driver", row.bucket, fallback: row.label)
    }

    private func groupName(_ group: AssetChangeGroup) -> String {
        strings.assetLabel("group", group.key, fallback: group.label)
    }

    private func inspector(_ selection: Inspection, paths: LedgerPaths, context: AssetChangesContext) -> some View {
        let query = selection.query
        let ledger: (AssetChangeDayLink) -> Void = { link in
            afterSheet = {
                let hasDate = !link.date.isEmpty
                let period = hasDate ? WealthHistoryRange(from: link.date, to: link.date) : query.range
                openLedger(link, period)
            }
            inspection = nil
        }
        let history: (String) -> Void = { day in
            afterSheet = { openWealthHistory(day, query.range) }
            inspection = nil
        }
        let dismiss = { inspection = nil }
        let item: AssetChangesInspector.Item
        var returnType: String?
        switch selection.detail {
        case .driver(let row):
            switch row.bucket {
            case "dividend_interest": returnType = "dividend_interest"
            case "price_change", "fx_impact", "fx_conversion_spread", "fee": returnType = "total_return"
            default: break
            }
            item = .driver(key: row.bucket, title: driverName(row), amount: row.amount)
        case .category(let row, let type):
            item = .category(key: row.key, type: type, title: AssetChangesInspector.dimensionName(row, strings: strings, context: context),
                             amount: row.amount)
        }
        let returns: (() -> Void)? = returnType.map { type in
            {
                afterSheet = { openReturns(.init(query: query, returnType: type)) }
                inspection = nil
            }
        }
        return AssetChangesInspector(item: item, paths: paths, query: query, context: context, strings: strings,
                                     openLedger: ledger, openWealthHistory: history, dismiss: dismiss, openReturns: returns)
    }

    private func failure(_ error: Error, title: String, retry: @escaping () -> Void) -> some View {
        let field = error as? LedgerFieldFailure
        let detail = field?.field == "to" || field?.field == "from" || field?.field == "query.range"
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Label(strings.asset(title), systemImage: "exclamationmark.circle")
                    .font(.callout.weight(.semibold))
                if detail {
                    Text(strings.asset("checkDates")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 6)
            Button(strings.text(.retry), action: retry)
        }
        .padding(10)
        .accessibilityIdentifier("asset-changes-" + title)
    }

    private func loadContext(_ paths: LedgerPaths) async {
        navigation.prepare(paths)
        contextError = nil
        loadingContext = true
        defer { if !Task.isCancelled { loadingContext = false } }
        do {
            let refreshed = try await AssetChangesClient.context(paths)
            try Task.checkCancellation()
            navigation.setContext(refreshed)
            reportRevision += 1
        } catch {
            if !Task.isCancelled { contextError = error }
        }
    }

    private func loadReport(_ paths: LedgerPaths, _ request: Request) async {
        guard let query = request.query, request == reportRequest, !Task.isCancelled else { return }
        let ticket = reportRead.begin(query, revision: request.revision, retainingValue: true)
        do {
            let result = try await AssetChangesClient.summary(paths, query)
            guard !Task.isCancelled, request == reportRequest else { return }
            reportRead.finish(ticket, value: result)
        } catch {
            guard !Task.isCancelled, request == reportRequest else { return }
            reportRead.fail(ticket, error: error)
        }
    }
}

func analysisPageFilters(
    _ query: Binding<AssetChangesQuery>, context: AssetChangesContext, strings: AppLocalization,
    cashTitle: String? = nil, currencyTitle: String? = nil
) -> [AppliedPageFilter] {
    let value = query.wrappedValue
    var filters: [AppliedPageFilter] = []
    if value.scopeKind != "household", let id = value.scopeId {
        let label = strings.asset("scope." + value.scopeKind)
        let name = value.scopeKind == "account" ? context.accountName(id) : context.instrumentName(id)
        filters.append(.init(id: "scope", label: label, value: name ?? strings.text(.unavailable)) {
            var changed = query.wrappedValue
            changed.scopeKind = "household"
            changed.scopeId = nil
            query.wrappedValue = changed
        })
    }
    if value.valuation != "base" {
        filters.append(.init(id: "valuation", label: strings.asset("valuation"), value: strings.asset("nativeCurrency")) {
            query.wrappedValue.valuation = "base"
        })
    }
    if !value.includeCash {
        filters.append(.init(id: "cash", label: cashTitle ?? strings.asset("includeCash"),
                             value: strings.catalog("catalog.pageFilter.disabled")) {
            query.wrappedValue.includeCash = true
        })
    }
    for (key, path, name) in [
        ("account", \AssetChangesQuery.accountId, value.accountId.flatMap(context.accountName)),
        ("instrument", \AssetChangesQuery.instrumentId, value.instrumentId.flatMap(context.instrumentName)),
        ("member", \AssetChangesQuery.memberId, context.members.first { $0.id == value.memberId }?.name),
        ("currency", \AssetChangesQuery.currency, value.currency),
        ("assetClass", \AssetChangesQuery.assetClass, value.assetClass.map(strings.assetClass)),
    ] {
        guard value[keyPath: path] != nil else { continue }
        let label = switch key {
        case "account", "instrument": strings.asset("scope." + key)
        case "currency": currencyTitle ?? strings.asset("currency")
        default: strings.asset(key)
        }
        filters.append(.init(id: key, label: label, value: name ?? strings.text(.unavailable)) {
            query.wrappedValue[keyPath: path] = nil
        })
    }
    return filters
}

struct AssetChangesFilters: View {
    @Binding var query: AssetChangesQuery
    let context: AssetChangesContext
    let strings: AppLocalization
    let reset: () -> Void
    let done: () -> Void
    var cashTitle: String? = nil
    var currencyTitle: String? = nil
    var usesFixedValuationCurrency = false

    @State private var draft: AssetChangesQuery?

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: strings.asset("filters")) {
                Button(strings.asset("reset")) {
                    draft = AssetChangesQuery(from: query.from, to: query.to)
                }
                .accessibilityIdentifier("asset-changes-reset-draft")
            }
            .padding(16)
            Divider()
            ScrollView {
                ResponsiveFormRows {
                    VStack(alignment: .leading, spacing: 13) {
                        scopeControls
                        Divider()
                        valuationControls
                        Divider()
                        detailControls
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
            }
            Divider()
            HStack(spacing: 10) {
                Button(strings.asset("resetPeriod")) {
                    reset()
                    done()
                }
                .accessibilityIdentifier("asset-changes-reset-all")
                Spacer(minLength: 10)
                Button(strings.catalog("catalog.cancel"), action: done)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("asset-changes-filter-cancel")
                Button(strings.catalog("catalog.inputApply")) {
                    if let draft { query = draft }
                    done()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("asset-changes-filter-apply")
                .disabled(chosen.scopeKind != "household" && chosen.scopeId == nil)
            }
            .padding(16)
        }
        .frame(minWidth: 385, idealWidth: 520, maxWidth: 580,
               minHeight: 345, idealHeight: 490, maxHeight: 545, alignment: .topLeading)
        .accessibilityIdentifier("asset-changes-filter-sheet")
    }

    private var chosen: AssetChangesQuery { draft ?? query }

    private var scopeControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            FormPickerRow(title: strings.asset("scope"), selection: Binding {
                chosen.scopeKind
            } set: { kind in
                var changed = chosen
                changed.scopeKind = kind
                changed.scopeId = nil
                draft = changed
            }, options: context.scopeKinds, accessibilityID: "asset-changes-scope-kind") {
                strings.assetLabel("scope", $0, fallback: strings.asset("scope.household"))
            }
            if chosen.scopeKind == "account" || chosen.scopeKind == "instrument" {
                entity(strings.asset("scope." + chosen.scopeKind),
                       options: chosen.scopeKind == "account" ? context.accounts : activeInstruments,
                       selection: binding(\.scopeId), id: "scope-selection")
            }
        }
    }

    private var valuationControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            if usesFixedValuationCurrency {
                LabeledContent(strings.asset("valuation"), value: strings.asset("baseCurrency", context.baseCurrency))
                    .accessibilityIdentifier("asset-structure-valuation-currency")
            } else {
                FormPickerRow(title: strings.asset("valuation"), selection: binding(\.valuation),
                              options: ["base", "native"], accessibilityID: "asset-changes-valuation") {
                    $0 == "base" ? strings.asset("baseCurrency", context.baseCurrency) : strings.asset("nativeCurrency")
                }
            }
            Toggle(cashTitle ?? strings.asset("includeCash"), isOn: binding(\.includeCash))
                .accessibilityIdentifier("asset-changes-include-cash")
        }
    }

    private var detailControls: some View {
        let currencyLabel = currencyTitle ?? strings.asset("currency")
        return VStack(alignment: .leading, spacing: 7) {
            Text(strings.asset("narrowScope")).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            entity(strings.asset("scope.account"), options: context.accounts,
                   selection: binding(\.accountId), id: "account")
            entity(strings.asset("scope.instrument"), options: activeInstruments,
                   selection: binding(\.instrumentId), id: "instrument")
            entity(strings.asset("member"), options: context.members,
                   selection: binding(\.memberId), id: "member")
            LabeledContent(currencyLabel) {
                EntitySearchPicker(title: currencyLabel, options: context.currencies.map { .currency($0, locale: strings.locale) },
                                   selection: binding(\.currency), strings: strings, accessibilityID: "asset-changes-filter-currency",
                                   emptySelectionTitle: strings.asset("any"))
            }
            FormPickerRow(title: strings.asset("assetClass"), selection: binding(\.assetClass),
                          options: [nil] + context.assetClasses.map(Optional.some), accessibilityID: "asset-changes-filter-class") {
                $0.map(strings.assetClass) ?? strings.asset("any")
            }
        }
    }

    private var activeInstruments: [AssetChangesContext.Option] {
        context.instruments.filter { $0.archived != true || $0.id == chosen.instrumentId || $0.id == chosen.scopeId }
    }

    private func entity(_ title: String, options: [AssetChangesContext.Option],
                        selection: Binding<String?>, id: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                EntitySearchPicker(title: title, options: options.map { option in
                    let flags = option.archived == true ? strings.asset("archived") : nil
                    let details = [option.institutionName, option.symbol, option.marketCode, option.currency, flags]
                        .compactMap { $0 }.filter { !$0.isEmpty }
                    return EntitySearchOption(id: option.id, title: option.name, detail: details.joined(separator: " · "))
                }, selection: selection, strings: strings, accessibilityID: "asset-changes-filter-" + id,
                   emptySelectionTitle: id == "scope-selection" ? strings.asset("chooseScope") : strings.asset("any"))
                if selection.wrappedValue != nil {
                    Button {
                        selection.wrappedValue = nil
                    } label: {
                        Image(systemName: "xmark.circle")
                    }
                    .help(strings.asset("clearFilter", title))
                    .accessibilityLabel(strings.asset("clearFilter", title))
                }
            }
        }
    }

    private func binding<Value>(_ path: WritableKeyPath<AssetChangesQuery, Value>) -> Binding<Value> {
        Binding {
            chosen[keyPath: path]
        } set: { newValue in
            var change = chosen
            change[keyPath: path] = newValue
            draft = change
        }
    }
}
