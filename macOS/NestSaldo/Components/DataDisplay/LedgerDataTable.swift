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

    @State private var selectedID: Row.ID?
    @State private var wide = false
    @State private var measurement: TableMeasurement?
    // Keep the scroller observation alive even if AppKit recycles the first cell.
    @State private var scrollConfiguration = PageTableScrollConfiguration()

    private var tableHeight: CGFloat {
        let estimated = CGFloat(rows.count * 24 + 43)
        guard let measurement, measurement.rowCount == rows.count else { return estimated }
        return max(estimated, measurement.height)
    }

    var body: some View {
        let visibleColumns = columns.enumerated().filter { wide || !$0.element.wideOnly }
        Table(rows, selection: selection ?? $selectedID) {
            TableColumnForEach(visibleColumns, id: \.offset) { index, column in
                TableColumn(column.title) { row in
                    cell(row, column: column, leading: index == 0)
                }
                .width(min: column.wideOnly ? 100 : 74, ideal: column.numeric ? 108 : 100)
            }
        }
        .tableStyle(.inset)
        .alternatingRowBackgrounds(.enabled)
        .frame(height: tableHeight)
        .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        .scrollIndicators(.hidden, axes: .vertical)
        .onGeometryChange(for: Bool.self) { $0.size.width >= 590 } action: { wide = $0 }
        .accessibilityIdentifier(accessibilityID)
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
