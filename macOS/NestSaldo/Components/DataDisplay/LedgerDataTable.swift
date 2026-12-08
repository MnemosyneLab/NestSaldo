import AppKit
import SwiftUI

struct LedgerDataCell {
    let value: String
    var help: String?
    var tone: ProductTone?

    init(_ value: String, help: String? = nil, tone: ProductTone? = nil) {
        self.value = value
        self.help = help
        self.tone = tone
    }
}

struct LedgerDataColumn<Row> {
    let title: String
    let numeric: Bool
    let wideOnly: Bool
    let identifierPrefix: String?
    let cell: (Row) -> LedgerDataCell

    init(_ title: String, numeric: Bool = false, wideOnly: Bool = false, identifierPrefix: String? = nil,
         cell: @escaping (Row) -> LedgerDataCell) {
        self.title = title
        self.numeric = numeric
        self.wideOnly = wideOnly
        self.identifierPrefix = identifierPrefix
        self.cell = cell
    }

    init(_ title: String, numeric: Bool = false, wideOnly: Bool = false, text: @escaping (Row) -> String) {
        self.init(title, numeric: numeric, wideOnly: wideOnly, cell: { LedgerDataCell(text($0)) })
    }
}

/// Native tabular presentation shared by financial reports and chart readouts.
struct LedgerDataTable<Row: Identifiable>: View {
    let rows: [Row]
    let columns: [LedgerDataColumn<Row>]
    var selection: Binding<Row.ID?>? = nil
    let accessibilityID: String
    var rowIdentifier: ((Row) -> String)? = nil
    var openRow: ((Row) -> Void)? = nil
    var columnDetailsTitle: String? = nil

    @State private var selectedID: Row.ID?
    @State private var wide = false
    @State private var detailID: Row.ID?
    @State private var measurement: TableMeasurement?
    // Keep the scroller observation alive even if AppKit recycles the first cell.
    @State private var scrollConfiguration = PageTableScrollConfiguration()

    private var tableHeight: CGFloat {
        let estimated = CGFloat(rows.count * 24 + 43)
        guard let measurement, measurement.rowCount == rows.count else { return estimated }
        return max(estimated, measurement.height)
    }

    var body: some View {
        let usesRowDetails = !wide && columnDetailsTitle != nil && columns.contains(where: \.wideOnly)
        let visibleColumns = columns.indices.filter { !usesRowDetails || !columns[$0].wideOnly }
        let indices = usesRowDetails ? visibleColumns + [columns.endIndex] : visibleColumns
        let minimumWidth = columns.reduce(CGFloat.zero) { $0 + ($1.wideOnly ? 100 : 74) }
        let wideThreshold: CGFloat = max(590, minimumWidth + 48)
        Table(rows, selection: selection ?? $selectedID) {
            TableColumnForEach(indices, id: \.self) { index in
                let column = index < columns.endIndex ? columns[index] : nil
                TableColumn(column?.title ?? "") { row in
                    if let column {
                        cell(row, column: column, leading: index == 0)
                    } else if let label = columnDetailsTitle {
                        columnDetails(row, title: label)
                    }
                }
                .width(min: column.map { $0.wideOnly ? 100 : 74 } ?? 36,
                       ideal: column.map { $0.numeric ? 108 : 100 } ?? 36,
                       max: column == nil ? 44 : nil)
            }
        }
        .contextMenu(forSelectionType: Row.ID.self) { ids in
            if usesRowDetails, let label = columnDetailsTitle, let id = ids.first {
                Button(label) { detailID = id }
            }
        }
        .tableStyle(.inset)
        .alternatingRowBackgrounds(.enabled)
        .frame(height: tableHeight)
        .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        .scrollIndicators(.hidden, axes: .vertical)
        .onGeometryChange(for: Bool.self) { [wideThreshold] geometry in
            geometry.size.width >= wideThreshold
        } action: { wide = $0 }
        .onChange(of: usesRowDetails) { if !usesRowDetails { detailID = nil } }
        .accessibilityIdentifier(accessibilityID)
    }

