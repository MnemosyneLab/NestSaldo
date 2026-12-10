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
    let financial: Bool
    let wideOnly: Bool
    let identifierPrefix: String?
    let cell: (Row) -> LedgerDataCell

    init(_ title: String, numeric: Bool = false, financial: Bool = false, wideOnly: Bool = false, identifierPrefix: String? = nil,
         cell: @escaping (Row) -> LedgerDataCell) {
        self.title = title
        self.numeric = numeric
        self.financial = financial
        self.wideOnly = wideOnly
        self.identifierPrefix = identifierPrefix
        self.cell = cell
    }

    init(_ title: String, numeric: Bool = false, financial: Bool = false, wideOnly: Bool = false, text: @escaping (Row) -> String) {
        self.init(title, numeric: numeric, financial: financial, wideOnly: wideOnly, cell: { LedgerDataCell(text($0)) })
    }
}

struct LedgerCompactColumns<Row> {
    let title: LedgerDataColumn<Row>
    let value: LedgerDataColumn<Row>
    let detailsTitle: String
}

/// Native tabular presentation shared by financial reports and chart readouts.
struct LedgerDataTable<Row: Identifiable>: View {
    let rows: [Row]
    let columns: [LedgerDataColumn<Row>]
    var selection: Binding<Row.ID?>? = nil
    let accessibilityID: String
    var rowIdentifier: ((Row) -> String)? = nil
    var openRow: ((Row) -> Void)? = nil
    var compactColumns: LedgerCompactColumns<Row>? = nil

    @State private var selectedID: Row.ID?
    @State private var wide = false
    @StateObject private var nativeTable = AppKitTableHost()

    private var selectedRow: Binding<Row.ID?> { selection ?? $selectedID }

    var body: some View {
        let minimumWidth = columns.reduce(CGFloat.zero) { $0 + ($1.wideOnly ? 100 : 74) }
        let wideThreshold: CGFloat = max(590, minimumWidth + 48)
        Group {
            if !wide, let compactColumns, columns.contains(where: \.wideOnly) {
                LedgerCompactRows(rows: rows, columns: columns, compact: compactColumns, selectedRow: selectedRow,
                                  accessibilityID: accessibilityID, rowIdentifier: rowIdentifier)
            } else {
                table
            }
        }
        .onGeometryChange(for: Bool.self) { [wideThreshold] geometry in
            geometry.size.width >= wideThreshold
        } action: { wide = $0 }
        .accessibilityIdentifier(accessibilityID)
    }

    private var table: some View {
        Table(rows, selection: selectedRow) {
            TableColumnForEach(columns.enumerated(), id: \.offset) { index, column in
                TableColumn(column.title) { row in
                    cell(row, column: column, leading: index == 0)
                }
                .width(min: column.wideOnly ? 100 : 74, ideal: column.numeric ? 108 : 100)
            }
        }
        .tableStyle(.inset)
        .alternatingRowBackgrounds(.enabled)
        .frame(height: nativeTable.height(rowCount: rows.count))
        .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        .scrollIndicators(.hidden, axes: .vertical)
    }

    @ViewBuilder
    private func cell(_ row: Row, column: LedgerDataColumn<Row>, leading: Bool) -> some View {
        let value = column.cell(row)
        let identifier = leading ? rowIdentifier?(row) : column.identifierPrefix.map { $0 + String(describing: row.id) }
        let text = Group {
            if column.financial {
                FinancialValueText(value.value, role: .body, tone: value.tone, help: value.help ?? value.value)
            } else {
                Text(value.value)
                    .font(column.numeric ? .body.monospacedDigit() : .body)
                    .financialValueTone(value.tone)
                    .help(value.help ?? value.value)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: column.numeric ? .trailing : .leading)
        .background {
                // The cell is hosted inside this table's AppKit scroll view.
                if leading, row.id == rows.first?.id {
                    nativeTable.probe(rowCount: rows.count)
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
