import AppKit
import SwiftUI

/// Explicit sort value for a data table cell so chronological dates and exact
/// decimals sort by underlying data rather than formatted display strings.
enum LedgerDataSortValue: Equatable {
    case number(Decimal)
    case key(String)
    case text(String)

    static func decimal(_ raw: String?) -> Self? {
        guard let raw, let value = Decimal(string: raw.trimmingCharacters(in: .whitespacesAndNewlines),
                                         locale: Locale(identifier: "en_US_POSIX")) else {
            return nil
        }
        return .number(value)
    }

    static func integer(_ value: Int?) -> Self? {
        value.map { .number(Decimal($0)) }
    }
}

struct LedgerDataCell {
    let value: String
    var help: String?
    var tone: ProductTone?
    var sortValue: LedgerDataSortValue?
    var explicitSortValue: Bool

    init(_ value: String, help: String? = nil, tone: ProductTone? = nil, sortValue: LedgerDataSortValue? = nil) {
        self.value = value
        self.help = help
        self.tone = tone
        self.sortValue = sortValue
        self.explicitSortValue = sortValue != nil
    }

    init(_ value: String, help: String? = nil, tone: ProductTone? = nil, rawSortValue: LedgerDataSortValue?) {
        self.value = value
        self.help = help
        self.tone = tone
        self.sortValue = rawSortValue
        self.explicitSortValue = true
    }

    var resolvedSortValue: LedgerDataSortValue? {
        explicitSortValue ? sortValue : .text(value)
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

    init(_ title: String, numeric: Bool = false, financial: Bool = false, wideOnly: Bool = false,
         text: @escaping (Row) -> String, sortValue: @escaping (Row) -> LedgerDataSortValue?) {
        self.init(title, numeric: numeric, financial: financial, wideOnly: wideOnly,
                  cell: { LedgerDataCell(text($0), rawSortValue: sortValue($0)) })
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
        ThemePalette.rowDivider(scheme: scheme, increasedContrast: increasedContrast)
    }

    static func zebraFill(scheme: ColorScheme, increasedContrast: Bool) -> Color {
        ThemePalette.zebraFill(scheme: scheme, increasedContrast: increasedContrast)
    }
}

/// Continuous rounded card container shared by wide, compact, and composition data tables.
struct DataTableCard<Content: View>: View {
    var focused = false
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
                    focused ? palette.accent.opacity(palette.increasedContrast ? 1 : 0.65)
                        : DataTableStyle.borderColor(scheme: scheme, increasedContrast: palette.increasedContrast),
                    lineWidth: focused ? 1.5 : (palette.increasedContrast ? 1 : 0.75)
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

enum LedgerDataSort {
    static func sorted<Row>(_ rows: [Row], by column: LedgerDataColumn<Row>, ascending: Bool) -> [Row] {
        let indexed = rows.enumerated().map { (offset: $0.offset, row: $0.element, value: column.cell($0.element).resolvedSortValue) }
        let ordered = indexed.sorted { lhs, rhs in
            switch (lhs.value, rhs.value) {
            case let (a?, b?):
                if let cmp = compare(a, b), cmp != .orderedSame {
                    return ascending ? cmp == .orderedAscending : cmp == .orderedDescending
                }
                return lhs.offset < rhs.offset
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.offset < rhs.offset
            }
        }
        return ordered.map(\.row)
    }

    private static func compare(_ lhs: LedgerDataSortValue, _ rhs: LedgerDataSortValue) -> ComparisonResult? {
        switch (lhs, rhs) {
        case let (.number(a), .number(b)):
            if a < b { return .orderedAscending }
            if a > b { return .orderedDescending }
            return .orderedSame
        case let (.key(a), .key(b)):
            if a < b { return .orderedAscending }
            if a > b { return .orderedDescending }
            return .orderedSame
        case let (.text(a), .text(b)):
            return a.localizedStandardCompare(b)
        default:
            return stringKey(lhs).localizedStandardCompare(stringKey(rhs))
        }
    }

    private static func stringKey(_ value: LedgerDataSortValue) -> String {
        switch value {
        case let .number(decimal): NSDecimalNumber(decimal: decimal).stringValue
        case let .key(key): key
        case let .text(text): text
        }
    }
}

enum LedgerDataKeyboardNavigation {
    enum Action {
        case up, down, home, end
    }

