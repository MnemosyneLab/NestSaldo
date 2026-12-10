import AppKit
import Charts
import SwiftUI

struct ChartDataColumn {
    let title: String
    let value: (String) -> String?
    let financial: Bool

    init(title: String, values: [String: String], financial: Bool = false) {
        self.init(title: title, financial: financial) { values[$0] }
    }

    init(title: String, financial: Bool, value: @escaping (String) -> String?) {
        self.title = title
        self.financial = financial
        self.value = value
    }
}

struct ChartColumnDescriptor<Row> {
    let tableColumn: LedgerDataColumn<Row>
    let export: (Row) -> String

    var title: String { tableColumn.title }

    init(_ tableColumn: LedgerDataColumn<Row>, export: ((Row) -> String)? = nil) {
        self.tableColumn = tableColumn
        self.export = export ?? { tableColumn.cell($0).value }
    }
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

struct ChartPanel<Rows: RandomAccessCollection, Plot: View>: View where Rows.Element == FinancialChartRow {
    let title: String
    var subtitle: String? = nil
    let rows: Rows
    let strings: AppLocalization
    var suppliedSelection: Binding<String?>? = nil
    var suppliedDisclosure: Binding<Bool>? = nil
    var rowLabel: (FinancialChartRow) -> String = { $0.label }
    var itemHeading: String? = nil
    var amountHeading: String? = nil
    var dataColumns: [ChartDataColumn] = []
    var headerControls: AnyView? = nil
    var canCopyData: () -> Bool = { true }
    @ViewBuilder var plot: (Binding<String?>) -> Plot

    @Environment(\.themePalette) private var palette
    @State private var selectedID: String?
    @State private var showsData = false

    private var selection: Binding<String?> { suppliedSelection ?? $selectedID }

