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
    var formatsAxis = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.themePalette) private var palette

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 380
            let monthDay = Date.FormatStyle(locale: strings.locale, calendar: NetWorthTrend.civilCalendar,
                                          timeZone: NetWorthTrend.civilTimeZone)
                .month(compact ? .twoDigits : .abbreviated).day()
            let distinctYears = NetWorthTrend.civilCalendar.component(.year, from: dates.lowerBound) !=
                NetWorthTrend.civilCalendar.component(.year, from: dates.upperBound)
            let format = distinctYears ? monthDay.year(.twoDigits) : monthDay
            let ticks = NetWorthTrend.axisDates(in: dates, maximumCount: compact ? 3 : 5)

            Chart {
                ForEach(points) { point in
                    if let value = point.row.coordinate {
                        if point.row.state == .verified {
                            let mark = LineMark(x: .value(strings.text(.chartDate), point.date), y: .value(valueTitle, value),
                                     series: .value(strings.text(.chartSegment), point.segment))
                                .lineStyle(StrokeStyle(lineWidth: 2.25, lineCap: .round))
                                .foregroundStyle(palette.series)
                                .symbol(.circle)
                                .symbolSize(20)
                            accessible(mark, point)
                        } else {
                            let mark = PointMark(x: .value(strings.text(.chartDate), point.date), y: .value(valueTitle, value))
                                .symbol(.diamond)
                                .symbolSize(60)
                                .foregroundStyle(ProductTone.warning.color(in: colorScheme))
                                .accessibilityLabel(strings.text(.provisional))
                            accessible(mark, point)
                        }
                    }
                }
                if let point = points.first(where: { $0.id == selection }) {
                    RuleMark(x: .value(strings.text(.chartDate), point.date))
                        .foregroundStyle(palette.selectionOutline)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .accessibilityHidden(true)
                }
            }
            .environment(\.timeZone, NetWorthTrend.civilTimeZone)
            .chartXScale(domain: dates)
            .chartYScale(domain: .automatic(includesZero: false))
            .onChartPlotTap { proxy, location in
                guard let date = proxy.value(atX: location.x, as: Date.self) else { return }
                selection = DailyChartPoint.nearestID(to: date, in: points)
            }
            .chartXAxis {
                AxisMarks(values: ticks) { tick in
                    let anchor: UnitPoint = switch tick.index {
                    case 0: .topLeading
                    case ticks.count - 1: .topTrailing
                    default: .top
                    }
                    AxisGridLine().foregroundStyle(palette.chartGrid)
                    AxisValueLabel(format: format, centered: false, anchor: anchor,
                                   collisionResolution: .greedy(minimumSpacing: 8))
                        .foregroundStyle(palette.chartText)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { mark in
                    AxisGridLine().foregroundStyle(palette.chartGrid)
                    if formatsAxis {
                        AxisValueLabel {
                            if let value = mark.as(Double.self) {
                                Text(value.formatted(.number.precision(.fractionLength(0...2)).locale(strings.locale)))
                                    .foregroundStyle(palette.chartText).monospacedDigit()
                            }
                        }
                    } else {
                        AxisValueLabel().foregroundStyle(palette.chartText)
                    }
                }
            }
            .accessibilityLabel(accessibilityTitle)
            .accessibilityIdentifier(accessibilityID)
        }
        .frame(height: 205)
    }

    @ChartContentBuilder
    private func accessible(_ mark: some ChartContent, _ point: DailyChartPoint) -> some ChartContent {
        if formatsAxis {
            mark.accessibilityLabel(strings.text(.joinedDetails, strings.civilDate(point.id), strings.text(point.row.state.label)))
                .accessibilityValue(point.row.amount?.display(strings) ?? strings.text(.notAvailableMark))
        } else {
            mark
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
