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

/// Shared visual tokens for embedded chart and report data tables.
enum DataTableStyle {
    static let cornerRadius: CGFloat = 10
    static let horizontalPadding: CGFloat = 14
    static let columnSpacing: CGFloat = 18

    static func borderColor(scheme: ColorScheme, increasedContrast: Bool) -> Color {
        if increasedContrast { return Color.primary.opacity(0.55) }
        return Color.primary.opacity(scheme == .dark ? 0.14 : 0.10)
    }

    static func headerBackground(scheme: ColorScheme) -> Color {
        Color.primary.opacity(scheme == .dark ? 0.065 : 0.038)
    }

    static func headerDivider(scheme: ColorScheme, increasedContrast: Bool) -> Color {
        if increasedContrast { return Color.primary.opacity(0.45) }
        return Color.primary.opacity(scheme == .dark ? 0.12 : 0.085)
    }

    static func rowDivider(scheme: ColorScheme, increasedContrast: Bool) -> Color {
        if increasedContrast { return Color.primary.opacity(0.24) }
        return Color.primary.opacity(scheme == .dark ? 0.06 : 0.045)
    }

    static func zebraFill(scheme: ColorScheme, increasedContrast: Bool) -> Color {
        if increasedContrast { return Color.primary.opacity(scheme == .dark ? 0.06 : 0.04) }
        return Color.primary.opacity(scheme == .dark ? 0.032 : 0.022)
    }
}

/// Continuous rounded card container shared by wide, compact, and composition data tables.
struct DataTableCard<Content: View>: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DataTableStyle.cornerRadius, style: .continuous)
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.panelSurface, in: shape)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(
                    DataTableStyle.borderColor(scheme: scheme, increasedContrast: palette.increasedContrast),
                    lineWidth: palette.increasedContrast ? 1 : 0.75
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

enum LedgerDataSortParser {
    static func numericValue(from text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed
            .replacingOccurrences(of: "\u{2212}", with: "-")
            .replacingOccurrences(of: "\u{FF0D}", with: "-")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: ",", with: "")
        var negative = false
        var numberChars = ""
        var seenDigit = false
        var seenDot = false
        var suffixStart: String.Index?

        for index in normalized.indices {
            let ch = normalized[index]
            let isAsciiDigit = ch.isASCII && ch.isNumber
            if !seenDigit {
                if ch == "-" {
                    negative = true
                } else if isAsciiDigit {
                    seenDigit = true
                    numberChars.append(ch)
                } else if ch == "." {
                    seenDigit = true
                    seenDot = true
                    numberChars.append("0.")
                }
            } else {
                if isAsciiDigit {
                    numberChars.append(ch)
                } else if ch == "." && !seenDot {
                    seenDot = true
                    numberChars.append(ch)
                } else {
                    suffixStart = index
                    break
                }
            }
        }
        guard !numberChars.isEmpty, var value = Double(numberChars) else { return nil }
        if let suffixStart {
            let suffix = normalized[suffixStart...].trimmingCharacters(in: .whitespaces).uppercased()
            if suffix.hasPrefix("T") { value *= 1_000_000_000_000 }
            else if suffix.hasPrefix("B") { value *= 1_000_000_000 }
            else if suffix.hasPrefix("M") { value *= 1_000_000 }
            else if suffix.hasPrefix("K") { value *= 1_000 }
            else if suffix.hasPrefix("亿") || suffix.hasPrefix("億") { value *= 100_000_000 }
            else if suffix.hasPrefix("万") || suffix.hasPrefix("萬") { value *= 10_000 }
        }
        return negative ? -value : value
    }
}

enum LedgerDataTableLayout {
    struct ColumnSpec {
        let minWidth: CGFloat
        let idealWidth: CGFloat
        let weight: CGFloat
    }

