import SwiftUI

struct LedgerCompactRows<Row: Identifiable>: View {
    let rows: [Row]
    let columns: [LedgerDataColumn<Row>]
    let compact: LedgerCompactColumns<Row>
    let selectedRow: Binding<Row.ID?>
    let accessibilityID: String
    let rowIdentifier: ((Row) -> String)?
    let openRow: ((Row) -> Void)?
    let keyboardOpenRow: ((Row) -> Void)?
    @Binding var detailID: Row.ID?
    let takeKeyboardFocus: (() -> Void)?
    var wrappedInCard = true

    @State private var hoveredRowID: Row.ID?
    @FocusState private var focusedRow: Row.ID?
    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if wrappedInCard {
                DataTableCard {
                    rowsContent
                }
            } else {
                rowsContent
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var rowsContent: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                let item = compact.title.cell(row)
                let amount = compact.value.cell(row)
                let isSelected = selectedRow.wrappedValue == row.id
                let isHovered = hoveredRowID == row.id
                VStack(spacing: 0) {
                    HStack(alignment: .center, spacing: 8) {
                            Button {
                                selectedRow.wrappedValue = row.id
                                if let takeKeyboardFocus {
                                    takeKeyboardFocus()
                                } else {
                                    focusedRow = row.id
                                }
                                openRow?(row)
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
                                if let action = keyboardOpenRow ?? openRow { action(row) }
                                else { detailID = row.id }
                                return .handled
                            }
                            .accessibilityLabel(item.value)
                            .accessibilityValue(amount.value)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityIdentifier(rowIdentifier?(row) ?? "")
                        columnDetails(row, title: compact.detailsTitle, item: item.value)
                        if openRow != nil {
                            Image(systemName: "chevron.forward")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                    }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background {
                            if isSelected {
                                palette.selectionFill
                            } else if isHovered {
                                palette.rowHover
                            } else if index % 2 == 1 {
                                DataTableStyle.zebraFill(scheme: scheme, increasedContrast: palette.increasedContrast)
                            } else {
                                Color.clear
                            }
                        }
                        .overlay(alignment: .leading) {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                    .fill(palette.accent)
                                    .frame(width: 3)
                                    .padding(.vertical, 4)
                                    .padding(.leading, 3)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                        .overlay {
                            if isSelected && palette.increasedContrast {
                                Rectangle()
                                    .strokeBorder(palette.selectionOutline, lineWidth: 1)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                        .onHover { hovering in
                            if hovering {
                                hoveredRowID = row.id
                            } else if hoveredRowID == row.id {
                                hoveredRowID = nil
                            }
                        }
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)

                        if index < rows.count - 1 {
                            Rectangle()
                                .fill(DataTableStyle.rowDivider(scheme: scheme, increasedContrast: palette.increasedContrast))
                                .frame(height: palette.increasedContrast ? 1 : 0.5)
                                .padding(.horizontal, 12)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                }
            }
        }
    }

    private func columnDetails(_ row: Row, title: String, item: String) -> some View {
        let values = columns.map { (title: $0.title, financial: $0.financial, numeric: $0.numeric, cell: $0.cell(row)) }
        return Button {
            detailID = row.id
        } label: {
            Label(title, systemImage: "info.circle").labelStyle(.iconOnly)
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .help(title)
        .accessibilityLabel(title + " · " + item)
        .accessibilityIdentifier(accessibilityID + "-details-" + String(describing: row.id))
        .popover(isPresented: Binding(get: { detailID == row.id }, set: { shown in
            if !shown && detailID == row.id { detailID = nil }
        })) {
            VStack(alignment: .leading, spacing: 9) {
                Text(item).font(.headline).accessibilityAddTraits(.isHeader)
                Divider()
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
