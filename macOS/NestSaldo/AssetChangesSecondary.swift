import SwiftUI

struct AssetChangesTrendView: View {
    let paths: LedgerPaths
    let query: AssetChangesQuery
    let strings: AppLocalization
    let context: AssetChangesContext
    let revision: Int
    @Binding var metric: String
    @Binding var granularity: String
    @Binding var selectedPeriod: String?
    let openWealthDay: (String) -> Void
    let openMaintenance: () -> Void
    @Environment(\.themePalette) private var palette

    private struct Request: Equatable {
        let paths: LedgerPaths
        let query: AssetChangesQuery
        let metric, granularity: String
    }

    @State private var captured: Request?
    @State private var result: AssetChangesTrendResult?
    @State private var timeline: Timeline?
    @State private var failure: Request?
    @State private var retry = 0
    @State private var showsData = false

    private static let metricGroups: [(key: String, items: [String])] = [
        ("balance", ["net_worth", "assets", "liabilities"]),
        ("cashflow", ["external_flow", "income", "spending", "fees"]),
        ("investment", ["investment_return", "return_rate", "dividend_interest", "price_change", "fx_impact", "fx_conversion_spread"]),
        ("summary", ["net_change", "residual"]),
    ]
    private static let levelMetrics = ["net_worth", "assets", "liabilities"]
    private static let intervals = ["day", "week", "month"]

    private var request: Request {
        Request(paths: paths, query: query, metric: metric, granularity: granularity)
    }

