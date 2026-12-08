import SwiftUI

struct WealthHistoryTrend<RangeControl: View>: View {
    let series: WealthHistorySeries
    @Binding var selectedDay: String?
    let strings: AppLocalization
    @ViewBuilder let rangeControl: () -> RangeControl

    @State private var metric = WealthHistoryMetric.netWorth
    @State private var showsDailyValues = false

    var body: some View {
        let days = series.points.map { presentation(for: $0) }
        let plot = chartPoints(days)

        SectionPanel {
            VStack(alignment: .leading, spacing: 13) {
                ChartHeader(title: strings.text(.trend)) {
                    HStack(spacing: 8) {
                        metricPicker
                        rangeControl()
                    }
                }

                if let dateDomain, plot.contains(where: { $0.row.coordinate != nil }) {
                    DailyTrendChart(points: plot, dates: dateDomain, valueTitle: strings.history(metric.titleKey),
                                    accessibilityTitle: strings.history(metric.titleKey), strings: strings,
                                    selection: chartSelection, accessibilityID: "wealth-history-trend-chart")
                    legend(plot)
                } else {
                    Label(strings.history("trendNoCoordinates"), systemImage: "chart.xyaxis.line")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                        .accessibilityIdentifier("wealth-history-trend-empty")
                }

                if !days.isEmpty {
                    Divider().opacity(0.6)
                    DisclosureGroup(strings.catalog("catalog.charts.data"), isExpanded: $showsDailyValues) {
                        LedgerDataTable(rows: days, columns: [
                            .init(strings.text(.chartDate), text: { strings.civilDate($0.id) }),
                            .init(strings.history(metric.titleKey), numeric: true, cell: { day in
                                .init(day.amount?.display(strings) ?? strings.text(.notAvailableMark),
                                      help: day.amount?.exactDescription ?? dayStatus(day))
                            }),
                            .init(strings.catalog("catalog.charts.quality"), text: dayStatus)
                        ], selection: chartSelection, accessibilityID: "wealth-history-trend-table",
                           rowIdentifier: { "wealth-history-trend-day-" + $0.id })
                        .chartDataCopy(strings) {
                            days.map { day in
                                [strings.civilDate(day.id), day.amount?.display(strings) ?? strings.text(.notAvailableMark),
                                 dayStatus(day)]
                            }
                        }
                    }
                    .disclosureIdentifier("wealth-history-trend-table-toggle")
                }
            }
        }
        .accessibilityIdentifier("wealth-history-trend")
    }

    private struct Day: Identifiable {
        let point: WealthHistoryPoint
        let amount: Money?
        let state: ChartValueState

        var id: String { point.date }
        var chartRow: FinancialChartRow {
            FinancialChartRow(id: id, label: id, amount: amount, state: state)
        }
    }

    private var metricPicker: some View {
        GlassSegmentedPicker(title: strings.history("trendMetric"), selection: $metric,
                             options: WealthHistoryMetric.allCases, accessibilityID: "wealth-history-trend-metric") {
            strings.history($0.titleKey)
        }
    }

    private var chartSelection: Binding<String?> {
        Binding(get: { selectedDay }, set: { day in
            if let day, series.points.contains(where: { $0.date == day && $0.available }) {
                selectedDay = day
            }
        })
    }

    private var dateDomain: ClosedRange<Date>? {
        guard let from = ChartCivilDay.date(series.from), let to = ChartCivilDay.date(series.to), from <= to else {
            return nil
        }
        return from...(from == to ? to.addingTimeInterval(86_400) : to)
    }

    private func presentation(for point: WealthHistoryPoint) -> Day {
        guard point.available else { return Day(point: point, amount: nil, state: .missing) }
        let valuation = point.displayValuation.map { metric.coverage(in: $0) }
        let exact = metric.amount(in: point)
        if let valuation, valuation.quality.availability == "full", let total = valuation.total {
            let amount = Money(amount: exact ?? total.amount, currency: total.currency)
            let estimated = valuation.quality.coverage != "verified" || (valuation.quality.carriedCount ?? 0) > 0
            return Day(point: point, amount: amount, state: estimated ? .provisional : .verified)
        }
        if let subtotal = valuation?.knownSubtotal {
            return Day(point: point, amount: subtotal, state: .knownSubtotal)
        }
        return Day(point: point, amount: nil, state: .missing)
    }

    private func chartPoints(_ days: [Day]) -> [DailyChartPoint] {
        var segment = 0
        var previousVerifiedDate: Date?
        return days.compactMap { day in
            guard let date = ChartCivilDay.date(day.id) else {
                previousVerifiedDate = nil
                return nil
            }
            let row = day.chartRow
            let isVerified = row.state == .verified && row.coordinate != nil
            let nextVerifiedDate = previousVerifiedDate.flatMap { ChartCivilDay.calendar.date(byAdding: .day, value: 1, to: $0) }
            if nextVerifiedDate != date || !metric.connects(day.point) { segment += 1 }
            previousVerifiedDate = isVerified ? date : nil
            return DailyChartPoint(date: date, row: row, segment: segment)
        }
    }

    @ViewBuilder private func legend(_ points: [DailyChartPoint]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if points.contains(where: { $0.row.state == .provisional && $0.row.coordinate != nil }) {
                Label(strings.catalog("catalog.charts.provisionalLegend"), systemImage: "diamond.fill")
            }
            if points.contains(where: { $0.row.state != .verified || $0.row.coordinate == nil }) ||
                Set(points.filter { $0.row.state == .verified }.map(\.segment)).count > 1 {
                Label(strings.history("trendMissing"), systemImage: "line.3.horizontal.decrease")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func dayStatus(_ day: Day) -> String {
        if day.point.gapReason == "nonexistent_civil_date" { return strings.history("trendSkippedDay") }
        if day.state == .knownSubtotal, metric == .netWorth { return strings.history("trendKnownContribution") }
        return strings.text(day.state.label)
    }
}
