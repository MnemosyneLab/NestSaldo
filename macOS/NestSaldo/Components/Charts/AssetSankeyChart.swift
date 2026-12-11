import AppKit
import SwiftUI

struct AssetSankeyChart: View {
    let data: AssetSankeyData
    let strings: AppLocalization
    @Binding var selection: String?
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewportWidth: CGFloat = 0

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
                            if let ribbon = ribbon(at: tap.location, in: layout) {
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
            .overlay(alignment: .leading) {
                if visibleRect.minX > 1 { scrollHint(.leading) }
            }
            .overlay(alignment: .trailing) {
                if viewportWidth > 0, width + 4 > viewportWidth + 1,
                   visibleRect.isEmpty || visibleRect.maxX < width + 3 { scrollHint(.trailing) }
            }
            .chartHoverCard(hover)
            .accessibilityIdentifier("catalog-sankey-chart")
        }
    }

    private func scrollHint(_ edge: UnitPoint) -> some View {
        LinearGradient(colors: [palette.panelSurface, palette.panelSurface.opacity(0)],
                       startPoint: edge, endPoint: edge == .leading ? .trailing : .leading)
            .frame(width: 14)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func nodeLabel(_ mark: AssetSankeyLayout.Mark, columnWidth: CGFloat) -> some View {
        let label = data.labels[mark.id] ?? mark.node.label
        let exact = data.rowsByID[mark.id]
        let selected = selection == mark.id
        let highlighted = hover.map { $0.detail.id == "node-" + mark.id } ?? selected
        let amount = exact?.amount.map { $0.display(strings) }
            ?? strings.text(.unavailable)
        let spokenValue = amount + " · " + strings.text(mark.node.state.label)
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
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
                .background(palette.panelSurface.opacity(0.88), in: shape)
                .overlay { shape.strokeBorder(highlighted ? palette.selectionOutline : palette.panelBorder,
                                              lineWidth: highlighted || palette.increasedContrast ? 1 : 0.5) }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: highlighted)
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
            return detail(row, id: "node-" + mark.id, title: data.labels[mark.id] ?? mark.node.label)
        }
        guard let ribbon = ribbon(at: point, in: layout),
              let row = data.rowsByID[ribbon.id],
              let source = data.labels[ribbon.sourceID], let target = data.labels[ribbon.id] else { return nil }
        return detail(row, id: "ribbon-" + ribbon.id, title: source + " → " + target)
    }

    private func detail(_ row: FinancialChartRow, id: String, title: String) -> ChartHoverDetail {
        let rows = totalShareText(for: row).map {
            [ChartHoverDetail.Row(strings.catalog("catalog.overview.composition.share"), $0)]
        } ?? []
        return .init(id: id, title: title, primary: row.amount.map { .init($0.display(strings)) }, rows: rows,
                     status: row.state == .verified ? nil
                         : .init(strings.text(row.state.label), tone: row.state == .missing ? .neutral : .warning))
    }

    private func ribbon(at point: CGPoint, in layout: AssetSankeyLayout) -> AssetSankeyLayout.Ribbon? {
        if let exact = layout.ribbons.first(where: { $0.path.contains(point) }) { return exact }
        // Give thin flows a forgiving hit area without stealing events inside other ribbons.
        return layout.ribbons.compactMap { ribbon -> (AssetSankeyLayout.Ribbon, CGFloat)? in
            guard ribbon.height < 8, let distance = ribbon.distanceToCenter(at: point), distance <= 4 else { return nil }
            return (ribbon, distance)
        }.min { $0.1 < $1.1 }?.0
    }

    private func totalShareText(for row: FinancialChartRow) -> String? {
        guard let root = data.nodes.first(where: { $0.level == .total }),
              row.id != root.id,
              let rootAmount = root.amount.flatMap(Double.init),
              rootAmount > 0, let value = row.coordinate, value > 0 else { return nil }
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
        let childrenBySource = Dictionary(grouping: layout.ribbons, by: \.sourceID)
        var result: Set<String> = [targetID]
        var current = byID[targetID]
        while let parentID = current?.parentID {
            result.insert(parentID)
            current = byID[parentID]
        }
        var queue = [targetID]
        while let nodeID = queue.popLast() {
            for ribbon in childrenBySource[nodeID] ?? [] where result.insert(ribbon.id).inserted {
                queue.append(ribbon.id)
            }
        }
        return result
    }

    private func branchColors(_ layout: AssetSankeyLayout) -> [String: Color] {
        let classes = layout.marks.filter { $0.node.level == .assetClass }
        return Dictionary(classes.map { mark in
            (mark.branch, palette.categorySeries(AllocationClassStyle.index(mark.node.entityID)))
        }, uniquingKeysWith: { first, _ in first })
    }
}

private extension AssetSankeyLayout.Ribbon {
    func distanceToCenter(at point: CGPoint) -> CGFloat? {
        guard point.x > start.x, point.x < end.x else { return nil }
        let progress = (point.x - start.x) / (end.x - start.x)
        // The horizontal control points sit halfway between the endpoints.
        var low: CGFloat = 0
        var high: CGFloat = 1
        for _ in 0..<9 {
            let t = (low + high) / 2
            let x = 1.5 * t * (1 - t) + t * t * t
            if x < progress { low = t } else { high = t }
        }
        let t = (low + high) / 2
        let center = start.y + (end.y - start.y) * t * t * (3 - 2 * t) + height / 2
        return abs(point.y - center)
    }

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