    var body: some View {
        let request = request
        SectionPanel {
            VStack(alignment: .leading, spacing: 12) {
                ChartHeader(title: strings.asset("mode.trend")) { controls }
                if captured == request, let result, let timeline {
                    contents(result, timeline: timeline)
                }
                if failure == request {
                    AssetSecondaryRetry(strings: strings) { retry += 1 }
                } else if captured != request {
                    ProgressView(strings.asset("loading"))
                        .frame(maxWidth: .infinity, minHeight: 125)
                        .accessibilityIdentifier("asset-trend-loading")
                }
            }
        }
        .task(id: AssetSecondaryTask(request: request, revision: revision, retry: retry)) { await load(request) }
        .accessibilityIdentifier("asset-trend")
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                metricPicker.fixedSize(horizontal: true, vertical: false)
                intervalPicker.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 9) {
                metricPicker
                intervalPicker
            }
        }
    }

    private var metricPicker: some View {
        Menu {
            ForEach(Self.metricGroups, id: \.key) { group in
                Section(strings.asset("metricGroup." + group.key)) {
                    ForEach(group.items, id: \.self) { item in
                        Button(metricName(item)) { metric = item }
                    }
                }
            }
        } label: {
            Label(metricName(metric), systemImage: "line.3.horizontal.decrease")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel(strings.asset("trendMetric"))
        .accessibilityIdentifier("asset-trend-metric")
    }

    private var intervalPicker: some View {
        GlassSegmentedPicker(title: strings.asset("trendInterval"), selection: $granularity,
                             options: Self.intervals, accessibilityID: "asset-trend-interval") { interval in
            strings.assetLabel("interval", interval, fallback: strings.asset("trendInterval"))
        }
    }

    @ViewBuilder private func contents(_ result: AssetChangesTrendResult, timeline: Timeline) -> some View {
        let isLevel = Self.levelMetrics.contains(metric)
        let amountStyle: MoneyText.Style = isLevel ? .full : .compact

        AssetSecondaryCoverage(status: result.status, forced: nil, strings: strings)
        if let dateDomain = timeline.domain, timeline.plot.contains(where: { $0.row.coordinate != nil }) {
            let currency = timeline.plot.lazy.compactMap { $0.row.amount?.currency }.first
            let title = metric == "return_rate" ? strings.asset("trendRateAxis")
                : [metricName(metric), currency].compactMap { $0 }.joined(separator: " · ")
            DailyTrendChart(points: timeline.plot, dates: dateDomain, valueTitle: title,
                            accessibilityTitle: title, strings: strings,
                            selection: $selectedPeriod, accessibilityID: "asset-trend-chart",
                            percentageAxis: metric == "return_rate", groupedDates: granularity != "day",
                            connections: timeline.connections, amountStyle: amountStyle)
        } else {
            Label(strings.asset("trendNoValues"), systemImage: "chart.xyaxis.line")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 110)
                .accessibilityIdentifier("asset-trend-empty")
        }
        if timeline.gaps > 0, metric != "return_rate" {
            Button(strings.asset("periodGaps"), action: openMaintenance)
                .accessibilityIdentifier("asset-trend-period-gaps")
        }
        if granularity == "day", let id = selectedPeriod, context.calendar?.day(id) != nil,
           timeline.entries.contains(where: { $0.id == id && $0.point?.available == true }) {
            Button(strings.text(.labeledValue, strings.asset("openWealthDay"), strings.civilDate(id))) { openWealthDay(id) }
                .accessibilityIdentifier("asset-trend-open-wealth-day")
        }
        if !timeline.entries.isEmpty {
            Divider().opacity(0.6)
            ChartDataDisclosure(isExpanded: $showsData, accessibilityID: "asset-trend-data-toggle") {
                Text(strings.catalog("catalog.charts.data"))
            } accessory: {
                ChartCopyButton(strings: strings) {
                    let header = [granularity == "day" ? strings.text(.chartDate) : strings.asset("period"),
                                  metricName(metric), strings.catalog("catalog.charts.quality")]
                    let body = timeline.entries.map { entry in
                        let exact = isLevel ? nil : entry.row.amount?.exactDescription
                        return [entry.row.label, exact ?? entry.row.hoverValue(strings), strings.text(entry.row.state.label)]
                    }
                    return [header] + body
                }
            } content: {
                LedgerDataTable(rows: timeline.entries, columns: [
                    .init(granularity == "day" ? strings.text(.chartDate) : strings.asset("period"),
                          text: periodLabel, sortValue: { .key($0.id) }),
                    .init(metricName(metric), numeric: true, financial: metric != "return_rate", cell: { entry in
                        let value = entry.row.hoverValue(strings, style: amountStyle)
                        let tone = isLevel ? nil
                            : MoneyText.changeTone(for: entry.row.percentage ?? entry.row.amount?.amount)
                        return .init(value, help: entry.row.amount?.exactDescription, tone: tone,
                                     rawSortValue: .decimal(entry.row.percentage ?? entry.row.amount?.amount))
                    }),
                    .init(strings.catalog("catalog.charts.quality"), text: entryQuality)
                ], selection: $selectedPeriod, accessibilityID: "asset-trend-data",
                   rowIdentifier: { "asset-trend-row-" + $0.id })
            }
        }
    }

    private func entryQuality(_ entry: Timeline.Entry) -> String {
        let status = strings.text(entry.row.state.label)
        guard metric == "return_rate", let point = entry.point, point.totalDays > 0 else { return status }
        let coverage = strings.catalog("catalog.calendar.coverage", strings.count(point.ratedDays), strings.count(point.totalDays))
        return strings.text(.joinedDetails, status, coverage)
    }

    private func periodLabel(_ entry: Timeline.Entry) -> String {
        if granularity == "week" {
            return strings.asset("trendPointDay", strings.civilDate(entry.id))
        }
        if granularity == "month" {
            let format = Date.FormatStyle(locale: strings.locale, calendar: ChartCivilDay.calendar,
                                          timeZone: ChartCivilDay.timeZone).month(.abbreviated).year()
            return entry.date.formatted(format)
        }
        return strings.civilDate(entry.id)
    }

    private func metricName(_ name: String) -> String {
        strings.assetLabel("metric", name, fallback: strings.asset("trendMetric"))
    }

    private func load(_ request: Request) async {
        failure = nil
        do {
            let next = try await AssetChangesClient.trend(request.paths, request.query,
                                                         granularity: request.granularity, metric: request.metric)
            try Task.checkCancellation()
            let projected = Timeline(result: next, request: request)
            result = next
            timeline = projected
            captured = request
            if let selectedPeriod, !projected.entries.contains(where: { $0.id == selectedPeriod }) {
                self.selectedPeriod = nil
            }
        } catch {
            if !Task.isCancelled { failure = request }
        }
    }

    private struct Timeline {
        struct Entry: Identifiable {
            let date: Date
            let row: FinancialChartRow
            let point: AssetChangesTrendResult.Point?
            var id: String { row.id }
        }

        let entries: [Entry]
        let plot: [DailyChartPoint]
        let connections: [DailyChartConnection]
        let gaps: Int
        let domain: ClosedRange<Date>?

        init(result: AssetChangesTrendResult, request: Request) {
            // Civil labels form the timeline. UTC is used as a neutral axis,
            // while Go supplies the ledger's financial period values and status.
            let calendar = ChartCivilDay.calendar
            let dates = LedgerCalendar(timeZone: ChartCivilDay.timeZone)
            guard let from = dates.day(request.query.from), let to = dates.day(request.query.to), from <= to else {
                entries = []; plot = []; connections = []; gaps = 0; domain = nil
                return
            }
            domain = from...(from == to ? to.addingTimeInterval(86_400) : to)
            let first: Date
            let unit: Calendar.Component
            let step: Int
            switch request.granularity {
            case "week":
                let offset = (calendar.component(.weekday, from: from) + 5) % 7
                first = calendar.date(byAdding: .day, value: -offset, to: from) ?? from
                unit = .day
                step = 7
            case "month":
                first = calendar.dateInterval(of: .month, for: from)?.start ?? from
                unit = .month
                step = 1
            default:
                first = from
                unit = .day
                step = 1
            }
            let points = Dictionary((result.points ?? []).map { ($0.period, $0) }, uniquingKeysWith: { first, _ in first })
            var entries: [Entry] = []
            var plot: [DailyChartPoint] = []
            var boundary = first
            while boundary <= to {
                let label = dates.label(boundary)
                let key = request.granularity == "month" ? String(label.prefix(7)) : label
                let point = points[key]
                let row = Self.row(key: key, point: point, metric: request.metric)
                let date = max(from, boundary)
                entries.append(Entry(date: date, row: row, point: point))
                plot.append(DailyChartPoint(date: date, row: row, segment: 0))
                guard let next = calendar.date(byAdding: unit, value: step, to: boundary) else { break }
                boundary = next
            }
            self.entries = entries
            self.plot = plot
            connections = DailyChartConnection.make(daily: plot, shown: plot, requiresConsecutiveDays: request.granularity == "day")
            gaps = plot.filter { $0.row.coordinate == nil }.count
        }

        private static func row(key: String, point: AssetChangesTrendResult.Point?, metric: String) -> FinancialChartRow {
            var row = FinancialChartRow(id: key, label: key, amount: nil, state: .missing)
            guard let point, point.available else { return row }
            let validState: ChartValueState = point.status == "ok" ? .verified : .partial
            if metric == "return_rate" {
                guard let rate = ReturnCalendarValue.percentage(point.rate) else { return row }
                row.percentage = rate
                row.state = validState
            } else if let valuation = point.displayValuation {
                return valuation.chartRow(id: key, exactTotal: point.value)
            } else if let value = point.value {
                row = FinancialChartRow(id: key, label: key, amount: value, state: validState)
            }
            return row
        }
    }
}