    static func nextSelection<ID: Equatable>(in rowIDs: [ID], current: ID?, action: Action) -> ID? {
        guard !rowIDs.isEmpty else { return nil }
        switch action {
        case .home:
            return rowIDs.first
        case .end:
            return rowIDs.last
        case .down:
            guard let current, let index = rowIDs.firstIndex(of: current) else { return rowIDs.first }
            return rowIDs[min(index + 1, rowIDs.count - 1)]
        case .up:
            guard let current, let index = rowIDs.firstIndex(of: current) else { return rowIDs.last }
            return rowIDs[max(index - 1, 0)]
        }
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

private extension EnvironmentValues {
    @Entry var ledgerDataTableScrollProxy: ScrollViewProxy? = nil
}

struct LedgerDataTableScrollReader<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollViewReader { proxy in
            content().environment(\.ledgerDataTableScrollProxy, proxy)
        }
    }
}

/// The table has one native responder regardless of which rows are in view.
private struct LedgerDataTableKeyboard: NSViewRepresentable {
    @MainActor
    final class Focus {
        weak var view: KeyView?

        func take() {
            guard let view, let window = view.window, window.firstResponder !== view else { return }
            window.makeFirstResponder(view)
        }
    }

    let focus: Focus
    let hasRows: Bool
    let focusChanged: (Bool) -> Void
    let navigate: (LedgerDataKeyboardNavigation.Action) -> Bool
    let openSelection: () -> Bool

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView(frame: .zero)
        view.title = ""
        view.isBordered = false
        view.focusRingType = .none
        view.setAccessibilityElement(false)
        focus.view = view
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.isEnabled = hasRows
        view.focusChanged = focusChanged
        view.navigate = navigate
        view.openSelection = openSelection
    }

    final class KeyView: NSButton {
        var focusChanged: (Bool) -> Void = { _ in }
        var navigate: (LedgerDataKeyboardNavigation.Action) -> Bool = { _ in false }
        var openSelection: () -> Bool = { false }

        override var acceptsFirstResponder: Bool { isEnabled }

        override var canBecomeKeyView: Bool {
            acceptsFirstResponder && window != nil && !isHiddenOrHasHiddenAncestor
        }

        // Row clicks and VoiceOver actions belong to the SwiftUI cells.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted { reportFocus() }
            return accepted
        }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned { reportFocus() }
            return resigned
        }

        override func keyDown(with event: NSEvent) {
            if !handleTableKey(event) { super.keyDown(with: event) }
        }

        private func handleTableKey(_ event: NSEvent) -> Bool {
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.keyCode == 48, let window { // Tab
                if modifiers.isEmpty {
                    window.selectNextKeyView(self)
                    return true
                }
                if modifiers == .shift {
                    window.selectPreviousKeyView(self)
                    return true
                }
            }
            guard modifiers.isEmpty else { return false }
            switch event.keyCode {
            case 125: return navigate(.down)
            case 126: return navigate(.up)
            case 115: return navigate(.home)
            case 119: return navigate(.end)
            case 36, 76: return event.isARepeat || openSelection() // Return, keypad Enter
            default: return false
            }
        }

