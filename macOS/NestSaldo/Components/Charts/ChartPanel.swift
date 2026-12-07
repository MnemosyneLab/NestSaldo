import AppKit
import Charts
import SwiftUI

struct ChartDataColumn {
    let title: String
    let values: [String: String]
}

struct ChartHeader<Controls: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                heading.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                controls().fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 8) {
                heading
                controls().fixedSize(horizontal: true, vertical: false)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
        }
    }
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
    var dataColumns: [ChartDataColumn] = []
    var headerControls: AnyView? = nil
    var expandsDataTable = false
    var canCopyData: () -> Bool = { true }
    @ViewBuilder var plot: (Binding<String?>) -> Plot

    @Environment(\.themePalette) private var palette
    @State private var selectedID: String?
    @State private var showsData = false

    private var selection: Binding<String?> { suppliedSelection ?? $selectedID }

    var body: some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 13) {
                if let headerControls {
                    ChartHeader(title: title, subtitle: subtitle) { headerControls }
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 8)
                        if let subtitle {
                            Text(subtitle).font(.caption).foregroundStyle(palette.chartText)
                        }
                    }
                }
                plot(selection)
                if !rows.isEmpty {
                    DisclosureGroup(strings.catalog("catalog.charts.data"), isExpanded: suppliedDisclosure ?? $showsData) {
                        FinancialChartDataTable(rows: rows, strings: strings, suppliedSelection: selection,
                                                itemHeading: itemHeading, amountHeading: amountHeading,
                                                dataColumns: dataColumns, expandsToFit: expandsDataTable,
                                                canCopyData: canCopyData)
                    }
                    .disclosureIdentifier("chart-data-toggle")
                }
            }
        }
        .onChange(of: rows.map(\.id)) {
            if let selectedID = selection.wrappedValue, !rows.contains(where: { $0.id == selectedID }) {
                selection.wrappedValue = nil
            }
        }
    }

}

struct FinancialChartDataTable: View {
    let rows: [FinancialChartRow]
    let strings: AppLocalization
    var suppliedSelection: Binding<String?>? = nil
    var itemHeading: String? = nil
    var amountHeading: String? = nil
    var dataColumns: [ChartDataColumn] = []
    var colorBySign: (FinancialChartRow) -> Bool = { _ in false }
    var expandsToFit = false
    var canCopyData: () -> Bool = { true }
    @State private var wideTable = false
    @State private var selectedID: String?

    private var selection: Binding<String?> { suppliedSelection ?? $selectedID }

    private var tableHeight: CGFloat {
        // The full-height table uses the native row stride plus room for the header and insets.
        expandsToFit ? CGFloat(rows.count * 24 + 36) : min(240, CGFloat(rows.count * 26 + 32))
    }

