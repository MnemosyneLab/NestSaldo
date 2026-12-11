import AppKit
import Charts
import SwiftUI

struct ChartDataColumn {
    let title: String
    let value: (String) -> String?
    let financial: Bool
    let sortValue: ((String) -> LedgerDataSortValue?)?

    init(title: String, values: [String: String], financial: Bool = false,
         sortValues: [String: LedgerDataSortValue]? = nil) {
        self.init(title: title, financial: financial,
                  sortValue: sortValues.map { map in { map[$0] } }) { values[$0] }
    }

    init(title: String, financial: Bool,
         sortValue: ((String) -> LedgerDataSortValue?)? = nil,
         value: @escaping (String) -> String?) {
        self.title = title
        self.financial = financial
        self.sortValue = sortValue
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
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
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
                        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                        if let subtitle {
                            Text(subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                plot(selection)
                if !rows.isEmpty {
                    let rowArray = Array(rows)
                    Divider().opacity(0.6)
                    ChartDataDisclosure(isExpanded: suppliedDisclosure ?? $showsData, accessibilityID: "chart-data-toggle") {
                        Text(strings.catalog("catalog.charts.data"))
                    } accessory: {
                        ChartCopyButton(title: strings.catalog("catalog.charts.copyData")) {
                            guard canCopyData() else { return false }
                            let tsv = FinancialChartDataTable.tsv(rows: rowArray, strings: strings,
                                                                  selectedID: selection.wrappedValue,
                                                                  rowLabel: rowLabel, itemHeading: itemHeading,
                                                                  amountHeading: amountHeading, dataColumns: dataColumns)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(tsv, forType: .string)
                            return true
                        }
                        .disabled(!canCopyData())
                    } content: {
                        FinancialChartDataTable(rows: rowArray, strings: strings, suppliedSelection: selection,
                                                rowLabel: rowLabel, itemHeading: itemHeading, amountHeading: amountHeading,
                                                dataColumns: dataColumns, canCopyData: canCopyData, showsCopyButton: false)
                    }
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
    var showsCopyButton = true
    @State private var selectedID: String?

    private var selection: Binding<String?> { suppliedSelection ?? $selectedID }

    static func tsv(rows: [FinancialChartRow], strings: AppLocalization, selectedID: String? = nil,
                    rowLabel: @escaping (FinancialChartRow) -> String = { $0.label },
                    itemHeading: String? = nil, amountHeading: String? = nil,
                    dataColumns: [ChartDataColumn] = []) -> String {
        let descriptors = columnDescriptors(rows: rows, strings: strings, rowLabel: rowLabel,
                                            itemHeading: itemHeading, amountHeading: amountHeading,
                                            dataColumns: dataColumns, colorBySign: { _ in false },
                                            amountStyle: { _ in .full })
        let copied = ChartDataExport.selectedOrAll(rows, selectedID: selectedID)
        let matrix = [descriptors.map(\.title)] + copied.map { row in descriptors.map { $0.export(row) } }
        return ChartDataExport.tabSeparated(matrix)
    }

    private static func columnDescriptors(
        rows: [FinancialChartRow],
        strings: AppLocalization,
        rowLabel: @escaping (FinancialChartRow) -> String,
        itemHeading: String?,
        amountHeading: String?,
        dataColumns: [ChartDataColumn],
        colorBySign: @escaping (FinancialChartRow) -> Bool,
        amountStyle: @escaping (FinancialChartRow) -> MoneyText.Style
    ) -> [ChartColumnDescriptor<FinancialChartRow>] {
        let item = itemHeading ?? strings.catalog("catalog.charts.item")
        let value = amountHeading ?? strings.catalog("catalog.charts.value")
        let quality = strings.catalog("catalog.charts.quality")
        let label = ChartColumnDescriptor<FinancialChartRow>(
            .init(item, text: rowLabel, sortValue: { row in
                Self.isISOChronologicalKey(row.id) ? .key(row.id) : .text(rowLabel(row))
            })
        )
        let measure = ChartColumnDescriptor<FinancialChartRow>(
            .init(value, numeric: true, financial: true, identifierPrefix: "chart-value-", cell: { row in
                .init(row.hoverValue(strings, style: amountStyle(row)), help: row.exactDisplayValue,
                      tone: colorBySign(row) ? MoneyText.changeTone(for: row.percentage ?? row.amount?.amount) : nil,
                      rawSortValue: .decimal(row.percentage ?? row.amount?.amount))
            }), export: { $0.exactDisplayValue ?? $0.hoverValue(strings) })
        let showsQuality = rows.contains { $0.state != .verified }
        return [label, measure] + dataColumns.map { column in
            .init(.init(column.title, numeric: true, financial: column.financial, wideOnly: true, cell: { row in
                let display = column.value(row.id) ?? strings.text(.notAvailableMark)
                if let sortValue = column.sortValue {
                    return .init(display, rawSortValue: sortValue(row.id))
                }
                return .init(display)
            }), export: { column.value($0.id) ?? "" })
        } + (showsQuality ? [.init(.init(quality, text: { $0.qualityText(strings) }))] : [])
    }

    private static func isISOChronologicalKey(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        let isDigit: (UInt8) -> Bool = { $0 >= 48 && $0 <= 57 }
        let dash: UInt8 = 45
        if bytes.count == 7 {
            return bytes[0...3].allSatisfy(isDigit) && bytes[4] == dash && bytes[5...6].allSatisfy(isDigit)
        }
        if bytes.count == 10 {
            return bytes[0...3].allSatisfy(isDigit) && bytes[4] == dash
                && bytes[5...6].allSatisfy(isDigit) && bytes[7] == dash && bytes[8...9].allSatisfy(isDigit)
        }
        return false
    }

    var body: some View {
        let columns = Self.columnDescriptors(rows: rows, strings: strings, rowLabel: rowLabel,
                                             itemHeading: itemHeading, amountHeading: amountHeading,
                                             dataColumns: dataColumns, colorBySign: colorBySign,
                                             amountStyle: amountStyle)
        let table = LedgerDataTable(
            rows: rows,
            columns: columns.map(\.tableColumn),
            selection: selection,
            accessibilityID: "chart-data-table",
            rowIdentifier: { "chart-row-" + $0.id },
            compactColumns: .init(title: columns[0].tableColumn, value: columns[1].tableColumn,
                                  detailsTitle: strings.catalog("catalog.viewDetails"))
        )
        if showsCopyButton {
            table.chartDataCopy(strings, canCopy: canCopyData) {
                let copied = ChartDataExport.selectedOrAll(rows, selectedID: selection.wrappedValue)
                return [columns.map(\.title)] + copied.map { row in columns.map { $0.export(row) } }
            }
        } else {
            table
        }
    }
}

/// Disclosure section for chart data tables with an inline trailing accessory (such as Copy Data).
struct ChartDataDisclosure<Label: View, Accessory: View, Content: View>: View {
    @Binding var isExpanded: Bool
    var accessibilityID = ""
    @ViewBuilder var label: () -> Label
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                FullWidthDisclosureHeader(isExpanded: $isExpanded, accessibilityID: accessibilityID) {
                    label()
                }
                if isExpanded {
                    accessory()
                        .fixedSize()
                        .transition(.opacity)
                }
            }
            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    content()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .disclosureGroupStyle(FullWidthDisclosureStyle())
                .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isExpanded)
    }
}

/// Sleek utility copy button with brief checkmark confirmation feedback.
struct ChartCopyButton: View {
    let title: String
    var accessibilityID = "chart-copy-data"
    var action: () -> Bool

