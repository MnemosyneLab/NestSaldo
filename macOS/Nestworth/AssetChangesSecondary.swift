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

    private static let metrics = [
        "net_worth", "assets", "liabilities", "external_flow", "income", "spending", "fees",
        "dividend_interest", "price_change", "fx_impact", "fx_conversion_spread", "investment_return",
        "return_rate", "net_change", "residual",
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
                controls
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
        Picker(strings.asset("trendMetric"), selection: $metric) {
            ForEach(Self.metrics, id: \.self) { Text(metricName($0)).tag($0) }
        }
        .accessibilityIdentifier("asset-trend-metric")
    }

    private var intervalPicker: some View {
        Picker(strings.asset("trendInterval"), selection: $granularity) {
            ForEach(Self.intervals, id: \.self) { interval in
                Text(strings.assetLabel("interval", interval, fallback: strings.asset("trendInterval"))).tag(interval)
            }
        }
        .accessibilityIdentifier("asset-trend-interval")
    }

    @ViewBuilder private func contents(_ result: AssetChangesTrendResult, timeline: Timeline) -> some View {
        if let change = result.valueChange {
            levelSummary(change)
        } else if metric == "return_rate", let rate = percentage(result.rate) {
            LabeledContent(strings.asset("trendRate")) {
                Text(MoneyText.percentage(rate, strings: strings))
                    .monospacedDigit()
                    .financialValueTone(MoneyText.changeTone(for: result.rate))
            }
        } else if let total = result.summary {
            LabeledContent(strings.asset("trendPeriodTotal")) { strings.signedAssetAmount(total) }
        }

        AssetSecondaryCoverage(status: result.status, forced: result.valuationForced, strings: strings)
        if let dateDomain = timeline.domain, !timeline.plot.isEmpty {
            let currency = timeline.plot.first?.row.amount?.currency
            let title = metric == "return_rate" ? strings.asset("trendRateAxis")
                : [metricName(metric), currency].compactMap { $0 }.joined(separator: " · ")
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            DailyTrendChart(points: timeline.plot, dates: dateDomain, valueTitle: title,
                            accessibilityTitle: title, strings: strings,
                            selection: $selectedPeriod, accessibilityID: "asset-trend-chart",
                            percentageAxis: metric == "return_rate", groupedDates: granularity != "day")
        } else {
            Label(strings.asset("trendNoValues"), systemImage: "chart.xyaxis.line")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 110)
                .accessibilityIdentifier("asset-trend-empty")
        }
        if timeline.plot.contains(where: { $0.row.state == .provisional || $0.row.state == .partial }) {
            Label(strings.asset("trendEstimateLegend"), systemImage: "diamond.fill")
                .font(.caption).foregroundStyle(.secondary)
        }
        if timeline.gaps > 0 {
            VStack(alignment: .leading, spacing: 5) {
                Label(strings.asset("trendGapCount", strings.count(timeline.gaps)), systemImage: "line.3.horizontal.decrease")
                    .font(.caption).foregroundStyle(.secondary)
                if metric != "return_rate" {
                    Button(strings.asset("periodGaps"), action: openMaintenance)
                        .accessibilityIdentifier("asset-trend-period-gaps")
                }
            }
        }
        if granularity == "day", let id = selectedPeriod, context.calendar?.day(id) != nil,
           timeline.entries.contains(where: { $0.id == id && $0.point?.available == true }) {
            Button(strings.text(.labeledValue, strings.asset("openWealthDay"), strings.civilDate(id))) { openWealthDay(id) }
                .accessibilityIdentifier("asset-trend-open-wealth-day")
        }
        if !timeline.entries.isEmpty {
            DisclosureGroup(strings.catalog("catalog.charts.data"), isExpanded: $showsData) {
                LazyVStack(spacing: 0) {
                    AlternatingRows(timeline.entries) { entry in
                        if entry.id != timeline.entries.first?.id { Divider().accessibilityHidden(true) }
                        Button {
                            selectedPeriod = entry.id
                        } label: {
                            entryLabel(entry).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(entry.id == selectedPeriod ? .isSelected : [])
                        .accessibilityIdentifier("asset-trend-row-" + entry.id)
                    }
                }
                .padding(.top, 7)
                .chartDataCopy(strings) {
                    timeline.entries.map { entry in
                        [entry.row.label, entry.row.hoverValue(strings), strings.text(entry.row.state.label)]
                    }
                }
            }
            .disclosureIdentifier("asset-trend-data-toggle")
        }
    }

    private func levelSummary(_ change: AssetChangeSnapshot) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
            GridRow {
                Text(strings.asset("trendBegin"))
                Text(strings.assetAmount(change.beginningValue))
            }
            GridRow {
                Text(strings.asset("trendEnd"))
                Text(strings.assetAmount(change.endingValue))
            }
            GridRow {
                Text(strings.asset("trendChange"))
                strings.signedAssetAmount(change.change)
            }
            if let rate = percentage(change.changeRate) {
                GridRow {
                    Text(strings.asset("trendChangeRate"))
                    Text(MoneyText.percentage(rate, strings: strings))
                        .financialValueTone(MoneyText.changeTone(for: change.changeRate))
                }
            } else if let reason = change.changeRateMissingReason, !reason.isEmpty {
                GridRow {
                    Text(strings.asset("trendChangeRate"))
                    Text(strings.assetLabel("rateReason", reason, fallback: strings.text(.unavailable)))
                }
            }
        }
        .font(.callout)
        .monospacedDigit()
        .accessibilityIdentifier("asset-trend-summary")
    }

    private func entryLabel(_ entry: Timeline.Entry) -> some View {
        let state = entry.row.state
        let value = entry.row.percentage.map { MoneyText.percentage($0, strings: strings) }
            ?? strings.assetAmount(entry.row.amount)
        let tone = Self.levelMetrics.contains(metric) ? nil
            : MoneyText.changeTone(for: entry.row.percentage ?? entry.row.amount?.amount)
        let status = state == .verified ? nil : strings.text(state.label)
        let rated = entry.point.flatMap { point in
            metric == "return_rate" && point.totalDays > 0
                ? strings.catalog("catalog.calendar.coverage", strings.count(point.ratedDays), strings.count(point.totalDays))
                : nil
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(periodLabel(entry))
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(value).monospacedDigit()
                    .help(entry.row.amount.map { $0.amount + " " + $0.currency } ?? value)
                    .financialValueTone(tone)
                if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
                if let rated { Text(rated).font(.caption).foregroundStyle(.secondary) }
            }
            .multilineTextAlignment(.trailing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }

    private func periodLabel(_ entry: Timeline.Entry) -> String {
        if granularity == "week" {
            return strings.asset("trendPointDay", strings.civilDate(entry.id))
        }
        if granularity == "month" {
            let format = Date.FormatStyle(locale: strings.locale, calendar: NetWorthTrend.civilCalendar,
                                          timeZone: NetWorthTrend.civilTimeZone).month(.abbreviated).year()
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
        let gaps: Int
        let domain: ClosedRange<Date>?

        init(result: AssetChangesTrendResult, request: Request) {
            // Civil labels form the timeline. UTC is used as a neutral axis,
            // while Go supplies the ledger's financial period values and status.
            let calendar = NetWorthTrend.civilCalendar
            let dates = LedgerCalendar(timeZone: NetWorthTrend.civilTimeZone)
            guard let from = dates.day(request.query.from), let to = dates.day(request.query.to), from <= to else {
                entries = []; plot = []; gaps = 0; domain = nil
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
            var gaps = 0
            var segment = 0
            var boundary = first
            while boundary <= to {
                let label = dates.label(boundary)
                let key = request.granularity == "month" ? String(label.prefix(7)) : label
                let point = points[key]
                let row = Self.row(key: key, point: point, metric: request.metric)
                let date = max(from, boundary)
                entries.append(Entry(date: date, row: row, point: point))
                if row.coordinate != nil { plot.append(DailyChartPoint(date: date, row: row, segment: segment)) }
                else { gaps += 1 }
                if row.coordinate == nil || row.state != .verified { segment += 1 }
                guard let next = calendar.date(byAdding: unit, value: step, to: boundary) else { break }
                boundary = next
            }
            self.entries = entries
            self.plot = plot
            self.gaps = gaps
        }

        private static func row(key: String, point: AssetChangesTrendResult.Point?, metric: String) -> FinancialChartRow {
            var row = FinancialChartRow(id: key, label: key, amount: nil, state: .missing)
            guard let point, point.available else { return row }
            let validState: ChartValueState = point.status == "ok" ? .verified : .partial
            if metric == "return_rate" {
                guard let rate = percentage(point.rate) else { return row }
                row.percentage = rate
                row.state = validState
            } else if let valuation = point.displayValuation {
                if let total = valuation.total {
                    let carried = (valuation.quality.carriedCount ?? 0) > 0 || valuation.quality.coverage != "verified"
                    row = FinancialChartRow(id: key, label: key, amount: point.value ?? total,
                                            state: carried ? .provisional : validState)
                } else if let known = valuation.knownSubtotal {
                    row = FinancialChartRow(id: key, label: key, amount: known, state: .knownSubtotal)
                }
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
                Picker(strings.asset("categoryType"), selection: $categoryType) {
                    ForEach(Self.categories, id: \.self) { category in
                        Text(strings.assetLabel("category", category, fallback: strings.asset("categoryType"))).tag(category)
                    }
                }
                .accessibilityIdentifier("asset-category-type")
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

    @ViewBuilder private func contents(_ result: AssetChangesCategories) -> some View {
        AssetSecondaryCoverage(status: result.status, forced: result.valuationForced, strings: strings)
        if let money = result.total {
            LabeledContent(strings.asset("categoryTotal")) { strings.signedAssetAmount(money) }
                .font(.headline)
                .accessibilityIdentifier("asset-category-total")
        }

        if let rows = result.rows, !rows.isEmpty, result.available {
            LazyVStack(spacing: 0) {
                AlternatingRows(rows) { row in
                    Divider().accessibilityHidden(true)
                    Button {
                        selectedCategory = row.id
                        openCategory(row)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(name(row))
                                .lineLimit(2)
                                .help(name(row))
                            Spacer(minLength: 8)
                            strings.signedAssetAmount(row.amount)
                                .multilineTextAlignment(.trailing)
                                .help(row.amount.map { $0.amount + " " + $0.currency } ?? strings.text(.unavailable))
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, 8)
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
            if let institution = record.institutionName, !institution.isEmpty,
               context.accounts.contains(where: { $0.id != id && $0.name == record.name }) {
                return record.name + " · " + institution
            }
            return record.name
        }
        if let id = row.instrumentId, !id.isEmpty {
            return context.instrumentName(id) ?? strings.asset("unknownInstrument")
        }
        if row.key == "cash" { return strings.asset("cash") }
        if let key = row.assetClass, !key.isEmpty {
            return strings.text(AssetComposition.Path(assetClass: key, institutionId: "", institutionName: "",
                                                       accountId: "", accountName: "", amount: "").classLabel)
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

private func percentage(_ ratio: String?) -> String? {
    ReturnCalendarValue(amount: nil, amountStatus: .unavailable, ratio: ratio, ratedDays: 0, totalDays: 0).percentage
}
