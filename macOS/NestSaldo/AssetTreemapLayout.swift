import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Binary partitioning along the longest side keeps proportional area without
// imposing a minimum area on small positions. Input order breaks ties.
struct AssetTreemapLayout {
    struct Tile: Identifiable {
        let id: String
        let bounds: CGRect
    }

    let tiles: [Tile]

    init(values: [(id: String, weight: Double)], size: CGSize) {
        let positive = values.filter { $0.weight.isFinite && $0.weight > 0 }
        guard size.width > 0, size.height > 0, let largest = positive.map(\.weight).max() else {
            tiles = []
            return
        }
        let items = positive.map { (id: $0.id, weight: $0.weight / largest) }
        var prefix = [0.0]
        for item in items { prefix.append(prefix.last! + item.weight) }
        var placed: [Tile] = []
        func split(_ range: Range<Int>, in bounds: CGRect) {
            guard bounds.width > 0, bounds.height > 0 else { return }
            if range.count == 1 {
                placed.append(Tile(id: items[range.lowerBound].id, bounds: bounds))
                return
            }
            let start = prefix[range.lowerBound]
            let total = prefix[range.upperBound] - start
            guard total > 0 else { return }
            let middle = start + total / 2
            var low = range.lowerBound + 1, high = range.upperBound - 1
            while low < high {
                let index = low + (high - low) / 2
                if prefix[index] < middle { low = index + 1 } else { high = index }
            }
            if low > range.lowerBound + 1 && abs(prefix[low - 1] - middle) <= abs(prefix[low] - middle) {
                low -= 1
            }
            let ratio = (prefix[low] - start) / total
            let (first, second) = bounds.divided(atDistance: CGFloat(ratio) * max(bounds.width, bounds.height),
                                                 from: bounds.width >= bounds.height ? .minXEdge : .minYEdge)
            split(range.lowerBound..<low, in: first)
            split(low..<range.upperBound, in: second)
        }
        split(items.indices, in: CGRect(origin: .zero, size: size))
        tiles = placed
    }

    func hit(at point: CGPoint) -> String? {
        // Half-open bounds assign a shared edge to exactly one tile.
        tiles.first { tile in
            let bounds = tile.bounds
            return point.x >= bounds.minX && point.x < bounds.maxX &&
                point.y >= bounds.minY && point.y < bounds.maxY
        }?.id
    }
}

struct AssetTreemapLabelMetrics {
    let inset: CGFloat
    let content: CGSize
    let nameSize: CGFloat
    let fallbackLines: Int

    init?(tile: CGSize) {
        guard tile.width >= 48, tile.height >= 22 else { return nil }
        inset = min(10, max(4, min(tile.width, tile.height) * 0.10))
        content = CGSize(width: tile.width - 2 * inset, height: tile.height - 2 * inset)
        nameSize = min(24, max(11, min(content.width / 9, content.height / 3)))
        fallbackLines = max(1, min(3, Int(content.height / (nameSize * 1.35))))
    }

    var compactNameSize: CGFloat? {
        let size = max(11, nameSize * 0.85)
        return nameSize - size >= 1 ? size : nil
    }

    func shareSize(for titleSize: CGFloat) -> CGFloat { max(10, titleSize * 0.76) }

    func hasShareHeight(for titleSize: CGFloat) -> Bool {
        // Reserve room for two readable lines and their spacing. SwiftUI
        // checks the wrapped title and the actual width of the percentage.
        content.height >= (titleSize + shareSize(for: titleSize)) * 1.35 + 3
    }
}

// Shared with the historical stacked chart so colors stay fixed across dates,
// scopes, chart dimensions and the absence of any category in a sample.
enum AllocationClassStyle {
    static let order = ["cash", "bond", "bank_investment_product", "stock", "etf", "mutual_fund",
                        "precious_metal", "crypto", "property", "vehicle", "receivable",
                        "unclassified_investment", "insurance", "collectible", "pension", "other_asset"]

    static func index(_ key: String) -> Int { order.firstIndex(of: key) ?? order.count }
}
