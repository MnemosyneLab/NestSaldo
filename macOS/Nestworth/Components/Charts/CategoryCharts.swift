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
    @Environment(\.themePalette) private var palette
    @State private var hover: ChartHover?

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
                .chartPlotInteractions(hover: $hover, detail: { proxy, location in
                    row(at: proxy.value(atY: location.y, as: String.self))?.hoverDetail(strings)
                }) { proxy, location in
                    selection = row(at: proxy.value(atY: location.y, as: String.self))?.id
                }
                .frame(height: CGFloat(max(180, rows.count * 27 + 32)))
                .accessibilityIdentifier("catalog-category-bar-chart")
        case .vertical:
            chart
                .chartXScale(domain: categories)
                .chartYScale(domain: .automatic(includesZero: true))
                .chartXAxis { categoryAxis(labels) }
                .chartYAxis { numberAxis }
                .chartPlotInteractions(hover: $hover, detail: { proxy, location in
                    row(at: proxy.value(atX: location.x, as: String.self))?.hoverDetail(strings)
                }) { proxy, location in
                    selection = row(at: proxy.value(atX: location.x, as: String.self))?.id
                }
                .frame(height: 205)
                .accessibilityIdentifier("catalog-category-bar-chart")
        }
    }

    private func row(at id: String?) -> FinancialChartRow? {
        rows.first { $0.id == id }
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
            .foregroundStyle(palette.chartNeutral)
            .accessibilityHidden(true)

            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if let value = row.coordinate {
                    Plot { mark(row, value: value) }
                        .foregroundStyle(CategoryChartStyle.tint(row, color: palette.categorySeries(index),
                                                                 selection: hover?.detail.id ?? selection))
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
            AxisGridLine().foregroundStyle(palette.chartGrid)
            AxisTick().foregroundStyle(palette.chartGrid)
            AxisValueLabel {
                if let number = value.as(Double.self) {
                    Text(number.formatted(.number.locale(strings.locale)) + (percent ? "%" : ""))
                        .monospacedDigit().foregroundStyle(palette.chartText)
                }
            }
        }
    }

    private func categoryAxis(_ labels: [String: String]) -> some AxisContent {
        AxisMarks(position: orientation == .horizontal ? .leading : .bottom) { value in
            AxisValueLabel(centered: true) {
                if let id = value.as(String.self), let label = labels[id] {
                    Text(label)
                        .lineLimit(1)
                        .foregroundStyle(palette.chartText)
                        .frame(maxWidth: orientation == .horizontal ? 116 : 74)
                        .help(label)
                }
            }
        }
    }
}

struct CategoryDonutChart: View {
    let rows: [FinancialChartRow]
    let side: CategoryDonutSide
    let strings: AppLocalization
    @Binding var selection: String?
    @Environment(\.themePalette) private var palette
    @State private var hover: ChartHover?

    private typealias Slice = CategoryDonutPlot.Slice

    var body: some View {
        let plot = CategoryDonutPlot(rows: rows, side: side)
        VStack(alignment: .leading, spacing: 10) {
            switch plot.presentation {
            case .sectors(let slices) where slices.isEmpty:
                ContentUnavailableView(strings.catalog("catalog.charts.noSlices"), systemImage: "chart.pie")
            case .bars(let eligibleRows):
                Text(strings.catalog("catalog.charts.compositionFallback"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                CategoryBarChart(rows: eligibleRows, orientation: .horizontal, strings: strings, selection: $selection)
            case .sectors(let slices):
                sectors(slices)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { legend(slices) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 125), alignment: .leading)], alignment: .leading) {
                        legend(slices)
                    }
                }
            }
            if plot.zeroCount > 0 || plot.unplottedCount > 0 {
                Text(strings.catalog("catalog.charts.compositionExcluded",
                                     strings.count(plot.zeroCount), strings.count(plot.unplottedCount)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func sectors(_ slices: [Slice]) -> some View {
        Chart(Array(slices.enumerated()), id: \.element.id) { index, slice in
            SectorMark(angle: .value(strings.text(.composition), slice.sectorSize),
                       innerRadius: .ratio(0.60), angularInset: 1.4)
                .cornerRadius(3)
                .foregroundStyle(CategoryChartStyle.tint(slice.row, color: palette.categorySeries(index),
                                                         selection: hover?.detail.id ?? selection))
                .accessibilityLabel(slice.row.label)
                .accessibilityValue(CategoryChartStyle.valueLabel(slice.row, strings: strings))
        }
        .frame(height: 200)
        .chartPlotInteractions(hover: $hover, detail: { proxy, location in
            guard let slice = slice(at: location, proxy: proxy, in: slices) else { return nil }
            let total = slices.reduce(0) { $0 + $1.sectorSize }
            let share = (slice.sectorSize / total).formatted(.percent.precision(.fractionLength(0...2)).locale(strings.locale))
            let row = slice.row.hoverDetail(strings)
            return .init(id: row.id, title: row.title, lines: [slice.row.hoverValue(strings), share, strings.text(slice.row.state.label)])
        }) { proxy, location in
            if let slice = slice(at: location, proxy: proxy, in: slices) { selection = slice.id }
        }
        .accessibilityIdentifier("catalog-category-donut-chart")
    }

    private func legend(_ slices: [Slice]) -> some View {
        ForEach(Array(slices.enumerated()), id: \.element.id) { index, slice in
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
                        .fill(CategoryChartStyle.tint(slice.row, color: palette.categorySeries(index), selection: hover?.detail.id ?? selection))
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

    private func slice(at location: CGPoint, proxy: ChartProxy, in slices: [Slice]) -> Slice? {
        let size = proxy.plotSize
        let radius = min(size.width, size.height) / 2
        let distance = hypot(location.x - size.width / 2, location.y - size.height / 2)
        guard distance > radius * 0.6, distance < radius,
              let angle = proxy.value(atAngle: proxy.angle(at: location), as: Double.self), angle >= 0 else { return nil }
        var end = 0.0
        let gap = slices.count > 1 ? slices.reduce(0) { $0 + $1.sectorSize } * 1.4 / (2 * .pi * distance) : 0
        for slice in slices {
            let start = end
            end += slice.sectorSize
            if angle <= end {
                return angle - start >= gap && end - angle >= gap ? slice : nil
            }
        }
        return nil
    }
}

private enum CategoryChartStyle {
    static func tint(_ row: FinancialChartRow, color: Color, selection: String?) -> Color {
        let qualityOpacity = row.state == .provisional ? 0.58 : 1
        return color.opacity(qualityOpacity * (selection == nil || selection == row.id ? 1 : 0.32))
    }

    static func valueLabel(_ row: FinancialChartRow, strings: AppLocalization) -> String {
        let value = row.percentage.map { MoneyText.percentage($0, strings: strings) } ?? row.amount?.display(strings) ?? strings.text(.unavailable)
        if row.state == .provisional { return strings.text(.joinedDetails, value, strings.text(.provisional)) }
        return value
    }
}
