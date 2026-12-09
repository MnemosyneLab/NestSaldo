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
                ChartHeader(title: strings.performance("trendTitle")) {
                    modePicker.fixedSize()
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
        let rate = result.display == "linked_rate"
        let rows = Dictionary(uniqueKeysWithValues: days.map { ($0.id, chartRow($0, display: result.display)) })
        let data = days.compactMap { day -> DailyChartPoint? in
            guard let date = ChartCivilDay.date(day.id), let row = rows[day.id] else { return nil }
            return DailyChartPoint(date: date, row: row, segment: 0)
        }
        let title = rate ? strings.performance("dailyRate") : strings.performance("display." + result.display)
        if let bounds = chartBounds, data.contains(where: { $0.row.coordinate != nil }) {
            DailyTrendChart(points: data, dates: bounds, valueTitle: title, accessibilityTitle: title,
                            strings: strings, selection: $selectedDay, accessibilityID: "return-trend-chart",
                            percentageAxis: rate, connections: DailyChartConnection.make(daily: data, shown: data),
                            amountStyle: .compact)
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
            Divider().opacity(0.6)
            DisclosureGroup(strings.catalog("catalog.charts.data"), isExpanded: $table) {
                LedgerDataTable(rows: days, columns: [
                    .init(strings.text(.chartDate), text: { strings.civilDate($0.date) }),
                    .init(title, numeric: true, cell: { point in
                        let row = rows[point.id]
                        let amount = row?.amount
                        let rateValue = row?.percentage == nil ? nil : point.rate
                        return .init(rate ? strings.performanceRate(rateValue) : strings.assetAmount(amount, signed: true, style: .compact),
                                     help: rate ? rateValue : amount?.exactDescription,
                                     tone: MoneyText.changeTone(for: rate ? rateValue : amount?.amount))
                    }),
                    .init(strings.catalog("catalog.charts.quality"), text: { rows[$0.id]?.qualityText(strings) ?? "" })
                ], selection: $selectedDay, accessibilityID: "return-trend-data",
                   rowIdentifier: { "return-trend-day-" + $0.date })
                .chartDataCopy(strings) {
                    days.map { point in
                        let row = rows[point.id]
                        return [strings.civilDate(point.date), strings.performanceRate(row?.percentage == nil ? nil : point.rate),
                                row?.amount?.exactDescription ?? strings.text(.notAvailableMark),
                                row?.qualityText(strings) ?? ""]
                    }
                }
            }
            .disclosureIdentifier("return-trend-table")
        }
        if let sources = result.sources, !sources.isEmpty {
            DisclosureGroup(strings.performance("sources")) {
                VStack(alignment: .leading, spacing: 2) {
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

    private func chartRow(_ point: ReturnAnalysisTrendResult.Point, display: String) -> FinancialChartRow {
        let rate = display == "linked_rate"
        let amount = rate ? nil : (display == "cumulative_amount" ? point.value : point.amount)
        let percentage = rate ? ReturnCalendarValue.percentage(point.rate) : nil
        let usable = point.valuationMissing != true && (rate ? percentage != nil : point.amount != nil)
        let state: ChartValueState = !usable ? .missing : point.status == "ok" ? .verified : .partial
        let reason = point.valuationMissing == true || (rate && point.rate == nil)
            ? strings.performanceRateReason(point.rateMissingReason, rated: point.ratedDays, total: point.totalDays) : nil
        return FinancialChartRow(id: point.date, label: point.date, amount: usable ? amount : nil,
                                 state: state, percentage: usable ? percentage : nil, qualityDescription: reason)
    }

    private var chartBounds: ClosedRange<Date>? {
        guard let first = ChartCivilDay.date(query.from), let last = ChartCivilDay.date(query.to), first <= last else { return nil }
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
