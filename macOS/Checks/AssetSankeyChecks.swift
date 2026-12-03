import Foundation

enum AssetSankeyChecks {
    static func run() {
        let strings = AppLocalization(.english)
        for sample in AssetSankeySample.allCases {
            let data = sample.fixture(strings: strings)
            precondition(Set(data.rows.map(\.id)).count == data.nodes.count)
            let reversed = AssetSankeyData(nodes: Array(data.nodes.reversed()), currency: "CNY")
            let layout = AssetSankeyLayout(data: reversed, width: 640)
            precondition(Set(layout.marks.map { $0.node.level }) == Set(AssetFlowNode.Level.allCases))
            let ribbons = Dictionary(uniqueKeysWithValues: layout.ribbons.map { ($0.id, $0) })
            for parent in data.nodes where parent.level != .account {
                let children = data.nodes.filter { $0.parentID == parent.id }
                let positive = children.filter { node in
                    guard let text = node.amount, let value = Decimal(string: text) else { return false }
                    return value > 0
                }
                // Exact conservation of the fixture independent of all drawing.
                precondition(positive.reduce(Decimal(0)) { $0 + Decimal(string: $1.amount!)! }
                             == Decimal(string: parent.amount!)!)
                let parentRect = layout.marks.first { $0.id == parent.id }!.rect
                var bottom = parentRect.minY
                let ordered = positive.sorted { left, right in
                    let leftAmount = Decimal(string: left.amount!)!
                    let rightAmount = Decimal(string: right.amount!)!
                    return leftAmount == rightAmount ? left.id < right.id : leftAmount > rightAmount
                }
                let drawn = layout.marks.filter { $0.node.parentID == parent.id }
                precondition(drawn.map(\.id) == ordered.map(\.id))
                for child in ordered {
                    let ribbon = ribbons[child.id]!
                    precondition(abs(ribbon.start.y - bottom) < 1e-8)
                    bottom += ribbon.height
                    precondition(data.rowsByID[child.id]?.amount?.amount == child.amount)
                }
                precondition(abs(bottom - parentRect.maxY) < 1e-8)
            }
            precondition(data.labels["cash/north/1042"] != data.labels["cash/harbor/4820"])
            precondition(data.rowsByID["cash/north/1042"]?.amount?.amount == "40500.1375")
            if sample == .mixed {
                precondition(Set(data.rows.filter { $0.state == .knownSubtotal }.map(\.id)) == ["total", "stock", "stock/meridian"])
                precondition(data.rowsByID["cash"]?.state == .verified)
                precondition(ribbons["stock/meridian"] != nil)
                for id in ["cash/north/3041", "cash/north/5016", "stock/meridian/8419"] {
                    precondition(ribbons[id] == nil && data.rowsByID[id] != nil)
                }
                precondition(data.rowsByID["cash/north/3041"]?.amount?.amount == "-230.75")
                precondition(data.rowsByID["cash/north/5016"]?.amount?.amount == "0")
                precondition(data.rowsByID["stock/meridian/8419"]?.state == .missing)
            } else {
                precondition(ribbons.count == data.nodes.count - 1)
            }
            if sample == .crowded {
                precondition(data.nodes.filter { $0.level == .account }.count == 12)
                precondition(data.labels["cash/north/2098"] == data.labels["bond/north/2098"])
                precondition(data.rowsByID["cash/north/2098"]?.label != data.rowsByID["bond/north/2098"]?.label)
                let viewport = CGRect(x: 0, y: 0, width: 510, height: 330)
                let last = layout.marks.last!
                let reveal = last.revealPoint(in: viewport, columnWidth: 160)!
                precondition(reveal.x > 0 && reveal.y > 0)
                let moved = CGRect(origin: reveal, size: viewport.size)
                precondition(last.revealPoint(in: moved, columnWidth: 160) == nil)
            }
            let localized = sample.fixture(strings: AppLocalization(.japanese))
            precondition(localized.rows.map(\.id) == data.rows.map(\.id))
        }
    }
}
