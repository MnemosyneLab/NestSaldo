import SwiftUI

struct InvestmentPortfolioView: View {
    let paths: LedgerPaths
    @ObservedObject var navigation: InvestmentNavigation
    let revision: Int
    let strings: AppLocalization
    let openAccount: (String) -> Void

    @State private var page: PortfolioAllocationPage?
    @State private var trend: InvestmentPortfolioTrend?
    @State private var pageFailed = false
    @State private var trendFailed = false
    @State private var refresh = 0
    @State private var retryTrend = 0
    @State private var category: String?
    @State private var showsCategories = false
    @State private var showsDailyValues = false

    private var query: String? {
        guard let page, let zone = TimeZone(identifier: page.calendar.timezone) else { return nil }
        let dates = LedgerCalendar(timeZone: zone)
        guard let bounds = chosenRange(page.calendar, dates: dates) else { return nil }
        return dates.label(bounds.start) + ":" + dates.label(bounds.end)
    }

    var body: some View {
        Group {
            if let page {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if pageFailed {
                            HStack {
                                Text(strings.investment("portfolio.failed")).foregroundStyle(.secondary)
                                Button(strings.text(.retry)) { refresh += 1 }
                            }
                        }
                        summary(page).id("summary")
                        allocation(page.allocation).id("allocation")
                        trendPanel(page.calendar).id("trend")
                        accounts(page.allocation.accounts).id("accounts")
                    }
                    .scrollTargetLayout()
                    .padding(.bottom, MainPageLayout.inset)
                }
                .scrollPosition(id: $navigation.portfolioScrollID)
                .accessibilityIdentifier("investment-portfolio")
            } else if pageFailed {
                ProductStateView(title: strings.investment("portfolio.failed"), symbol: "exclamationmark.triangle",
                                 detail: strings.investment("failed.detail")) {
                    Button(strings.text(.retry)) { refresh += 1 }
                }
            } else {
                ProgressView(strings.investment("loading")).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: [revision, refresh]) { await loadPage() }
        .task(id: [query ?? "", String(revision), String(refresh), String(retryTrend)]) {
            if let query { await loadTrend(query) }
        }
    }

    private func summary(_ page: PortfolioAllocationPage) -> some View {
        SectionPanel(style: .prominent) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 24) {
                    headline(page).frame(minWidth: 178, alignment: .leading)
                    Spacer(minLength: 16)
                    scope(page).frame(minWidth: 165, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 8) { headline(page); scope(page) }
            }
        }
    }

    private func headline(_ page: PortfolioAllocationPage) -> some View {
        MetricCard(title: strings.investment("portfolio.value"), value: page.allocation.displayValuation,
                   id: "investment-portfolio-value", prominent: true, strings: strings)
    }

    private func scope(_ page: PortfolioAllocationPage) -> some View {
        let state = page.allocation.displayValuation.chartState
        let dateText = strings.civilDate(page.calendar.today)
        return VStack(alignment: .leading, spacing: 4) {
            Text(state == .verified ? dateText : strings.investment("portfolio.asOf", dateText))
                .font(.callout.weight(.medium)).accessibilityIdentifier("investment-portfolio-date")
            let unpriced = page.allocation.displayValuation.quality.unpricedCount
            if unpriced > 0 {
                StatusBadge(label: strings.text(unpriced == 1 ? .missingValue : .missingValues, strings.count(unpriced)),
                            symbol: "exclamationmark.circle", tone: .warning)
            }
        }
    }

    private func allocation(_ allocation: PortfolioAllocationPage.Allocation) -> some View {
        let valuation = allocation.displayValuation
        // The allocation can draw known components even when its total is unavailable.
        let state: ChartValueState = valuation.chartState == .knownSubtotal ? .partial : valuation.chartState
        let rows = allocation.byInstrumentType.map { item in
            FinancialChartRow(id: item.key, label: strings.text(AssetComposition.classLabel(item.key)),
                              amount: item.amount, state: state,
                              shareBps: valuation.amount.map { MoneyText.direction(of: $0.amount) != 0 } == true ? item.shareBps : nil)
        }
        return SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                Text(strings.investment("portfolio.allocation")).font(.headline).accessibilityAddTraits(.isHeader)
                if rows.isEmpty {
                    Text(strings.investment("portfolio.noAllocation")).foregroundStyle(.secondary)
                } else {
                    if valuation.quality.unpricedCount > 0 {
                        Text(strings.investment("portfolio.shareBasis")).font(.caption).foregroundStyle(.secondary)
                    }
                    CategoryDonutChart(rows: rows, side: .assets, strings: strings, selection: $category,
                                       showsProvisionalQuality: false, sideBySideAtWidth: 520,
                                       categoryArtwork: DirectoryIcons.instrumentTypeArtwork)
                    Divider().opacity(0.6)
                    let tableData = OverviewCompositionTableData(rows: rows, strings: strings)
                    ChartDataDisclosure(isExpanded: $showsCategories, accessibilityID: "investment-portfolio-category-table") {
                        Text(strings.catalog("catalog.charts.data"))
                    } accessory: {
                        ChartCopyButton(strings: strings, accessibilityID: "investment-portfolio-allocation-copy") {
                            tableData.tsv
                        }
                    } content: {
                        CompositionTable(data: tableData,
                                         selection: category, accessibilityPrefix: "investment-portfolio-allocation",
                                         showsCopyButton: false,
                                         categoryArtwork: DirectoryIcons.instrumentTypeArtwork)
                    }
                }
            }
        }
    }

    private func accounts(_ accounts: [LedgerAccountRow]) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                Text(strings.investment("portfolio.accounts")).font(.headline).accessibilityAddTraits(.isHeader)
                if accounts.isEmpty {
                    Text(strings.investment("portfolio.noAccounts")).foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 2) {
                        AlternatingRows(accounts, interactive: true) { row in
                            Button { openAccount(row.id) } label: {
                                HStack(alignment: .top, spacing: 9) {
                                    EntityIcon(artwork: DirectoryIcons.accountArtwork(row.displayIconKey, type: row.account.accountType,
                                        institutionID: row.account.institutionId, institutionIconType: row.institutionIconType,
                                        usesTypeIcon: row.usesTypeIcon == true))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(row.account.name).fontWeight(.medium)
                                        if let institution = row.institutionName {
                                            Text(institution).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }.multilineTextAlignment(.leading)
                                    Spacer(minLength: 5)
                                    Text(row.baseValue?.display(strings) ?? strings.text(.unavailable))
                                        .font(.financialAmount(.callout))
                                        .fixedSize(horizontal: true, vertical: false)
                                    Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 4).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("investment-portfolio-account-" + row.id)
                        }
                    }
                }
            }
        }
    }

    private func trendPanel(_ calendar: PortfolioAllocationPage.Calendar) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                ChartHeader(title: strings.investment("portfolio.trend")) { rangeControl(calendar) }
                if trendFailed {
                    Text(strings.investment("portfolio.failed")).foregroundStyle(.secondary)
                    Button(strings.text(.retry)) { retryTrend += 1 }
                } else if let trend, trend.range == query {
                    trendResults(trend)
                } else {
                    ProgressView(strings.investment("loading"))
                }
            }
        }
    }

    @ViewBuilder private func trendResults(_ trend: InvestmentPortfolioTrend) -> some View {
        let observations = trend.points.map(\.chartRow)
        let plot = DailyChartPoint.make(observations)
        if let first = plot.first?.date, let last = plot.last?.date, plot.contains(where: { $0.row.coordinate != nil }) {
            let domain = first == last ? first.addingTimeInterval(-43_200)...last.addingTimeInterval(43_200) : first...last
            DailyTrendChart(points: plot, dates: domain, valueTitle: strings.investment("portfolio.value"),
                            accessibilityTitle: strings.investment("portfolio.trend"), strings: strings,
                            selection: $navigation.portfolioDay, accessibilityID: "investment-portfolio-trend-chart",
                            connections: DailyChartConnection.make(daily: plot, shown: plot))
        } else {
            Label(strings.investment("portfolio.noTrend"), systemImage: "chart.xyaxis.line").foregroundStyle(.secondary)
        }
        if let point = trend.points.first(where: { $0.id == navigation.portfolioDay }) {
            trendRow(point).accessibilityIdentifier("investment-portfolio-selected-day")
        }
        if !trend.points.isEmpty {
            Divider().opacity(0.6)
            ChartDataDisclosure(isExpanded: $showsDailyValues, accessibilityID: "investment-portfolio-trend-table") {
                Text(strings.catalog("catalog.charts.data"))
            } accessory: {
                ChartCopyButton(strings: strings) {
                    trend.points.map { point in
                        let row = point.chartRow
                        return [strings.civilDate(point.id), row.amount?.exactDescription ?? strings.text(.unavailable),
                                strings.text(row.state.label)]
                    }
                }
            } content: {
                LedgerDataTable(rows: Array(trend.points.reversed()), columns: [
                    .init(strings.text(.chartDate), text: { strings.civilDate($0.id) }, sortValue: { .key($0.id) }),
                    .init(strings.investment("portfolio.value"), numeric: true, financial: true, cell: { point in
                        let amount = point.chartRow.amount
                        return .init(amount?.display(strings) ?? strings.text(.notAvailableMark),
                                     help: amount?.exactDescription,
                                     rawSortValue: .decimal(amount?.amount))
                    }),
                    .init(strings.catalog("catalog.charts.quality"), text: { strings.text($0.chartRow.state.label) })
                ], selection: $navigation.portfolioDay, accessibilityID: "investment-portfolio-trend-data")
            }
        }
    }

    private func trendRow(_ point: InvestmentPortfolioTrend.Point) -> some View {
        let row = point.chartRow
        return DetailFactRow(label: strings.civilDate(point.id)) {
            VStack(alignment: .trailing, spacing: 3) {
                Text(row.amount?.display(strings) ?? strings.text(.notAvailableMark))
                    .font(.financialAmount(.callout))
                if row.state != .verified {
                    Text(strings.text(row.state.label)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func rangeControl(_ calendar: PortfolioAllocationPage.Calendar) -> some View {
        if let zone = TimeZone(identifier: calendar.timezone) {
            let dates = LedgerCalendar(timeZone: zone)
            if let first = dates.day(calendar.originDate), let today = dates.day(calendar.today), first <= today {
                let bounds = first...today
                let selection = Binding<LedgerDayRange?> {
                    chosenRange(calendar, dates: dates)
                } set: { range in
                    navigation.portfolioRange = range.map { dates.label($0.start)...dates.label($0.end) }
                }
                LedgerDateRangePicker(title: strings.investment("portfolio.range"), selection: selection, dates: dates,
                                      referenceDay: today, strings: strings, accessibilityID: "investment-portfolio-range",
                                      allowedDays: bounds, shortcuts: shortcuts(bounds, dates: dates),
                                      selectedShortcut: $navigation.portfolioShortcut, allowsClearing: false, glass: true)
            }
        }
    }

    private func chosenRange(_ calendar: PortfolioAllocationPage.Calendar, dates: LedgerCalendar) -> LedgerDayRange? {
        guard let first = dates.day(calendar.originDate), let today = dates.day(calendar.today), first <= today else { return nil }
        if let range = navigation.portfolioRange,
           let from = dates.day(range.lowerBound), let to = dates.day(range.upperBound),
           max(first, from) <= min(today, to) {
            return dates.range(start: max(first, from), end: min(today, to))
        }
        return dates.range(start: max(first, dates.calendar.date(byAdding: .month, value: -1, to: today) ?? first), end: today)
    }

    private func shortcuts(_ bounds: ClosedRange<Date>, dates: LedgerCalendar) -> [LedgerDateRangePicker.Shortcut] {
        let today = bounds.upperBound
        let first = bounds.lowerBound
        let specs: [(String, Date?, LedgerPeriodWidth)] = [
            ("1d", today, .days(1)),
            ("1w", dates.calendar.date(byAdding: .day, value: -6, to: today), .days(7)),
            ("1m", dates.calendar.date(byAdding: .month, value: -1, to: today), .months(1)),
            ("3m", dates.calendar.date(byAdding: .month, value: -3, to: today), .months(3)),
            ("6m", dates.calendar.date(byAdding: .month, value: -6, to: today), .months(6)),
            ("1y", dates.calendar.date(byAdding: .month, value: -12, to: today), .months(12)),
            ("all", first, .entireHistory)
        ]
        return specs.compactMap { key, from, width in
            guard let from, let range = dates.range(start: max(first, from), end: today) else { return nil }
            return .init(id: key, title: strings.catalog("catalog.overview.preset." + key), range: range, width: width)
        }
    }

    private func loadPage() async {
        pageFailed = false
        do {
            let result = try await InvestmentClient.portfolio(paths)
            if !Task.isCancelled { page = result }
        } catch {
            if !Task.isCancelled { pageFailed = true }
        }
    }

    private func loadTrend(_ request: String) async {
        trend = nil
        trendFailed = false
        do {
            let result = try await InvestmentClient.portfolioTrend(paths, range: request)
            guard !Task.isCancelled, request == query else { return }
            trend = result
            if !result.points.contains(where: { $0.id == navigation.portfolioDay }) {
                navigation.portfolioDay = nil
            }
        } catch {
            if !Task.isCancelled { trendFailed = true }
        }
    }
}
