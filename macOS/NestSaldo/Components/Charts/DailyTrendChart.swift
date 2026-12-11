import Charts
import SwiftUI

struct DailyTrendChart: View {
    let points: [DailyChartPoint]
    let dates: ClosedRange<Date>
    let valueTitle: String
    let accessibilityTitle: String
    let strings: AppLocalization
    @Binding var selection: String?
    var accessibilityID = "net-worth-chart"
    var percentageAxis = false
    var groupedDates = false
    var connections: [DailyChartConnection]? = nil
    var observationValue: ((Money) -> String)? = nil
    var observationTitle: ((DailyChartPoint) -> String)? = nil
    var amountStyle: MoneyText.Style = .full
    @State private var hover: ChartHover?
    @Environment(\.themePalette) private var palette

    private let byDay: [Date: [DailyChartPoint]]
    private let hitIndex: ChartDateIndex<String>

    init(points: [DailyChartPoint], dates: ClosedRange<Date>, valueTitle: String, accessibilityTitle: String,
         strings: AppLocalization, selection: Binding<String?>, accessibilityID: String = "net-worth-chart",
         percentageAxis: Bool = false, groupedDates: Bool = false, connections: [DailyChartConnection]? = nil,
         observationValue: ((Money) -> String)? = nil, observationTitle: ((DailyChartPoint) -> String)? = nil,
         amountStyle: MoneyText.Style = .full) {
        self.points = points
        self.dates = dates
        self.valueTitle = valueTitle
        self.accessibilityTitle = accessibilityTitle
        self.strings = strings
        _selection = selection
        self.accessibilityID = accessibilityID
        self.percentageAxis = percentageAxis
        self.groupedDates = groupedDates
        self.connections = connections
        self.observationValue = observationValue
        self.observationTitle = observationTitle
        self.amountStyle = amountStyle
        byDay = Dictionary(grouping: points, by: \.date)
        hitIndex = ChartDateIndex(points.map { ($0.date, $0.id) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            plot.frame(height: 205)
            if connections?.contains(where: \.provisional) == true || points.contains(where: { $0.row.state == .provisional }) {
                provisionalLegend
            }
        }
        .onChange(of: dates) { hover = nil }
        .onChange(of: valueTitle) { hover = nil }
    }

    private var plot: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 380
            let monthDay = Date.FormatStyle(locale: strings.locale, calendar: ChartCivilDay.calendar,
                                          timeZone: ChartCivilDay.timeZone)
                .month(compact ? .twoDigits : .abbreviated).day()
            let distinctYears = ChartCivilDay.calendar.component(.year, from: dates.lowerBound) !=
                ChartCivilDay.calendar.component(.year, from: dates.upperBound)
            let format = distinctYears ? monthDay.year(.twoDigits) : monthDay
            let ticks = ChartCivilDay.axisDates(in: dates, maximumCount: compact ? 3 : 5)
            let coordinates = points.compactMap(\.row.coordinate)
            let amountAxis = percentageAxis ? nil : AmountAxis(values: coordinates)
            let hasNegative = coordinates.contains { $0 < 0 }
            let hasPositive = coordinates.contains { $0 > 0 }
            let hasZeroBaseline = hasNegative && (hasPositive || coordinates.contains { $0 == 0 })
            let areaBaseline = hasZeroBaseline ? 0 : amountAxis?.ticks.first ?? coordinates.min() ?? 0
            let showRoutineDots = coordinates.count <= 2
            let fillOpacity = palette.scheme == .dark ? 0.22 : 0.14
            let areaGradient = LinearGradient(
                colors: [palette.series.opacity(fillOpacity), palette.series.opacity(0.0)],
                startPoint: .top,
                endPoint: .bottom
            )
            let negativeAreaGradient = LinearGradient(
                colors: [palette.series.opacity(0.0), palette.series.opacity(fillOpacity)],
                startPoint: .top,
                endPoint: .bottom
            )
            let mixedAreaGradient = LinearGradient(
                colors: [
                    palette.series.opacity(fillOpacity * 0.85),
                    palette.series.opacity(0.03),
                    palette.series.opacity(fillOpacity * 0.85),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            let pointAreaGradient = hasNegative ? (hasPositive ? mixedAreaGradient : negativeAreaGradient) : areaGradient
            let hoveringDate = hover.flatMap { ChartCivilDay.date($0.detail.id) }
            let highlightedDate = hoveringDate ?? points.first(where: { $0.id == selection })?.date

            Chart {
                if let connections {
                    ForEach(connections) { edge in
                        if !edge.provisional {
                            let edgeGradient: LinearGradient = {
                                guard hasZeroBaseline, let start = edge.start.row.coordinate, let end = edge.end.row.coordinate else {
                                    return pointAreaGradient
                                }
                                if start >= 0 && end >= 0 { return areaGradient }
                                if start <= 0 && end <= 0 { return negativeAreaGradient }
                                return mixedAreaGradient
                            }()
                            connectedArea(edge, baseline: areaBaseline, gradient: edgeGradient)
                        }
                        connectedLine(edge, color: edge.provisional ? palette.chartTone(.warning) : palette.series)
                    }
                } else {
                    ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                        if point.row.state == .verified, let value = point.row.coordinate {
                            AreaMark(x: .value(strings.text(.chartDate), point.date),
                                     yStart: .value(valueTitle, areaBaseline),
                                     yEnd: .value(valueTitle, value),
                                     series: .value(strings.text(.chartSegment), "area-\(point.segment)"))
                                .foregroundStyle(pointAreaGradient)
                                .accessibilityHidden(true)
                        }
                    }
                }
                if hasZeroBaseline {
                    RuleMark(y: .value(valueTitle, 0))
                        .foregroundStyle(palette.chartGrid)
                        .lineStyle(StrokeStyle(lineWidth: 1))
                        .accessibilityHidden(true)
                }
                ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                    if let value = point.row.coordinate {
                        if point.row.state == .verified, connections != nil {
                            let mark = PointMark(x: .value(strings.text(.chartDate), point.date), y: .value(valueTitle, value))
                                .symbol(.circle)
                                .symbolSize(showRoutineDots ? 24 : 12)
                                .foregroundStyle(showRoutineDots ? palette.series : palette.series.opacity(0.001))
                            accessible(mark, point)
                        } else if point.row.state == .verified {
                            let mark = LineMark(x: .value(strings.text(.chartDate), point.date), y: .value(valueTitle, value),
                                     series: .value(strings.text(.chartSegment), point.segment))
                                .lineStyle(StrokeStyle(lineWidth: 2.25, lineCap: .round))
                                .foregroundStyle(palette.series)
                                .symbol(.circle)
                                .symbolSize(showRoutineDots ? 20 : 0)
                            accessible(mark, point)
                        } else {
                            PointMark(x: .value(strings.text(.chartDate), point.date), y: .value(valueTitle, value))
                                .symbol(.circle)
                                .symbolSize(34)
                                .foregroundStyle(palette.panelSurface)
                                .accessibilityHidden(true)
                            let mark = PointMark(x: .value(strings.text(.chartDate), point.date), y: .value(valueTitle, value))
                                .symbol(.circle)
                                .symbolSize(26)
                                .foregroundStyle(palette.chartTone(.warning))
                            accessible(mark, point)
                        }
                    }
                }
                if let highlightedDate {
                    RuleMark(x: .value(strings.text(.chartDate), highlightedDate))
                        .foregroundStyle(palette.selectionOutline)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .accessibilityHidden(true)
                    ForEach(Array((byDay[highlightedDate] ?? []).enumerated()), id: \.offset) { _, point in
                        if let value = point.row.coordinate {
                            let tint = point.row.state == .verified ? palette.series : palette.chartTone(.warning)
                            PointMark(x: .value(strings.text(.chartDate), highlightedDate), y: .value(valueTitle, value))
                                .foregroundStyle(tint.opacity(0.22))
                                .symbol(.circle)
                                .symbolSize(130)
                                .accessibilityHidden(true)
                            PointMark(x: .value(strings.text(.chartDate), highlightedDate), y: .value(valueTitle, value))
                                .foregroundStyle(palette.panelSurface)
                                .symbol(.circle)
                                .symbolSize(74)
                                .accessibilityHidden(true)
                            PointMark(x: .value(strings.text(.chartDate), highlightedDate), y: .value(valueTitle, value))
                                .foregroundStyle(tint)
                                .symbol(.circle)
                                .symbolSize(38)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            .environment(\.timeZone, ChartCivilDay.timeZone)
            .chartXScale(domain: paddedDates)
            .amountAxisScale(amountAxis)
            .chartPlotInteractions(hover: $hover, detail: { proxy, location in
                guard let date = proxy.value(atX: location.x, as: Date.self) else { return nil }
                let civil = LedgerCalendar(timeZone: ChartCivilDay.timeZone)
                let inside = min(dates.upperBound, max(dates.lowerBound, date))
                let closest = groupedDates ? hitIndex.nearest(to: inside)?.date : nil
                let day = closest ?? ChartCivilDay.roundedDay(inside)
                guard dates.contains(day) else { return nil }
                let id = civil.label(day)
                let matched = byDay[day] ?? []
                let title = matched.first.flatMap { observationTitle?($0) } ?? strings.civilDate(id)
                if let point = matched.first, matched.count == 1 {
                    let present = point.row.amount != nil || point.row.percentage != nil
                    let text = readoutValue(point)
                    let isSignedReadout = percentageAxis || text.hasPrefix("+") || text.hasPrefix("−")
                    let tone = isSignedReadout ? MoneyText.changeTone(for: point.row.percentage ?? point.row.amount?.amount) : nil
                    return ChartHoverDetail(id: id, title: title,
                                            primary: present ? .init(text, tone: tone) : nil,
                                            status: point.row.state == .verified ? nil
                                                : .init(point.row.qualityText(strings),
                                                        tone: point.row.state == .missing ? .neutral : .warning))
                }
                let rows = matched.map { point in
                    let value = readoutValue(point)
                    let readout = point.row.state == .verified ? value
                        : strings.text(.joinedDetails, value, point.row.qualityText(strings))
                    return ChartHoverDetail.Row(point.row.label, readout)
                }
                return ChartHoverDetail(id: id, title: title, rows: rows,
                                        status: rows.isEmpty ? .init(strings.text(.unavailable), tone: .neutral) : nil)
            }) { proxy, location in
                guard let date = proxy.value(atX: location.x, as: Date.self) else { return }
                selection = hitIndex.nearest(to: date)?.value
            }
            .chartXAxis {
                AxisMarks(values: ticks) { tick in
                    let anchor: UnitPoint = switch tick.index {
                    case 0: .topLeading
                    case ticks.count - 1: .topTrailing
                    default: .top
                    }
                    AxisValueLabel(format: format, centered: false, anchor: anchor,
                                   collisionResolution: .greedy(minimumSpacing: 8))
                        .font(.caption2)
                        .foregroundStyle(palette.increasedContrast ? palette.chartText : Color.secondary)
                }
            }
            .chartYAxis {
                if let amountAxis {
                    AxisMarks(position: .leading, values: amountAxis.ticks) { mark in
                        AxisGridLine().foregroundStyle(palette.chartGridSubtle)
                        AxisValueLabel {
                            if let value = mark.as(Double.self) {
                                Text(MoneyText.axis(value, axis: amountAxis, strings: strings))
                                    .font(.caption2)
                                    .foregroundStyle(palette.increasedContrast ? palette.chartText : Color.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                } else {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { mark in
                        AxisGridLine().foregroundStyle(palette.chartGridSubtle)
                        AxisValueLabel {
                            if let value = mark.as(Double.self) {
                                Text(MoneyText.axis(value, strings: strings, percentage: percentageAxis))
                                    .font(.caption2)
                                    .foregroundStyle(palette.increasedContrast ? palette.chartText : Color.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
            }
            .chartYAxisLabel(position: .topLeading, alignment: .leading, spacing: 4) {
                if let axisUnit {
                    Text(verbatim: axisUnit)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 5)
                }
            }
            .accessibilityLabel(accessibilityTitle)
            .accessibilityIdentifier(accessibilityID)
        }
    }

    private var paddedDates: ClosedRange<Date> {
        let duration = dates.upperBound.timeIntervalSince(dates.lowerBound)
        let padding = max(10_800, duration * 0.025)
        return dates.lowerBound.addingTimeInterval(-padding)...dates.upperBound.addingTimeInterval(padding)
    }

    private var axisUnit: String? {
        percentageAxis ? nil : points.lazy.compactMap { $0.row.amount?.currency }.first
    }

    private var provisionalLegend: some View {
        HStack(spacing: 5) {
            Path { path in
                path.move(to: CGPoint(x: 0, y: 2))
                path.addLine(to: CGPoint(x: 16, y: 2))
            }
            .stroke(palette.chartTone(.warning), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 3]))
            .frame(width: 16, height: 4)
            .accessibilityHidden(true)
            Text(strings.text(.provisional)).font(.caption2).foregroundStyle(.secondary)
        }
    }

    @ChartContentBuilder
    private func connectedArea(_ edge: DailyChartConnection, baseline: Double, gradient: LinearGradient) -> some ChartContent {
        if let start = edge.start.row.coordinate, let end = edge.end.row.coordinate {
            Plot {
                AreaMark(x: .value(strings.text(.chartDate), edge.start.date),
                         yStart: .value(valueTitle, baseline),
                         yEnd: .value(valueTitle, start),
                         series: .value(strings.text(.chartSegment), "area-" + edge.id))
                AreaMark(x: .value(strings.text(.chartDate), edge.end.date),
                         yStart: .value(valueTitle, baseline),
                         yEnd: .value(valueTitle, end),
                         series: .value(strings.text(.chartSegment), "area-" + edge.id))
            }
            .foregroundStyle(gradient)
            .accessibilityHidden(true)
        }
    }

    @ChartContentBuilder
    private func connectedLine(_ edge: DailyChartConnection, color: Color) -> some ChartContent {
        if let start = edge.start.row.coordinate, let end = edge.end.row.coordinate {
            Plot {
                LineMark(x: .value(strings.text(.chartDate), edge.start.date), y: .value(valueTitle, start),
                         series: .value(strings.text(.chartSegment), edge.id))
                LineMark(x: .value(strings.text(.chartDate), edge.end.date), y: .value(valueTitle, end),
                         series: .value(strings.text(.chartSegment), edge.id))
            }
            .lineStyle(StrokeStyle(lineWidth: 2.25, lineCap: .round, dash: edge.provisional ? [5, 4] : []))
            .foregroundStyle(color)
            .accessibilityHidden(true)
        }
    }

    private func readoutValue(_ point: DailyChartPoint) -> String {
        if let observationValue, let amount = point.row.amount { return observationValue(amount) }
        return point.row.hoverValue(strings, style: amountStyle)
    }

    @ChartContentBuilder
    private func accessible(_ mark: some ChartContent, _ point: DailyChartPoint) -> some ChartContent {
        let exact = amountStyle == .compact ? point.row.amount?.exactDescription : nil
        let title = observationTitle?(point) ?? strings.civilDate(point.id)
        mark.accessibilityLabel(strings.text(.joinedDetails, title, point.row.qualityText(strings)))
            .accessibilityValue(exact ?? readoutValue(point))
    }
}

private extension View {
    @ViewBuilder func amountAxisScale(_ axis: AmountAxis?) -> some View {
        if let axis, let first = axis.ticks.first, let last = axis.ticks.last {
            chartYScale(domain: first...last)
        } else {
            chartYScale(domain: .automatic(includesZero: false))
        }
    }
}
