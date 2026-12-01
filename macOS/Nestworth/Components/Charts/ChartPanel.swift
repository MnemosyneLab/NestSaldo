import SwiftUI

struct ChartPanel<Plot: View>: View {
    let title: String
    var subtitle: String? = nil
    let rows: [FinancialChartRow]
    let strings: AppLocalization
    @ViewBuilder var plot: (Binding<String?>) -> Plot

    @State private var selectedID: String?
    @State private var showsData = false

    var body: some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    if let subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                plot($selectedID)
                if let row = rows.first(where: { $0.id == selectedID }) {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            selectionLabel(row)
                            Spacer()
                            clear
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            selectionLabel(row)
                            clear
                        }
                    }
                }
                if !rows.isEmpty {
                    DisclosureGroup(strings.catalog("catalog.charts.data"), isExpanded: $showsData) {
                        dataTable
                    }
                    .accessibilityIdentifier("chart-data-toggle")
                }
            }
        }
        .onChange(of: rows.map(\.id)) {
            if let selectedID, !rows.contains(where: { $0.id == selectedID }) {
                self.selectedID = nil
            }
        }
    }

    private func selectionLabel(_ row: FinancialChartRow) -> some View {
        Text(verbatim: "\(row.label) · \(amount(row)) · \(strings.text(row.state.label))")
            .font(.callout)
            .monospacedDigit()
            .textSelection(.enabled)
            .accessibilityIdentifier("chart-selected-value")
    }

    private var clear: some View {
        Button(strings.catalog("catalog.charts.clearSelection")) { selectedID = nil }
            .controlSize(.small)
            .accessibilityIdentifier("chart-clear-selection")
    }

    private var dataTable: some View {
        Table(rows, selection: $selectedID) {
            TableColumn(strings.catalog("catalog.charts.item")) { row in
                Text(row.label)
                    .accessibilityIdentifier("chart-row-" + row.id)
            }.width(min: 80, ideal: 140)
            TableColumn(strings.catalog("catalog.charts.value")) { row in
                Text(amount(row)).monospacedDigit().textSelection(.enabled)
            }.width(min: 75, ideal: 115)
            TableColumn(strings.catalog("catalog.charts.quality")) { row in
                Text(strings.text(row.state.label))
            }.width(min: 85, ideal: 125)
        }
        .frame(height: min(240, CGFloat(rows.count * 26 + 32)))
        .accessibilityIdentifier("chart-data-table")
    }

    private func amount(_ row: FinancialChartRow) -> String {
        if let percentage = row.percentage { return MoneyText.percentage(percentage, strings: strings) }
        if let amount = row.amount { return amount.amount + " " + amount.currency }
        return strings.text(.notAvailableMark)
    }
}
