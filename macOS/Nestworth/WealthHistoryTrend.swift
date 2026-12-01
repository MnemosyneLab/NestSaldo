import SwiftUI

struct WealthHistoryTrend: View {
    let series: WealthHistorySeries
    @Binding var selectedDay: String?
    let strings: AppLocalization

    @State private var metric = WealthHistoryMetric.netWorth
    @State private var showsDailyValues = false

    var body: some View {
        let days = series.points.map { presentation(for: $0) }
        let plot = chartPoints(days)

        SectionPanel {
            VStack(alignment: .leading, spacing: 13) {
                Text(strings.text(.trend))
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)

                metricPicker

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

                if let selection = days.first(where: { $0.point.date == selectedDay }) {
                    dayValue(selection)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 9)
                        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
                        .textSelection(.enabled)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("wealth-history-trend-selection")
                }

                if !days.isEmpty {
                    DisclosureGroup(strings.catalog("catalog.charts.data"), isExpanded: $showsDailyValues) {
                        VStack(spacing: 0) {
                            ForEach(days) { day in
                                if day.id != days.first?.id { Divider().accessibilityHidden(true) }
                                dailyRow(day)
                            }
                        }
                        .padding(.top, 5)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("wealth-history-trend-table")
                    }
                    .accessibilityIdentifier("wealth-history-trend-table-toggle")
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
        ViewThatFits(in: .horizontal) {
            metricChoices.pickerStyle(.segmented).labelsHidden().fixedSize(horizontal: true, vertical: false)
            metricChoices.pickerStyle(.menu)
        }
        .accessibilityIdentifier("wealth-history-trend-metric")
    }

    private var metricChoices: some View {
        Picker(strings.history("trendMetric"), selection: $metric) {
            ForEach(WealthHistoryMetric.allCases) { choice in
                Text(strings.history(choice.titleKey)).tag(choice)
                    .accessibilityIdentifier("wealth-history-trend-metric-" + choice.rawValue)
            }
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
        guard let from = NetWorthTrend.date(series.from), let to = NetWorthTrend.date(series.to), from <= to else {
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
            guard let date = NetWorthTrend.date(day.id) else {
                previousVerifiedDate = nil
                return nil
            }
            let row = day.chartRow
            let isVerified = row.state == .verified && row.coordinate != nil
            let nextVerifiedDate = previousVerifiedDate.flatMap { NetWorthTrend.civilCalendar.date(byAdding: .day, value: 1, to: $0) }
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

    @ViewBuilder private func dailyRow(_ day: Day) -> some View {
        if day.point.available {
            Button {
                selectedDay = day.id
            } label: {
                dayValue(day)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selectedDay == day.id ? .isSelected : [])
            .accessibilityIdentifier("wealth-history-trend-day-" + day.id)
        } else {
            dayValue(day)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("wealth-history-trend-day-" + day.id)
        }
    }

    private func dayValue(_ day: Day) -> some View {
        let status = dayStatus(day)
        let amount = day.amount?.display(strings) ?? strings.text(.notAvailableMark)
        let exact = day.amount.map { $0.amount + " " + $0.currency }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(strings.civilDate(day.id))
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(amount)
                    .monospacedDigit()
                    .help(exact ?? status)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.trailing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }

    private func dayStatus(_ day: Day) -> String {
        if day.point.gapReason == "nonexistent_civil_date" { return strings.history("trendSkippedDay") }
        if day.state == .knownSubtotal, metric == .netWorth { return strings.history("trendKnownContribution") }
        return strings.text(day.state.label)
    }
}
