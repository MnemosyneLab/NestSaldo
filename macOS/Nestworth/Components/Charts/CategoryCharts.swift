import Charts
import SwiftUI

enum CategoryChartOrientation: String, CaseIterable {
    case horizontal, vertical
}

struct CategoryBarChart: View {
    let rows: [FinancialChartRow]
    let orientation: CategoryChartOrientation
    let strings: AppLocalization
    @Binding var selection: String?

    @ViewBuilder
    var body: some View {
        let categories = rows.map(\.id)
        let labels = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.label) })
        switch orientation {
        case .horizontal:
            chart
                .chartXScale(domain: .automatic(includesZero: true))
                .chartYScale(domain: Array(categories.reversed()))
                .chartXAxis { numberAxis }
                .chartYAxis { categoryAxis(labels) }
                .onChartPlotTap { proxy, location in
                    selection = proxy.value(atY: location.y, as: String.self)
                }
                .frame(height: CGFloat(max(180, rows.count * 27 + 32)))
                .accessibilityIdentifier("catalog-category-bar-chart")
        case .vertical:
            chart
                .chartXScale(domain: categories)
                .chartYScale(domain: .automatic(includesZero: true))
                .chartXAxis { categoryAxis(labels) }
                .chartYAxis { numberAxis }
                .onChartPlotTap { proxy, location in
                    selection = proxy.value(atX: location.x, as: String.self)
                }
                .frame(height: 205)
                .accessibilityIdentifier("catalog-category-bar-chart")
        }
    }

    private var chart: some View {
        let amount = strings.catalog("catalog.charts.amount")
        return Chart {
            Plot {
                if orientation == .horizontal {
                    RuleMark(x: .value(amount, 0.0))
                } else {
                    RuleMark(y: .value(amount, 0.0))
                }
            }
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)

            ForEach(rows) { row in
                if let value = row.coordinate {
                    Plot { mark(row, value: value) }
                        .foregroundStyle(CategoryChartStyle.tint(row, selection: selection))
                        .annotation(position: .overlay) {
                            if row.state == .provisional {
                                Image(systemName: "clock.fill")
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .accessibilityHidden(true)
                            }
                        }
                        .accessibilityLabel(row.label)
                        .accessibilityValue(CategoryChartStyle.valueLabel(row, strings: strings))
                }
            }
        }
    }

    @ChartContentBuilder
    private func mark(_ row: FinancialChartRow, value: Double) -> some ChartContent {
        let category = PlottableValue.value(strings.text(.composition), row.id)
        let amount = PlottableValue.value(strings.catalog(
            row.percentage == nil ? "catalog.charts.amount" : "catalog.charts.percent"), value)
        switch (orientation, value == 0) {
        case (.horizontal, false): BarMark(x: amount, y: category)
        case (.vertical, false): BarMark(x: category, y: amount)
        case (.horizontal, true): PointMark(x: amount, y: category).symbolSize(32)
        case (.vertical, true): PointMark(x: category, y: amount).symbolSize(32)
        }
    }

    private var numberAxis: some AxisContent {
        let percent = rows.contains { $0.percentage != nil }
        return AxisMarks(values: .automatic(desiredCount: 4)) { value in
            AxisGridLine()
            AxisTick()
            AxisValueLabel {
                if let number = value.as(Double.self) {
                    Text(number.formatted(.number.locale(strings.locale)) + (percent ? "%" : ""))
                        .monospacedDigit()
                }
            }
        }
    }

    private func categoryAxis(_ labels: [String: String]) -> some AxisContent {
        AxisMarks { value in
            AxisValueLabel {
                if let id = value.as(String.self), let label = labels[id] {
                    Text(label)
                        .lineLimit(1)
                        .frame(maxWidth: orientation == .horizontal ? 116 : 74)
                        .help(label)
                }
            }
        }
    }
}

enum CategoryDonutSide {
    case assets, liabilities

    func sectorSize(_ value: Double) -> Double? {
        switch self {
        case .assets: value > 0 ? value : nil
        case .liabilities: value < 0 ? abs(value) : nil
        }
    }
}

struct CategoryDonutChart: View {
    let rows: [FinancialChartRow]
    let side: CategoryDonutSide
    let strings: AppLocalization
    @Binding var selection: String?

    private struct Slice: Identifiable {
        let row: FinancialChartRow
        let sectorSize: Double
        var id: String { row.id }
    }

