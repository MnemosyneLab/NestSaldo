import Charts
import SwiftUI

struct DailyTrendChart: View {
    let points: [DailyChartPoint]
    let dates: ClosedRange<Date>
    let valueTitle: String
    let accessibilityTitle: String
    let strings: AppLocalization
    @Binding var selection: String?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 380
            let format = Date.FormatStyle(locale: strings.locale, calendar: NetWorthTrend.civilCalendar,
                                          timeZone: NetWorthTrend.civilTimeZone)
                .month(compact ? .twoDigits : .abbreviated).day()
            let ticks = NetWorthTrend.axisDates(in: dates, maximumCount: compact ? 3 : 5)

            Chart {
                ForEach(points) { point in
                    if let value = point.row.coordinate {
                        if point.row.state == .verified {
                            LineMark(x: .value(strings.text(.chartDate), point.date), y: .value(valueTitle, value),
                                     series: .value(strings.text(.chartSegment), point.segment))
                                .lineStyle(StrokeStyle(lineWidth: 2.25, lineCap: .round))
                                .foregroundStyle(ProductTone.success.color(in: colorScheme))
                                .symbol(.circle)
                                .symbolSize(20)
                        } else {
                            PointMark(x: .value(strings.text(.chartDate), point.date), y: .value(valueTitle, value))
                                .symbol(.diamond)
                                .symbolSize(60)
                                .foregroundStyle(ProductTone.warning.color(in: colorScheme))
                                .accessibilityLabel(strings.text(.provisional))
                        }
                    }
                }
                if let point = points.first(where: { $0.id == selection }) {
                    RuleMark(x: .value(strings.text(.chartDate), point.date))
                        .foregroundStyle(.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .accessibilityHidden(true)
                }
            }
            .environment(\.timeZone, NetWorthTrend.civilTimeZone)
            .chartXScale(domain: dates)
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXSelection(value: selectedDate)
            .chartXAxis {
                AxisMarks(values: ticks) { tick in
                    let anchor: UnitPoint = switch tick.index {
                    case 0: .topLeading
                    case ticks.count - 1: .topTrailing
                    default: .top
                    }
                    AxisGridLine()
                    AxisValueLabel(format: format, centered: false, anchor: anchor,
                                   collisionResolution: .greedy(minimumSpacing: 8))
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) {
                    AxisGridLine()
                    AxisValueLabel()
                }
            }
            .accessibilityLabel(accessibilityTitle)
            .accessibilityIdentifier("net-worth-chart")
        }
        .frame(height: 205)
    }

    private var selectedDate: Binding<Date?> {
        Binding {
            points.first(where: { $0.id == selection })?.date
        } set: { date in
            selection = date.flatMap { DailyChartPoint.nearestID(to: $0, in: points) }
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
