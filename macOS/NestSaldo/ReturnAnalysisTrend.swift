import SwiftUI

struct ReturnAnalysisTrend: View {
    struct Query: Equatable {
        let query: AssetChangesQuery
        let display: String
        let revision, retry: Int
    }

    let paths: LedgerPaths
    let query: AssetChangesQuery
    let strings: AppLocalization
    let revision: Int
    @Binding var display: String
    @Binding var selectedDay: String?
    let openDay: (String) -> Void

    @State private var last: Query?
    @State private var result: ReturnAnalysisTrendResult?
    @State private var failure: Query?
    @State private var retry = 0
    @State private var table = false

    private let displays = ["cumulative_amount", "linked_rate", "period_return_amount"]

    private var request: Query { .init(query: query, display: display, revision: revision, retry: retry) }

    var body: some View {
        let request = request
        SectionPanel {
            VStack(alignment: .leading, spacing: 11) {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        heading
                        Spacer(minLength: 7)
                        modePicker.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 6) { heading; modePicker }
                }
                if last == request, let result {
                    content(result)
                } else if failure == request {
                    ReturnAnalysisRetry(title: strings.performance("trendError"), strings: strings) { retry += 1 }
                } else {
                    ProgressView(strings.performance("loading"))
                        .frame(maxWidth: .infinity, minHeight: 125)
                }
            }
        }
        .id("return-trend")
        .accessibilityIdentifier("return-trend-view")
        .task(id: request) { await load(request) }
    }

    private var heading: some View {
        Text(strings.performance("trendTitle")).font(.headline).accessibilityAddTraits(.isHeader)
    }

    private var modePicker: some View {
        Picker(strings.performance("trendMetric"), selection: $display) {
            ForEach(displays, id: \.self) { code in
                Text(strings.performance("display." + code)).tag(code)
            }
        }
        .accessibilityIdentifier("return-trend-display")
    }

    @ViewBuilder
    private func content(_ result: ReturnAnalysisTrendResult) -> some View {
        let days = result.points ?? []
        let data = points(days)
        let rate = result.display == "linked_rate"
        let title = rate ? strings.performance("dailyRate") : strings.performance("display." + result.display)
        if let bounds = chartBounds, data.contains(where: { $0.row.coordinate != nil }) {
            DailyTrendChart(points: data, dates: bounds, valueTitle: title, accessibilityTitle: title,
                            strings: strings, selection: $selectedDay, accessibilityID: "return-trend-chart",
                            percentageAxis: rate, amountStyle: .compact)
            Text(rate ? strings.performance("dailyRateExplanation") :
                strings.performance("trendMonetaryAxis", result.amount?.currency ?? data.first?.row.amount?.currency ?? ""))
                .font(.caption).foregroundStyle(.secondary)
            if data.contains(where: { $0.row.state != .verified }) {
                Label(strings.performance("trendGaps"), systemImage: "line.3.horizontal.decrease")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Label(strings.performance("trendEmpty"), systemImage: "chart.xyaxis.line")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 125)
                .accessibilityIdentifier("return-trend-empty")
        }

        if let point = days.first(where: { $0.date == selectedDay }) {
            Button(strings.text(.labeledValue, strings.performance("inspectDay"), strings.civilDate(point.date))) {
                openDay(point.date)
            }
            .accessibilityIdentifier("return-trend-inspect")
        }
        if !days.isEmpty {
            DisclosureGroup(strings.catalog("catalog.charts.data"), isExpanded: $table) {
                LedgerDataTable(rows: days, columns: [
                    .init(strings.text(.chartDate), text: { strings.civilDate($0.date) }),
                    .init(title, numeric: true, cell: { point in
                        let amount = trendAmount(point)
                        return .init(rate ? strings.performanceRate(point.rate) : strings.assetAmount(amount, signed: true, style: .compact),
                                     help: rate ? point.rate : amount?.exactDescription,
                                     tone: MoneyText.changeTone(for: rate ? point.rate : amount?.amount))
                    }),
                    .init(strings.catalog("catalog.charts.quality"), text: { quality($0, rate: rate) })
                ], selection: $selectedDay, accessibilityID: "return-trend-data",
                   rowIdentifier: { "return-trend-day-" + $0.date })
                .chartDataCopy(strings) {
                    days.map { point in
                        [strings.civilDate(point.date), strings.performanceRate(point.rate),
                         trendAmount(point)?.exactDescription ?? strings.text(.notAvailableMark),
                         strings.text((point.valuationMissing == true ? ChartValueState.missing :
                            point.status == "ok" ? .verified : .partial).label)]
                    }
                }
            }
            .disclosureIdentifier("return-trend-table")
        }
        if let sources = result.sources, !sources.isEmpty {
            DisclosureGroup(strings.performance("sources")) {
                VStack(alignment: .leading, spacing: 7) {
                    AlternatingRows(sources) { source in
                        LabeledContent(strings.performanceLabel("component", source.key, fallback: source.label)) {
                            HStack {
                                strings.signedChangeAmount(source.amount)
                                if let share = source.share {
                                    Text(strings.performanceRate(share)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .monospacedDigit().padding(.top, 6)
            }
        }
    }

    private func trendAmount(_ point: ReturnAnalysisTrendResult.Point) -> Money? {
        guard point.valuationMissing != true else { return nil }
        return display == "cumulative_amount" ? point.value : point.amount
    }

    private func quality(_ point: ReturnAnalysisTrendResult.Point, rate: Bool) -> String {
        if point.valuationMissing == true { return strings.performance("rateReason.valuation_missing") }
        if rate && point.rate == nil {
            return strings.performanceRateReason(point.rateMissingReason, rated: point.ratedDays, total: point.totalDays)
        }
        return strings.text((point.status == "ok" ? ChartValueState.verified : .partial).label)
    }

    private func points(_ values: [ReturnAnalysisTrendResult.Point]) -> [DailyChartPoint] {
        var segment = 0
        var previous: Date?
        return values.compactMap { point in
            guard let date = NetWorthTrend.date(point.date) else {
                segment += 1
                previous = nil
                return nil
            }
            if let previous, NetWorthTrend.civilCalendar.date(byAdding: .day, value: 1, to: previous) != date {
                segment += 1
            }
            previous = date
            let rate = display == "linked_rate"
            let usable = point.valuationMissing != true && (rate ? point.rate != nil : point.amount != nil)
            let value = ReturnCalendarValue(amount: nil, amountStatus: .unavailable, ratio: point.rate,
                                            ratedDays: point.ratedDays, totalDays: point.totalDays)
            let state: ChartValueState = !usable ? .missing : point.status == "ok" ? .verified : .provisional
            let row = FinancialChartRow(id: point.date, label: point.date,
                                       amount: usable && !rate ? (display == "cumulative_amount" ? point.value : point.amount) : nil,
                                       state: state, percentage: usable && rate ? value.percentage : nil)
            let plotted = DailyChartPoint(date: date, row: row, segment: segment)
            if row.coordinate == nil || state != .verified { segment += 1 }
            return plotted
        }
    }

    private var chartBounds: ClosedRange<Date>? {
        guard let first = NetWorthTrend.date(query.from), let last = NetWorthTrend.date(query.to), first <= last else { return nil }
        return first...(first == last ? last.addingTimeInterval(86_400) : last)
    }

    private func load(_ request: Query) async {
        failure = nil
        do {
            let result = try await ReturnAnalysisClient.trend(paths, query, display: request.display)
            try Task.checkCancellation()
            guard request == self.request else { return }
            self.result = result
            last = request
        } catch {
            if !Task.isCancelled, request == self.request { failure = request }
        }
    }
}
