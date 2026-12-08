import Charts
import SwiftUI

struct AssetStructureView: View {
    private enum Display: String, CaseIterable { case amount, percent }

    let paths: LedgerPaths
    let query: AssetChangesQuery
    let strings: AppLocalization
    let revision: Int
    let openWealthDay: (String) -> Void

    @State private var display = Display.amount
    @State private var selected: String?
    @State private var result: AssetStructureData?
    @State private var captured: Request?
    @State private var failure: Request?
    @State private var retry = 0
    @Environment(\.themePalette) private var palette

    private struct Request: Equatable {
        let paths: LedgerPaths
        let query: AssetChangesQuery
        let revision, retry: Int
    }

    private var request: Request {
        Request(paths: paths, query: query, revision: revision, retry: retry)
    }

    var body: some View {
        let request = request
        SectionPanel {
            VStack(alignment: .leading, spacing: 12) {
                ChartHeader(title: copy("title")) { displayPicker }
                Text(copy("purpose")).font(.caption).foregroundStyle(.secondary)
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

    private var displayPicker: some View {
        GlassSegmentedPicker(title: copy("display"), selection: $display, options: Display.allCases,
                             accessibilityID: "asset-structure-display") { copy($0.rawValue) }
    }

    private func content(_ data: AssetStructureData) -> some View {
        let stack = AssetStructureStack(points: data.points, percentage: display == .percent)
        let active = data.points.first { $0.id == selected } ?? data.points.last(where: \.isPlottable) ?? data.points.last
        let omitted = data.points.reduce(0) { $0 + $1.missingDays }
        return VStack(alignment: .leading, spacing: 10) {
            Label(strings.asset("baseCurrency", data.currency), systemImage: "chart.xyaxis.line")
                .font(.caption).foregroundStyle(.secondary)
            if omitted > 0 {
                Text(strings.asset("structure.gaps", strings.count(omitted))).font(.caption).foregroundStyle(.secondary)
            }
            if data.openingBasis == "missing" || data.openingBasis == "starting_point" {
                Text(copy("opening." + data.openingBasis)).font(.caption).foregroundStyle(.secondary)
            }
            if stack.bands.isEmpty {
                Text(copy("empty")).foregroundStyle(.secondary).padding(.vertical, 18)
            } else {
                AssetStructurePlot(points: data.points, stack: stack, currency: data.currency, range: query.range,
                                   activeID: active?.id, percentage: display == .percent, strings: strings,
                                   selected: $selected, detail: { detail($0, currency: data.currency) })
                legend(stack.categories)
                if data.points.contains(where: { $0.quality == "provisional" }) {
                    Label(strings.asset("trendEstimateLegend"), systemImage: "diamond.fill")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let active { sampleDetail(active, data: data) }
            if !data.points.isEmpty { samplesTable(data) }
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
        return VStack(alignment: .leading, spacing: 6) {
            Text(strings.civilDate(point.date)).font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(sampleNotes(point, currency: data.currency).joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
            if !rows.isEmpty {
                DisclosureGroup(copy("breakdown")) {
                    FinancialChartDataTable(rows: rows, strings: strings)
                }
                Button(strings.asset("openWealthDay")) { openWealthDay(point.date) }
            }
        }
    }

    private func samplesTable(_ data: AssetStructureData) -> some View {
        let rows = data.points.map { point in
            let date = strings.civilDate(point.date)
            let label = point.gapReason.map { strings.text(.joinedDetails, date, gapLabel($0)) } ?? date
            return FinancialChartRow(id: point.id, label: label,
                                     amount: point.positive.map { Money(amount: $0, currency: data.currency) }, state: state(point))
        }
        return DisclosureGroup(copy("samples")) {
            FinancialChartDataTable(rows: rows, strings: strings, suppliedSelection: $selected,
                                    itemHeading: strings.text(.chartDate), amountHeading: copy("positiveTotal"))
        }
    }

    private func state(_ point: AssetStructureData.Point) -> ChartValueState {
        if point.gapReason == "zero" { return .verified }
        if point.gapReason != nil { return .missing }
        return point.quality == "provisional" ? .provisional : .verified
    }

    private func sampleNotes(_ point: AssetStructureData.Point, currency: String) -> [String] {
        var notes = [point.gapReason.map(gapLabel) ?? strings.text(state(point).label)]
        if let negative = point.negative, negative != "0" {
            notes.append(strings.asset("structure.negative", MoneyText.format(negative, currency: currency, strings: strings)))
        }
        return notes
    }

    private func detail(_ point: AssetStructureData.Point, currency: String) -> ChartHoverDetail {
        let values = point.assets.map { asset in
            let value = display == .percent ? MoneyText.percentage(asset.percent, strings: strings)
                : MoneyText.format(asset.amount, currency: currency, strings: strings)
            return strings.text(.labeledValue, strings.assetClass(asset.key), value)
        }
        return .init(id: point.id, title: strings.civilDate(point.date), lines: sampleNotes(point, currency: currency) + values)
    }

    private func gapLabel(_ reason: String) -> String { copy("gap." + reason) }

    private func copy(_ key: String) -> String { strings.asset("structure." + key) }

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
    let percentage: Bool
    let strings: AppLocalization
    @Binding var selected: String?
    let detail: (AssetStructureData.Point) -> ChartHoverDetail

    @Environment(\.themePalette) private var palette
    @State private var hover: ChartHover?
    private let byID: [String: Date]
    private let hitIndex: ChartDateIndex<AssetStructureData.Point>

    init(points: [AssetStructureData.Point], stack: AssetStructureStack, currency: String, range: WealthHistoryRange,
         activeID: String?, percentage: Bool, strings: AppLocalization, selected: Binding<String?>,
         detail: @escaping (AssetStructureData.Point) -> ChartHoverDetail) {
        self.points = points
        self.stack = stack
        self.currency = currency
        self.range = range
        self.activeID = activeID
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
                            if stack.singleSampleRuns.contains(band.run) {
                                BarMark(x: .value(xTitle, date), yStart: .value(yTitle, band.lower),
                                        yEnd: .value(yTitle, band.upper), width: .fixed(9))
                                    .foregroundStyle(tint.opacity(0.72))
                            } else {
                                AreaMark(x: .value(xTitle, date), yStart: .value(yTitle, band.lower),
                                         yEnd: .value(yTitle, band.upper), series: .value(strings.text(.chartSegment), band.series))
                                    .foregroundStyle(tint.opacity(0.72))
                                    .interpolationMethod(.linear)
                            }
                        }
                    }
                    ForEach(points.filter { $0.quality == "provisional" }) { point in
                        if let date = byID[point.id], let top = tops[point.id] {
                            PointMark(x: .value(xTitle, date), y: .value(yTitle, top))
                                .symbol(.diamond).symbolSize(35).foregroundStyle(palette.chartTone(.warning))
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
                    AxisMarks(values: ChartCivilDay.axisDates(in: start...end, maximumCount: 4)) { mark in
                        AxisGridLine().foregroundStyle(palette.chartGrid)
                        AxisValueLabel {
                            if let date = mark.as(Date.self) {
                                Text(strings.civilDate(LedgerCalendar(timeZone: ChartCivilDay.timeZone).label(date)))
                                    .foregroundStyle(palette.chartText)
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { mark in
                        AxisGridLine().foregroundStyle(palette.chartGrid)
                        AxisValueLabel {
                            if let value = mark.as(Double.self) {
                                Text(MoneyText.axis(value, strings: strings, percentage: percentage))
                                    .foregroundStyle(palette.chartText).monospacedDigit()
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
