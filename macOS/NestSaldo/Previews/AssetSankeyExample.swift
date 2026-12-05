import SwiftUI

struct AssetSankeyExample: View {
    let strings: AppLocalization
    @State private var sample = AssetSankeySample.complete

    var body: some View {
        let data = sample.fixture(strings: strings)
        let subtitle = data.rows.first.flatMap { root in
            root.amount.map { amount in
                let value = amount.amount + " " + amount.currency
                return root.state == .knownSubtotal ? strings.text(.labeledValue, strings.text(.knownAmount), value) : value
            }
        }
        VStack(alignment: .leading, spacing: 12) {
            Picker(strings.catalog("catalog.charts.compositionSample"), selection: $sample) {
                ForEach(AssetSankeySample.allCases, id: \.self) { entry in
                    Text(strings.catalog("catalog.sankey." + entry.rawValue)).tag(entry)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("catalog-sankey-sample")
            ChartPanel(title: strings.catalog("catalog.sankey.allocation"),
                       subtitle: subtitle,
                       rows: data.rows, strings: strings) { selection in
                if sample == .mixed {
                    Text(strings.catalog("catalog.sankey.mixedSummary", "−230.75 CNY"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                AssetSankeyChart(data: data, strings: strings, selection: selection)
            }
            .id(sample)
        }
    }
}
