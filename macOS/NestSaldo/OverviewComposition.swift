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
                Text(strings.catalog("catalog.overview.compositionTitle"))
                    .font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                GlassSegmentedPicker(title: strings.catalog("catalog.overview.compositionTitle"), selection: $side,
                                     options: OverviewCompositionSide.allCases,
                                     accessibilityID: "overview-composition-side") {
                    strings.text($0.title)
                }
                if let qualifier = value.qualifier, qualifier != .provisional {
                    Label(strings.text(qualifier), systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if rows.isEmpty {
                    Text(strings.text(.compositionEmpty)).foregroundStyle(.secondary).padding(.vertical, 8)
                } else {
                    CategoryDonutChart(rows: rows, side: side.plotSide, strings: strings, selection: $selection,
                                       showsProvisionalQuality: false, categoryArtwork: DirectoryIcons.assetClassArtwork)
                    DisclosureGroup(isExpanded: $expanded) {
                        CompositionTable(data: .init(rows: rows, strings: strings, showsProvisionalQuality: false),
                                         plot: .init(rows: rows, side: side.plotSide), selection: selection,
                                         categoryArtwork: DirectoryIcons.assetClassArtwork)
                    } label: {
                        Label(strings.catalog("catalog.charts.data"), systemImage: "tablecells")
                    }
                    .disclosureIdentifier("overview-composition-table-toggle")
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
    let plot: CategoryDonutPlot
    let selection: String?
    var accessibilityPrefix = "overview-composition"
    var categoryArtwork: ((String) -> EntityIcon.Artwork)? = nil
    @Environment(\.themePalette) private var palette

    private struct RowBounds: PreferenceKey {
        static var defaultValue: [String: [Anchor<CGRect>]] { [:] }

        static func reduce(value: inout [String: [Anchor<CGRect>]], nextValue: () -> [String: [Anchor<CGRect>]]) {
            value.merge(nextValue(), uniquingKeysWith: +)
        }
    }

    var body: some View {
        let colors = Dictionary(uniqueKeysWithValues: plot.slices.enumerated().map { ($0.element.id, $0.offset) })
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 0) {
                GridRow {
                    heading(0, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    heading(1, alignment: .trailing)
                    heading(2, alignment: .trailing)
                    Color.clear.frame(width: 24, height: 1).accessibilityHidden(true)
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(data.rows) { row in
                    GridRow {
                        category(row, color: colors[row.id].map(palette.donutSeries))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        number(row.hoverValue(data.strings), heading: data.headings[1], id: "amount-" + row.id,
                               help: row.amount?.exactDescription)
                        number(data.share(row), heading: data.headings[2], id: "share-" + row.id)
                    }
                    .padding(.vertical, 6)
                    .anchorPreference(key: RowBounds.self, value: .bounds) { [row.id: [$0]] }
                    if row.id != data.rows.last?.id {
                        Divider().opacity(0.6).gridCellUnsizedAxes(.horizontal)
                    }
                }
            }
            .backgroundPreferenceValue(RowBounds.self) { anchors in
                GeometryReader { geometry in
                    ForEach(data.rows.enumerated(), id: \.element.id) { index, row in
                        if let cells = anchors[row.id] {
                            let bounds = cells.reduce(CGRect.null) { $0.union(geometry[$1]) }
                            Color.clear
                                .frame(width: geometry.size.width, height: bounds.height)
                                .themedSelection(selection == row.id)
                                .alternatingDataRow(index)
                                .position(x: geometry.size.width / 2, y: bounds.midY)
                        }
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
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
            .overlay(alignment: .topTrailing) { copyButton }
            Text(data.strings.catalog("catalog.overview.composition.shareBasis"))
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
    }

    private var copyButton: some View {
        let title = data.strings.catalog("catalog.charts.copyData")
        return Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(data.tsv, forType: .string)
        } label: {
            Label(title, systemImage: "document.on.document").labelStyle(.iconOnly)
        }
        .controlSize(.small)
        .help(title)
        .accessibilityIdentifier(accessibilityPrefix + "-copy")
    }

    private func accessibleValues(_ row: FinancialChartRow) -> String {
        let strings = data.strings
        let amount = row.amount?.display(strings) ?? strings.text(.unavailable)
        let share = row.shareRatio == nil ? strings.text(.unavailable) : data.share(row)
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

    private func category(_ row: FinancialChartRow, color: Color?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            if let color {
                Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
            } else {
                Circle().strokeBorder(.secondary, lineWidth: 1).frame(width: 8, height: 8).accessibilityHidden(true)
            }
            if let categoryArtwork {
                EntityIcon(artwork: categoryArtwork(row.id), size: 18)
            }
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

    private func number(_ value: String, heading: String, id: String, help: String? = nil) -> some View {
        Text(value)
            .monospacedDigit()
            .fixedSize(horizontal: true, vertical: false)
            .help(help ?? value)
            .accessibilityLabel(heading)
            .accessibilityValue(value)
            .accessibilityIdentifier(accessibilityPrefix + "-" + id)
    }
}

struct OverviewAllocation: View {
    let overview: Overview
    let strings: AppLocalization
    @Binding var expanded: Bool
    @Binding var tableExpanded: Bool
    @Binding var selected: String?
    let openAccount: (String) -> Void
    let openInvestments: (String) -> Void

    var body: some View {
        SectionPanel {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 12) {
                    diagram
                    coverage
                    if !overview.assetComposition.paths.isEmpty {
                        DisclosureGroup(isExpanded: $tableExpanded) {
                            pathTable
                        } label: {
                            Text(strings.catalog("catalog.overview.accountPaths"))
                        }
                        .disclosureIdentifier("overview-allocation-paths")
                    }
                }
                .padding(.top, 12)
            } label: {
                Text(strings.catalog("catalog.overview.allocationTitle"))
                    .font(.title3.weight(.semibold))
            }
            .disclosureIdentifier("overview-allocation-toggle")
        }
    }

    private var diagram: some View {
        let nodes = flowNodes
        let data = AssetSankeyData(nodes: nodes, currency: overview.currency, disambiguateWithEntityID: false)
        let node = selected.flatMap { id in nodes.first { $0.id == id } }
        return VStack(alignment: .leading, spacing: 10) {
            Text(strings.catalog("catalog.overview.flowHint")).font(.caption).foregroundStyle(.secondary)
            AssetSankeyChart(data: data, strings: strings, selection: $selected)
            if let node, node.level == .account {
                HStack {
                    Button(strings.text(.labeledValue, strings.history("openAccount"), node.label)) { openAccount(node.entityID) }
                        .accessibilityIdentifier("overview-allocation-open-account")
                    if overview.holdingLabels?.contains(where: { $0.accountId == node.entityID }) == true {
                        Button(strings.text(.investmentAssets)) { openInvestments(node.entityID) }
                            .accessibilityIdentifier("overview-allocation-open-investments")
                    }
                }
            }
        }
        .onChange(of: nodes.map(\.id), initial: true) {
            if let selected, !nodes.contains(where: { $0.id == selected }) { self.selected = nil }
        }
    }

    private var flowNodes: [AssetFlowNode] {
        let composition = overview.assetComposition
        let source = composition.nodes ?? []
        let pathsByAccountName = Dictionary(grouping: composition.paths, by: \.accountName)
        let institutionNames = Dictionary(source.filter { $0.kind == "institution" }.map {
            ($0.id, institutionLabel($0.label ?? ""))
        }, uniquingKeysWith: { first, _ in first })
        let state: ChartValueState = overview.displayValuation.assets.total == nil ? .knownSubtotal : .verified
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
                if accountIDs.count > 1, let institution = item.parentId.flatMap({ institutionNames[$0] }) {
                    label = strings.text(.joinedDetails, name, institution)
                } else {
                    label = name
                }
            default:
                return nil
            }
            return AssetFlowNode(id: item.id, parentID: item.parentId, level: level, entityID: item.key,
                                 label: label, amount: item.amount, state: state)
        }
    }

    private var pathTable: some View {
        VStack(alignment: .leading, spacing: 0) {
            AlternatingRows(overview.assetComposition.paths) { path in
                Button { openAccount(path.accountId) } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(path.accountName).font(.callout.weight(.medium))
                            Text(strings.text(.joinedDetails, strings.text(path.classLabel),
                                              institutionLabel(path.institutionName)))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .help(strings.text(.joinedDetails, path.accountName, institutionLabel(path.institutionName)))
                        Spacer(minLength: 4)
                        Text(MoneyText.format(path.amount, currency: overview.currency, strings: strings))
                            .monospacedDigit().fixedSize()
                        Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("composition-\(path.accountId)-\(path.assetClass)")
                Divider()
            }
        }
        .chartDataCopy(strings) {
            overview.assetComposition.paths.map { path in
                [path.accountName, strings.text(path.classLabel), institutionLabel(path.institutionName),
                 MoneyText.format(path.amount, currency: overview.currency, strings: strings)]
            }
        }
    }

    @ViewBuilder
    private var coverage: some View {
        let composition = overview.assetComposition
        let notes = [
            composition.zeroCount > 0 ? (composition.zeroCount == 1 ? strings.text(.zeroValue) :
                strings.text(.zeroValues, strings.count(composition.zeroCount))) : nil,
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