    var body: some View {
        let slices: [Slice] = rows.compactMap { row in
            guard let value = row.coordinate, let size = side.sectorSize(value) else { return nil }
            return Slice(row: row, sectorSize: size)
        }
        VStack(alignment: .leading, spacing: 10) {
            if slices.isEmpty {
                ContentUnavailableView(strings.catalog("catalog.charts.noSlices"), systemImage: "chart.pie")
            } else if slices.count > 6 {
                Text(strings.catalog("catalog.charts.compositionFallback"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                CategoryBarChart(rows: rows, orientation: .horizontal, strings: strings, selection: $selection)
            } else {
                sectors(slices)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { legend(slices) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 125), alignment: .leading)], alignment: .leading) {
                        legend(slices)
                    }
                }
            }
            let zeroCount = rows.filter { $0.coordinate == 0 }.count
            let unplottedCount = rows.count - zeroCount - slices.count
            if zeroCount > 0 || unplottedCount > 0 {
                Text(strings.catalog("catalog.charts.compositionExcluded",
                                     strings.count(zeroCount), strings.count(unplottedCount)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func sectors(_ slices: [Slice]) -> some View {
        Chart(slices) { slice in
            SectorMark(angle: .value(strings.text(.composition), slice.sectorSize),
                       innerRadius: .ratio(0.60), angularInset: 1.4)
                .cornerRadius(3)
                .foregroundStyle(CategoryChartStyle.tint(slice.row, selection: selection))
                .accessibilityLabel(slice.row.label)
                .accessibilityValue(CategoryChartStyle.valueLabel(slice.row, strings: strings))
        }
        .frame(height: 200)
        .onChartPlotTap { proxy, location in
            let size = proxy.plotSize
            let radius = min(size.width, size.height) / 2
            let distance = hypot(location.x - size.width / 2, location.y - size.height / 2)
            guard distance > radius * 0.6, distance < radius else { return }
            let value = proxy.value(atAngle: proxy.angle(at: location), as: Double.self)
            selection = id(at: value, in: slices)
        }
        .accessibilityIdentifier("catalog-category-donut-chart")
    }

    private func legend(_ slices: [Slice]) -> some View {
        ForEach(slices) { slice in
            Button {
                selection = selection == slice.id ? nil : slice.id
            } label: {
                Label {
                    HStack(spacing: 4) {
                        Text(slice.row.label).lineLimit(1)
                        if slice.row.state == .provisional {
                            Image(systemName: "clock")
                                .help(strings.text(.provisional))
                                .accessibilityHidden(true)
                        }
                    }
                } icon: {
                    Circle()
                        .fill(CategoryChartStyle.tint(slice.row, selection: selection))
                        .frame(width: 8, height: 8)
                }
            }
            .buttonStyle(.plain)
            .help(slice.row.label)
            .accessibilityLabel(slice.row.label)
            .accessibilityValue(CategoryChartStyle.valueLabel(slice.row, strings: strings))
            .accessibilityAddTraits(selection == slice.id ? .isSelected : [])
            .accessibilityIdentifier("catalog-chart-legend-\(slice.id)")
        }
    }

    private func id(at angle: Double?, in slices: [Slice]) -> String? {
        guard let angle, angle >= 0 else { return nil }
        var end = 0.0
        for slice in slices {
            end += slice.sectorSize
            if angle < end { return slice.id }
        }
        return angle == end ? slices.last?.id : nil
    }
}

private enum CategoryChartStyle {
    static func tint(_ row: FinancialChartRow, selection: String?) -> Color {
        let palette: [Color] = [.blue, .teal, .indigo, .orange, .green, .purple,
                                .pink, .cyan, .mint, .brown, .yellow, .red]
        let index = row.id.utf8.reduce(0) { ($0 * 31 + Int($1)) % palette.count }
        let qualityOpacity = row.state == .provisional ? 0.58 : 1
        return palette[index].opacity(qualityOpacity * (selection == nil || selection == row.id ? 1 : 0.32))
    }

    static func valueLabel(_ row: FinancialChartRow, strings: AppLocalization) -> String {
        let value = row.percentage.map { MoneyText.percentage($0, strings: strings) } ?? row.amount?.display(strings) ?? strings.text(.unavailable)
        if row.state == .provisional { return strings.text(.joinedDetails, value, strings.text(.provisional)) }
        return value
    }
}
