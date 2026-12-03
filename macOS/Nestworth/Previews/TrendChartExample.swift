import SwiftUI

struct TrendChartExample: View {
    let strings: AppLocalization
    @State private var recentOnly = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                GlassSegmentedPicker(title: strings.catalog("catalog.charts.range"), selection: $recentOnly,
                                     options: [false, true], accessibilityID: "trend-range") {
                    strings.catalog($0 ? "catalog.charts.recentRange" : "catalog.charts.fullRange")
                }
                let points = Array(Self.points.suffix(recentOnly ? 5 : Self.points.count))
                if let first = points.first, let last = points.last {
                    ChartPanel(title: strings.text(.trend), subtitle: strings.text(.dateRange, first.id, last.id),
                               rows: points.map(\.row), strings: strings) { selected in
                        DailyTrendChart(points: points, dates: first.date...last.date,
                                        valueTitle: strings.text(.netWorth),
                                        accessibilityTitle: strings.text(.trendCurrency, "CNY"),
                                        strings: strings, selection: selected)
                        TrendQualityLegend(points: points, strings: strings)
                    }
                }
            }
            .padding(20)
        }
    }

    private static let points = DailyChartPoint.make([
        .init(day: "2026-11-27", amount: Money(amount: "100.257", currency: "CNY"), state: .verified),
        .init(day: "2026-11-28", amount: Money(amount: "103", currency: "CNY"), state: .verified),
        .init(day: "2026-11-29", amount: Money(amount: "104.229", currency: "CNY"), state: .provisional),
        .init(day: "2026-11-30", amount: nil, state: .missing),
        .init(day: "2026-12-01", amount: Money(amount: "107.003", currency: "CNY"), state: .verified),
        .init(day: "2026-12-02", amount: Money(amount: "110.325", currency: "CNY"), state: .verified),
        .init(day: "2026-12-03", amount: Money(amount: "109.55", currency: "CNY"), state: .verified),
    ])
}
