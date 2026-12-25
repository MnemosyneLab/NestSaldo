import SwiftUI

struct WealthHistoryScreen: View {
    let paths: LedgerPaths?
    let strings: AppLocalization
    @ObservedObject var navigation: WealthHistoryNavigation
    @Environment(\.themePalette) var palette
    let openLedger: (String, String?, LedgerDayRange) -> Void
    let openAccount: (String) -> Void
    let openInstrument: (String) -> Void
    let openMaintenance: (MarketTarget?, String, WealthHistoryRange) -> Void
    let openAssetChanges: (WealthHistoryRange, String?) -> Void

    struct OverviewQuery: Equatable {
        let request: WealthHistoryRequest?
        let revision: Int
    }

    struct Inspection: Identifiable {
        let row: WealthHistoryRow
        let result: WealthHistoryOverview
        var id: String { row.id }
    }

    @State var overviewRead = KeyedRead<WealthHistoryRequest, Int, WealthHistoryOverview>()
    @State var contextError: Error?
    @State var revision = 0
    @State var detailRevision = 0
    @State var inspection: Inspection?
    @State var afterInspection: (() -> Void)?
    @State var editingDate: DateOpening?
    @State var editingComparison: DateOpening?
    @State var refreshing = false

    struct DateOpening: Identifiable {
        let id = UUID()
        let day: Date
    }

    var overviewQuery: OverviewQuery { .init(request: navigation.request, revision: detailRevision) }

    var visibleOverview: WealthHistoryOverview? {
        navigation.request.flatMap { overviewRead.retainedValue(for: $0) }
    }

    var overviewError: (any Error)? {
        navigation.request.flatMap { overviewRead.error(for: $0, revision: detailRevision) }
    }


