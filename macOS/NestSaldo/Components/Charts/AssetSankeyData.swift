import Foundation

/// Each node carries its source amount. In the four-level allocation tree a
/// nonroot node and its incoming edge have the same amount and selection ID.
struct AssetFlowNode: Identifiable {
    enum Level: Int, CaseIterable {
        case total, assetClass, institution, account
    }

    let id: String
    let parentID: String?
    let level: Level
    let entityID: String
    let label: String
    let amount: String?
    var shareRatio: String? = nil
    let state: ChartValueState
}

struct AssetSankeyData {
    let nodes: [AssetFlowNode]
    let rows: [FinancialChartRow]
    let labels: [String: String]
    let rowsByID: [String: FinancialChartRow]

    init(nodes: [AssetFlowNode], currency: String, disambiguateWithEntityID: Bool = true) {
        // One institution or account can occur in multiple class branches.
        // Disambiguate distinct entities only, retaining the caller's path IDs.
        let names = Dictionary(grouping: nodes, by: \.level).mapValues { peers in
            Dictionary(grouping: peers, by: \.label).mapValues { Set($0.map(\.entityID)) }
        }
        let labels = nodes.reduce(into: [String: String]()) { result, node in
            let duplicate = disambiguateWithEntityID && (names[node.level]?[node.label]?.count ?? 0) > 1
            result[node.id] = duplicate ? "\(node.label) · \(node.entityID)" : node.label
        }
        self.labels = labels
        self.nodes = nodes
        let byID = nodes.reduce(into: [String: AssetFlowNode]()) { $0[$1.id] = $1 }
        rows = nodes.map { node in
            var path = [labels[node.id] ?? node.label]
            var child = node
            while let parent = child.parentID.flatMap({ byID[$0] }), parent.level.rawValue + 1 == child.level.rawValue {
                path.append(labels[parent.id] ?? parent.label)
                child = parent
                // For deep edges the class, institution and account identify
                // the complete branch without repeating the root in every row.
                if child.level == .assetClass { break }
            }
            return FinancialChartRow(id: node.id, label: path.reversed().joined(separator: " › "),
                                     amount: node.amount.map { Money(amount: $0, currency: currency) },
                                     state: node.state,
                                     shareRatio: node.shareRatio)
        }
        rowsByID = rows.reduce(into: [:]) { $0[$1.id] = $1 }
    }
}

struct AssetSankeyLayout {
    struct Mark: Identifiable {
        let node: AssetFlowNode
        let rect: CGRect
        let branch: String
        var id: String { node.id }

        /// Keep the native node control and its incoming edge endpoint visible.
        func revealPoint(in viewport: CGRect, columnWidth: CGFloat) -> CGPoint? {
            guard !viewport.isEmpty else { return nil }
            let bounds = CGRect(x: rect.minX, y: rect.midY - 12, width: columnWidth - 2, height: 24)
            guard !viewport.contains(bounds) else { return nil }
            func offset(_ start: CGFloat, _ end: CGFloat, _ visibleStart: CGFloat, _ visibleSize: CGFloat) -> CGFloat {
                max(0, min(start, max(visibleStart, end - visibleSize)))
            }
            return CGPoint(x: offset(bounds.minX, bounds.maxX, viewport.minX, viewport.width),
                           y: offset(bounds.minY, bounds.maxY, viewport.minY, viewport.height))
        }
    }

    struct Ribbon: Identifiable {
        let id: String
        let sourceID: String
        let branch: String
        let start: CGPoint
        let end: CGPoint
        let height: CGFloat
    }

    let marks: [Mark]
    let ribbons: [Ribbon]
    let height: CGFloat

    static let header: CGFloat = 28
    static let width: CGFloat = 500

    init(data: AssetSankeyData, width: CGFloat) {
        // All arithmetic here is for drawing. The original strings remain in
        // rows and are never inferred from ribbon thickness or node positions.
        let levels = Dictionary(grouping: data.nodes, by: \.level)
        guard let root = levels[.total]?.first, let text = root.amount,
              let total = Double(text), total.isFinite, total > 0 else {
            marks = []
            ribbons = []
            height = 0
            return
        }
        var layoutMarks: [Mark] = []
        var layoutRibbons: [Ribbon] = []
        var byID: [String: Mark] = [:]
        var drawOrder: [String: Int] = [:]
        var consumed: [String: CGFloat] = [:]
        let flowHeight: CGFloat = 122
        let gap: CGFloat = 25
        let count = levels.values.map { $0.filter { ($0.amount.flatMap(Double.init) ?? 0) > 0 }.count }.max() ?? 1
        let plotHeight = flowHeight + CGFloat(max(0, count - 1)) * gap
        height = Self.header + plotHeight + 16
        for level in AssetFlowNode.Level.allCases {
            let drawable = (levels[level] ?? []).compactMap { node -> (node: AssetFlowNode, thickness: CGFloat, amount: Decimal)? in
                guard level == .total ? node.id == root.id : node.parentID.flatMap({ byID[$0] }) != nil,
                      let raw = node.amount, let value = Double(raw), value.isFinite, value > 0 else { return nil }
                let thickness = CGFloat(value / total) * flowHeight
                guard thickness.isFinite, thickness > 0 else { return nil }
                return (node, thickness, Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")) ?? 0)
            }.sorted { left, right in
                // Keep each parent's ribbons together, then draw its largest children first.
                let leftParent = left.node.parentID.flatMap { drawOrder[$0] } ?? 0
                let rightParent = right.node.parentID.flatMap { drawOrder[$0] } ?? 0
                if leftParent != rightParent { return leftParent < rightParent }
                if left.amount != right.amount { return left.amount > right.amount }
                return left.node.id < right.node.id
            }
            let columnHeight = drawable.reduce(CGFloat(0)) { $0 + $1.thickness } + CGFloat(max(0, drawable.count - 1)) * gap
            let x = 4 + width / 4 * CGFloat(level.rawValue)
            var y = Self.header + (plotHeight - columnHeight) / 2 + 4
            for (node, thickness, _) in drawable {
                let rect = CGRect(x: x, y: y, width: 7, height: thickness)
                let parent = node.parentID.flatMap { byID[$0] }
                let branch = level == .assetClass ? node.entityID : parent?.branch ?? ""
                let mark = Mark(node: node, rect: rect, branch: branch)
                if let parent {
                    let offset = consumed[parent.id, default: 0]
                    let start = CGPoint(x: parent.rect.maxX, y: parent.rect.minY + offset)
                    layoutRibbons.append(Ribbon(id: node.id, sourceID: parent.id, branch: branch, start: start,
                                                end: rect.origin, height: thickness))
                    consumed[parent.id] = offset + thickness
                }
                drawOrder[node.id] = layoutMarks.count
                layoutMarks.append(mark)
                byID[node.id] = mark
                y += thickness + gap
            }
        }
        marks = layoutMarks
        ribbons = layoutRibbons
    }
}
