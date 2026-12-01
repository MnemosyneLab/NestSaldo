import SwiftUI

struct WaterfallChartExample: View {
    let strings: AppLocalization
    @State private var partial = false

    var body: some View {
        let steps = sample
        VStack(alignment: .leading, spacing: 12) {
            Picker(strings.text(.completeness), selection: $partial) {
                Text(strings.text(.complete)).tag(false)
                Text(strings.text(.partial)).tag(true)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("waterfall-sample")

            ChartPanel(title: strings.catalog("catalog.waterfall.title"),
                       subtitle: strings.text(.dateRange, "2026-11-01", "2026-11-30"),
                       rows: steps.map(\.row), strings: strings) { selection in
                AssetWaterfallChart(plot: AssetWaterfallPlot(steps: steps, currency: "CNY"),
                                    strings: strings, selection: selection)
                if partial {
                    Text(strings.catalog("catalog.waterfall.gaps"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // Synthetic inputs follow AssetChangeDTO.summary, waterfall[].amount and groups[].amount.
    // Group totals and the closing amount are independent source values.
    private var sample: [AssetWaterfallStep] {
        [
            step(.opening, "beginning", "catalog.waterfall.opening", "1000"),
            step(.change, "income", "catalog.waterfall.income", "600.125"),
            step(.change, "spending", "catalog.waterfall.spending", "-250.0625"),
            step(.groupSubtotal, "group-cash", "catalog.waterfall.cashSubtotal", "350.0625"),
            step(.change, "dividend_interest", "catalog.waterfall.dividendInterest", "80"),
            step(.change, "price_change", "catalog.waterfall.priceChange", partial ? nil : "-130.0075"),
            step(.change, "fee", "catalog.charts.fees", "0"),
            step(.groupSubtotal, "group-market", "catalog.waterfall.marketSubtotal", partial ? nil : "-50.0075"),
            step(.closing, "ending", "catalog.waterfall.closing", partial ? nil : "1300.055"),
        ]
    }

    private func step(_ kind: AssetWaterfallStep.Kind, _ id: String, _ key: String, _ exact: String?) -> AssetWaterfallStep {
        let money = exact.map { Money(amount: $0, currency: "CNY") }
        return AssetWaterfallStep(kind: kind, row: FinancialChartRow(
            id: id, label: strings.catalog(key), amount: money, state: money == nil ? .missing : .verified
        ))
    }
}