    var body: some View {
        let hasDataColumns = !dataColumns.isEmpty
        return Table(rows, selection: selection) {
            TableColumn(itemHeading ?? strings.catalog("catalog.charts.item")) { row in
                Text(row.label)
                    .accessibilityIdentifier("chart-row-" + row.id)
            }.width(min: 80, ideal: 100)
            TableColumn(amountHeading ?? strings.catalog("catalog.charts.value")) { row in
                Text(amount(row)).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .help(row.amount?.exactDescription ?? row.percentage ?? amount(row))
                    .financialValueTone(colorBySign(row) ? MoneyText.changeTone(for: row.percentage ?? row.amount?.amount) : nil)
                    .accessibilityIdentifier("chart-value-" + row.id)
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
        .frame(height: tableHeight)
        .scrollDisabled(expandsToFit)
        .scrollIndicators(expandsToFit ? .hidden : .automatic, axes: .vertical)
        .onGeometryChange(for: Bool.self) { hasDataColumns && $0.size.width >= 590 } action: { wideTable = $0 }
        .accessibilityIdentifier("chart-data-table")
        .chartDataCopy(strings, canCopy: canCopyData) {
            let selectedRows = rows.filter { $0.id == selection.wrappedValue }
            let copied = selectedRows.isEmpty ? rows : selectedRows
            let headings = [itemHeading ?? strings.catalog("catalog.charts.item"),
                            amountHeading ?? strings.catalog("catalog.charts.value")]
                + dataColumns.map(\.title) + [strings.catalog("catalog.charts.quality")]
            return [headings] + copied.map { row in
                [row.label, row.amount?.exactDescription ?? row.percentage ?? amount(row)] + dataColumns.map { $0.values[row.id] ?? "" } + [strings.text(row.state.label)]
            }
        }
    }

    private func amount(_ row: FinancialChartRow) -> String {
        if let percentage = row.percentage { return MoneyText.percentage(percentage, strings: strings) }
        if let amount = row.amount { return amount.display(strings) }
        return strings.text(.notAvailableMark)
    }
}

struct ChartHoverDetail: Equatable {
    let id: String
    let title: String
    let lines: [String]
}

struct ChartHover: Equatable {
    let detail: ChartHoverDetail
    let location: CGPoint
}

extension FinancialChartRow {
    func hoverValue(_ strings: AppLocalization) -> String {
        if let percentage { return MoneyText.percentage(percentage, strings: strings) }
        return amount?.display(strings) ?? strings.text(.notAvailableMark)
    }

    func hoverDetail(_ strings: AppLocalization) -> ChartHoverDetail {
        .init(id: id, title: label, lines: [hoverValue(strings), strings.text(state.label)])
    }
}

extension View {
    func chartDataCopy(_ strings: AppLocalization, canCopy: @escaping () -> Bool = { true },
                       rows: @escaping () -> [[String]]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            self
            Button(strings.catalog("catalog.charts.copyData")) {
                guard canCopy() else { return }
                let text = rows().map { $0.joined(separator: "\t") }.joined(separator: "\n")
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            .controlSize(.small)
            .accessibilityIdentifier("chart-copy-data")
        }
    }

    func chartPlotInteractions(
        hover: Binding<ChartHover?>,
        detail: @escaping (ChartProxy, CGPoint) -> ChartHoverDetail?,
        onTap: ((ChartProxy, CGPoint) -> Void)? = nil
    ) -> some View {
        chartOverlay { proxy in
            GeometryReader { geometry in
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { tap in
                        guard let plot = proxy.plotFrame else { return }
                        let bounds = geometry[plot]
                        guard bounds.contains(tap.location) else { return }
                        onTap?(proxy, CGPoint(x: tap.location.x - bounds.minX, y: tap.location.y - bounds.minY))
                    }, isEnabled: onTap != nil)
                    .onContinuousHover { phase in
                        guard case .active(let location) = phase, let plot = proxy.plotFrame else {
                            hover.wrappedValue = nil
                            return
                        }
                        let bounds = geometry[plot]
                        let point = CGPoint(x: location.x - bounds.minX, y: location.y - bounds.minY)
                        let hit = bounds.contains(location) ? detail(proxy, point) : nil
                        hover.wrappedValue = hit.map { ChartHover(detail: $0, location: location) }
                    }
                    .accessibilityHidden(true)
            }
        }
        .chartHoverCard(hover.wrappedValue)
    }

    func chartItemHover(_ detail: ChartHoverDetail, in space: Namespace.ID,
                        hover: Binding<ChartHover?>) -> some View {
        onContinuousHover(coordinateSpace: .named(space)) { phase in
            switch phase {
            case .active(let location): hover.wrappedValue = .init(detail: detail, location: location)
            case .ended:
                if hover.wrappedValue?.detail.id == detail.id { hover.wrappedValue = nil }
            }
        }
    }

    func chartHoverCard(_ hover: ChartHover?) -> some View {
        modifier(ChartHoverCard(hover: hover))
    }
}

private struct ChartHoverCard: ViewModifier {
    let hover: ChartHover?
    @State private var cardSize = CGSize.zero

#if DEBUG
    private var evidencePath: String? {
        let environment = ProcessInfo.processInfo.environment
        guard Bundle.main.bundleIdentifier == "com.mnemosynelab.nestsaldo.qa",
              let path = environment["NESTSALDO_QA_CAPTURE_PATH"], path.hasPrefix("/"), path.hasSuffix(".png"),
              environment["NESTSALDO_DATABASE_PATH"]?.isEmpty == false,
              environment["NESTSALDO_SETTINGS_PATH"]?.isEmpty == false else { return nil }
        return path
    }
#endif

    func body(content: Content) -> some View {
        content.overlay(alignment: .topLeading) {
            GeometryReader { geometry in
                if let hover {
                    let size = geometry.size
                    let point = hover.location
                    let width = min(218, max(0, size.width - 8))
                    let gap: CGFloat = 13
                    let right = point.x + gap
                    let left = point.x - gap - width
                    let x = right + width <= size.width - 4 ? right : max(4, left)
                    let sideFits = right + width <= size.width - 4 || left >= 4
                    let below = point.y + gap
                    let above = point.y - gap - cardSize.height
                    let y = if below + cardSize.height <= size.height - 4 {
                        below
                    } else if above >= 4 {
                        above
                    } else if sideFits {
                        min(max(4, point.y - 14), max(4, size.height - cardSize.height - 4))
                    } else {
                        max(4, above)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: hover.detail.title).font(.callout.weight(.semibold))
                        ForEach(Array(hover.detail.lines.enumerated()), id: \.offset) { _, line in
                            Text(verbatim: line).font(.caption).monospacedDigit()
                        }
                    }
                    .lineLimit(2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(width: width, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }
                    .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { cardSize = $0 }
                    .offset(x: x, y: y)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
#if DEBUG
        .onChange(of: hover?.detail) { _, detail in
            guard let path = evidencePath else { return }
            let lines = detail.map { [$0.id, $0.title] + $0.lines } ?? []
            try? Data(lines.joined(separator: "\n").utf8).write(to: URL(filePath: path + ".hover.txt"), options: .atomic)
        }
        .task(id: hover?.detail.id) {
            if evidencePath != nil, let id = hover?.detail.id {
                let file = id.replacingOccurrences(of: "[^a-zA-Z0-9_-]", with: "-", options: .regularExpression)
                await QAWindowCapture.captureIfRequested(suffix: "hover-" + file)
            }
        }
#endif
    }
}