        private func reportFocus() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.focusChanged(self.window?.firstResponder === self)
            }
        }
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
    var keyboardOpenRow: ((Row) -> Void)? = nil

    @State private var selectedID: Row.ID?
    @State private var measuredWidth: CGFloat = 0
    @State private var sortColumn: Int?
    @State private var sortAscending = true
    @State private var hoveredRowID: Row.ID?
    @State private var tableFocused = false
    @State private var keyboardFocus = LedgerDataTableKeyboard.Focus()
    @State private var compactDetailID: Row.ID?
    @Namespace private var tableNamespace

    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale

    @Environment(\.ledgerDataTableScrollProxy) private var scrollProxy

    private struct ScrollID: Hashable {
        let table: Namespace.ID
        let row: Row.ID
    }

    private struct IndexedRow: Identifiable {
        let id: ScrollID
        let index: Int
        let row: Row
    }

    private var selectedRow: Binding<Row.ID?> { selection ?? $selectedID }
    private var scrollsVertically: Bool { rows.count > 30 }
    private var rowActionWidth: CGFloat { openRow == nil ? 0 : 22 }

    var body: some View {
        let minimumWidth = columns.reduce(CGFloat.zero) { $0 + ($1.wideOnly ? 100 : 74) }
        let wideThreshold: CGFloat = max(590, minimumWidth + 48)
        let isWide = measuredWidth == 0 || measuredWidth >= wideThreshold
        Group {
            if !isWide, let compactColumns, columns.contains(where: \.wideOnly) {
                if scrollsVertically {
                    let rowsToRender = displayedRows
                    DataTableCard(focused: tableFocused) {
                        VStack(alignment: .leading, spacing: 0) {
                            ScrollViewReader { proxy in
                                VerticalScrollView {
                                    compactTable(compactColumns, rows: rowsToRender, wrappedInCard: false,
                                                 takeKeyboardFocus: keyboardFocus.take)
                                }
                                .frame(height: 394)
                                .accessibilityIdentifier(accessibilityID + "-scroll")
                                .background(alignment: .topLeading) {
                                    tableKeyboard(rows: rowsToRender, openFallback: { compactDetailID = $0.id }) { id in
                                        proxy.scrollTo(id)
                                    }
                                }
                            }
                            rowCount
                        }
                    }
                } else {
                    compactTable(compactColumns, rows: displayedRows)
                }
            } else {
                table()
            }
        }
        // Take the parent's width even if the table's proposed columns are wider.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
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
        return LedgerDataSort.sorted(rows, by: columns[sortColumn], ascending: sortAscending)
    }

    private func compactTable(_ compact: LedgerCompactColumns<Row>, rows: [Row], wrappedInCard: Bool = true,
                              takeKeyboardFocus: (() -> Void)? = nil) -> some View {
        LedgerCompactRows(rows: rows, columns: columns, compact: compact, selectedRow: selectedRow,
                          accessibilityID: accessibilityID, rowIdentifier: rowIdentifier, openRow: openRow,
                          keyboardOpenRow: keyboardOpenRow, detailID: $compactDetailID,
                          takeKeyboardFocus: takeKeyboardFocus, wrappedInCard: wrappedInCard)
    }

    private func table() -> some View {
        let effectiveWidth = measuredWidth > 0 ? measuredWidth : 680
        // The header is outside the scroll view. Budget the same document
        // width for both header and rows, in either system scroller style.
        let scrollerWidth = scrollsVertically ? max(
            NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy),
            NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay)
        ) : 0
        let totalHorizontalChrome = DataTableStyle.horizontalPadding * 2
            + DataTableStyle.columnSpacing * CGFloat(max(0, columns.count - 1)) + rowActionWidth
        let contentWidth = max(0, effectiveWidth - totalHorizontalChrome - scrollerWidth)
        let layout = LedgerDataTableLayout.distribute(specs: columnSpecs(), availableWidth: contentWidth)
        let tableContentWidth = layout.widths.reduce(CGFloat.zero, +) + totalHorizontalChrome + scrollerWidth
        let rowsToRender = displayedRows
        return DataTableCard(focused: tableFocused) {
            VStack(alignment: .leading, spacing: 0) {
                if layout.needsHorizontalScroll {
                    ScrollView(.horizontal, showsIndicators: true) {
                        tableContent(rows: rowsToRender, widths: layout.widths, outerProxy: nil)
                            .frame(width: max(effectiveWidth, tableContentWidth), alignment: .leading)
                    }
                } else {
                    tableContent(rows: rowsToRender, widths: layout.widths, outerProxy: scrollProxy)
                }
                if scrollsVertically { rowCount }
            }
        }
        .onDisappear { tableFocused = false }
    }

    @ViewBuilder
    private func tableContent(rows: [Row], widths: [CGFloat], outerProxy: ScrollViewProxy?) -> some View {
        if scrollsVertically {
            ScrollViewReader { proxy in
                VStack(alignment: .leading, spacing: 0) {
                    tableHeader(rows: rows, widths: widths, proxy: proxy)
                    // Keep the header outside the scroll viewport so keyboard reveal
                    // uses the exact same visible area as the row content.
                    ScrollView {
                        tableRows(rows: rows, widths: widths)
                    }
                    .accessibilityIdentifier(accessibilityID + "-scroll")
                }
                .frame(height: 394)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                tableHeader(rows: rows, widths: widths, proxy: outerProxy)
                tableRows(rows: rows, widths: widths)
            }
        }
    }

    private var rowCount: some View {
        let language = AppLanguage.resolve(.system, systemLocale: locale.identifier)
        let label = AppLocalization(language).catalog("catalog.ledger.rows", rows.count.formatted(.number.locale(locale)))
        return Text(label)
            .font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, DataTableStyle.horizontalPadding)
            .padding(.vertical, 7)
            .overlay(alignment: .top) {
                DataTableStyle.headerDivider(scheme: scheme, increasedContrast: palette.increasedContrast)
                    .frame(height: palette.increasedContrast ? 1 : 0.5)
                    .accessibilityHidden(true)
            }
    }

    private func handleNavigation(_ action: LedgerDataKeyboardNavigation.Action, rows: [Row],
                                  reveal: (Row.ID) -> Void) -> Bool {
        guard let next = LedgerDataKeyboardNavigation.nextSelection(in: rows.map(\.id),
                                                                    current: selectedRow.wrappedValue, action: action) else {
            return false
        }
        selectedRow.wrappedValue = next
        reveal(next)
        return true
    }

    private func openSelectedRow(in rows: [Row], fallback: ((Row) -> Void)?) -> Bool {
        guard let action = keyboardOpenRow ?? openRow ?? fallback,
              let current = selectedRow.wrappedValue,
              let row = rows.first(where: { $0.id == current }) else { return false }
        action(row)
        return true
    }

    private func tableKeyboard(rows: [Row], openFallback: ((Row) -> Void)? = nil,
                               reveal: @escaping (Row.ID) -> Void) -> some View {
        LedgerDataTableKeyboard(focus: keyboardFocus, hasRows: !rows.isEmpty,
                                focusChanged: { tableFocused = $0 },
                                navigate: { handleNavigation($0, rows: rows, reveal: reveal) },
                                openSelection: { openSelectedRow(in: rows, fallback: openFallback) })
            .frame(width: 1, height: 1)
    }

    private func tableHeader(rows: [Row], widths: [CGFloat], proxy: ScrollViewProxy?) -> some View {
        VStack(spacing: 0) {
            headerRow(widths: widths)
            DataTableStyle.headerDivider(scheme: scheme, increasedContrast: palette.increasedContrast)
                .frame(height: palette.increasedContrast ? 1 : 0.5)
                .accessibilityHidden(true)
                .background(alignment: .leading) {
                    tableKeyboard(rows: rows) { id in
                        proxy?.scrollTo(ScrollID(table: tableNamespace, row: id))
                    }
                }
        }
        .background(palette.panelSurface)
    }

    private func tableRows(rows rowsToRender: [Row], widths: [CGFloat]) -> some View {
        let indexedRows = rowsToRender.enumerated().map { index, row in
            IndexedRow(id: ScrollID(table: tableNamespace, row: row.id), index: index, row: row)
        }
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(indexedRows) { item in
                dataRow(item.row, index: item.index, total: indexedRows.count, widths: widths)
            }
        }
    }

    private func headerRow(widths: [CGFloat]) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: DataTableStyle.columnSpacing) {
                ForEach(Array(columns.enumerated()), id: \.offset) { index, column in
                    HeaderColumnButton(
                        title: column.title,
                        numeric: column.numeric,
                        sortDirection: sortColumn == index ? (sortAscending ? .ascending : .descending) : nil
                    ) {
                        toggleSort(columnIndex: index, numeric: column.numeric || column.financial)
                    }
                    .frame(width: widths[index], alignment: column.numeric ? .trailing : .leading)
                }
            }
            if openRow != nil { Color.clear.frame(width: rowActionWidth, height: 1) }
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
            rowContent(row, widths: widths, isSelected: isSelected, isHovered: isHovered)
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
    private func rowContent(_ row: Row, widths: [CGFloat], isSelected: Bool, isHovered: Bool) -> some View {
        if let openRow {
            Button {
                select(row)
                openRow(row)
            } label: {
                rowCells(row, widths: widths, isSelected: isSelected, isHovered: isHovered)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(columns.map { $0.cell(row).value }.joined(separator: " · "))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier(rowIdentifier?(row) ?? "", isEnabled: rowIdentifier != nil)
        } else {
            rowCells(row, widths: widths, isSelected: isSelected, isHovered: isHovered)
                .onTapGesture { select(row) }
        }
    }

    private func select(_ row: Row) {
        selectedRow.wrappedValue = row.id
        keyboardFocus.take()
    }

    private func rowCells(_ row: Row, widths: [CGFloat], isSelected: Bool, isHovered: Bool) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: DataTableStyle.columnSpacing) {
                ForEach(Array(columns.enumerated()), id: \.offset) { index, column in
                    cell(row, column: column, leading: index == 0, isSelected: isSelected)
                        .frame(width: widths[index], alignment: column.numeric ? .trailing : .leading)
                }
            }
            if openRow != nil {
                Image(systemName: "chevron.forward")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isHovered ? palette.accent : .secondary)
                    .frame(width: rowActionWidth, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, DataTableStyle.horizontalPadding)
        .padding(.vertical, 7.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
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
    private func cell(_ row: Row, column: LedgerDataColumn<Row>, leading: Bool, isSelected: Bool) -> some View {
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

        if leading && openRow == nil {
            text
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityAction {
                    select(row)
                }
                .accessibilityIdentifier(identifier ?? "", isEnabled: identifier != nil)
        } else if !leading, let identifier {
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
            let cellWidth = ceil(maxCellWidth) + 6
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
                if numeric {
                    sortChevron
                }
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(sortDirection != nil ? palette.accent : (hovering ? .primary : .secondary))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !numeric {
                    sortChevron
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

    private var sortChevron: some View {
        let symbol = switch sortDirection {
        case .ascending: "chevron.up"
        case .descending: "chevron.down"
        case nil: "chevron.up.chevron.down"
        }
        return Image(systemName: symbol)
            .font(.system(size: 8.5, weight: .bold))
            .foregroundStyle(sortDirection == nil ? Color.secondary : palette.accent)
            .opacity(sortDirection != nil || hovering ? 1 : 0)
            .accessibilityHidden(true)
    }
}
