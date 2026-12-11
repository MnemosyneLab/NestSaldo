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
        if rows.contains(where: { $0.coordinate != nil }) {
            orientedChart(categories: categories, labels: labels)
        } else {
            ContentUnavailableView(strings.catalog("catalog.charts.noValues"), systemImage: "chart.bar")
        }
    }

    @ViewBuilder
    private func orientedChart(categories: [String], labels: [String: String]) -> some View {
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
                .accessibilityIdentifier("catalog-category-column-chart")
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
            .foregroundStyle(palette.chartGridSubtle)
            .accessibilityHidden(true)

            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if let value = row.coordinate {
                    Plot { mark(row, value: value) }
                        .foregroundStyle(CategoryChartStyle.tint(row, color: palette.categorySeries(index),
                                                                 selection: hover?.detail.id ?? selection))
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
        case (.horizontal, false): BarMark(x: amount, y: category).cornerRadius(4)
        case (.vertical, false): BarMark(x: category, y: amount).cornerRadius(4)
        case (.horizontal, true): PointMark(x: amount, y: category).symbolSize(32)
        case (.vertical, true): PointMark(x: category, y: amount).symbolSize(32)
        }
    }

    private var numberAxis: some AxisContent {
        let percent = rows.contains { $0.percentage != nil }
        return AxisMarks(values: .automatic(desiredCount: 4)) { value in
            AxisGridLine().foregroundStyle(palette.chartGridSubtle)
            AxisTick().foregroundStyle(palette.chartGridSubtle)
            AxisValueLabel {
                if let number = value.as(Double.self) {
                    Text(MoneyText.axis(number, strings: strings, percentage: percent))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(palette.increasedContrast ? palette.chartText : Color.secondary)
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
                        .frame(maxWidth: orientation == .horizontal ? 148 : 92)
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
    var showsProvisionalQuality = true
    var sideBySideAtWidth: CGFloat? = nil
    var categoryArtwork: ((String) -> EntityIcon.Artwork)? = nil
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredSliceID: String?
    @State private var hoveredLegendID: String?
    @State private var containerWidth: CGFloat = 0

    private typealias Slice = CategoryDonutPlot.Slice
    private var activeHoverID: String? { hoveredSliceID ?? hoveredLegendID }

    var body: some View {
        let plot = CategoryDonutPlot(rows: rows, side: side)
        let usesSideBySide = sideBySideAtWidth.map { containerWidth >= $0 } ?? false
        VStack(alignment: .leading, spacing: 10) {
            if plot.slices.isEmpty {
                ContentUnavailableView(strings.catalog("catalog.charts.noSlices"), systemImage: "chart.pie")
            } else if usesSideBySide {
                let donutSize = min(236, max(204, containerWidth * 0.27))
                let maxLegend = max(180, containerWidth - donutSize - 32)
                let legendWidth = min(maxLegend, min(320, max(236, containerWidth * 0.36)))
                let remaining = max(0, containerWidth - donutSize - legendWidth)
                let spacing = min(64, max(28, remaining * 0.32))
                HStack(alignment: .center, spacing: spacing) {
                    sectors(plot.slices, size: donutSize)
                        .frame(width: donutSize, height: donutSize)
                    VStack(alignment: .leading, spacing: 6) {
                        sideBySideLegend(plot.slices)
                    }
                    .frame(width: legendWidth, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .center)
            } else {
                sectors(plot.slices)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 168), spacing: 16, alignment: .topLeading)],
                          alignment: .leading, spacing: 10) {
                    legend(plot.slices)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 10)
            }
            if plot.unplottedCount > 0 {
                Text(strings.catalog("catalog.charts.compositionUnplotted", strings.count(plot.unplottedCount)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
#if DEBUG
        .chartHoverEvidence(hoverEvidence(plot.slices))
#endif
        .onDisappear {
            hoveredSliceID = nil
            hoveredLegendID = nil
        }
    }

#if DEBUG
    private func hoverEvidence(_ slices: [Slice]) -> ChartHoverDetail? {
        guard let id = activeHoverID, let slice = slices.first(where: { $0.id == id }) else { return nil }
        let detail = slice.row.hoverDetail(strings)
        let share = slice.row.shareText(strings).map { value in
            ChartHoverDetail.Row(strings.catalog("catalog.overview.composition.share"), value)
        }
        return .init(id: detail.id, title: detail.title, primary: detail.primary,
                     rows: share.map { [$0] } ?? [], status: detail.status)
    }
#endif

    private func sectors(_ slices: [Slice], size: CGFloat = 204) -> some View {
        let total = slices.reduce(0) { $0 + $1.sectorSize }
        let focused = focusedSlice(in: slices)
        let active = focused?.id == (activeHoverID ?? selection)
        return Chart(Array(slices.enumerated()), id: \.element.id) { index, slice in
            let inset = sectorInset(slice, total: total, count: slices.count)
            SectorMark(angle: .value(strings.text(.composition), slice.sectorSize),
                       innerRadius: .ratio(0.64), angularInset: inset)
                .cornerRadius(min(4, inset * 4))
                .foregroundStyle(CategoryChartStyle.tint(slice.row, color: palette.donutSeries(index),
                                                         selection: activeHoverID ?? selection,
                                                         showsProvisional: showsProvisionalQuality))
                .accessibilityLabel(slice.row.label)
                .accessibilityValue(CategoryChartStyle.valueLabel(slice.row, strings: strings,
                                                                   showsProvisional: showsProvisionalQuality))
        }
        .frame(height: size)
        .chartBackground { proxy in
            GeometryReader { geometry in
                if let plot = proxy.plotFrame, let focused {
                    let bounds = geometry[plot]
                    let innerWidth = min(124, max(72, min(bounds.width, bounds.height) * 0.50))
                    VStack(spacing: 2) {
                        if !active {
                            Text(strings.catalog("catalog.charts.largestSlice"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Text(focused.row.label)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let share = focused.row.shareText(strings) {
                            Text(share)
                                .font(.financialAmount(size: size >= 224 ? 22 : 20, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        if active {
                            Text(focused.row.hoverValue(strings, style: .compact))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: innerWidth)
                    .contentTransition(.opacity)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: focused.id)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: active)
                    .position(x: bounds.midX, y: bounds.midY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { tap in
                        guard let plot = proxy.plotFrame else { return }
                        let bounds = geometry[plot]
                        guard bounds.contains(tap.location) else { return }
                        let point = CGPoint(x: tap.location.x - bounds.minX, y: tap.location.y - bounds.minY)
                        if let slice = slice(at: point, proxy: proxy, in: slices, total: total) {
                            selection = selection == slice.id ? nil : slice.id
                        }
                    })
                    .onContinuousHover { phase in
                        guard case .active(let location) = phase, let plot = proxy.plotFrame else {
                            hoveredSliceID = nil
                            return
                        }
                        let bounds = geometry[plot]
                        let point = CGPoint(x: location.x - bounds.minX, y: location.y - bounds.minY)
                        hoveredSliceID = bounds.contains(location)
                            ? slice(at: point, proxy: proxy, in: slices, total: total)?.id
                            : nil
                    }
                    .accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier("catalog-category-donut-chart")
    }

    private func focusedSlice(in slices: [Slice]) -> Slice? {
        if let activeID = activeHoverID ?? selection,
           let matched = slices.first(where: { $0.id == activeID }) {
            return matched
        }
        return slices.max(by: { $0.sectorSize < $1.sectorSize })
    }

    private func sideBySideLegend(_ slices: [Slice]) -> some View {
        let total = slices.reduce(0) { $0 + $1.sectorSize }
        return ForEach(Array(slices.enumerated()), id: \.element.id) { index, slice in
            let ratio = total > 0 ? max(0, min(1, slice.sectorSize / total)) : 0
            Button {
                selection = selection == slice.id ? nil : slice.id
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .center, spacing: 8) {
                        Circle()
                            .fill(palette.donutSeries(index))
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                        if let categoryArtwork {
                            EntityIcon(artwork: categoryArtwork(slice.id), size: 18)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(slice.row.label)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            if slice.row.amount != nil {
                                FinancialValueText(slice.row.hoverValue(strings), role: .captionRegular, tone: .neutral)
                            } else {
                                Text(slice.row.hoverValue(strings))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        Spacer(minLength: 12)
                        if let share = slice.row.shareText(strings) {
                            Text(share)
                                .font(.callout.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.primary)
                                .fixedSize()
                        }
                        if slice.row.state == .partial || (showsProvisionalQuality && slice.row.state == .provisional) {
                            Image(systemName: slice.row.state == .partial ? "exclamationmark.circle" : "clock")
                                .font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                    }
                    legendProgress(ratio, color: palette.donutSeries(index))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6.5)
                .interactiveRow(cornerRadius: 8)
                .themedSelection(selection == slice.id, cornerRadius: 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                if hovering { hoveredLegendID = slice.id }
                else if hoveredLegendID == slice.id { hoveredLegendID = nil }
            }
            .help(legendDetail(slice.row))
            .accessibilityLabel(slice.row.label)
            .accessibilityValue(legendDetail(slice.row))
            .accessibilityAddTraits(selection == slice.id ? .isSelected : [])
            .accessibilityIdentifier("catalog-chart-legend-\(slice.id)")
        }
    }

    private func legend(_ slices: [Slice]) -> some View {
        let total = slices.reduce(0) { $0 + $1.sectorSize }
        return ForEach(Array(slices.enumerated()), id: \.element.id) { index, slice in
            let ratio = total > 0 ? max(0, min(1, slice.sectorSize / total)) : 0
            Button {
                selection = selection == slice.id ? nil : slice.id
            } label: {
                HStack(alignment: .top, spacing: 7) {
                    Circle()
                        .fill(palette.donutSeries(index))
                        .frame(width: 8, height: 8)
                        .padding(.top, 5)
                        .accessibilityHidden(true)
                    if let categoryArtwork {
                        EntityIcon(artwork: categoryArtwork(slice.id), size: 18)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(slice.row.label)
                                .lineLimit(1)
                            if let share = slice.row.shareText(strings) {
                                Spacer(minLength: 4)
                                Text(share)
                                    .font(.caption.monospacedDigit().weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                            }
                        }
                        if slice.row.amount != nil {
                            FinancialValueText(slice.row.hoverValue(strings), role: .captionRegular, tone: .neutral)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(slice.row.hoverValue(strings))
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        legendProgress(ratio, color: palette.donutSeries(index))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if slice.row.state == .partial || (showsProvisionalQuality && slice.row.state == .provisional) {
                        Image(systemName: slice.row.state == .partial ? "exclamationmark.circle" : "clock")
                            .font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .interactiveRow(cornerRadius: 8)
                .themedSelection(selection == slice.id, cornerRadius: 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                if hovering { hoveredLegendID = slice.id }
                else if hoveredLegendID == slice.id { hoveredLegendID = nil }
            }
            .help(legendDetail(slice.row))
            .accessibilityLabel(slice.row.label)
            .accessibilityValue(legendDetail(slice.row))
            .accessibilityAddTraits(selection == slice.id ? .isSelected : [])
            .accessibilityIdentifier("catalog-chart-legend-\(slice.id)")
        }
    }

    private func legendProgress(_ ratio: Double, color: Color) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary.opacity(0.6))
                Capsule().fill(color.opacity(0.85)).frame(width: geometry.size.width * ratio)
            }
        }
        .frame(height: 3.5)
        .accessibilityHidden(true)
    }

    private func legendDetail(_ row: FinancialChartRow) -> String {
        let share = row.shareText(strings)
        return [row.amount?.exactDescription, share, row.qualityText(strings, showsProvisional: showsProvisionalQuality)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func sectorInset(_ slice: Slice, total: Double, count: Int) -> CGFloat {
        // Cap the gap on small slices so it never consumes the sector.
        count > 1 ? min(2, CGFloat(slice.sectorSize / total) * 100) : 0
    }

    private func slice(at location: CGPoint, proxy: ChartProxy, in slices: [Slice], total: Double) -> Slice? {
        let size = proxy.plotSize
        let radius = min(size.width, size.height) / 2
        let distance = hypot(location.x - size.width / 2, location.y - size.height / 2)
        guard distance > radius * 0.64, distance < radius,
              let angle = proxy.value(atAngle: proxy.angle(at: location), as: Double.self), angle >= 0 else { return nil }
        var end = 0.0
        for slice in slices {
            let start = end
            end += slice.sectorSize
            if angle <= end {
                let inset = sectorInset(slice, total: total, count: slices.count)
                let buffer = asin(min(1, Double(inset / distance))) / (2 * .pi) * total
                return angle >= start + buffer && angle <= end - buffer ? slice : nil
            }
        }
        return nil
    }
}

private enum CategoryChartStyle {
    static func tint(_ row: FinancialChartRow, color: Color, selection: String?, showsProvisional: Bool = true) -> Color {
        let qualityOpacity = showsProvisional && row.state == .provisional ? 0.76 : 1
        return color.opacity(qualityOpacity * (selection == nil || selection == row.id ? 1 : 0.32))
    }

    static func valueLabel(_ row: FinancialChartRow, strings: AppLocalization, showsProvisional: Bool = true) -> String {
        let value = row.percentage.map { MoneyText.percentage($0, strings: strings) } ?? row.amount?.display(strings) ?? strings.text(.unavailable)
        if row.state == .provisional || row.state == .partial,
           let quality = row.qualityText(strings, showsProvisional: showsProvisional) {
            return strings.text(.joinedDetails, value, quality)
        }
        return value
    }
}
