import Charts
import SwiftUI

struct AssetStructureView: View {
    private enum Display: String, CaseIterable { case amount, percent }

    let paths: LedgerPaths
    let query: AssetChangesQuery
    let strings: AppLocalization
    let revision: Int
    @Binding var granularity: String
    let openWealthDay: (String) -> Void

    @State private var display = Display.amount
    @State private var selected: String?
    @State private var hover: ChartHover?
    @State private var result: AssetStructureData?
    @State private var captured: Request?
    @State private var failure: Request?
    @State private var retry = 0
    @Environment(\.themePalette) private var palette

    private struct Request: Equatable {
        let paths: LedgerPaths
        let query: AssetChangesQuery
        let granularity: String
        let revision, retry: Int
    }

    private var request: Request {
        var baseQuery = query
        baseQuery.valuation = "base"
        return Request(paths: paths, query: baseQuery, granularity: granularity, revision: revision, retry: retry)
    }

    var body: some View {
        let request = request
        SectionPanel {
            VStack(alignment: .leading, spacing: 12) {
                ChartHeader(title: copy("title")) { controls }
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
        .onChange(of: display) { hover = nil }
        .accessibilityIdentifier("asset-structure")
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                displayPicker
                intervalPicker
            }
            VStack(alignment: .trailing, spacing: 7) {
                displayPicker
                intervalPicker
            }
        }
    }

    private var displayPicker: some View {
        GlassSegmentedPicker(title: copy("display"), selection: $display, options: Display.allCases,
                             accessibilityID: "asset-structure-display") { copy($0.rawValue) }
    }

    private var intervalPicker: some View {
        Picker(strings.asset("trendInterval"), selection: $granularity) {
            ForEach(["day", "week", "month"], id: \.self) { interval in
                Text(strings.asset("interval." + interval)).tag(interval)
            }
        }
        .accessibilityIdentifier("asset-structure-interval")
    }

    private func content(_ data: AssetStructureData) -> some View {
        let stack = AssetStructureStack(points: data.points, percentage: display == .percent)
        let active = data.points.first { $0.id == selected } ?? data.points.last(where: \.isPlottable) ?? data.points.last
        let omitted = data.points.reduce(0) { $0 + $1.missingDays }
        return VStack(alignment: .leading, spacing: 10) {
            Label(strings.asset("baseCurrency", data.currency), systemImage: "chart.xyaxis.line")
                .font(.caption).foregroundStyle(.secondary)
            if granularity != "day" {
                Text(copy("sampleRule")).font(.caption).foregroundStyle(.secondary)
            }
            if omitted > 0 {
                Text(strings.asset("structure.gaps", strings.count(omitted))).font(.caption).foregroundStyle(.secondary)
            }
            if data.openingBasis == "missing" || data.openingBasis == "starting_point" {
                Text(copy("opening." + data.openingBasis)).font(.caption).foregroundStyle(.secondary)
            }
            if stack.bands.isEmpty {
                Text(copy("empty")).foregroundStyle(.secondary).padding(.vertical, 18)
            } else {
                plot(data.points, stack: stack, currency: data.currency, active: active)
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

    private func plot(_ points: [AssetStructureData.Point], stack: AssetStructureStack, currency: String,
                      active: AssetStructureData.Point?) -> some View {
        let start = NetWorthTrend.date(query.from)
        let end = NetWorthTrend.date(query.to)
        let dates = points.compactMap { point in NetWorthTrend.date(point.date).map { (point.period, $0) } }
        let byID = Dictionary(uniqueKeysWithValues: dates)
        let selectedDate = hover.flatMap { byID[$0.detail.id] } ?? active.flatMap { byID[$0.id] }
        let tops = Dictionary(stack.bands.map { ($0.period, $0.upper) }, uniquingKeysWith: max)
        let maximum = tops.values.max() ?? 0
        let upper = display == .percent ? 102.0 : max(0.0001, maximum * 1.04)
        let yTitle = display == .percent ? copy("percent") : currency
        let xTitle = strings.text(.chartDate)
        return Group {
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
                    AxisMarks(values: NetWorthTrend.axisDates(in: start...end, maximumCount: 4)) { mark in
                        AxisGridLine().foregroundStyle(palette.chartGrid)
                        AxisValueLabel {
                            if let date = mark.as(Date.self) {
                                Text(strings.civilDate(LedgerCalendar(timeZone: NetWorthTrend.civilTimeZone).label(date)))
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
                                Text(MoneyText.axis(value, strings: strings, percentage: display == .percent))
                                    .foregroundStyle(palette.chartText).monospacedDigit()
                            }
                        }
                    }
                }
                .chartPlotInteractions(hover: $hover, detail: { proxy, location in
                    sample(at: proxy.value(atX: location.x, as: Date.self), points: points, dates: dates)
                        .map { detail($0, currency: currency) }
                }) { proxy, location in
                    selected = sample(at: proxy.value(atX: location.x, as: Date.self), points: points, dates: dates)?.id
                }
                .environment(\.timeZone, NetWorthTrend.civilTimeZone)
                .frame(height: 245)
                .accessibilityHidden(true)
            }
        }
    }

    private func sample(at date: Date?, points: [AssetStructureData.Point], dates: [(String, Date)]) -> AssetStructureData.Point? {
        guard let date, let closest = dates.min(by: {
            abs($0.1.timeIntervalSince(date)) < abs($1.1.timeIntervalSince(date))
        }) else { return nil }
        return points.first { $0.id == closest.0 }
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
            let label = (point.gapReason != nil || point.date != point.bucketEnd)
                ? strings.text(.joinedDetails, date, point.gapReason.map(gapLabel) ?? copy("earlierClose")) : date
            return FinancialChartRow(id: point.id, label: label,
                                     amount: point.positive.map { Money(amount: $0, currency: data.currency) }, state: state(point))
        }
        let endColumn = ChartDataColumn(title: copy("bucketEnd"), values: Dictionary(uniqueKeysWithValues: data.points.map {
            ($0.id, strings.civilDate($0.bucketEnd))
        }))
        return DisclosureGroup(copy("samples")) {
            FinancialChartDataTable(rows: rows, strings: strings, suppliedSelection: $selected,
                                    itemHeading: strings.text(.chartDate), amountHeading: copy("positiveTotal"),
                                    dataColumns: [endColumn])
        }
    }

    private func state(_ point: AssetStructureData.Point) -> ChartValueState {
        if point.gapReason == "zero" { return .verified }
        if point.gapReason != nil { return .missing }
        return point.quality == "provisional" ? .provisional : .verified
    }

    private func sampleNotes(_ point: AssetStructureData.Point, currency: String) -> [String] {
        var notes = [point.gapReason.map(gapLabel) ?? strings.text(state(point).label)]
        if point.date != point.bucketEnd {
            notes.append(strings.asset("structure.bucketEnded", strings.civilDate(point.bucketEnd)))
        }
        for reason in point.bucketGaps ?? [] where reason != point.gapReason {
            notes.append(gapLabel(reason))
        }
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
        hover = nil
        selected = nil
        do {
            let value = try await AssetChangesClient.structure(request.paths, request.query, granularity: request.granularity)
            try Task.checkCancellation()
            guard self.request == request else { return }
            result = value
            captured = request
        } catch {
            if !Task.isCancelled, self.request == request { failure = request }
        }
    }
}
