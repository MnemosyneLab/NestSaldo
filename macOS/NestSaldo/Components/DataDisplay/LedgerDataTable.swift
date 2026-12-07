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
    var expandsToFit = true
    let accessibilityID: String
    var rowIdentifier: ((Row) -> String)? = nil
    var openRow: ((Row) -> Void)? = nil

    @State private var selectedID: Row.ID?
    @State private var wide = false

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
        // A full-height table uses the native row stride plus its header and insets.
        .frame(height: expandsToFit ? CGFloat(rows.count * 24 + 36) : min(240, CGFloat(rows.count * 26 + 32)))
        .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        .scrollIndicators(expandsToFit ? .hidden : .automatic, axes: .vertical)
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
