import Charts
import SwiftUI

struct AssetStructureView: View {
    private enum Display: String, CaseIterable { case amount, percent }

    let paths: LedgerPaths
    let query: AssetChangesQuery
    let baseCurrency: String
    @Binding var includeCash: Bool
    let strings: AppLocalization
    let revision: Int
    @Binding var read: KeyedRead<AssetChangesQuery, Int, AssetStructureData>

    @State private var display = Display.amount
    @State private var selected: String?
    @State private var hoveredCategory: String?
    @State private var pinnedCategory: String?
    @State private var retry = 0
    @State private var showsBreakdown = false
    @Environment(\.themePalette) private var palette

    private var structureQuery: AssetChangesQuery {
        var derived = query
        derived.valuation = "base"
        derived.includeCash = includeCash
        return derived
    }

    var body: some View {
        let request = structureQuery
        let task = ReportReadTask(scope: request, revision: revision, retry: retry)
        let result = read.retainedValue(for: request)
        SectionPanel {
            VStack(alignment: .leading, spacing: 12) {
                ChartHeader(title: copy("title")) { headerControls }
                if let result { content(result) }
                if read.failed(for: request, revision: revision) {
                    InlineErrorBanner(message: strings.asset("loadError"), retryTitle: strings.text(.retry)) { retry += 1 }
                } else if result == nil {
                    ProgressView(strings.asset("loading")).frame(maxWidth: .infinity, minHeight: 125)
                }
            }
        }
        .onChange(of: request) {
            selected = nil
            hoveredCategory = nil
            pinnedCategory = nil
        }
        .task(id: task) {
            await task.load($read) { try await AssetChangesClient.structure(paths, request) }
        }
        .accessibilityIdentifier("asset-structure")
    }

