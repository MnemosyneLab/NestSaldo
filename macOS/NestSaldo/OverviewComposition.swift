import AppKit
import SwiftUI

struct OverviewComposition: View {
    let overview: Overview
    let strings: AppLocalization
    @Binding var side: OverviewCompositionSide
    @State private var selection: String?
    @State private var expanded = false

    var body: some View {
        let value = side.value(overview)
        let rows = side.categories(overview).map { $0.row(side: side, currency: overview.currency, strings: strings) }
        SectionPanel {
            VStack(alignment: .leading, spacing: 11) {
                ChartHeader(title: strings.catalog("catalog.overview.compositionTitle")) {
                    GlassSegmentedPicker(title: strings.catalog("catalog.overview.compositionTitle"), selection: $side,
                                         options: OverviewCompositionSide.allCases,
                                         accessibilityID: "overview-composition-side") {
                        strings.text($0.title)
                    }
                }
                if let qualifier = value.qualifier, qualifier != .provisional {
                    Label(strings.text(qualifier), systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if rows.isEmpty {
                    PanelEmptyState(title: strings.text(.compositionEmpty), symbol: "chart.pie")
                } else {
                    CategoryDonutChart(rows: rows, side: side.plotSide, strings: strings, selection: $selection,
                                       showsProvisionalQuality: false, categoryArtwork: DirectoryIcons.assetClassArtwork)
                    let tableData = OverviewCompositionTableData(rows: rows, strings: strings, showsProvisionalQuality: false)
                    ChartDataDisclosure(isExpanded: $expanded, accessibilityID: "overview-composition-table-toggle") {
                        Label(strings.catalog("catalog.charts.data"), systemImage: "tablecells")
                    } accessory: {
                        ChartCopyButton(title: strings.catalog("catalog.charts.copyData"),
                                        accessibilityID: "overview-composition-copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(tableData.tsv, forType: .string)
                            return true
                        }
                    } content: {
                        CompositionTable(data: tableData,
                                         selection: selection,
                                         showsCopyButton: false,
                                         categoryArtwork: DirectoryIcons.assetClassArtwork)
                    }
                }
            }
        }
        .onChange(of: side) { selection = nil }
        .onChange(of: rows.map(\.id)) {
            if let selection, !rows.contains(where: { $0.id == selection }) { self.selection = nil }
        }
    }
}

struct CompositionTable: View {
    let data: OverviewCompositionTableData
    let selection: String?
    var accessibilityPrefix = "overview-composition"
    var showsCopyButton = true
    let categoryArtwork: (String) -> EntityIcon.Artwork

    @State private var hoveredRowID: String?
    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct RowBounds: PreferenceKey {
        static var defaultValue: [String: [Anchor<CGRect>]] { [:] }

        static func reduce(value: inout [String: [Anchor<CGRect>]], nextValue: () -> [String: [Anchor<CGRect>]]) {
            value.merge(nextValue(), uniquingKeysWith: +)
        }
    }

    private struct HeaderBounds: PreferenceKey {
        static var defaultValue: [Anchor<CGRect>] { [] }

        static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
            value.append(contentsOf: nextValue())
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsCopyButton {
                HStack {
                    Spacer(minLength: 0)
                    copyButton
                }
            }
            DataTableCard {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: DataTableStyle.columnSpacing, verticalSpacing: 0) {
                    GridRow {
                        heading(0, alignment: .leading)
                            .padding(.leading, DataTableStyle.horizontalPadding)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        heading(1, alignment: .trailing)
                        heading(2, alignment: .trailing)
                            .padding(.trailing, DataTableStyle.horizontalPadding)
                    }
                    .padding(.vertical, 8)
                    .anchorPreference(key: HeaderBounds.self, value: .bounds) { [$0] }

                    Rectangle()
                        .fill(DataTableStyle.headerDivider(scheme: scheme, increasedContrast: palette.increasedContrast))
                        .frame(height: palette.increasedContrast ? 1 : 0.5)
                        .gridCellUnsizedAxes(.horizontal)
                        .accessibilityHidden(true)

                    ForEach(Array(data.rows.enumerated()), id: \.element.id) { index, row in
                        GridRow {
                            category(row)
                                .padding(.leading, DataTableStyle.horizontalPadding)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            number(row.hoverValue(data.strings), heading: data.headings[1], id: "amount-" + row.id,
                                   financial: true, help: row.amount?.exactDescription)
                            number(data.share(row), heading: data.headings[2], id: "share-" + row.id)
                                .padding(.trailing, DataTableStyle.horizontalPadding)
                        }
                        .padding(.vertical, 7.5)
                        .anchorPreference(key: RowBounds.self, value: .bounds) { [row.id: [$0]] }
                        .onHover { hovering in
                            if hovering {
                                hoveredRowID = row.id
                            } else if hoveredRowID == row.id {
                                hoveredRowID = nil
                            }
                        }

                        if index < data.rows.count - 1 {
                            Rectangle()
                                .fill(DataTableStyle.rowDivider(scheme: scheme, increasedContrast: palette.increasedContrast))
                                .frame(height: palette.increasedContrast ? 1 : 0.5)
                                .padding(.horizontal, DataTableStyle.horizontalPadding)
                                .gridCellUnsizedAxes(.horizontal)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .backgroundPreferenceValue(HeaderBounds.self) { anchors in
                    GeometryReader { geometry in
                        if !anchors.isEmpty {
                            let bounds = anchors.reduce(CGRect.null) { $0.union(geometry[$1]) }
                            DataTableStyle.headerBackground(scheme: scheme)
                                .frame(width: geometry.size.width, height: bounds.height)
                                .position(x: geometry.size.width / 2, y: bounds.midY)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .backgroundPreferenceValue(RowBounds.self) { anchors in
                    GeometryReader { geometry in
                        ForEach(Array(data.rows.enumerated()), id: \.element.id) { index, row in
                            if let cells = anchors[row.id] {
                                let bounds = cells.reduce(CGRect.null) { $0.union(geometry[$1]) }
                                let isSelected = selection == row.id
                                let isHovered = hoveredRowID == row.id
                                ZStack(alignment: .leading) {
                                    rowFill(index: index, isSelected: isSelected, isHovered: isHovered)
                                    if isSelected {
                                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                            .fill(palette.accent)
                                            .frame(width: 3)
                                            .padding(.vertical, 4)
                                            .padding(.leading, 3)
                                    }
                                    if isSelected && palette.increasedContrast {
                                        Rectangle()
                                            .strokeBorder(palette.selectionOutline, lineWidth: 1)
                                    }
                                }
                                .frame(width: geometry.size.width, height: bounds.height)
                                .position(x: geometry.size.width / 2, y: bounds.midY)
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
                            }
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .accessibilityRepresentation {
                VStack {
                    ForEach(Array(data.headings.enumerated()), id: \.offset) { index, title in
                        Text(title)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(title)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier(accessibilityPrefix + "-heading-\(index)")
                    }
                    ForEach(data.rows) { row in
                        Color.clear
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(row.label + " · " + accessibleValues(row))
                            .accessibilityIdentifier(accessibilityPrefix + "-row-" + row.id)
                            .accessibilityAddTraits(selection == row.id ? .isSelected : [])
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(data.strings.catalog("catalog.overview.compositionTitle"))
                .accessibilityIdentifier(accessibilityPrefix + "-table")
            }
            if data.rows.contains(where: { $0.state == .missing || $0.state == .partial || $0.state == .knownSubtotal }) {
                Text(data.strings.catalog("catalog.overview.composition.shareBasis"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func rowFill(index: Int, isSelected: Bool, isHovered: Bool) -> some View {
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

    private var copyButton: some View {
        ChartCopyButton(title: data.strings.catalog("catalog.charts.copyData"),
                        accessibilityID: accessibilityPrefix + "-copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(data.tsv, forType: .string)
            return true
        }
    }

    private func accessibleValues(_ row: FinancialChartRow) -> String {
        let strings = data.strings
        let amount = row.amount?.display(strings) ?? strings.text(.unavailable)
        let share = row.shareText(strings) ?? strings.text(.unavailable)
        return [strings.text(.labeledValue, data.headings[1], amount),
                strings.text(.labeledValue, data.headings[2], share),
                data.quality(row)].compactMap { $0 }.joined(separator: " · ")
    }

    private func heading(_ index: Int, alignment: HorizontalAlignment) -> some View {
        Text(data.headings[index])
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .fixedSize(horizontal: true, vertical: false)
            .gridColumnAlignment(alignment)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(accessibilityPrefix + "-heading-\(index)")
    }

    private func category(_ row: FinancialChartRow) -> some View {
        HStack(alignment: .center, spacing: 7) {
            EntityIcon(artwork: categoryArtwork(row.id), size: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.label).fixedSize(horizontal: false, vertical: true)
                if row.state != .verified, let quality = data.quality(row) {
                    Text(quality)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func number(_ value: String, heading: String, id: String, financial: Bool = false,
                        help: String? = nil) -> some View {
        Group {
            if financial {
                FinancialValueText(value, role: .body, help: help ?? value)
            } else {
                Text(value)
                    .monospacedDigit()
                    .help(help ?? value)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(heading)
        .accessibilityValue(value)
        .accessibilityIdentifier(accessibilityPrefix + "-" + id)
    }
}

struct OverviewAllocation: View {
    let overview: Overview
    let strings: AppLocalization
    @Binding var tableExpanded: Bool
    @Binding var selected: String?
    let openAccount: (String) -> Void
    let openInvestments: (String) -> Void

    var body: some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 12) {
                Text(strings.catalog("catalog.overview.allocationTitle"))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                diagram
                coverage
                if !overview.assetComposition.paths.isEmpty {
                    let columns = pathColumns
                    ChartDataDisclosure(isExpanded: $tableExpanded, accessibilityID: "overview-allocation-paths") {
                        Text(strings.catalog("catalog.overview.accountPaths"))
                    } accessory: {
                        ChartCopyButton(title: strings.catalog("catalog.charts.copyData")) {
                            let rows = overview.assetComposition.paths.map { path in columns.map { $0.export(path) } }
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(ChartDataExport.tabSeparated(rows), forType: .string)
                            return true
                        }
                    } content: {
                        LedgerDataTable(rows: overview.assetComposition.paths, columns: columns.map(\.tableColumn),
                                        accessibilityID: "overview-allocation-path-table",
                                        rowIdentifier: { "composition-\($0.accountId)-\($0.assetClass)" },
                                        openRow: { openAccount($0.accountId) })
                    }
                }
            }
        }
    }

    private var diagram: some View {
        let nodes = flowNodes
        let data = AssetSankeyData(nodes: nodes, currency: overview.currency, disambiguateWithEntityID: false)
        let node = selected.flatMap { id in nodes.first { $0.id == id } }
        return VStack(alignment: .leading, spacing: 10) {
            AssetSankeyChart(data: data, strings: strings, selection: $selected)
            if let node, node.level == .account {
                SectionPanel(style: .inset) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(node.label).font(.subheadline.weight(.semibold))
                            Spacer(minLength: 4)
                            FinancialValueText(data.rowsByID[node.id]?.amount, strings: strings)
                            Button(strings.catalog("catalog.clear"), systemImage: "xmark") { selected = nil }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .foregroundStyle(.secondary)
                                .help(strings.catalog("catalog.clear"))
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) { accountActions(node) }
                            VStack(alignment: .leading, spacing: 6) { accountActions(node) }
                        }
                    }
                }
            }
        }
        .onChange(of: nodes.map(\.id), initial: true) {
            if let selected, !nodes.contains(where: { $0.id == selected }) { self.selected = nil }
        }
    }

    @ViewBuilder private func accountActions(_ node: AssetFlowNode) -> some View {
        Button(strings.history("openAccount")) { openAccount(node.entityID) }
            .buttonStyle(.link)
            .accessibilityIdentifier("overview-allocation-open-account")
        if overview.holdingLabels?.contains(where: { $0.accountId == node.entityID }) == true {
            Button(strings.text(.investmentAssets)) { openInvestments(node.entityID) }
                .buttonStyle(.link)
                .accessibilityIdentifier("overview-allocation-open-investments")
        }
    }

    private var flowNodes: [AssetFlowNode] {
        let composition = overview.assetComposition
        let source = composition.nodes ?? []
        let pathsByAccountName = Dictionary(grouping: composition.paths, by: \.accountName)
        let institutionNames = Dictionary(source.filter { $0.kind == "institution" }.map {
            ($0.id, institutionLabel($0.label ?? ""))
        }, uniquingKeysWith: { first, _ in first })
        let overall = overview.displayValuation.assets.chartState
        return source.compactMap { item in
            let level: AssetFlowNode.Level
            let label: String
            switch item.kind {
            case "total":
                level = .total
                label = strings.text(.assets)
            case "assetClass":
                level = .assetClass
                label = strings.text(AssetComposition.classLabel(item.key))
            case "institution":
                level = .institution
                label = institutionLabel(item.label ?? "")
            case "account":
                level = .account
                let name = item.label ?? strings.text(.genericAccount)
                let accountIDs = Set((pathsByAccountName[name] ?? []).map(\.accountId))
                label = disambiguatedAccountName(name, institution: item.parentId.flatMap { institutionNames[$0] },
                                                 hasDuplicateName: accountIDs.count > 1)
            default:
                return nil
            }
            let state = level == .total ? overall : flowState(provisional: item.provisional)
            return AssetFlowNode(id: item.id, parentID: item.parentId, level: level, entityID: item.key,
                                 label: label, amount: item.amount, shareRatio: item.shareRatio, state: state)
        }
    }

    private func flowState(provisional: Bool?) -> ChartValueState {
        let overall = overview.displayValuation.assets.chartState
        if overall == .knownSubtotal || overall == .missing { return overall }
        return provisional.map { $0 ? .provisional : .verified } ?? overall
    }

    private var pathColumns: [ChartColumnDescriptor<AssetComposition.Path>] {
        [
            .init(.init(strings.text(.genericAccount), text: { $0.accountName })),
            .init(.init(strings.catalog("catalog.sankey.class"), text: { strings.text($0.classLabel) })),
            .init(.init(strings.ledger("institution"), text: { institutionLabel($0.institutionName) })),
            .init(.init(strings.catalog("catalog.overview.composition.amount"), numeric: true, financial: true, cell: { path in
                .init(MoneyText.format(path.amount, currency: overview.currency, strings: strings),
                      help: path.amount + " " + overview.currency,
                      rawSortValue: .decimal(path.amount))
            })),
            .init(.init(strings.catalog("catalog.charts.quality"), text: { path in
                strings.text(flowState(provisional: path.provisional).label)
            }))
        ]
    }

    @ViewBuilder
    private var coverage: some View {
        let composition = overview.assetComposition
        let notes = [
            composition.missingCount > 0 ? (composition.missingCount == 1 ? strings.text(.missingAssetValue) :
                strings.text(.missingAssetValues, strings.count(composition.missingCount))) : nil,
            composition.negative != "0" ? strings.catalog("catalog.overview.negativeFlow",
                MoneyText.format(composition.negative, currency: overview.currency, strings: strings)) : nil,
        ].compactMap { $0 }
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(notes, id: \.self) { Text($0) }
            }
            .font(.caption).foregroundStyle(.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(notes.joined(separator: " · "))
            .accessibilityIdentifier("composition-coverage")
        }
    }

    private func institutionLabel(_ name: String) -> String {
        name.isEmpty ? strings.text(.unassignedInstitution) : name
    }
}
