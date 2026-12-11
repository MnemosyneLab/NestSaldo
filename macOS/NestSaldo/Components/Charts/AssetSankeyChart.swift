import AppKit
import SwiftUI

struct AssetSankeyChart: View {
    let data: AssetSankeyData
    let strings: AppLocalization
    @Binding var selection: String?
    @Environment(\.themePalette) private var palette
    @State private var viewportWidth: CGFloat = AssetSankeyLayout.width

    @State private var position = ScrollPosition()
    @State private var visibleRect = CGRect.zero
    @State private var hover: ChartHover?

    private var headers: [String] {
        [strings.text(.assets), strings.catalog("catalog.sankey.class"),
         strings.catalog("catalog.ledger.institution"), strings.text(.genericAccount)]
    }

    var body: some View {
        let width = max(AssetSankeyLayout.width, viewportWidth - 12)
        let layout = AssetSankeyLayout(data: data, width: width)
        let branches = branchColors(layout)
        if layout.marks.isEmpty {
            Text(strings.catalog("catalog.sankey.empty")).foregroundStyle(.secondary)
        } else {
            ScrollView(.horizontal) {
                ZStack(alignment: .topLeading) {
                    Canvas { context, _ in
                        let highlightedEdges = highlightedRibbonIDs(in: layout)
                        for ribbon in layout.ribbons {
                            let path = ribbon.path
                            let selected = highlightedEdges.contains(ribbon.id)
                            let tint = branches[ribbon.branch] ?? palette.chartNeutral
                            context.fill(path, with: .color(tint.opacity(selected ? 0.6 : hover == nil ? 0.20 : 0.11)))
                            if selected {
                                context.stroke(path, with: .color(tint), lineWidth: 1.5)
                            }
                        }
                        for mark in layout.marks {
                            let nodeRect = Path(roundedRect: mark.rect, cornerRadius: 2)
                            context.fill(nodeRect, with: .color(branches[mark.branch] ?? palette.chartNeutral))
                        }
                    }
                    .accessibilityHidden(true)
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded { tap in
                            if let ribbon = layout.ribbons.first(where: { $0.path.contains(tap.location) }) {
                                selection = ribbon.id
                            }
                        })
                        .accessibilityHidden(true)
                    HStack(spacing: 0) {
                        ForEach(Array(headers.enumerated()), id: \.offset) { _, header in
                            Text(header).font(.caption.weight(.semibold)).foregroundStyle(palette.chartText)
                                .frame(width: width / 4, alignment: .leading)
                        }
                    }
                    .padding(.leading, 4)
                    ForEach(layout.marks) { mark in
                        nodeLabel(mark, columnWidth: width / 4)
                    }
                }
                .frame(width: width, height: layout.height)
                .onContinuousHover { phase in
                    guard case .active(let point) = phase,
                          let detail = detail(at: point, in: layout, columnWidth: width / 4) else {
                        hover = nil
                        return
                    }
                    hover = ChartHover(detail: detail, location: CGPoint(x: point.x - visibleRect.minX,
                                                                         y: point.y - visibleRect.minY))
                }
                .padding(.trailing, 4)
            }
            .fixedSize(horizontal: false, vertical: true)
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, rect in
                visibleRect = rect
                hover = nil
            }
            .onChange(of: selection) {
                guard let mark = layout.marks.first(where: { $0.id == selection }),
                      let point = mark.revealPoint(in: visibleRect, columnWidth: width / 4) else { return }
                position.scrollTo(point: point)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewportWidth = $0 }
            .chartHoverCard(hover)
            .accessibilityIdentifier("catalog-sankey-chart")
        }
    }

    private func nodeLabel(_ mark: AssetSankeyLayout.Mark, columnWidth: CGFloat) -> some View {
        let label = data.labels[mark.id] ?? mark.node.label
        let exact = data.rowsByID[mark.id]
        let selected = selection == mark.id
        let highlighted = hover.map { $0.detail.id == "node-" + mark.id } ?? selected
        let amount = exact?.amount.map { $0.display(strings) }
            ?? strings.text(.unavailable)
        let spokenValue = amount + " · " + strings.text(mark.node.state.label)
        return Button {
            selection = mark.id
        } label: {
            HStack(spacing: 3) {
                if mark.node.state == .knownSubtotal { Image(systemName: "circle.lefthalf.filled") }
                Text(verbatim: label).lineLimit(1)
            }
            .font(.caption.weight(selected ? .bold : .medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(palette.panelSurface.opacity(0.88), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay {
                    if highlighted {
                        RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(palette.selectionOutline, lineWidth: 1)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(exact?.label ?? label)
        .accessibilityValue(spokenValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("sankey-node-" + mark.id)
        .frame(width: columnWidth - 15, alignment: .leading)
        .position(x: mark.rect.maxX + (columnWidth - 15) / 2 + 2, y: mark.rect.midY)
    }

    private func detail(at point: CGPoint, in layout: AssetSankeyLayout, columnWidth: CGFloat) -> ChartHoverDetail? {
        let mark = layout.marks.first { mark in
            let label = data.labels[mark.id] ?? mark.node.label
            let labelWidth = (label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width
            let additional = mark.node.state == .knownSubtotal ? 23.0 : 12.0
            let labelBounds = CGRect(x: mark.rect.maxX, y: mark.rect.midY - 9,
                                     width: min(columnWidth - 15, labelWidth + additional), height: 18)
            return mark.rect.contains(point) || labelBounds.contains(point)
        }
        if let mark, let row = data.rowsByID[mark.id] {
            let quality = row.state == .verified ? nil : strings.text(row.state.label)
            let share = totalShareText(for: row)
            return .init(id: "node-" + mark.id, title: data.labels[mark.id] ?? mark.node.label,
                         lines: [row.hoverValue(strings), share, quality].compactMap { $0 })
        }
        guard let ribbon = layout.ribbons.first(where: { $0.path.contains(point) }),
              let row = data.rowsByID[ribbon.id],
              let source = data.labels[ribbon.sourceID], let target = data.labels[ribbon.id] else { return nil }
        let quality = row.state == .verified ? nil : strings.text(row.state.label)
        let share = totalShareText(for: row)
        return .init(id: "ribbon-" + ribbon.id, title: source + " → " + target,
                     lines: [row.hoverValue(strings), share, quality].compactMap { $0 })
    }

    private func totalShareText(for row: FinancialChartRow) -> String? {
        guard let rootAmount = data.nodes.first(where: { $0.level == .total })?.amount.flatMap(Double.init),
              rootAmount > 0, let value = row.coordinate, value > 0, value < rootAmount else { return nil }
        let pct = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), (value / rootAmount) * 100)
        return MoneyText.percentage(pct, strings: strings)
    }

    private func highlightedRibbonIDs(in layout: AssetSankeyLayout) -> Set<String> {
        guard let hit = hover?.detail.id else {
            return selection.map { [$0] } ?? []
        }
        let targetID: String
        if hit.hasPrefix("node-") {
            targetID = String(hit.dropFirst("node-".count))
        } else if hit.hasPrefix("ribbon-") {
            targetID = String(hit.dropFirst("ribbon-".count))
        } else {
            return []
        }
        let byID = Dictionary(uniqueKeysWithValues: data.nodes.map { ($0.id, $0) })
        var result: Set<String> = [targetID]
        var current = byID[targetID]
        while let parentID = current?.parentID {
            result.insert(parentID)
            current = byID[parentID]
        }
        for ribbon in layout.ribbons where ribbon.sourceID == targetID {
            result.insert(ribbon.id)
        }
        return result
    }

    private func branchColors(_ layout: AssetSankeyLayout) -> [String: Color] {
        let classes = layout.marks.filter { $0.node.level == .assetClass }
        return Dictionary(classes.enumerated().map { index, mark in
            (mark.branch, palette.categorySeries(index))
        }, uniquingKeysWith: { first, _ in first })
    }
}

private extension AssetSankeyLayout.Ribbon {
    var path: Path {
        let middle = (start.x + end.x) / 2
        let lowerStart = CGPoint(x: start.x, y: start.y + height)
        let lowerEnd = CGPoint(x: end.x, y: end.y + height)
        var path = Path()
        path.move(to: start)
        path.addCurve(to: end, control1: CGPoint(x: middle, y: start.y), control2: CGPoint(x: middle, y: end.y))
        path.addLine(to: lowerEnd)
        path.addCurve(to: lowerStart, control1: CGPoint(x: middle, y: lowerEnd.y), control2: CGPoint(x: middle, y: lowerStart.y))
        path.closeSubpath()
        return path
    }
}