    private var headerControls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 10) {
                if query.valuation != "base" {
                    Text(copy("baseSummary", baseCurrency))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                Toggle(copy("cashToggle"), isOn: $includeCash)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityIdentifier("asset-structure-include-cash")
                displayPicker.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Toggle(copy("cashToggle"), isOn: $includeCash)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .accessibilityIdentifier("asset-structure-include-cash")
                    if query.valuation != "base" {
                        Text(copy("baseSummary", baseCurrency))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                displayPicker
            }
        }
    }

    private var displayPicker: some View {
        GlassSegmentedPicker(title: copy("display"), selection: $display, options: Display.allCases,
                             accessibilityID: "asset-structure-display") { copy($0.rawValue) }
    }

    private func content(_ data: AssetStructureData) -> some View {
        let stack = AssetStructureStack(points: data.points, percentage: display == .percent)
        let active = data.points.first { $0.id == selected } ?? data.points.last(where: \.isPlottable) ?? data.points.last
        let focus = (hoveredCategory ?? pinnedCategory).flatMap { stack.categories.contains($0) ? $0 : nil }
        return VStack(alignment: .leading, spacing: 10) {
            if stack.bands.isEmpty {
                PanelEmptyState(title: copy("empty"), symbol: "chart.bar.xaxis")
            } else {
                AssetStructurePlot(points: data.points, stack: stack, currency: data.currency, range: query.range,
                                   activeID: active?.id, focusedCategory: focus,
                                   percentage: display == .percent, strings: strings,
                                   selected: $selected, detail: { detail($0, currency: data.currency) })
                legend(stack.categories, focus: focus)
            }
            if let active { sampleDetail(active, data: data) }
        }
    }

    private func legend(_ keys: [String], focus: String?) -> some View {
        AssetStructureLegendFlow(spacing: 6) {
            ForEach(keys, id: \.self) { key in
                let pinned = pinnedCategory == key
                let highlighted = focus == key
                Button {
                    pinnedCategory = pinned ? nil : key
                } label: {
                    HStack(spacing: 5) {
                        Circle().fill(palette.categorySeries(AllocationClassStyle.index(key)))
                            .frame(width: 8, height: 8).accessibilityHidden(true)
                        Text(strings.assetClass(key)).lineLimit(1)
                    }
                    .font(.caption.weight(pinned ? .semibold : .regular))
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4)
                    .background(highlighted ? palette.selectionFill : palette.insetSurface, in: .capsule)
                    .overlay {
                        Capsule().strokeBorder(pinned ? palette.selectionOutline : palette.panelBorder,
                                               lineWidth: pinned || palette.increasedContrast ? 1 : 0.5)
                    }
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hoveredCategory = key }
                    else if hoveredCategory == key { hoveredCategory = nil }
                }
                .accessibilityAddTraits(pinned ? .isSelected : [])
                .accessibilityIdentifier("asset-structure-legend-" + key)
            }
        }
    }

    private func sampleDetail(_ point: AssetStructureData.Point, data: AssetStructureData) -> some View {
        let rows = point.assets.map { asset in
            FinancialChartRow(id: asset.key, label: strings.assetClass(asset.key),
                              amount: display == .amount ? .init(amount: asset.amount, currency: data.currency) : nil,
                              state: asset.provisional ? .provisional : .verified,
                              percentage: display == .percent ? asset.percent : nil)
        }
        let notes = sampleNotes(point, currency: data.currency)
        return VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    sampleDate(point).fixedSize()
                    Spacer(minLength: 8)
                    sampleTotal(point, currency: data.currency).fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    sampleDate(point)
                    sampleTotal(point, currency: data.currency)
                }
            }
            if !notes.isEmpty {
                Text(notes.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !rows.isEmpty {
                Divider().opacity(0.6)
                ChartDataDisclosure(isExpanded: $showsBreakdown) {
                    Text(copy("breakdown"))
                } accessory: {
                    ChartCopyButton(strings: strings) {
                        FinancialChartDataTable.tsv(rows: rows, strings: strings)
                    }
                } content: {
                    FinancialChartDataTable(rows: rows, strings: strings, showsCopyButton: false)
                }
            }
        }
    }

    private func sampleDate(_ point: AssetStructureData.Point) -> some View {
        Text(strings.civilDate(point.date)).font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func sampleTotal(_ point: AssetStructureData.Point, currency: String) -> some View {
        if let amount = point.positive {
            LabeledContent(copy("positiveTotal")) {
                FinancialValueText(Money(amount: amount, currency: currency), strings: strings)
            }
            .font(.caption)
        }
    }

    private func state(_ point: AssetStructureData.Point) -> ChartValueState {
        if point.gapReason == "zero" { return .verified }
        if point.gapReason != nil { return .missing }
        return point.quality == "provisional" ? .provisional : .verified
    }

    private func sampleNotes(_ point: AssetStructureData.Point, currency: String) -> [String] {
        var notes: [String] = []
        if let gap = point.gapReason {
            notes.append(gapLabel(gap))
        } else if state(point) != .verified {
            notes.append(strings.text(state(point).label))
        }
        if let negative = point.negative, negative != "0" {
            notes.append(strings.asset("structure.negative", MoneyText.format(negative, currency: currency, strings: strings)))
        }
        return notes
    }

    private func detail(_ point: AssetStructureData.Point, currency: String) -> ChartHoverDetail {
        let primary = display == .amount && point.gapReason == nil ? point.positive.map {
            ChartHoverDetail.Value(MoneyText.format($0, currency: currency, strings: strings))
        } : nil
        let rows = point.assets.map { asset in
            let value = display == .percent ? MoneyText.percentage(asset.percent, strings: strings)
                : MoneyText.format(asset.amount, currency: currency, strings: strings)
            return ChartHoverDetail.Row(strings.assetClass(asset.key), value)
        }
        let notes = sampleNotes(point, currency: currency)
        return .init(id: point.id, title: strings.civilDate(point.date), primary: primary, rows: rows,
                     status: notes.isEmpty ? nil : .init(notes.joined(separator: " · "),
                                                         tone: state(point) == .provisional ? .warning : .neutral))
    }

    private func gapLabel(_ reason: String) -> String { copy("gap." + reason) }

    private func copy(_ key: String, _ arguments: String...) -> String {
        let template = strings.catalog("catalog.assetChanges.structure." + key)
        return arguments.isEmpty ? template : String(format: template, locale: strings.locale, arguments: arguments)
    }

}

private struct AssetStructurePlot: View {
    let points: [AssetStructureData.Point]
    let stack: AssetStructureStack
    let currency: String
    let range: WealthHistoryRange
    let activeID: String?
    let focusedCategory: String?
    let percentage: Bool
    let strings: AppLocalization
    @Binding var selected: String?
    let detail: (AssetStructureData.Point) -> ChartHoverDetail

    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover: ChartHover?
    private let byID: [String: Date]
    private let hitIndex: ChartDateIndex<AssetStructureData.Point>

    init(points: [AssetStructureData.Point], stack: AssetStructureStack, currency: String, range: WealthHistoryRange,
         activeID: String?, focusedCategory: String?, percentage: Bool, strings: AppLocalization, selected: Binding<String?>,
         detail: @escaping (AssetStructureData.Point) -> ChartHoverDetail) {
        self.points = points
        self.stack = stack
        self.currency = currency
        self.range = range
        self.activeID = activeID
        self.focusedCategory = focusedCategory
        self.percentage = percentage
        self.strings = strings
        self.detail = detail
        _selected = selected
        let dated = points.compactMap { point in ChartCivilDay.date(point.date).map { ($0, point) } }
        byID = Dictionary(dated.map { ($0.1.id, $0.0) }, uniquingKeysWith: { first, _ in first })
        hitIndex = ChartDateIndex(dated)
    }