    private func columnDetails(_ row: Row, title: String) -> some View {
        let values = columns.map { (title: $0.title, cell: $0.cell(row)) }
        return Button {
            detailID = row.id
        } label: {
            Label(title, systemImage: "info.circle").labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .help(title)
        .accessibilityLabel(title + " · " + (values.first?.cell.value ?? ""))
        .accessibilityIdentifier(accessibilityID + "-details-" + String(describing: row.id))
        .popover(isPresented: Binding(get: { detailID == row.id }, set: { shown in
            if !shown && detailID == row.id { detailID = nil }
        })) {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                    LabeledContent(value.title) {
                        Text(value.cell.value)
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                            .financialValueTone(value.cell.tone)
                            .help(value.cell.help ?? value.cell.value)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(14)
            .frame(width: 300)
        }
    }

    @ViewBuilder
    private func cell(_ row: Row, column: LedgerDataColumn<Row>, leading: Bool) -> some View {
        let value = column.cell(row)
        let identifier = leading ? rowIdentifier?(row) : column.identifierPrefix.map { $0 + String(describing: row.id) }
        let text = Text(value.value)
            .lineLimit(1)
            .font(column.numeric ? .body.monospacedDigit() : .body)
            .frame(maxWidth: .infinity, alignment: column.numeric ? .trailing : .leading)
            .financialValueTone(value.tone)
            .help(value.help ?? value.value)
            .background {
                // The cell is hosted inside this table's AppKit scroll view.
                if leading, row.id == rows.first?.id {
                    PageScrollingTable(rowCount: rows.count, configuration: scrollConfiguration) { measured in
                        if measurement != measured { measurement = measured }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        if leading, let openRow {
            Button { openRow(row) } label: {
                HStack(spacing: 5) {
                    text
                    Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(columns.map { $0.cell(row).value }.joined(separator: " · "))
            .accessibilityIdentifier(identifier ?? "")
        } else if let identifier {
            text.accessibilityIdentifier(identifier)
        } else {
            text
        }
    }
}

private struct TableMeasurement: Equatable {
    let rowCount: Int
    let height: CGFloat
}

// Native tables manage their own scroll indicators. Configure the inner view
// directly and provide enough height for the rows and any horizontal scroller.
private struct PageScrollingTable: NSViewRepresentable {
    let rowCount: Int
    let configuration: PageTableScrollConfiguration
    let measure: (TableMeasurement) -> Void

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {
        view.rowCount = rowCount
        view.configuration = configuration
        view.measure = measure
        view.scheduleConfiguration()
    }

    final class Marker: NSView {
        var rowCount = 0
        var configuration: PageTableScrollConfiguration?
        var measure: ((TableMeasurement) -> Void)?
        private var configurationScheduled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleConfiguration()
        }

        override func layout() {
            super.layout()
            scheduleConfiguration()
        }

        func scheduleConfiguration() {
            guard !configurationScheduled else { return }
            configurationScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.configurationScheduled = false
                self.configureTable()
            }
        }

        private func configureTable() {
            var ancestor = superview
            while let view = ancestor, !(view is NSTableView) { ancestor = view.superview }
            guard let table = ancestor as? NSTableView, let scroll = table.enclosingScrollView else { return }
            configuration?.attach(to: scroll)
            if scroll.verticalScrollElasticity != .none { scroll.verticalScrollElasticity = .none }
            guard rowCount > 0, table.numberOfRows == rowCount else { return }

            // The native document includes bottom padding beyond the last row.
            let rowsHeight = max(table.rect(ofRow: rowCount - 1).maxY, table.bounds.height)
            let header = max(table.headerView?.frame.height ?? 0, scroll.contentInsets.top)
            let scrollerSpace = scroll.bounds.height - scroll.contentView.frame.height
            let height = ceil(rowsHeight + header + scrollerSpace + scroll.contentInsets.bottom)
            measure?(.init(rowCount: rowCount, height: height))
        }
    }
}

@MainActor
private final class PageTableScrollConfiguration {
    private weak var scrollView: NSScrollView?
    private var verticalScrollerObservation: NSKeyValueObservation?

    func attach(to scroll: NSScrollView) {
        guard scrollView !== scroll else { return }
        scrollView = scroll
        // SwiftUI enables the native scroller again when it updates the selection.
        // Undo that change in the same update so AppKit never draws the gutter.
        verticalScrollerObservation = scroll.observe(\.hasVerticalScroller, options: [.new]) { scroll, change in
            if change.newValue == true { scroll.hasVerticalScroller = false }
        }
        if scroll.hasVerticalScroller { scroll.hasVerticalScroller = false }
    }
}