    var body: some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 12) {
                if let headerControls {
                    ChartHeader(title: title, subtitle: subtitle) { headerControls }
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        if let subtitle {
                            Text(subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                plot(selection)
                if !rows.isEmpty {
                    Divider().opacity(0.6)
                    DisclosureGroup(strings.catalog("catalog.charts.data"), isExpanded: suppliedDisclosure ?? $showsData) {
                        if (suppliedDisclosure ?? $showsData).wrappedValue {
                            FinancialChartDataTable(rows: Array(rows), strings: strings, suppliedSelection: selection,
                                                    rowLabel: rowLabel, itemHeading: itemHeading, amountHeading: amountHeading,
                                                    dataColumns: dataColumns, canCopyData: canCopyData)
                        }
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
    var rowLabel: (FinancialChartRow) -> String = { $0.label }
    var itemHeading: String? = nil
    var amountHeading: String? = nil
    var dataColumns: [ChartDataColumn] = []
    var colorBySign: (FinancialChartRow) -> Bool = { _ in false }
    var amountStyle: (FinancialChartRow) -> MoneyText.Style = { _ in .full }
    var canCopyData: () -> Bool = { true }
    @State private var selectedID: String?

    private var selection: Binding<String?> { suppliedSelection ?? $selectedID }

    var body: some View {
        let item = itemHeading ?? strings.catalog("catalog.charts.item")
        let value = amountHeading ?? strings.catalog("catalog.charts.value")
        let quality = strings.catalog("catalog.charts.quality")
        let label = ChartColumnDescriptor<FinancialChartRow>(.init(item, text: rowLabel))
        let measure = ChartColumnDescriptor<FinancialChartRow>(
            .init(value, numeric: true, financial: true, identifierPrefix: "chart-value-", cell: { row in
                .init(row.hoverValue(strings, style: amountStyle(row)), help: row.exactDisplayValue,
                      tone: colorBySign(row) ? MoneyText.changeTone(for: row.percentage ?? row.amount?.amount) : nil)
            }), export: { $0.exactDisplayValue ?? $0.hoverValue(strings) })
        let showsQuality = rows.contains { $0.state != .verified }
        let columns = [label, measure] + dataColumns.map { column in
            .init(.init(column.title, numeric: true, financial: column.financial, wideOnly: true, text: {
                column.value($0.id) ?? strings.text(.notAvailableMark)
            }), export: { column.value($0.id) ?? "" })
        } + (showsQuality ? [.init(.init(quality, text: { $0.qualityText(strings) }))] : [])

        LedgerDataTable(rows: rows, columns: columns.map(\.tableColumn), selection: selection,
                        accessibilityID: "chart-data-table", rowIdentifier: { "chart-row-" + $0.id },
                        compactColumns: .init(title: label.tableColumn, value: measure.tableColumn,
                                              detailsTitle: strings.catalog("catalog.viewDetails")))
            .chartDataCopy(strings, canCopy: canCopyData) {
                let copied = ChartDataExport.selectedOrAll(rows, selectedID: selection.wrappedValue)
                return [columns.map(\.title)] + copied.map { row in columns.map { $0.export(row) } }
            }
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
    func hoverValue(_ strings: AppLocalization, style: MoneyText.Style = .full) -> String {
        if let percentage { return MoneyText.percentage(percentage, strings: strings) }
        return amount?.display(strings, style: style) ?? strings.text(.notAvailableMark)
    }

    func hoverDetail(_ strings: AppLocalization) -> ChartHoverDetail {
        let lines = state == .verified ? [hoverValue(strings)] : [hoverValue(strings), qualityText(strings)]
        return .init(id: id, title: label, lines: lines)
    }
}

extension View {
    func chartDataCopy(_ strings: AppLocalization, canCopy: @escaping () -> Bool = { true },
                       rows: @escaping () -> [[String]]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Spacer(minLength: 0)
                Button {
                    guard canCopy() else { return }
                    let text = ChartDataExport.tabSeparated(rows())
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                } label: {
                    Label(strings.catalog("catalog.charts.copyData"), systemImage: "document.on.document")
                }
                .controlSize(.small)
                .accessibilityIdentifier("chart-copy-data")
            }
            self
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
        .onDisappear { hover.wrappedValue = nil }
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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.themePalette) private var palette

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
                    let maxCardWidth = min(252, max(0, size.width - 8))
                    let estimated = cardSize == .zero ? CGSize(width: min(176, maxCardWidth), height: 54) : cardSize
                    let width = min(estimated.width, maxCardWidth)
                    let gap: CGFloat = 13
                    let right = point.x + gap
                    let left = point.x - gap - width
                    let x = right + width <= size.width - 4 ? right : max(4, left)
                    let sideFits = right + width <= size.width - 4 || left >= 4
                    let below = point.y + gap
                    let above = point.y - gap - estimated.height
                    let y = if below + estimated.height <= size.height - 4 {
                        below
                    } else if above >= 4 {
                        above
                    } else if sideFits {
                        min(max(4, point.y - 14), max(4, size.height - estimated.height - 4))
                    } else {
                        max(4, above)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: hover.detail.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(Array(hover.detail.lines.enumerated()), id: \.offset) { index, line in
                            Text(verbatim: line)
                                .font(index == 0 ? .financialAmount(size: 14, weight: .semibold) : .caption)
                                .foregroundStyle(index == 0 ? .primary : .secondary)
                                .monospacedDigit()
                        }
                    }
                    .lineLimit(2)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .frame(minWidth: min(136, maxCardWidth), maxWidth: maxCardWidth, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: true)
                    .background(reduceTransparency ? AnyShapeStyle(Color(nsColor: .controlBackgroundColor)) : AnyShapeStyle(.regularMaterial),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(palette.panelBorder, lineWidth: palette.increasedContrast ? 1 : 0.75)
                    }
                    .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { cardSize = $0 }
                    .offset(x: x, y: y)
                    .transition(.opacity)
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
