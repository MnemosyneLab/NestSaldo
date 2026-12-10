import SwiftUI

struct LedgerCompactRows<Row: Identifiable>: View {
    let rows: [Row]
    let columns: [LedgerDataColumn<Row>]
    let compact: LedgerCompactColumns<Row>
    let selectedRow: Binding<Row.ID?>
    let accessibilityID: String
    let rowIdentifier: ((Row) -> String)?

    @State private var detailID: Row.ID?
    @FocusState private var focusedRow: Row.ID?

    var body: some View {
        LazyVStack(spacing: 2) {
            ForEach(rows.enumerated(), id: \.element.id) { index, row in
                let item = compact.title.cell(row)
                let amount = compact.value.cell(row)
                let isSelected = selectedRow.wrappedValue == row.id
                HStack(alignment: .top, spacing: 8) {
                    columnDetails(row, title: compact.detailsTitle, item: item.value)
                    Button {
                        selectedRow.wrappedValue = row.id
                        focusedRow = row.id
                    } label: {
                        DetailFactRow(label: item.value) {
                            Group {
                                if compact.value.financial {
                                    FinancialValueText(amount.value, role: .row, tone: amount.tone,
                                                       help: amount.help ?? amount.value)
                                } else {
                                    Text(amount.value)
                                        .monospacedDigit()
                                        .financialValueTone(amount.tone)
                                        .help(amount.help ?? amount.value)
                                }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusable(interactions: .edit)
                    .focused($focusedRow, equals: row.id)
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.isEmpty else { return .ignored }
                        selectedRow.wrappedValue = row.id
                        detailID = row.id
                        return .handled
                    }
                    .accessibilityLabel(item.value)
                    .accessibilityValue(amount.value)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier(rowIdentifier?(row) ?? "")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .themedSelection(isSelected)
                .alternatingDataRow(index)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func columnDetails(_ row: Row, title: String, item: String) -> some View {
        let values = columns.map { (title: $0.title, financial: $0.financial, numeric: $0.numeric, cell: $0.cell(row)) }
        return Button {
            detailID = row.id
        } label: {
            Label(title, systemImage: "info.circle").labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .help(title)
        .accessibilityLabel(title + " · " + item)
        .accessibilityIdentifier(accessibilityID + "-details-" + String(describing: row.id))
        .popover(isPresented: Binding(get: { detailID == row.id }, set: { shown in
            if !shown && detailID == row.id { detailID = nil }
        })) {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                    LabeledContent(value.title) {
                        Group {
                            if value.financial {
                                FinancialValueText(value.cell.value, role: .row, tone: value.cell.tone,
                                                   help: value.cell.help ?? value.cell.value)
                            } else {
                                Text(value.cell.value)
                                    .font(value.numeric ? .callout.monospacedDigit() : .callout)
                                    .financialValueTone(value.cell.tone)
                                    .help(value.cell.help ?? value.cell.value)
                            }
                        }
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(14)
            .frame(width: 300)
        }
    }
}
