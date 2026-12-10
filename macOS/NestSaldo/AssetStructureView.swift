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

    @State private var display = Display.amount
    @State private var selected: String?
    @State private var hoveredCategory: String?
    @State private var result: AssetStructureData?
    @State private var captured: Request?
    @State private var failure: Request?
    @State private var retry = 0
    @State private var showsBreakdown = false
    @Environment(\.themePalette) private var palette

    private struct Request: Equatable {
        let paths: LedgerPaths
        let query: AssetChangesQuery
        let revision, retry: Int
    }

    private var structureQuery: AssetChangesQuery {
        var derived = query
        derived.valuation = "base"
        derived.includeCash = includeCash
        return derived
    }

    private var request: Request {
        Request(paths: paths, query: structureQuery, revision: revision, retry: retry)
    }

    var body: some View {
        let request = request
        SectionPanel {
            VStack(alignment: .leading, spacing: 12) {
                ChartHeader(title: copy("title")) { headerControls }
                if captured == request, let result {
                    content(result)
                } else if failure == request {
                    HStack {
                        Label(strings.asset("loadError"), systemImage: "exclamationmark.circle")
                        Spacer()
                        Button(strings.text(.retry)) { retry += 1 }
                    }
                } else {
                    ProgressView(strings.asset("loading")).frame(maxWidth: .infinity, minHeight: 125)
                }
            }
        }
        .task(id: request) { await load(request) }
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
        return VStack(alignment: .leading, spacing: 10) {
            if stack.bands.isEmpty {
                Text(copy("empty")).foregroundStyle(.secondary).padding(.vertical, 18)
            } else {
                AssetStructurePlot(points: data.points, stack: stack, currency: data.currency, range: query.range,
                                   activeID: active?.id, hoveredCategory: hoveredCategory,
                                   percentage: display == .percent, strings: strings,
                                   selected: $selected, detail: { detail($0, currency: data.currency) })
                legend(stack.categories)
            }
            if let active { sampleDetail(active, data: data) }
        }
    }

    private func legend(_ keys: [String]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), alignment: .leading)], alignment: .leading, spacing: 5) {
            ForEach(keys, id: \.self) { key in
                Label {
                    Text(strings.assetClass(key)).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Circle().fill(palette.categorySeries(AllocationClassStyle.index(key)))
                        .frame(width: 8, height: 8).accessibilityHidden(true)
                }
                .font(.caption)
                .opacity(hoveredCategory == nil || hoveredCategory == key ? 1 : 0.45)
                .onHover { inside in
                    if inside { hoveredCategory = key }
                    else if hoveredCategory == key { hoveredCategory = nil }
                }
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
            Text(strings.civilDate(point.date)).font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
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
        var lines: [String] = []
        if display == .amount, let positive = point.positive, point.gapReason == nil {
            lines.append(MoneyText.format(positive, currency: currency, strings: strings))
        }
        lines.append(contentsOf: point.assets.map { asset in
            let value = display == .percent ? MoneyText.percentage(asset.percent, strings: strings)
                : MoneyText.format(asset.amount, currency: currency, strings: strings)
            return strings.text(.labeledValue, strings.assetClass(asset.key), value)
        })
        lines.append(contentsOf: sampleNotes(point, currency: currency))
        return .init(id: point.id, title: strings.civilDate(point.date), lines: lines)
    }

    private func gapLabel(_ reason: String) -> String { copy("gap." + reason) }

    private func copy(_ key: String, _ arguments: String...) -> String {
        let template = strings.catalog("catalog.assetChanges.structure." + key)
        return arguments.isEmpty ? template : String(format: template, locale: strings.locale, arguments: arguments)
    }

    private func load(_ request: Request) async {
        selected = nil
        do {
            let value = try await AssetChangesClient.structure(request.paths, request.query)
            try Task.checkCancellation()
            guard self.request == request else { return }
            result = value
            captured = request
        } catch {
            if !Task.isCancelled, self.request == request { failure = request }
        }
    }
}

private struct AssetStructurePlot: View {
    let points: [AssetStructureData.Point]
    let stack: AssetStructureStack
    let currency: String
    let range: WealthHistoryRange
    let activeID: String?
    let hoveredCategory: String?
    let percentage: Bool
    let strings: AppLocalization
    @Binding var selected: String?
    let detail: (AssetStructureData.Point) -> ChartHoverDetail

    @Environment(\.themePalette) private var palette
    @State private var hover: ChartHover?
    private let byID: [String: Date]
    private let hitIndex: ChartDateIndex<AssetStructureData.Point>

    init(points: [AssetStructureData.Point], stack: AssetStructureStack, currency: String, range: WealthHistoryRange,
         activeID: String?, hoveredCategory: String?, percentage: Bool, strings: AppLocalization, selected: Binding<String?>,
         detail: @escaping (AssetStructureData.Point) -> ChartHoverDetail) {
        self.points = points
        self.stack = stack
        self.currency = currency
        self.range = range
        self.activeID = activeID
        self.hoveredCategory = hoveredCategory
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
                            let opacity = hoveredCategory == nil ? 0.72 : (hoveredCategory == band.key ? 0.88 : 0.22)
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