    init(title: String, accessibilityID: String = "chart-copy-data", action: @escaping () -> Bool) {
        self.title = title
        self.accessibilityID = accessibilityID
        self.action = action
    }

    init(strings: AppLocalization, accessibilityID: String = "chart-copy-data",
         canCopy: @escaping () -> Bool = { true }, rows: @escaping () -> [[String]]) {
        self.init(title: strings.catalog("catalog.charts.copyData"), accessibilityID: accessibilityID) {
            guard canCopy() else { return false }
            let text = ChartDataExport.tabSeparated(rows())
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            return true
        }
    }

    init(strings: AppLocalization, accessibilityID: String = "chart-copy-data",
         canCopy: @escaping () -> Bool = { true }, tsv: @escaping () -> String) {
        self.init(title: strings.catalog("catalog.charts.copyData"), accessibilityID: accessibilityID) {
            guard canCopy() else { return false }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(tsv(), forType: .string)
            return true
        }
    }

    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?
    @State private var hovering = false
    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Button {
            guard action() else { return }
            copied = true
            resetTask?.cancel()
            resetTask = Task {
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                copied = false
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: copied ? "checkmark" : "document.on.document")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(copied ? palette.textTone(.success) : .secondary)
                    .contentTransition(.symbolEffect(.replace))
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(copied ? palette.textTone(.success) : .primary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(hovering ? palette.rowHover : palette.insetSurface, in: shape)
            .overlay {
                shape.strokeBorder(
                    copied ? palette.pillBorder(.success)
                        : Color.primary.opacity(palette.increasedContrast ? 0.45 : (scheme == .dark ? 0.13 : 0.09)),
                    lineWidth: palette.increasedContrast ? 1 : 0.5
                )
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: copied)
        .accessibilityLabel(title)
        .accessibilityIdentifier(accessibilityID)
        .onDisappear { resetTask?.cancel() }
    }
}

struct ChartHoverDetail: Equatable {
    struct Value: Equatable {
        let text: String
        let tone: ProductTone?