struct AssetChangesCategoriesView: View {
    let paths: LedgerPaths
    let query: AssetChangesQuery
    let strings: AppLocalization
    let context: AssetChangesContext
    let revision: Int
    @Binding var categoryType: String
    @Binding var selectedCategory: String?
    let openCategory: (AssetChangeDimension) -> Void
    let openMaintenance: () -> Void
    @Environment(\.themePalette) private var palette

    private struct Request: Equatable {
        let paths: LedgerPaths
        let query: AssetChangesQuery
        let category: String
    }

    @State private var captured: Request?
    @State private var result: AssetChangesCategories?
    @State private var failure: Request?
    @State private var retry = 0

    private static let categories = ["spending", "income", "fees", "investment_return", "dividend_interest"]

    var body: some View {
        let request = Request(paths: paths, query: query, category: categoryType)
        SectionPanel {
            VStack(alignment: .leading, spacing: 12) {
                ChartHeader(title: strings.asset("mode.categories")) {
                    categoryTypeControl
                }
                .onChange(of: categoryType) { selectedCategory = nil }

                if captured == request, let result { contents(result) }
                if failure == request {
                    AssetSecondaryRetry(strings: strings) { retry += 1 }
                } else if captured != request {
                    ProgressView(strings.asset("loading"))
                        .frame(maxWidth: .infinity, minHeight: 125)
                        .accessibilityIdentifier("asset-category-loading")
                }
            }
        }
        .task(id: AssetSecondaryTask(request: request, revision: revision, retry: retry)) { await load(request) }
        .accessibilityIdentifier("asset-categories")
    }

