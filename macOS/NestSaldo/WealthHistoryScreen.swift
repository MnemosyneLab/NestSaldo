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
    func captureVisit() -> NavigationVisit {
        return NavigationVisit(.wealth(self.day, self.range),
            owner: self, snapshot: VisitSnapshot(self, \.day, \.comparison, \.range, \.dimension, \.category,
                                        \.role, \.expanded, \.changesOnly, \.scrollID))
    }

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
        if let context, context.closedDays?.contains(day) == true {
            applyChanges(day, range: range, context: context)
        } else {
            pendingChanges = (day, range)
        }
    }

    func openFromOverview(_ day: String, range: WealthHistoryRange?) {
        pendingChanges = nil
        pendingOverview = nil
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

    private struct OverviewQuery: Equatable {
        let request: WealthHistoryRequest?
        let revision: Int
    }

    private struct Inspection: Identifiable {
        let row: WealthHistoryRow
        let result: WealthHistoryOverview
        var id: String { row.id }
    }

    @State private var overviewRead = KeyedRead<WealthHistoryRequest, Int, WealthHistoryOverview>()
    @State private var contextError: Error?
    @State private var revision = 0
    @State private var detailRevision = 0
    @State private var inspection: Inspection?
    @State private var afterInspection: (() -> Void)?
    @State private var editingDate: DateOpening?
    @State private var editingComparison: DateOpening?
    @State private var refreshing = false

    private struct DateOpening: Identifiable {
        let id = UUID()
        let day: Date
    }

    private var overviewQuery: OverviewQuery { .init(request: navigation.request, revision: detailRevision) }

    private var visibleOverview: WealthHistoryOverview? {
        navigation.request.flatMap { overviewRead.retainedValue(for: $0) }
    }

    private var overviewError: (any Error)? {
        navigation.request.flatMap { overviewRead.error(for: $0, revision: detailRevision) }
    }

    var body: some View {
        Group {
            if let paths {
                page
                    .task(id: revision) { await loadContext(paths) }
                    .task(id: overviewQuery) {
                        await loadOverview(paths, overviewQuery)
                    }
                    .onLedgerInvalidation(paths, scope: .reports) { revision += 1 }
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
        .mainPage(strings: strings) {
            if let context = navigation.context, context.closedDays != nil {
                PageActionLayout { compact in
                    primaryDateControls(context, compact: compact)
                    comparisonControls(context)
                    moreDateActions(context, compact: compact)
                }
            }
            PageRefreshButton(title: strings.history("refresh"), id: "history-refresh") { revision += 1 }
                .disabled(paths == nil || refreshing)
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
                    if context.closedDays == nil {
                        Text(strings.history("noClosed")).font(.callout).foregroundStyle(.secondary)
                    }
                    summary.id("history-date-controls")
                    if let visibleOverview {
                        WealthConcentrationView(day: visibleOverview.left, strings: strings)
                            .id("history-concentration")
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

    @ViewBuilder
    private func primaryDateControls(_ context: WealthHistoryContext, compact: Bool) -> some View {
        if let days = context.closedDays, let dates = context.dates {
            if !compact {
                Button { stepDay(-1, context: context, dates: dates) } label: {
                    PageActionLabel(title: strings.history("previousDay"), symbol: "chevron.left", iconOnly: true)
                }
                .disabled(navigation.day == days.lowerBound)
                .help(strings.history("previousDay"))
                .accessibilityIdentifier("history-previous-day")
            }
            let title = strings.history("valuationDay")
            let value = dateLabel(navigation.day, context: context)
            LedgerPickerTrigger(title: value, label: title, value: value,
                                accessibilityID: "history-selected-day", help: title, presentation: .action {
                let day = navigation.day.flatMap(dates.day) ?? dates.day(context.lastClosedDate)
                editingDate = day.map(DateOpening.init(day:))
            })
            .popover(item: $editingDate, arrowEdge: .bottom) { opening in
                datePopover(context, dates: dates, opening: opening, compare: false)
            }
            if !compact {
                Button { stepDay(1, context: context, dates: dates) } label: {
                    PageActionLabel(title: strings.history("nextDay"), symbol: "chevron.right", iconOnly: true)
                }
                .disabled(navigation.day == "current")
                .help(strings.history("nextDay"))
                .accessibilityIdentifier("history-next-day")
            }
        }
    }

    private func moreDateActions(_ context: WealthHistoryContext, compact: Bool) -> some View {
        PageActionMenu(title: strings.catalog("catalog.pageFilter.moreActions"), symbol: "ellipsis", iconOnly: true) {
            if compact, let dates = context.dates, let days = context.closedDays {
                Button(strings.history("previousDay")) { stepDay(-1, context: context, dates: dates) }
                    .disabled(navigation.day == days.lowerBound)
                    .accessibilityIdentifier("history-previous-day")
                Button(strings.history("nextDay")) { stepDay(1, context: context, dates: dates) }
                    .disabled(navigation.day == "current")
                    .accessibilityIdentifier("history-next-day")
            }
            Button(strings.history("today")) { navigation.selectDay("current") }
                .disabled(navigation.day == "current")
                .accessibilityIdentifier("history-today")
            if let comparison = navigation.comparison, comparison != "current" {
                Button(strings.history("swapDays")) { navigation.swapDays() }
                    .accessibilityIdentifier("history-swap-days")
            }
            if let range = navigation.range {
                Button(strings.asset("openPeriodChanges")) { openAssetChanges(range, nil) }
                    .accessibilityIdentifier("wealth-history-open-asset-changes")
            }
        }
        .accessibilityIdentifier("history-more-actions")
    }

    @ViewBuilder
    private func comparisonControls(_ context: WealthHistoryContext) -> some View {
        if let dates = context.dates, context.closedDays != nil, navigation.day != "current" {
            let title = navigation.comparison.map { dateLabel($0, context: context) } ?? strings.history("compare")
            PageActionMenu(title: title, symbol: "calendar.badge.plus") {
                Button(strings.history("compareDate")) {
                    let day = navigation.comparison.flatMap(dates.day) ?? navigation.day.flatMap(dates.day)
                        ?? dates.day(context.lastClosedDate)
                    editingComparison = day.map(DateOpening.init(day:))
                }
                Button(strings.history("today")) { navigation.comparison = "current" }
                if navigation.comparison != nil {
                    Button(strings.history("removeComparison")) { navigation.comparison = nil }
                }
            }
            .accessibilityLabel(strings.history("compare"))
            .accessibilityValue(navigation.comparison.map { dateLabel($0, context: context) } ?? "")
            .accessibilityIdentifier("history-comparison")
            .popover(item: $editingComparison, arrowEdge: .bottom) { opening in
                datePopover(context, dates: dates, opening: opening, compare: true)
            }
        }
    }

    @ViewBuilder
    private func datePopover(_ context: WealthHistoryContext, dates: LedgerCalendar,
                             opening: DateOpening, compare: Bool) -> some View {
        if let bounds = calendarBounds(context, dates: dates) {
            WealthHistoryDatePopover(
                selection: opening.day, bounds: bounds, dates: dates, strings: strings,
                today: dates.day(context.today) ?? bounds.upperBound,
                defaultDay: context.defaultDate.flatMap(dates.day), compare: compare
            ) { day in
                chooseDate(dates.label(day), comparing: compare)
            }
        }
    }

    private struct WealthHistoryDatePopover: View {
        @Environment(\.dismiss) private var dismiss
        let selection: Date
        let bounds: ClosedRange<Date>
        let dates: LedgerCalendar
        let strings: AppLocalization
        let today: Date
        let defaultDay: Date?
        let compare: Bool
        let commit: (Date) -> Void

        var body: some View {
            var actions = [LedgerDateQuickAction(id: "history-date-first", title: strings.history("firstDay"), date: bounds.lowerBound)]
            if let defaultDay {
                actions.append(LedgerDateQuickAction(id: "history-date-default", title: strings.history("monthEnd"), date: defaultDay))
            }
            actions.append(LedgerDateQuickAction(id: "history-date-latest", title: strings.history("latestDay"), date: bounds.upperBound))

            return LedgerSingleDatePopoverContent(
                title: strings.history(compare ? "compareDate" : "valuationDay"),
                selection: selection,
                dates: dates,
                strings: strings,
                referenceDay: today,
                lowerBound: bounds.lowerBound,
                upperBound: bounds.upperBound,
                accessibilityID: compare ? "history-comparison-picker" : "history-date-picker",
                quickActions: actions,
                onSelect: commit,
                onClose: { dismiss() }
            )
        }
    }

    @ViewBuilder
    private var summary: some View {
        if let result = visibleOverview {
            SectionPanel(style: .prominent) {
                VStack(alignment: .leading, spacing: 12) {
                    if let comparison = result.right {
                        comparisonSummary(left: result.left, right: comparison, change: result.change,
                                          estimated: result.estimatedChange, result: result)
                    } else {
                        daySummary(result.left, result: result)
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

    private func daySummary(_ day: WealthHistoryDay, result: WealthHistoryOverview) -> some View {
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
                HStack(alignment: .top, spacing: 10) {
                    summaryMetrics(day, large: true)
                }
                VStack(alignment: .leading, spacing: 8) {
                    summaryMetrics(day, large: false)
                }
            }
        }
    }

    private func dayHeading(_ day: WealthHistoryDay, result: WealthHistoryOverview) -> some View {
        let date = day.date
        return Text(strings.history(day.current ? "currentTitle" : "closedTitle", strings.civilDate(date)))
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
            .help(strings.historyTime(day.cutoffAt, timezone: result.timezone))
    }

    @ViewBuilder
    private func summaryMetrics(_ day: WealthHistoryDay, large: Bool) -> some View {
        ForEach(WealthHistoryMetric.allCases) { metric in
            let value = metric.coverage(in: day.displayValuation)
            let amount = historyAmount(metric.amount(in: day.totals), valuation: value, currency: day.currency)
            let tone: ProductTone? = metric == .liabilities && value.amount != nil ? .loss : nil
            if large {
                SectionPanel(style: .inset, fillHeight: true) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(strings.history(metric.titleKey))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        FinancialAmountText(
                            formatted: amount,
                            decimalSeparator: strings.decimalSeparator,
                            size: metric == .netWorth ? 28 : 22,
                            weight: .semibold,
                            tone: tone
                        )
                        .fixedSize(horizontal: true, vertical: false)
                        if let qualifier = qualifier(value, metric: metric) {
                            Text(qualifier).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("history-total-" + metric.rawValue)
            } else {
                LabeledContent(strings.history(metric.titleKey)) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(amount).font(.financialAmount(.headline)).financialValueTone(tone)
                        if let qualifier = qualifier(value, metric: metric) {
                            Text(qualifier).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("history-total-" + metric.rawValue)
            }
        }
    }

    private func comparisonSummary(left: WealthHistoryDay, right: WealthHistoryDay,
                                   change: WealthHistoryTotals?, estimated: WealthHistoryTotals?,
                                   result: WealthHistoryOverview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    dayHeading(left, result: result)
                    coverageBadge(left.displayValuation.netWorth, current: left.current)
                    Text("→").foregroundStyle(.secondary)
                    dayHeading(right, result: result)
                    coverageBadge(right.displayValuation.netWorth, current: right.current)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        dayHeading(left, result: result)
                        coverageBadge(left.displayValuation.netWorth, current: left.current)
                    }
                    HStack(spacing: 6) {
                        dayHeading(right, result: result)
                        coverageBadge(right.displayValuation.netWorth, current: right.current)
                    }
                }
            }
            SectionPanel(style: .inset) {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Color.clear.frame(height: 1)
                        Text(strings.civilDate(left.date))
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                        Text(strings.civilDate(right.date))
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                        Text(strings.history("difference"))
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                    }
                    Divider().opacity(0.6).gridCellUnsizedAxes(.horizontal)
                    ForEach(WealthHistoryMetric.allCases) { metric in
                        let leftVal = metric.coverage(in: left.displayValuation)
                        let rightVal = metric.coverage(in: right.displayValuation)
                        let leftText = historyAmount(metric.amount(in: left.totals), valuation: leftVal, currency: left.currency, style: .full)
                        let rightText = historyAmount(metric.amount(in: right.totals), valuation: rightVal, currency: right.currency, style: .full)
                        let tone: ProductTone? = metric == .liabilities ? .loss : nil
                        GridRow {
                            Text(strings.history(metric.titleKey))
                                .font(.callout.weight(metric == .netWorth ? .semibold : .medium))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(leftText)
                                .font(.financialAmount(metric == .netWorth ? .headline : .callout))
                                .financialValueTone(tone)
                                .accessibilityIdentifier("history-total-" + metric.rawValue)
                            Text(rightText)
                                .font(.financialAmount(metric == .netWorth ? .headline : .callout))
                                .financialValueTone(tone)
                            if let change {
                                comparisonDeltaCell(metric, change: change, estimated: estimated, left: left)
                            } else {
                                Text(strings.text(.notAvailableMark)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .accessibilityIdentifier("history-comparison-difference")
        }
    }

    @ViewBuilder
    private func comparisonDeltaCell(_ metric: WealthHistoryMetric, change: WealthHistoryTotals,
                                     estimated: WealthHistoryTotals?, left: WealthHistoryDay) -> some View {
        let strictAmount = metric.amount(in: change)
        let estimate = estimated.flatMap { metric.amount(in: $0) }
        if let amount = strictAmount ?? estimate {
            let money = Money(amount: amount, currency: left.currency)
            if metric == .liabilities {
                Text(formatted(amount, currency: left.currency, style: .compact, signed: true))
                    .font(.financialAmount(.callout))
                    .financialValueTone(MoneyText.changeTone(for: amount))
                    .exactAmountHelp(money)
            } else {
                ChangeText(value: money, strings: strings, style: .compact)
                    .font(.financialAmount(.callout))
                    .exactAmountHelp(money)
            }
        } else {
            Text(strings.text(.notAvailableMark)).foregroundStyle(.secondary)
        }
    }

    private func reconciliation(_ value: WealthHistoryReconciliation, currency: String) -> some View {
        let supportedMoney = value.supported.map { Money(amount: $0, currency: currency) }
        let residualMoney = value.residual.map { Money(amount: $0, currency: currency) }
        return SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(strings.history("explanation")).font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 8)
                        reconciliationSummaryFacts(supported: supportedMoney, residual: residualMoney)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(strings.history("explanation")).font(.headline).accessibilityAddTraits(.isHeader)
                        reconciliationSummaryFacts(supported: supportedMoney, residual: residualMoney)
                    }
                }
                VStack(spacing: 2) {
                    AlternatingRows(value.contributions) { item in
                        let itemMoney = Money(amount: item.amount, currency: currency)
                        HStack(spacing: 9) {
                            EntityIcon(artwork: contributionArtwork(item.key), size: 22)
                            Text(strings.historyLabel("contribution", item.key, fallback: "otherContribution"))
                                .font(.callout)
                            Spacer(minLength: 8)
                            Text(itemMoney.display(strings, style: .compact, signed: true))
                                .font(.callout.weight(.medium))
                                .monospacedDigit()
                                .financialValueTone(MoneyText.changeTone(itemMoney))
                                .exactAmountHelp(itemMoney)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                    }
                }
                if !value.reasons.isEmpty, value.status != "partial" {
                    Text(strings.history("explanationUnavailable"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .id("history-explanation")
        .accessibilityIdentifier("history-difference-explanation")
    }

    private func reconciliationSummaryFacts(supported: Money?, residual: Money?) -> some View {
        HStack(spacing: 12) {
            reconciliationFact(strings.history("explained"), money: supported)
            reconciliationFact(strings.history("unexplained"), money: residual)
        }
        .font(.caption)
    }

    private func reconciliationFact(_ label: String, money: Money?) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            if let money {
                Text(money.display(strings, style: .compact, signed: true))
                    .fontWeight(.medium)
                    .monospacedDigit()
                    .financialValueTone(MoneyText.changeTone(money))
                    .exactAmountHelp(money)
            } else {
                Text(strings.text(.notAvailableMark))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func contributionArtwork(_ key: String) -> EntityIcon.Artwork {
        let symbol: String = switch key {
        case "income": "arrow.down.left.circle"
        case "external_flow": "arrow.left.arrow.right.circle"
        case "spending": "cart"
        case "dividend_interest": "percent"
        case "price_change": "chart.line.uptrend.xyaxis"
        case "fx_impact": "dollarsign.arrow.circlepath"
        case "fx_conversion_spread": "arrow.triangle.2.circlepath"
        case "fee": "receipt"
        case "liability_impact": "creditcard"
        case "adjustment": "slider.horizontal.3"
        case "residual": "ellipsis.circle"
        default: "circle.grid.2x2"
        }
        return .symbol(symbol)
    }

    private func composition(_ result: WealthHistoryOverview) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                ChartHeader(title: strings.history("composition")) {
                    HStack(spacing: 8) {
                        if result.right != nil {
                            GlassSegmentedPicker(title: strings.history("compositionScope"), selection: $navigation.role,
                                                 options: ["asset", "liability"], accessibilityID: "history-composition-scope") {
                                strings.history($0 == "asset" ? "assets" : "liabilities")
                            }
                            .onChange(of: navigation.role) { navigation.category = nil }
                        }
                        GlassSegmentedPicker(title: strings.history("compositionDimension"), selection: $navigation.dimension,
                                             options: WealthHistoryNavigation.Dimension.allCases, accessibilityID: "history-composition-dimension") {
                            strings.history($0.rawValue)
                        }
                    }
                }

                if result.right != nil {
                    let categories = result.categories?.filter { $0.role == navigation.role && $0.dimension == navigation.dimension.rawValue } ?? []
                    if categories.isEmpty { noComposition }
                    ForEach(categories.enumerated(), id: \.element.key) { index, item in
                        let name = categoryName(item.key)
                        let before = categoryValue(item.left, currency: result.left.currency)
                        let after = categoryValue(item.right, currency: result.right?.currency ?? result.left.currency)
                        let change = item.amountChange.map { strings.history("amountDifference", formatted($0, currency: result.left.currency, style: .compact, signed: true)) }
                        let shares = item.shareChangePp.map { strings.history("percentagePoints", $0) }
                        categoryButton(name: name, key: item.key, role: item.role, detail: strings.history("twoValues", before, after),
                                       secondary: [change, shares].compactMap { $0 }.joined(separator: " · "),
                                       secondaryTone: item.amountChange.flatMap { MoneyText.changeTone(for: $0) })
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .interactiveRow(cornerRadius: 6)
                            .alternatingDataRow(index)
                    }
                } else {
                    let day = result.left
                    let allocations = (navigation.dimension == .byClass ? day.byClass : day.byCurrency) ?? []
                    if allocations.isEmpty { noComposition }
                    AlternatingRows(allocations, interactive: true) { allocation in
                        let ratio = Double(allocation.share) ?? 0
                        categoryButton(name: categoryName(allocation.key), key: allocation.key, role: "asset",
                                       detail: formatted(allocation.amount, currency: day.currency, style: .compact),
                                       secondary: MoneyText.percentage(allocation.share, strings: strings),
                                       barRatio: ratio > 0 ? min(1, ratio / 100) : nil)
                    }
                }
            }
        }
        .id("history-composition")
    }

    private var noComposition: some View {
        Text(strings.history("noComposition")).font(.callout).foregroundStyle(.secondary)
    }

    private func categoryButton(name: String, key: String, role: String, detail: String, secondary: String,
                                secondaryTone: ProductTone? = nil, barRatio: Double? = nil) -> some View {
        let filter = WealthHistoryNavigation.Category(dimension: navigation.dimension, role: role, key: key)
        let selected = navigation.category == filter
        let artwork = navigation.dimension == .byClass ? DirectoryIcons.assetClassArtwork(key) : DirectoryIcons.currencyArtwork(key)
        return Button {
            navigation.category = selected ? nil : filter
            if !selected {
                navigation.scrollID = "history-accounts"
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 9) {
                    EntityIcon(artwork: artwork, size: navigation.dimension == .byCurrency ? 20 : 26)
                    Text(name)
                        .accessibilityLabel(navigation.dimension == .byCurrency ? CurrencyBadge.spokenLabel(key, locale: strings.locale) : name)
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(detail).font(.financialAmount(.callout))
                        if !secondary.isEmpty {
                            Text(secondary)
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(secondaryTone.map { palette.textTone($0) } ?? .secondary)
                        }
                    }
                    Image(systemName: selected ? "checkmark" : "chevron.forward")
                        .font(.caption).foregroundStyle(selected ? palette.accent : .secondary)
                }
                if let barRatio {
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.quaternary.opacity(0.5))
                            Capsule().fill(palette.series.opacity(0.75)).frame(width: max(2, geometry.size.width * barRatio))
                        }
                    }
                    .frame(height: 3.5)
                    .accessibilityHidden(true)
                }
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
                }
                if accounts.isEmpty {
                    Text(strings.history("noAccounts")).foregroundStyle(.secondary).font(.callout)
                }
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(accounts.enumerated(), id: \.element.id) { index, account in
                        let members = (children[account.id] ?? []).filter { child in
                            (navigation.category?.matches(child) ?? true) &&
                                (result.right == nil || !navigation.changesOnly || child.changed)
                        }
                        let expanded = Binding(
                            get: { navigation.expanded.contains(account.id) },
                            set: { next in
                                if next { navigation.expanded.insert(account.id) }
                                else { navigation.expanded.remove(account.id) }
                            }
                        )
                        Group {
                            if members.isEmpty {
                                accountRow(account, result: result, child: false)
                            } else {
                                HStack(spacing: 7) {
                                    FullWidthDisclosureHeader(isExpanded: expanded,
                                                              accessibilityID: "history-expand-" + account.accountId,
                                                              showsHover: false) {
                                        accountRowLabel(account, result: result, child: false)
                                    }
                                    Button {
                                        inspection = Inspection(row: account, result: result)
                                    } label: {
                                        Image(systemName: "info.circle")
                                            .font(.caption)
                                            .foregroundStyle(.tertiary)
                                            .frame(width: 24, height: 26)
                                            .contentShape(.rect)
                                    }
                                    .buttonStyle(.plain)
                                    .help(strings.history("evidence"))
                                    .accessibilityLabel(strings.text(.labeledValue, strings.history("evidence"), account.name))
                                    .accessibilityIdentifier("history-row-" + account.id)
                                }
                            }
                        }
                        .padding(.horizontal, 4)
                        .interactiveRow(cornerRadius: 6)
                        .alternatingDataRow(index)
                        if !members.isEmpty, expanded.wrappedValue {
                            AlternatingRows(members, interactive: true) { row in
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
            HStack(spacing: 7) {
                accountRowLabel(row, result: result, child: child)
                    .padding(.leading, child ? 0 : FullWidthDisclosureStyle.labelInset + 6)
                Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.tertiary)
                    .frame(width: 20)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("history-row-" + row.id)
    }

    private func accountRowLabel(_ row: WealthHistoryRow, result: WealthHistoryOverview, child: Bool) -> some View {
        let liability = row.role == "liability"
        return HStack(spacing: 9) {
            if !child {
                let icon = navigation.context?.accountIcons[row.accountId]
                let artwork = DirectoryIcons.accountArtwork(icon?.key ?? (liability ? "card" : "bank"),
                    type: icon?.accountType ?? (liability ? "credit_card" : "bank_account"),
                    institutionID: icon?.institutionId, institutionIconType: icon?.institutionIconType,
                    usesTypeIcon: icon?.usesTypeIcon == true)
                EntityIcon(artwork: artwork)
            }
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(rowLabel(row)).fontWeight(child ? .regular : .semibold)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(rowLabel(row))
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 3) {
                    let left = cellValue(row.left, currency: result.left.currency, liability: liability)
                    let right = result.right.map { cellValue(row.right, currency: $0.currency, liability: liability) }
                    Text(right.map { strings.history("twoValues", left, $0) } ?? left)
                        .monospacedDigit()
                    if let change = row.baseChange ?? row.estimatedBaseChange {
                        let changeMoney = Money(amount: change, currency: result.left.currency).signedAccountValue(liability: liability)
                        let compactChange = changeMoney.display(strings, style: .compact, signed: true)
                        Text(row.baseChange == nil ? strings.history("estimatedDifference", compactChange) : strings.history("amountDifference", compactChange))
                            .foregroundStyle(MoneyText.changeTone(changeMoney).map { palette.textTone($0) } ?? .secondary)
                            .font(.caption)
                            .monospacedDigit()
                            .exactAmountHelp(changeMoney)
                    }
                }
            }
        }
        .padding(.vertical, 8)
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
        .frame(minWidth: 340, idealWidth: 520, maxWidth: 580,
               minHeight: 310, idealHeight: 505, maxHeight: 580, alignment: .topLeading)
        .accessibilityIdentifier("history-inspector")
    }

    private func cellDetails(_ cell: WealthHistoryCell?, row: WealthHistoryRow, day: WealthHistoryDay,
                             result: WealthHistoryOverview) -> some View {
        let liability = row.role == "liability"
        return VStack(alignment: .leading, spacing: 7) {
            dayHeading(day, result: result)
            if let cell {
                LabeledContent(strings.history("rowStatus"), value: cellStatus(cell))
                LabeledContent(strings.history("baseAmount"), value: cellValue(cell, currency: day.currency, liability: liability))
                if let native = cell.nativeAmount, !cell.currency.isEmpty {
                    LabeledContent(strings.history("nativeAmount"), value: formatted(native, currency: cell.currency, liability: liability))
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

    private func historyAmount(_ strict: String?, valuation: Valuation, currency: String, liability: Bool = false, style: MoneyText.Style = .full) -> String {
        let amount = valuation.total.map { strict ?? $0.amount } ?? valuation.knownSubtotal?.amount
        return formatted(amount, currency: currency, liability: liability, style: style)
    }

    private func qualifier(_ value: Valuation, metric: WealthHistoryMetric) -> String? {
        if value.amount == nil { return strings.text(.unavailable) }
        if value.total == nil { return metric == .netWorth ? strings.history("trendKnownContribution") : nil }
        if isEstimated(value) { return strings.history("estimate") }
        return nil
    }

    private func isEstimated(_ value: Valuation) -> Bool {
        value.chartState == .provisional
    }

    @ViewBuilder
    private func coverageBadge(_ value: Valuation, current: Bool) -> some View {
        let missing = value.quality.unpricedCount
        if missing > 0 {
            StatusBadge(label: strings.history("coverageMissing", strings.count(missing)),
                        symbol: "exclamationmark.circle", tone: .warning)
                .font(.caption)
                .accessibilityIdentifier("history-coverage")
        } else if value.total == nil {
            StatusBadge(label: strings.history("coverageUnavailable"),
                        symbol: "exclamationmark.circle", tone: .warning)
                .font(.caption)
                .accessibilityIdentifier("history-coverage")
        } else if current || isEstimated(value) {
            StatusBadge(label: strings.history("estimate"),
                        symbol: "clock", tone: .neutral)
                .font(.caption)
                .accessibilityIdentifier("history-coverage")
        }
    }

    private func cellValue(_ cell: WealthHistoryCell?, currency: String, liability: Bool) -> String {
        guard let cell else { return strings.history("status.absent") }
        guard let valuation = cell.displayValuation else { return formatted(cell.baseAmount, currency: currency, liability: liability, style: .compact) }
        let amount = historyAmount(cell.baseAmount, valuation: valuation, currency: currency, liability: liability, style: .compact)
        if valuation.chartState != .provisional, let marker = qualifier(valuation, metric: .assets) {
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
            return strings.text(AssetComposition.classLabel(key))
        }
    }

    private func categoryValue(_ value: WealthHistoryCategory.Cell, currency: String) -> String {
        if let amount = value.amount {
            let valueText = formatted(amount, currency: currency, style: .compact)
            return value.share.map { strings.history("qualifiedAmount", valueText, MoneyText.percentage($0, strings: strings)) } ?? valueText
        }
        if let known = value.knownAmount {
            return formatted(known, currency: currency, style: .compact)
        }
        return strings.historyLabel("status", value.status)
    }

    private func formatted(_ amount: String?, currency: String, liability: Bool = false, style: MoneyText.Style = .full, signed: Bool = false) -> String {
        guard let amount else { return strings.text(.notAvailableMark) }
        return Money(amount: amount, currency: currency).signedAccountValue(liability: liability).display(strings, style: style, signed: signed)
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
        } catch {
            if !Task.isCancelled { contextError = error }
        }
    }

    private func loadOverview(_ paths: LedgerPaths, _ query: OverviewQuery) async {
        guard let request = query.request, navigation.context != nil, query == overviewQuery, !Task.isCancelled else { return }
        let ticket = overviewRead.begin(request, revision: query.revision, retainingValue: true)
        do {
            let result = try await WealthHistoryClient.overview(paths, request)
            guard !Task.isCancelled, query == overviewQuery else { return }
            overviewRead.finish(ticket, value: result)
        } catch {
            guard !Task.isCancelled, query == overviewQuery else { return }
            overviewRead.fail(ticket, error: error)
        }
    }
}