        init(_ text: String, tone: ProductTone? = nil) {
            self.text = text
            self.tone = tone
        }
    }

    struct Row: Equatable {
        let label: String
        let value: Value

        init(_ label: String, _ value: String, tone: ProductTone? = nil) {
            self.label = label
            self.value = Value(value, tone: tone)
        }
    }

    struct Status: Equatable {
        let text: String
        let tone: ProductTone

        init(_ text: String, tone: ProductTone = .warning) {
            self.text = text
            self.tone = tone
        }
    }

    let id: String
    let title: String
    let primary: Value?
    let rows: [Row]
    let status: Status?

    init(id: String, title: String, primary: Value? = nil, rows: [Row] = [], status: Status? = nil) {
        self.id = id
        self.title = title
        self.primary = primary
        self.rows = rows
        self.status = status
    }

    init(id: String, title: String, lines: [String]) {
        self.init(id: id, title: title, primary: lines.first.map { Value($0) },
                  rows: lines.dropFirst().map { Row("", $0) })
    }

#if DEBUG
    var evidence: [String] {
        var lines = [id, title]
        if let primary { lines.append(primary.text) }
        lines += rows.map { $0.label.isEmpty ? $0.value.text : $0.label + ": " + $0.value.text }
        if let status { lines.append(status.text) }
        return lines
    }
#endif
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
        let primary = ChartHoverDetail.Value(hoverValue(strings))
        let status: ChartHoverDetail.Status? = state == .verified ? nil
            : .init(qualityText(strings), tone: state == .missing ? .neutral : .warning)
        return .init(id: id, title: label, primary: primary, status: status)
    }
}

extension View {
    func chartDataCopy(_ strings: AppLocalization, canCopy: @escaping () -> Bool = { true },
                       rows: @escaping () -> [[String]]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Spacer(minLength: 0)
                ChartCopyButton(title: strings.catalog("catalog.charts.copyData")) {
                    guard canCopy() else { return false }
                    let text = ChartDataExport.tabSeparated(rows())
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    return true
                }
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
            .chartHoverEvidence(hover?.detail)
    }

    func chartHoverEvidence(_ detail: ChartHoverDetail?) -> some View {
#if DEBUG
        modifier(ChartHoverEvidence(detail: detail))
#else
        self
#endif
    }
}

private struct ChartHoverCard: ViewModifier {
    let hover: ChartHover?
    @State private var cardSize = CGSize.zero
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.themePalette) private var palette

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
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: hover.detail.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        if let primary = hover.detail.primary {
                            Text(verbatim: primary.text)
                                .font(.financialAmount(size: 14))
                                .financialValueTone(primary.tone)
                        }
                        ForEach(Array(hover.detail.rows.enumerated()), id: \.offset) { _, row in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                if !row.label.isEmpty {
                                    Text(verbatim: row.label).foregroundStyle(.secondary)
                                    Spacer(minLength: 2)
                                }
                                Text(verbatim: row.value.text).monospacedDigit()
                                    .financialValueTone(row.value.tone)
                            }
                            .font(.caption)
                        }
                        if let status = hover.detail.status {
                            StatusBadge(label: status.text,
                                        symbol: status.tone == .warning ? "exclamationmark.circle" : "info.circle",
                                        tone: status.tone)
                                .font(.caption)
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
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hover != nil)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

#if DEBUG
private struct ChartHoverEvidence: ViewModifier {
    let detail: ChartHoverDetail?

    private var capturePath: String? {
        let environment = ProcessInfo.processInfo.environment
        guard Bundle.main.bundleIdentifier == "com.mnemosynelab.nestsaldo.qa",
              let path = environment["NESTSALDO_QA_CAPTURE_PATH"], path.hasPrefix("/"), path.hasSuffix(".png"),
              environment["NESTSALDO_DATABASE_PATH"]?.isEmpty == false,
              environment["NESTSALDO_SETTINGS_PATH"]?.isEmpty == false else { return nil }
        return path
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: detail) { _, detail in
                guard let path = capturePath else { return }
                let lines = detail?.evidence ?? []
                try? Data(lines.joined(separator: "\n").utf8).write(to: URL(filePath: path + ".hover.txt"), options: .atomic)
            }
            .task(id: detail?.id) {
                if capturePath != nil, let id = detail?.id {
                    let file = id.replacingOccurrences(of: "[^a-zA-Z0-9_-]", with: "-", options: .regularExpression)
                    await QAWindowCapture.captureIfRequested(suffix: "hover-" + file)
                }
            }
    }
}
#endif