    static func distribute(specs: [ColumnSpec], availableWidth: CGFloat) -> (widths: [CGFloat], needsHorizontalScroll: Bool) {
        guard !specs.isEmpty else { return ([], false) }
        let totalMin = specs.reduce(CGFloat.zero) { $0 + $1.minWidth }
        let totalIdeal = specs.reduce(CGFloat.zero) { $0 + $1.idealWidth }

        if availableWidth < totalMin {
            return (specs.map(\.minWidth), true)
        }
        if availableWidth < totalIdeal {
            let expandable = max(1, totalIdeal - totalMin)
            let extra = availableWidth - totalMin
            let widths = specs.map { spec in
                floor(spec.minWidth + extra * ((spec.idealWidth - spec.minWidth) / expandable))
            }
            return (widths, false)
        }
        let surplus = availableWidth - totalIdeal
        let totalWeight = max(0.001, specs.reduce(CGFloat.zero) { $0 + $1.weight })
        var widths = specs.map { spec in
            floor(spec.idealWidth + surplus * (spec.weight / totalWeight))
        }
        let remainder = availableWidth - widths.reduce(CGFloat.zero, +)
        if remainder > 0, !widths.isEmpty {
            widths[0] += floor(remainder)
        }
        return (widths, false)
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
    var compactColumns: LedgerCompactColumns<Row>? = nil

    @State private var selectedID: Row.ID?
    @State private var measuredWidth: CGFloat = 0
    @State private var sortColumn: Int?
    @State private var sortAscending = true
    @State private var hoveredRowID: Row.ID?

    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selectedRow: Binding<Row.ID?> { selection ?? $selectedID }

    var body: some View {
        let minimumWidth = columns.reduce(CGFloat.zero) { $0 + ($1.wideOnly ? 100 : 74) }
        let wideThreshold: CGFloat = max(590, minimumWidth + 48)
        let isWide = measuredWidth == 0 || measuredWidth >= wideThreshold
        Group {
            if !isWide, let compactColumns, columns.contains(where: \.wideOnly) {
                LedgerCompactRows(rows: rows, columns: columns, compact: compactColumns, selectedRow: selectedRow,
                                  accessibilityID: accessibilityID, rowIdentifier: rowIdentifier)
            } else {
                table
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if abs(width - measuredWidth) > 0.5 {
                measuredWidth = width
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(accessibilityID)
    }

    private var displayedRows: [Row] {
        guard let sortColumn, columns.indices.contains(sortColumn) else { return rows }
        let column = columns[sortColumn]
        let ascending = sortAscending
        let indexed = Array(rows.enumerated())
        let sorted = indexed.sorted { lhs, rhs in
            let leftCell = column.cell(lhs.element)
            let rightCell = column.cell(rhs.element)
            if column.numeric || column.financial {
                let leftNum = leftCell.help.flatMap(LedgerDataSortParser.numericValue) ?? LedgerDataSortParser.numericValue(from: leftCell.value)
                let rightNum = rightCell.help.flatMap(LedgerDataSortParser.numericValue) ?? LedgerDataSortParser.numericValue(from: rightCell.value)
                switch (leftNum, rightNum) {
                case let (a?, b?):
                    if a != b { return ascending ? a < b : a > b }
                    return lhs.offset < rhs.offset
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return lhs.offset < rhs.offset
                }
            } else {
                let cmp = leftCell.value.localizedStandardCompare(rightCell.value)
                if cmp != .orderedSame {
                    return ascending ? cmp == .orderedAscending : cmp == .orderedDescending
                }
                return lhs.offset < rhs.offset
            }
        }
        return sorted.map(\.element)
    }

    private var table: some View {
        let effectiveWidth = measuredWidth > 0 ? measuredWidth : 680
        let totalHorizontalChrome = DataTableStyle.horizontalPadding * 2
            + DataTableStyle.columnSpacing * CGFloat(max(0, columns.count - 1))
        let contentWidth = max(120, effectiveWidth - totalHorizontalChrome)
        let layout = LedgerDataTableLayout.distribute(specs: columnSpecs(), availableWidth: contentWidth)
        let tableContentWidth = layout.widths.reduce(CGFloat.zero, +) + totalHorizontalChrome
        let rowsToRender = displayedRows

        return DataTableCard {
            if layout.needsHorizontalScroll {
                ScrollView(.horizontal, showsIndicators: true) {
                    tableBody(rows: rowsToRender, widths: layout.widths)
                        .frame(width: max(effectiveWidth, tableContentWidth), alignment: .leading)
                }
            } else {
                tableBody(rows: rowsToRender, widths: layout.widths)
            }
        }
    }

    private func tableBody(rows rowsToRender: [Row], widths: [CGFloat]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            headerRow(widths: widths)
            Rectangle()
                .fill(DataTableStyle.headerDivider(scheme: scheme, increasedContrast: palette.increasedContrast))
                .frame(height: palette.increasedContrast ? 1 : 0.5)
                .accessibilityHidden(true)
            if rowsToRender.count > 80 {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rowsToRender.enumerated()), id: \.element.id) { index, row in
                        dataRow(row, index: index, total: rowsToRender.count, widths: widths)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rowsToRender.enumerated()), id: \.element.id) { index, row in
                        dataRow(row, index: index, total: rowsToRender.count, widths: widths)
                    }
                }
            }
        }
    }

    private func headerRow(widths: [CGFloat]) -> some View {
        HStack(spacing: DataTableStyle.columnSpacing) {
            ForEach(Array(columns.enumerated()), id: \.offset) { index, column in
                let width = widths.indices.contains(index) ? widths[index] : 100
                HeaderColumnButton(
                    title: column.title,
                    numeric: column.numeric,
                    sortDirection: sortColumn == index ? (sortAscending ? .ascending : .descending) : nil
                ) {
                    toggleSort(columnIndex: index, numeric: column.numeric || column.financial)
                }
                .frame(width: width, alignment: column.numeric ? .trailing : .leading)
            }
        }
        .padding(.horizontal, DataTableStyle.horizontalPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DataTableStyle.headerBackground(scheme: scheme))
    }

    private func toggleSort(columnIndex: Int, numeric: Bool) {
        let initialAscending = !numeric
        if sortColumn != columnIndex {
            sortColumn = columnIndex
            sortAscending = initialAscending
        } else if sortAscending == initialAscending {
            sortAscending.toggle()
        } else {
            sortColumn = nil
        }
    }

    private func dataRow(_ row: Row, index: Int, total: Int, widths: [CGFloat]) -> some View {
        let isSelected = selectedRow.wrappedValue == row.id
        let isHovered = hoveredRowID == row.id
        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: DataTableStyle.columnSpacing) {
                ForEach(Array(columns.enumerated()), id: \.offset) { columnIndex, column in
                    let width = widths.indices.contains(columnIndex) ? widths[columnIndex] : 100
                    cell(row, column: column, leading: columnIndex == 0, hovered: isHovered)
                        .frame(width: width, alignment: column.numeric ? .trailing : .leading)
                }
            }
            .padding(.horizontal, DataTableStyle.horizontalPadding)
            .padding(.vertical, 7.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                rowBackground(index: index, isSelected: isSelected, isHovered: isHovered)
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
            .contentShape(Rectangle())
            .onTapGesture {
                selectedRow.wrappedValue = row.id
            }
            .onHover { hovering in
                if hovering {
                    hoveredRowID = row.id
                } else if hoveredRowID == row.id {
                    hoveredRowID = nil
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            if index < total - 1 {
                Rectangle()
                    .fill(DataTableStyle.rowDivider(scheme: scheme, increasedContrast: palette.increasedContrast))
                    .frame(height: palette.increasedContrast ? 1 : 0.5)
                    .padding(.horizontal, DataTableStyle.horizontalPadding)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private func rowBackground(index: Int, isSelected: Bool, isHovered: Bool) -> some View {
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

    @ViewBuilder
    private func cell(_ row: Row, column: LedgerDataColumn<Row>, leading: Bool, hovered: Bool) -> some View {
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
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: column.numeric ? .trailing : .leading)

        if leading, let openRow {
            Button { openRow(row) } label: {
                HStack(spacing: 5) {
                    text
                    Image(systemName: "chevron.forward")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(hovered ? palette.accent : Color.secondary.opacity(0.65))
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

    private func columnSpecs() -> [LedgerDataTableLayout.ColumnSpec] {
        let headerFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let bodyFont = NSFont.systemFont(ofSize: 13, weight: .regular)
        let numericFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        let sampled = sampledRows()

        return columns.enumerated().map { index, column in
            let headerWidth = ceil(measureText(column.title, font: headerFont)) + 18
            let font = (column.numeric || column.financial) ? numericFont : bodyFont
            var maxCellWidth: CGFloat = 0
            for row in sampled {
                let measured = measureText(column.cell(row).value, font: font)
                if measured > maxCellWidth { maxCellWidth = measured }
            }
            let openArrowInset: CGFloat = (index == 0 && openRow != nil) ? 18 : 0
            let cellWidth = ceil(maxCellWidth) + openArrowInset + 6
            let minBase: CGFloat = column.wideOnly ? 92 : 64
            let minWidth: CGFloat = if column.numeric || column.financial {
                max(minBase, min(max(headerWidth, cellWidth), 156))
            } else {
                max(minBase, min(headerWidth, 136))
            }
            let idealWidth = max(minWidth, min(max(headerWidth, cellWidth), 320))
            let weight: CGFloat
            if index == 0 {
                weight = 3.0
            } else if column.numeric || column.financial {
                weight = columns.count == 2 ? 0.3 : 0.65
            } else if index == columns.count - 1 && idealWidth <= 116 {
                // Keep short trailing status columns (such as Quality) compact near the right edge.
                weight = 0.25
            } else {
                weight = 1.4
            }
            return .init(minWidth: minWidth, idealWidth: idealWidth, weight: weight)
        }
    }

    private func sampledRows() -> [Row] {
        let limit = 48
        guard rows.count > limit else { return rows }
        let step = Double(rows.count - 1) / Double(limit - 1)
        var picked: [Row] = []
        picked.reserveCapacity(limit)
        for i in 0..<limit {
            let idx = min(rows.count - 1, Int((Double(i) * step).rounded()))
            picked.append(rows[idx])
        }
        return picked
    }

    private func measureText(_ text: String, font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }
}

private struct HeaderColumnButton: View {
    enum SortDirection {
        case ascending, descending
    }

    let title: String
    let numeric: Bool
    let sortDirection: SortDirection?
    let action: () -> Void

    @State private var hovering = false
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if numeric, let sortDirection {
                    sortChevron(sortDirection)
                }
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(sortDirection != nil ? palette.accent : (hovering ? .primary : .secondary))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !numeric, let sortDirection {
                    sortChevron(sortDirection)
                }
            }
            .frame(maxWidth: .infinity, alignment: numeric ? .trailing : .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
        .accessibilityLabel(title)
    }

    private func sortChevron(_ direction: SortDirection) -> some View {
        Image(systemName: direction == .ascending ? "chevron.up" : "chevron.down")
            .font(.system(size: 8.5, weight: .bold))
            .foregroundStyle(palette.accent)
            .accessibilityHidden(true)
    }
}
