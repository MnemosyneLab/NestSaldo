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
    var amountStyle: MoneyText.Style = .full
    @State private var hover: ChartHover?
    @Environment(\.themePalette) private var palette

    private let byDay: [Date: [DailyChartPoint]]
    private let hitIndex: ChartDateIndex<String>

    init(points: [DailyChartPoint], dates: ClosedRange<Date>, valueTitle: String, accessibilityTitle: String,
         strings: AppLocalization, selection: Binding<String?>, accessibilityID: String = "net-worth-chart",
         percentageAxis: Bool = false, groupedDates: Bool = false, connections: [DailyChartConnection]? = nil,
         observationValue: ((Money) -> String)? = nil, amountStyle: MoneyText.Style = .full) {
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
        self.amountStyle = amountStyle
        byDay = Dictionary(grouping: points, by: \.date)
        hitIndex = ChartDateIndex(points.map { ($0.date, $0.id) })
    }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 380
            let monthDay = Date.FormatStyle(locale: strings.locale, calendar: ChartCivilDay.calendar,
                                          timeZone: ChartCivilDay.timeZone)
                .month(compact ? .twoDigits : .abbreviated).day()
            let distinctYears = ChartCivilDay.calendar.component(.year, from: dates.lowerBound) !=
                ChartCivilDay.calendar.component(.year, from: dates.upperBound)
            let format = distinctYears ? monthDay.year(.twoDigits) : monthDay
            let ticks = ChartCivilDay.axisDates(in: dates, maximumCount: compact ? 3 : 5)
            let amountAxis = percentageAxis ? nil : AmountAxis(values: points.compactMap { $0.row.coordinate })
            let areaBaseline = amountAxis?.ticks.first ?? points.compactMap(\.row.coordinate).min() ?? 0
            let showRoutineDots = points.filter { $0.row.coordinate != nil }.count <= 2
            let areaGradient = LinearGradient(
                colors: [
                    palette.series.opacity(palette.scheme == .dark ? 0.22 : 0.14),
                    palette.series.opacity(0.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            let hoveringDate = hover.flatMap { ChartCivilDay.date($0.detail.id) }
            let highlightedDate = hoveringDate ?? points.first(where: { $0.id == selection })?.date

            Chart {
                if let connections {
                    ForEach(connections) { edge in
                        if !edge.provisional {
                            connectedArea(edge, baseline: areaBaseline, gradient: areaGradient)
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
                                .foregroundStyle(areaGradient)
                                .accessibilityHidden(true)
                        }
                    }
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
                            let mark = PointMark(x: .value(strings.text(.chartDate), point.date), y: .value(valueTitle, value))
                                .symbol(.diamond)
                                .symbolSize(56)
                                .foregroundStyle(palette.chartTone(.warning))
                                .accessibilityLabel(strings.text(.provisional))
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
            .chartXScale(domain: dates)
            .amountAxisScale(amountAxis)
            .chartPlotInteractions(hover: $hover, detail: { proxy, location in
                guard let date = proxy.value(atX: location.x, as: Date.self) else { return nil }
                let civil = LedgerCalendar(timeZone: ChartCivilDay.timeZone)
                let closest = groupedDates ? hitIndex.nearest(to: date)?.date : nil
                let day = closest ?? ChartCivilDay.roundedDay(date)
                guard dates.contains(day) else { return nil }
                let id = civil.label(day)
                let matched = byDay[day] ?? []
                let lines = matched.map { point in
                    let readout = strings.text(.joinedDetails, readoutValue(point), point.row.qualityText(strings))
                    return matched.count == 1 ? readout : strings.text(.labeledValue, point.row.label, readout)
                }
                return ChartHoverDetail(id: id, title: strings.civilDate(id),
                                        lines: lines.isEmpty ? [strings.text(.unavailable)] : lines)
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
                    AxisGridLine().foregroundStyle(palette.chartGridSubtle)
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
            .accessibilityLabel(accessibilityTitle)
            .accessibilityIdentifier(accessibilityID)
        }
        .frame(height: 205)
        .onChange(of: dates) { hover = nil }
        .onChange(of: valueTitle) { hover = nil }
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
        mark.accessibilityLabel(strings.text(.joinedDetails, strings.civilDate(point.id), point.row.qualityText(strings)))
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

struct TrendQualityLegend: View {
    let points: [DailyChartPoint]
    let strings: AppLocalization

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if points.contains(where: { $0.row.state == .provisional && $0.row.coordinate != nil }) {
                Label(strings.catalog("catalog.charts.provisionalLegend"), systemImage: "diamond.fill")
            }
            if points.contains(where: { $0.row.coordinate == nil }) {
                Label(strings.text(.trendGaps), systemImage: "line.3.horizontal.decrease")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