    var body: some View {
        let start = ChartCivilDay.date(range.from)
        let end = ChartCivilDay.date(range.to)
        let selectedDate = hover.flatMap { byID[$0.detail.id] } ?? activeID.flatMap { byID[$0] }
        let tops = Dictionary(stack.bands.map { ($0.period, $0.upper) }, uniquingKeysWith: max)
        let maximum = tops.values.max() ?? 0
        let upper = percentage ? 102.0 : max(0.0001, maximum * 1.04)
        let yTitle = percentage ? strings.asset("structure.percent") : currency
        let xTitle = strings.text(.chartDate)
        Group {
            if let start, let end {
                let padding: TimeInterval = start == end ? 43_200 : 10_800
                let domain = start.addingTimeInterval(-padding)...end.addingTimeInterval(padding)
                Chart {
                    ForEach(stack.bands) { band in
                        if let date = byID[band.period] {
                            let tint = palette.categorySeries(AllocationClassStyle.index(band.key))
                            let opacity = focusedCategory == nil ? 0.72 : (focusedCategory == band.key ? 0.88 : 0.22)
                            if stack.singleSampleRuns.contains(band.run) {
                                BarMark(x: .value(xTitle, date), yStart: .value(yTitle, band.lower),
                                        yEnd: .value(yTitle, band.upper), width: .fixed(9))
                                    .foregroundStyle(tint.opacity(opacity))
                            } else {
                                AreaMark(x: .value(xTitle, date), yStart: .value(yTitle, band.lower),
                                         yEnd: .value(yTitle, band.upper), series: .value(strings.text(.chartSegment), band.series))
                                    .foregroundStyle(tint.opacity(opacity))
                                    .interpolationMethod(.linear)
                            }
                        }
                    }
                    ForEach(stack.bands) { band in
                        if !stack.singleSampleRuns.contains(band.run), let date = byID[band.period] {
                            let emphasized = focusedCategory == nil || focusedCategory == band.key
                            let opacity = palette.increasedContrast ? 0.64 : 0.32
                            LineMark(x: .value(xTitle, date), y: .value(yTitle, band.upper),
                                     series: .value(strings.text(.chartSegment), "edge-" + band.series))
                                .foregroundStyle(palette.chartText.opacity(emphasized ? opacity : opacity * 0.35))
                                .lineStyle(StrokeStyle(lineWidth: 1))
                                .interpolationMethod(.linear)
                                .accessibilityHidden(true)
                        }
                    }
                    ForEach(points.filter { $0.quality == "provisional" }) { point in
                        if let date = byID[point.id], let top = tops[point.id] {
                            PointMark(x: .value(xTitle, date), y: .value(yTitle, top))
                                .symbol(.circle).symbolSize(34).foregroundStyle(palette.panelSurface)
                            PointMark(x: .value(xTitle, date), y: .value(yTitle, top))
                                .symbol(.circle).symbolSize(24).foregroundStyle(palette.chartTone(.warning))
                        }
                    }
                    if let selectedDate {
                        RuleMark(x: .value(xTitle, selectedDate))
                            .foregroundStyle(palette.selectionOutline)
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                }
                .chartXScale(domain: domain)
                .chartYScale(domain: 0...upper)
                .chartXAxis {
                    let monthDay = Date.FormatStyle(locale: strings.locale, calendar: ChartCivilDay.calendar,
                                                    timeZone: ChartCivilDay.timeZone)
                        .month(.abbreviated).day()
                    let distinctYears = ChartCivilDay.calendar.component(.year, from: start) !=
                        ChartCivilDay.calendar.component(.year, from: end)
                    let format = distinctYears ? monthDay.year(.twoDigits) : monthDay
                    AxisMarks(values: ChartCivilDay.axisDates(in: start...end, maximumCount: 4)) { mark in
                        AxisValueLabel(format: format, centered: false,
                                       collisionResolution: .greedy(minimumSpacing: 8))
                            .font(.caption2)
                            .foregroundStyle(palette.increasedContrast ? palette.chartText : Color.secondary)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { mark in
                        AxisGridLine().foregroundStyle(palette.chartGridSubtle)
                        AxisValueLabel {
                            if let value = mark.as(Double.self) {
                                Text(MoneyText.axis(value, strings: strings, percentage: percentage))
                                    .font(.caption2)
                                    .foregroundStyle(palette.increasedContrast ? palette.chartText : Color.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                .chartYAxisLabel(position: .topLeading, alignment: .leading, spacing: 4) {
                    if !percentage {
                        Text(verbatim: currency)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 5)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: focusedCategory)
                .chartPlotInteractions(hover: $hover, detail: { proxy, location in
                    proxy.value(atX: location.x, as: Date.self).flatMap { hitIndex.nearest(to: $0)?.value }.map(detail)
                }) { proxy, location in
                    selected = proxy.value(atX: location.x, as: Date.self).flatMap { hitIndex.nearest(to: $0)?.value.id }
                }
                .environment(\.timeZone, ChartCivilDay.timeZone)
                .frame(height: 245)
                .accessibilityHidden(true)
            }
        }
        .onChange(of: percentage) { hover = nil }
    }
}

private struct AssetStructureLegendFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? usedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
