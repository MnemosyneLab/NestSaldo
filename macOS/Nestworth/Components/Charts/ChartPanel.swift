import Charts
import SwiftUI

struct ChartDataColumn {
    let title: String
    let values: [String: String]
}

struct ChartPanel<Plot: View>: View {
    let title: String
    var subtitle: String? = nil
    let rows: [FinancialChartRow]
    let strings: AppLocalization
    var suppliedSelection: Binding<String?>? = nil
    var suppliedDisclosure: Binding<Bool>? = nil
    var itemHeading: String? = nil
    var amountHeading: String? = nil
    var formatsMoney = false
    var dataColumns: [ChartDataColumn] = []
    @ViewBuilder var plot: (Binding<String?>) -> Plot

    @Environment(\.themePalette) private var palette
    @State private var selectedID: String?
    @State private var showsData = false
    @State private var wideTable = false

    private var selection: Binding<String?> { suppliedSelection ?? $selectedID }

    var body: some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    if let subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(palette.chartText)
                    }
                }
                plot(selection)
                if let row = rows.first(where: { $0.id == selection.wrappedValue }) {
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
                    DisclosureGroup(strings.catalog("catalog.charts.data"), isExpanded: suppliedDisclosure ?? $showsData) {
                        dataTable
                    }
                    .accessibilityIdentifier("chart-data-toggle")
                }
            }
        }
        .onChange(of: rows.map(\.id)) {
            if let selectedID = selection.wrappedValue, !rows.contains(where: { $0.id == selectedID }) {
                selection.wrappedValue = nil
            }
        }
    }

    private func selectionLabel(_ row: FinancialChartRow) -> some View {
        let label = "\(row.label) · \(amount(row)) · \(strings.text(row.state.label))"
        return Text(verbatim: label)
            .font(.callout)
            .monospacedDigit()
            .textSelection(.enabled)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityIdentifier("chart-selected-value")
    }

    private var clear: some View {
        Button(strings.catalog("catalog.charts.clearSelection")) { selection.wrappedValue = nil }
            .controlSize(.small)
            .accessibilityIdentifier("chart-clear-selection")
    }

    private var dataTable: some View {
        let hasDataColumns = !dataColumns.isEmpty
        return Table(rows, selection: selection) {
            TableColumn(itemHeading ?? strings.catalog("catalog.charts.item")) { row in
                Text(row.label)
                    .accessibilityIdentifier("chart-row-" + row.id)
            }.width(min: 80, ideal: 100)
            TableColumn(amountHeading ?? strings.catalog("catalog.charts.value")) { row in
                Text(amount(row)).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: formatsMoney ? .trailing : .leading)
            }.width(min: 78, ideal: 108)
            TableColumnForEach(wideTable ? Array(dataColumns.enumerated()) : [], id: \.offset) { _, column in
                TableColumn(column.title) { row in
                    Text(column.values[row.id] ?? strings.text(.notAvailableMark))
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }.width(min: 100, ideal: 115)
            }
            TableColumn(strings.catalog("catalog.charts.quality")) { row in
                Text(strings.text(row.state.label))
            }.width(min: 75, ideal: 90)
        }
        .frame(height: min(240, CGFloat(rows.count * 26 + 32)))
        .onGeometryChange(for: Bool.self) { hasDataColumns && $0.size.width >= 590 } action: { wideTable = $0 }
        .accessibilityIdentifier("chart-data-table")
    }

    private func amount(_ row: FinancialChartRow) -> String {
        if let percentage = row.percentage { return MoneyText.percentage(percentage, strings: strings) }
        if let amount = row.amount { return formatsMoney ? amount.display(strings) : amount.amount + " " + amount.currency }
        return strings.text(.notAvailableMark)
    }
}

extension View {
    func onChartPlotTap(_ action: @escaping (ChartProxy, CGPoint) -> Void) -> some View {
        chartOverlay { proxy in
            GeometryReader { geometry in
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { tap in
                        guard let plot = proxy.plotFrame else { return }
                        let bounds = geometry[plot]
                        guard bounds.contains(tap.location) else { return }
                        action(proxy, CGPoint(x: tap.location.x - bounds.minX, y: tap.location.y - bounds.minY))
                    })
                    .accessibilityHidden(true)
            }
        }
    }
}
