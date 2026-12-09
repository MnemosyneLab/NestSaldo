import Foundation

struct AssetWaterfallStep: Identifiable {
    enum Kind { case opening, change, groupSubtotal, closing }
    let kind: Kind
    let row: FinancialChartRow
    var id: String { row.id }
    var showsChange: Bool { kind == .change || kind == .groupSubtotal }
}

struct AssetWaterfallPlot {
    struct Bar: Identifiable {
        let step: AssetWaterfallStep
        let start: Double?
        let end: Double?
        var id: String { step.id }
    }

    let bars: [Bar]
    let domain: ClosedRange<Double>
    let currency: String

    // Steps retain the supplied waterfall order, with each supplied group subtotal
    // immediately after its members. Running coordinates only position the marks.
    init(steps: [AssetWaterfallStep], currency: String) {
        self.currency = currency
        var running: Double?
        var groupStart: Double?
        var bars: [Bar] = []
        for step in steps {
            let coordinate = step.row.amount?.currency == currency ? step.row.coordinate : nil
            let start: Double?
            switch step.kind {
            case .opening, .closing: start = 0
            case .change: start = running
            case .groupSubtotal: start = groupStart
            }
            let end = start.flatMap { base in coordinate.map { base + $0 } }.flatMap { $0.isFinite ? $0 : nil }
            bars.append(Bar(step: step, start: end == nil ? nil : start, end: end))
            switch step.kind {
            case .opening:
                running = end
                groupStart = end
            case .change:
                running = end
            case .groupSubtotal:
                // A supplied subtotal can locate the next group even when an
                // individual driver was missing. Its end already includes the group.
                running = end ?? running
                groupStart = running
            case .closing: break
            }
        }
        self.bars = bars
        let coordinates = bars.flatMap { [$0.start, $0.end].compactMap { $0 } }
        let low = min(0, coordinates.min() ?? 0)
        let high = max(0, coordinates.max() ?? 0)
        domain = low...(low == high ? 1 : high)
    }
}
