import SwiftUI

struct WealthConcentrationView: View {
    private enum Grouping: String, CaseIterable { case classes, assets }

    let day: WealthHistoryDay
    let strings: AppLocalization
    @State private var grouping = Grouping.classes
    @State private var selected: String?
    @State private var drill: String?
    @State private var hover: ChartHover?
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let data = day.assetConcentration {
                content(data)
            } else {
                SectionPanel {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(copy("title")).font(.headline).accessibilityAddTraits(.isHeader)
                        Text(copy("noDetails")).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .accessibilityIdentifier("history-concentration")
        .onChange(of: day.date) { reset() }
        .onChange(of: grouping) { reset() }
    }

    private func content(_ data: WealthHistoryConcentration) -> some View {
        let leaves = Dictionary(uniqueKeysWithValues: data.leaves.map { ($0.id, $0) })
        let groups = grouping == .classes ? data.classes : data.assets
        let branch = groups.first { $0.id == drill }
        let group = groups.first { $0.id == selected }
        let children = branch?.leafIds.compactMap { leaves[$0] }
        let rows = children.map { $0.map(leafRow) } ?? groups.map { groupRow($0, leaves: leaves) }
        let classes = children.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.id, $0.assetClass) }) }
            ?? Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0.assetClass) })
        let entries = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        let shares = ChartDataColumn(title: strings.catalog("catalog.overview.composition.share"),
                                     values: entries.compactMapValues { $0.shareRatio.map { MoneyText.ratio($0, strings: strings) } },
                                     sortValues: entries.compactMapValues { LedgerDataSortValue.decimal($0.shareRatio) })
        return ChartPanel(title: copy("title"), rows: rows, strings: strings,
                          suppliedSelection: $selected, dataColumns: [shares], headerControls: AnyView(picker)) { _ in
            VStack(alignment: .leading, spacing: 8) {
                coverage(data)
                if let branch {
                    HStack(spacing: 6) {
                        Button(copy("back")) { changeBranch(nil) }
                            .buttonStyle(.link)
                        Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.secondary)
                        Text(groupTitle(branch, leaves: leaves)).font(.callout.weight(.semibold))
                    }
                }
                if rows.contains(where: { ($0.coordinate ?? 0) > 0 }) {
                    treemap(rows, classes: classes, entries: entries,
                            drillableIDs: branch == nil ? Set(groups.map(\.id)) : [])
                } else {
                    Text(copy("empty")).foregroundStyle(.secondary).padding(.vertical, 8)
                }
                if let selected, let entry = entries[selected] {
                    selectedDetail(entry, drillID: branch == nil ? group?.id : nil)
                }
            }
        }
    }

    private func selectedDetail(_ entry: FinancialChartRow, drillID: String?) -> some View {
        SectionPanel(style: .inset) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 10) {
                    selectedReadout(entry).fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 12)
                    drillButton(drillID)
                    clearSelectionButton
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        selectedReadout(entry)
                        Spacer(minLength: 4)
                        clearSelectionButton
                    }
                    drillButton(drillID)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var clearSelectionButton: some View {
        Button(strings.catalog("catalog.clear"), systemImage: "xmark") { selected = nil }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(strings.catalog("catalog.clear"))
    }

    private func selectedReadout(_ row: FinancialChartRow) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(row.label).font(.callout.weight(.semibold))
            HStack(spacing: 8) {
                FinancialValueText(row.amount, strings: strings, role: .rowMedium)
                if let share = row.shareText(strings) {
                    Text(share).monospacedDigit()
                }
                if row.state != .verified {
                    Text(row.qualityText(strings))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func drillButton(_ id: String?) -> some View {
        if let id {
            Button {
                changeBranch(id)
            } label: {
                HStack(spacing: 4) {
                    Text(copy("drill"))
                    Image(systemName: "chevron.forward")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
            .accessibilityIdentifier("history-concentration-drill")
        }
    }

    private var picker: some View {
        GlassSegmentedPicker(title: copy("title"), selection: $grouping, options: Grouping.allCases,
                             accessibilityID: "history-concentration-grouping") { copy($0.rawValue) }
    }

    private func treemap(_ rows: [FinancialChartRow], classes: [String: String],
                         entries: [String: FinancialChartRow], drillableIDs: Set<String>) -> some View {
        GeometryReader { geometry in
            let layout = AssetTreemapLayout(values: rows.compactMap { row in
                row.coordinate.map { (row.id, $0) }
            }, size: geometry.size)
            ZStack(alignment: .topLeading) {
                ForEach(layout.tiles) { tile in
                    if let row = entries[tile.id] {
                        rectangle(tile, row: row, classKey: classes[tile.id] ?? "")
                            .transition(.opacity)
                    }
                }
                Color.clear.contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard case .active(let location) = phase,
                              let id = layout.hit(at: location), let entry = entries[id] else {
                            hover = nil
                            return
                        }
                        hover = ChartHover(detail: detail(entry), location: location)
                    }
                    .gesture(SpatialTapGesture().onEnded { event in
                        let id = layout.hit(at: event.location)
                        if let id, selected == id, drillableIDs.contains(id) {
                            changeBranch(id)
                        } else {
                            selected = id == selected ? nil : id
                        }
                    })
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: rows.map(\.id))
            .chartHoverCard(hover)
        }
        .frame(height: 250)
        .accessibilityHidden(true)
        .accessibilityIdentifier("history-concentration-treemap")
    }

    private func rectangle(_ tile: AssetTreemapLayout.Tile, row: FinancialChartRow, classKey: String) -> some View {
        let bounds = tile.bounds
        let isHovered = hover?.detail.id == row.id
        let isSelected = selected == row.id
        let tint = palette.categorySeries(AllocationClassStyle.index(classKey))
        let normal = palette.scheme == .dark ? 0.28 : 0.34
        let hoverFill = palette.scheme == .dark ? 0.42 : 0.48
        let selectedFill = palette.scheme == .dark ? 0.50 : 0.56
        let fill: Double = if palette.increasedContrast {
            isSelected ? 0.42 : isHovered ? 0.32 : 0.19
        } else {
            isSelected ? selectedFill : isHovered ? hoverFill : normal
        }
        let strokeColor: Color = isSelected ? palette.selectionOutline
            : isHovered ? tint.opacity(palette.scheme == .dark ? 0.95 : 0.90) : tint.opacity(0.65)
        let strokeWidth: CGFloat = isSelected ? (palette.increasedContrast ? 2.5 : 2.0)
            : isHovered ? 1.5 : 0.75
        let insetWidth = max(1, bounds.width - 3)
        let insetHeight = max(1, bounds.height - 3)
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return ZStack(alignment: .topLeading) {
            shape.fill(palette.panelSurface)
            shape.fill(tint.opacity(fill))
            shape.strokeBorder(strokeColor, lineWidth: strokeWidth)
            if let metrics = AssetTreemapLabelMetrics(tile: CGSize(width: insetWidth, height: insetHeight)) {
                AssetTreemapTileLabel(name: row.label,
                                      share: row.shareRatio.map { MoneyText.ratio($0, strings: strings) },
                                      metrics: metrics)
                    .foregroundStyle(palette.chartText)
                    .padding(metrics.inset)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: insetWidth, height: insetHeight)
        .clipShape(shape)
        .position(x: bounds.midX, y: bounds.midY)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isSelected)
    }

    @ViewBuilder private func coverage(_ data: WealthHistoryConcentration) -> some View {
        let notes = [
            data.missingCount > 0 ? coverageMessage("missing", count: data.missingCount) : nil,
            data.negative != "0" ? strings.history("concentration.negative",
                MoneyText.format(data.negative, currency: day.currency, strings: strings)) : nil,
        ].compactMap { $0 }
        ForEach(notes, id: \.self) { note in
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func coverageMessage(_ key: String, count: Int) -> String {
        strings.history("concentration." + key + (count == 1 ? ".one" : ""), strings.count(count))
    }

    private func groupTitle(_ group: WealthHistoryConcentration.Group, leaves: [String: WealthHistoryConcentration.Leaf]) -> String {
        if grouping == .classes { return strings.assetClass(group.assetClass) }
        guard let first = group.leafIds.first.flatMap({ leaves[$0] }), first.kind != "holding" else { return group.label }
        return leafTitle(first)
    }

    private func groupRow(_ group: WealthHistoryConcentration.Group, leaves: [String: WealthHistoryConcentration.Leaf]) -> FinancialChartRow {
        let children = group.leafIds.compactMap { leaves[$0] }
        let exact: String? = if group.amount != "0" { group.amount }
            else if children.count == 1 { children.first?.amount }
            else if group.missingCount == 0 && children.allSatisfy({ $0.amount == "0" }) { "0" }
            else { nil }
        let amount = exact.map { Money(amount: $0, currency: day.currency) }
        let state = ChartValueState.valuation(hasAmount: amount != nil, missingCount: group.missingCount,
                                              provisionalCount: group.provisionalCount)
        return .init(id: group.id, label: groupTitle(group, leaves: leaves), amount: amount, state: state,
                     shareRatio: amount == nil || exact?.hasPrefix("-") == true || group.ratio.isEmpty ? nil : group.ratio,
                     hasProvisionalValue: amount != nil && group.provisionalCount > 0)
    }

    private func leafTitle(_ leaf: WealthHistoryConcentration.Leaf) -> String {
        switch leaf.kind {
        case "cash": strings.text(.joinedDetails, leaf.account, strings.history("currencyCash", leaf.currency))
        case "balance": strings.text(.joinedDetails, leaf.account, leaf.currency)
        default: strings.text(.joinedDetails, leaf.label, leaf.account)
        }
    }

    private func leafRow(_ leaf: WealthHistoryConcentration.Leaf) -> FinancialChartRow {
        .init(id: leaf.id, label: leafTitle(leaf), amount: leaf.amount.map { Money(amount: $0, currency: day.currency) },
              state: leaf.amount == nil ? .missing : leaf.provisional ? .provisional : .verified, shareRatio: leaf.ratio)
    }

    private func detail(_ row: FinancialChartRow) -> ChartHoverDetail {
        let rows = row.shareText(strings).map {
            [ChartHoverDetail.Row(strings.catalog("catalog.overview.composition.share"), $0)]
        } ?? []
        return .init(id: row.id, title: row.label, primary: row.amount.map { .init($0.display(strings)) }, rows: rows,
                     status: row.state == .verified ? nil
                         : .init(row.qualityText(strings), tone: row.state == .missing ? .neutral : .warning))
    }

    private func copy(_ key: String) -> String { strings.history("concentration." + key) }

    private func changeBranch(_ id: String?) {
        drill = id
        selected = nil
        hover = nil
    }

    private func reset() { changeBranch(nil) }
}

struct AssetTreemapTileLabel: View {
    let name: String
    let share: String?
    let metrics: AssetTreemapLabelMetrics

    var body: some View {
        ViewThatFits(in: [.horizontal, .vertical]) {
            if let share, metrics.hasShareHeight(for: metrics.nameSize) {
                titleAndShare(share, titleSize: metrics.nameSize)
            }
            if let share, let compact = metrics.compactNameSize, metrics.hasShareHeight(for: compact) {
                titleAndShare(share, titleSize: compact)
            }
            fullTitle(size: metrics.nameSize)
            if let compact = metrics.compactNameSize {
                fullTitle(size: compact)
            }
            title(size: metrics.nameSize).lineLimit(metrics.fallbackLines).truncationMode(.tail)
        }
        .frame(width: metrics.content.width, height: metrics.content.height, alignment: .topLeading)
    }

    private func title(size: CGFloat) -> Text {
        Text(verbatim: name).font(.system(size: size, weight: .semibold))
    }

    private func fullTitle(size: CGFloat) -> some View {
        title(size: size).fixedSize(horizontal: false, vertical: true)
            .frame(width: metrics.content.width, alignment: .leading)
    }

    private func titleAndShare(_ value: String, titleSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            fullTitle(size: titleSize)
            Text(verbatim: value)
                .font(.system(size: metrics.shareSize(for: titleSize), weight: .medium)).monospacedDigit()
                .fixedSize()
        }
    }
}
