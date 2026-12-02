import SwiftUI

struct OverviewComposition: View {
    let overview: Overview
    let strings: AppLocalization
    @Binding var side: OverviewCompositionSide
    @State private var selection: String?

    var body: some View {
        let value = side.value(overview)
        let items = side.items(overview)
        let rows = items.map { item in
            FinancialChartRow(id: item.key, label: label(item),
                              amount: Money(amount: item.amount, currency: overview.currency))
        }
        SectionPanel {
            VStack(alignment: .leading, spacing: 11) {
                Text(strings.catalog("catalog.overview.compositionTitle"))
                    .font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Picker(strings.catalog("catalog.overview.compositionTitle"), selection: $side) {
                    ForEach(OverviewCompositionSide.allCases, id: \.self) { side in
                        Text(strings.text(side.title)).tag(side)
                    }
                }
                .pickerStyle(.segmented).labelsHidden()
                .accessibilityIdentifier("overview-composition-side")
                if let qualifier = value.qualifier {
                    Label(strings.text(qualifier), systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if rows.isEmpty {
                    Text(strings.text(.compositionEmpty)).foregroundStyle(.secondary).padding(.vertical, 8)
                } else {
                    // Liabilities here use the Go debt magnitude, like the current
                    // summary. The chart shows their distribution within debt.
                    CategoryDonutChart(rows: rows, side: .assets, strings: strings, selection: $selection)
                    DisclosureGroup(strings.catalog("catalog.charts.data")) {
                        VStack(spacing: 0) {
                            ForEach(rows) { row in
                                LabeledContent(row.label, value: row.hoverValue(strings))
                                    .monospacedDigit()
                                    .padding(.horizontal, 6).padding(.vertical, 4)
                                    .themedSelection(selection == row.id)
                                    .accessibilityElement(children: .combine)
                            }
                        }
                        .chartDataCopy(strings) { rows.map { [$0.label, $0.hoverValue(strings)] } }
                    }
                }
            }
        }
        .onChange(of: side) { selection = nil }
    }

    private func label(_ item: OverviewBreakdown) -> String {
        if side == .assets { return strings.text(AssetComposition.classLabel(item.key)) }
        let localized = strings.account("type." + item.key)
        return localized == "catalog.account.type." + item.key ? strings.text(.assetOther) : localized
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
                                .accessibilityIdentifier("overview-allocation-paths")
                        }
                    }
                }
                .padding(.top, 12)
            } label: {
                Text(strings.catalog("catalog.overview.allocationTitle"))
                    .font(.title3.weight(.semibold))
                    .accessibilityIdentifier("overview-allocation-toggle")
            }
        }
    }

    private var diagram: some View {
        let nodes = flowNodes
        let data = AssetSankeyData(nodes: nodes, currency: overview.currency, disambiguateWithEntityID: false)
        let node = selected.flatMap { id in nodes.first { $0.id == id } }
        return VStack(alignment: .leading, spacing: 10) {
            Text(strings.catalog("catalog.overview.flowHint")).font(.caption).foregroundStyle(.secondary)
            AssetSankeyChart(data: data, strings: strings, selection: $selected, formatsMoney: true)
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
            ForEach(overview.assetComposition.paths) { path in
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