    init(paths: LedgerPaths?, strings: AppLocalization, navigation: WealthHistoryNavigation,
         openLedger: @escaping (String, String?, LedgerDayRange) -> Void,
         openAccount: @escaping (String) -> Void,
         openInstrument: @escaping (String) -> Void,
         openMaintenance: @escaping (MarketTarget?, String, WealthHistoryRange) -> Void,
         openAssetChanges: @escaping (WealthHistoryRange, String?) -> Void) {
        self.paths = paths
        self.strings = strings
        _navigation = ObservedObject(wrappedValue: navigation)
        self.openLedger = openLedger
        self.openAccount = openAccount
        self.openInstrument = openInstrument
        self.openMaintenance = openMaintenance
        self.openAssetChanges = openAssetChanges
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

    var page: some View {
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
                    PanelLoadingState(title: strings.history("loading"), minHeight: 160)
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, MainPageLayout.inset)
            .mainPageColumn()
        }
        .scrollEdgeEffectStyle(.hard, for: .top)
        .scrollPosition(id: $navigation.scrollID, anchor: .top)
        .accessibilityIdentifier("wealth-history-page")
    }

    @ViewBuilder
    func primaryDateControls(_ context: WealthHistoryContext, compact: Bool) -> some View {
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

    func moreDateActions(_ context: WealthHistoryContext, compact: Bool) -> some View {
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
            if let range = visibleOverview?.assetChangesRange {
                Button(strings.asset("openPeriodChanges", strings.assetPeriod(range))) {
                    openAssetChanges(range, nil)
                }
                .accessibilityIdentifier("wealth-history-open-asset-changes")
            }
        }
        .accessibilityIdentifier("history-more-actions")
    }

    @ViewBuilder
    func comparisonControls(_ context: WealthHistoryContext) -> some View {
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
    func datePopover(_ context: WealthHistoryContext, dates: LedgerCalendar,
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

    struct WealthHistoryDatePopover: View {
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
    var summary: some View {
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
            PanelLoadingState(title: strings.history("readingDay"), minHeight: 122)
        }
    }

    func daySummary(_ day: WealthHistoryDay, result: WealthHistoryOverview) -> some View {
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
                .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 8) {
                    summaryMetrics(day, large: false)
                }
            }
        }
    }

    func dayHeading(_ day: WealthHistoryDay, result: WealthHistoryOverview) -> some View {
        let date = day.date
        return Text(strings.history(day.current ? "currentTitle" : "closedTitle", strings.civilDate(date)))
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
            .help(strings.historyTime(day.cutoffAt, timezone: result.timezone))
    }

    @ViewBuilder
    func summaryMetrics(_ day: WealthHistoryDay, large: Bool) -> some View {
        ForEach(WealthHistoryMetric.allCases) { metric in
            let value = metric.coverage(in: day.displayValuation)
            let money = historyMoney(metric.amount(in: day.totals), valuation: value, currency: day.currency)
            let amount = money?.display(strings) ?? strings.text(.notAvailableMark)
            let hasLiability = metric == .liabilities && (money.map { MoneyText.direction(of: $0.amount) != 0 } ?? false)
            let tone: ProductTone? = hasLiability ? .loss : nil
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
                        .exactAmountHelp(money)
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
                        FinancialValueText(money, strings: strings, role: .headline, tone: tone)
                        if let qualifier = qualifier(value, metric: metric) {
                            Text(qualifier).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("history-total-" + metric.rawValue)
            }
        }
    }

    func comparisonSummary(left: WealthHistoryDay, right: WealthHistoryDay,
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
                        let leftMoney = historyMoney(metric.amount(in: left.totals), valuation: leftVal, currency: left.currency)
                        let rightMoney = historyMoney(metric.amount(in: right.totals), valuation: rightVal, currency: right.currency)
                        let role: FinancialAmountRole = metric == .netWorth ? .headline : .row
                        let tone: ProductTone? = metric == .liabilities ? .loss : nil
                        GridRow {
                            Text(strings.history(metric.titleKey))
                                .font(.callout.weight(metric == .netWorth ? .semibold : .medium))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            FinancialValueText(leftMoney, strings: strings, role: role, tone: leftMoney == nil ? nil : tone)
                                .accessibilityIdentifier("history-total-" + metric.rawValue)
                            FinancialValueText(rightMoney, strings: strings, role: role, tone: rightMoney == nil ? nil : tone)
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
    func comparisonDeltaCell(_ metric: WealthHistoryMetric, change: WealthHistoryTotals,
                                     estimated: WealthHistoryTotals?, left: WealthHistoryDay) -> some View {
        let strictAmount = metric.amount(in: change)
        let estimate = estimated.flatMap { metric.amount(in: $0) }
        if let amount = strictAmount ?? estimate {
            let money = Money(amount: amount, currency: left.currency)
            if metric == .liabilities {
                FinancialValueText(money, strings: strings, style: .compact, signed: true, colorBySign: true)
            } else {
                ChangeText(value: money, strings: strings, style: .compact)
            }
        } else {
            Text(strings.text(.notAvailableMark)).foregroundStyle(.secondary)
        }
    }

    func reconciliation(_ value: WealthHistoryReconciliation, currency: String) -> some View {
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
                VStack(spacing: 0) {
                    AlternatingRows(value.contributions) { item in
                        let itemMoney = Money(amount: item.amount, currency: currency)
                        HStack(spacing: 9) {
                            EntityIcon(artwork: contributionArtwork(item.key), size: 22)
                            Text(strings.historyLabel("contribution", item.key, fallback: "otherContribution"))
                                .font(.callout)
                            Spacer(minLength: 8)
                            FinancialValueText(itemMoney, strings: strings, style: .compact, signed: true,
                                               role: .rowMedium, colorBySign: true)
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

    func reconciliationSummaryFacts(supported: Money?, residual: Money?) -> some View {
        HStack(spacing: 12) {
            reconciliationFact(strings.history("explained"), money: supported)
            reconciliationFact(strings.history("unexplained"), money: residual)
        }
        .font(.caption)
    }

    func reconciliationFact(_ label: String, money: Money?) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            if let money {
                FinancialValueText(money, strings: strings, style: .compact, signed: true,
                                   role: .caption, colorBySign: true)
            } else {
                Text(strings.text(.notAvailableMark))
                    .foregroundStyle(.secondary)
            }
        }
    }

    func contributionArtwork(_ key: String) -> EntityIcon.Artwork {
        switch key {
        case "income", "external_flow", "spending", "dividend_interest", "price_change",
             "fx_impact", "fx_conversion_spread", "fee", "liability_impact", "adjustment", "residual":
            return .catalogArtwork("HistoryContribution-" + key)
        default:
            return .catalogArtwork("HistoryContribution-other")
        }
    }

    func composition(_ result: WealthHistoryOverview) -> some View {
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

    var noComposition: some View {
        PanelEmptyState(title: strings.history("noComposition"), symbol: "chart.pie", minHeight: 72)
    }

    func categoryButton(name: String, key: String, role: String, detail: String, secondary: String,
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

    func accounts(_ result: WealthHistoryOverview) -> some View {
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

    func accountRow(_ row: WealthHistoryRow, result: WealthHistoryOverview, child: Bool) -> some View {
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

    func accountRowLabel(_ row: WealthHistoryRow, result: WealthHistoryOverview, child: Bool) -> some View {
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
                    FinancialValueText(right.map { strings.history("twoValues", left, $0) } ?? left, role: .row)
                    if let change = row.baseChange ?? row.estimatedBaseChange {
                        let changeMoney = Money(amount: change, currency: result.left.currency).signedAccountValue(liability: liability)
                        let compactChange = changeMoney.display(strings, style: .compact, signed: true)
                        FinancialValueText(
                            row.baseChange == nil
                                ? strings.history("estimatedDifference", compactChange)
                                : strings.history("amountDifference", compactChange),
                            role: .caption,
                            tone: MoneyText.changeTone(changeMoney) ?? .neutral,
                            help: changeMoney.exactDescription
                        )
                    }
                }
            }
        }
        .padding(.vertical, 8)
    }

    func rowLabel(_ row: WealthHistoryRow) -> String {
        switch row.kind {
        case "balance": strings.history("recordedBalance")
        case "cash": strings.history("currencyCash", row.name)
        default: row.name
        }
    }

}