    private var categoryTypeControl: some View {
        ViewThatFits(in: .horizontal) {
            GlassSegmentedPicker(title: strings.asset("categoryType"), selection: $categoryType,
                                 options: Self.categories, accessibilityID: "asset-category-type") { category in
                strings.assetLabel("category", category, fallback: strings.asset("categoryType"))
            }
            .fixedSize()

            Menu {
                ForEach(Self.categories, id: \.self) { category in
                    Button(strings.assetLabel("category", category, fallback: strings.asset("categoryType"))) {
                        categoryType = category
                    }
                }
            } label: {
                Text(strings.assetLabel("category", categoryType, fallback: strings.asset("categoryType")))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(strings.asset("categoryType"))
            .accessibilityIdentifier("asset-category-type")
        }
    }

    @ViewBuilder private func contents(_ result: AssetChangesCategories) -> some View {
        AssetSecondaryCoverage(status: result.status, forced: nil, strings: strings)
        if let money = result.total {
            LabeledContent(strings.asset("categoryTotal")) { strings.signedChangeAmount(money) }
                .font(.headline)
                .accessibilityIdentifier("asset-category-total")
        }

        if let rows = result.rows, !rows.isEmpty, result.available {
            let maxMagnitude = rows.compactMap { $0.amount.flatMap { Double($0.amount) } }.map(abs).filter(\.isFinite).max() ?? 0
            LazyVStack(spacing: 2) {
                AlternatingRows(rows, isSelected: { selectedCategory == $0.id }, interactive: true) { row in
                    let magnitude = row.amount.flatMap { Double($0.amount) }.map(abs) ?? 0
                    let barRatio = maxMagnitude > 0 ? min(1, magnitude / maxMagnitude) : 0
                    Button {
                        selectedCategory = row.id
                        openCategory(row)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(name(row))
                                    .lineLimit(2)
                                    .help(name(row))
                                Spacer(minLength: 8)
                                strings.signedChangeAmount(row.amount)
                                    .multilineTextAlignment(.trailing)
                                Image(systemName: "chevron.forward")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            if barRatio > 0 {
                                GeometryReader { geometry in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(.quaternary.opacity(0.5))
                                        Capsule()
                                            .fill(MoneyText.changeTone(row.amount).map { palette.textTone($0).opacity(0.75) } ?? palette.series.opacity(0.75))
                                            .frame(width: max(2, geometry.size.width * barRatio))
                                    }
                                }
                                .frame(height: 3.5)
                                .accessibilityHidden(true)
                            }
                        }
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedCategory == row.id ? .isSelected : [])
                    .accessibilityIdentifier("asset-category-row-" + row.id)
                }
            }
        } else if result.available {
            Text(strings.asset("categoryEmpty")).font(.callout).foregroundStyle(.secondary)
                .accessibilityIdentifier("asset-category-empty")
        }
        if result.status != "ok" {
            Button(strings.asset("periodGaps"), action: openMaintenance)
                .accessibilityIdentifier("asset-category-period-gaps")
        }
    }

    private func name(_ row: AssetChangeDimension) -> String {
        if let id = row.accountId, !id.isEmpty {
            guard let record = context.accounts.first(where: { $0.id == id }) else { return strings.asset("unknownAccount") }
            let duplicate = context.accounts.contains { $0.id != id && $0.name == record.name }
            return disambiguatedAccountName(record.name, institution: record.institutionName, hasDuplicateName: duplicate)
        }
        if let id = row.instrumentId, !id.isEmpty {
            return context.displayName(forInstrument: id) ?? strings.asset("unknownInstrument")
        }
        if row.key == "cash" { return strings.asset("cash") }
        if let key = row.assetClass, !key.isEmpty {
            return strings.text(AssetComposition.classLabel(key))
        }
        return row.label
    }

    private func load(_ request: Request) async {
        failure = nil
        do {
            let next = try await AssetChangesClient.categories(request.paths, request.query, categoryType: request.category)
            try Task.checkCancellation()
            result = next
            captured = request
            if let selectedCategory, (next.rows ?? []).allSatisfy({ $0.id != selectedCategory }) {
                self.selectedCategory = nil
            }
        } catch {
            if !Task.isCancelled { failure = request }
        }
    }
}

private struct AssetSecondaryTask<Request: Equatable>: Equatable {
    let request: Request
    let revision, retry: Int
}

private struct AssetSecondaryRetry: View {
    let strings: AppLocalization
    let retry: () -> Void

    var body: some View {
        HStack {
            Label(strings.asset("loadError"), systemImage: "exclamationmark.circle")
            Spacer()
            Button(strings.text(.retry), action: retry)
        }
        .font(.callout)
    }
}

private struct AssetSecondaryCoverage: View {
    let status: String
    let forced: String?
    let strings: AppLocalization

    @ViewBuilder var body: some View {
        if forced != nil {
            StatusBadge(label: strings.asset("valuationForced"), symbol: "arrow.left.arrow.right", tone: .warning)
                .font(.caption)
        }
        if status != "ok" {
            StatusBadge(label: strings.text(status == "partial" ? .partial : .unavailable),
                        symbol: "exclamationmark.circle", tone: .warning)
                .font(.caption)
        }
    }
}
