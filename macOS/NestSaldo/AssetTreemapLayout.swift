import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Squarify groups neighboring values until another tile would worsen the
// row's aspect ratio. Input order breaks ties between equal weights.
struct AssetTreemapLayout {
    struct Tile: Identifiable {
        let id: String
        let bounds: CGRect
    }

    let tiles: [Tile]

    init(values: [(id: String, weight: Double)], size: CGSize) {
        let positive = values.filter { $0.weight.isFinite && $0.weight > 0 }
        let area = size.width * size.height
        guard size.width > 0, size.height > 0, area.isFinite, area > 0,
              let largest = positive.map(\.weight).max() else {
            tiles = []
            return
        }
        let weights = positive.enumerated().sorted { lhs, rhs in
            lhs.element.weight == rhs.element.weight ? lhs.offset < rhs.offset
                : lhs.element.weight > rhs.element.weight
        }.map { (id: $0.element.id, weight: $0.element.weight / largest) }
        let total = weights.reduce(0) { $0 + $1.weight }
        let items = weights.map { (id: $0.id, area: CGFloat($0.weight / total) * area) }.filter { $0.area > 0 }

        var bounds = CGRect(origin: .zero, size: size)
        var placed = [Tile]()
        placed.reserveCapacity(items.count)
        var start = 0
        while start < items.count && bounds.width > 0 && bounds.height > 0 {
            let vertical = bounds.width >= bounds.height
            let side = min(bounds.width, bounds.height)
            let largestArea = items[start].area
            var rowArea = largestArea
            var end = start + 1
            while end < items.count {
                let candidateArea = rowArea + items[end].area
                let currentAspect = worstAspect(side: side, sum: rowArea, largest: largestArea,
                                                smallest: items[end - 1].area)
                let candidateAspect = worstAspect(side: side, sum: candidateArea, largest: largestArea,
                                                  smallest: items[end].area)
                guard candidateAspect <= currentAspect else { break }
                rowArea = candidateArea
                end += 1
            }

            let extent = vertical ? bounds.width : bounds.height
            let thickness = end == items.count ? extent : min(extent, rowArea / side)
            let (row, remaining) = bounds.divided(atDistance: thickness, from: vertical ? .minXEdge : .minYEdge)
            var offset: CGFloat = 0
            for index in start..<end {
                let length = index == end - 1 ? side - offset : min(side - offset, side * (items[index].area / rowArea))
                let tile = vertical
                    ? CGRect(x: row.minX, y: row.minY + offset, width: thickness, height: length)
                    : CGRect(x: row.minX + offset, y: row.minY, width: length, height: thickness)
                if tile.width > 0 && tile.height > 0 {
                    placed.append(Tile(id: items[index].id, bounds: tile))
                }
                offset += length
            }
            bounds = remaining
            start = end
        }
        tiles = placed

        func worstAspect(side: CGFloat, sum: CGFloat, largest: CGFloat, smallest: CGFloat) -> CGFloat {
            let thickness = sum / side
            return max((largest / thickness) / thickness, thickness / (smallest / thickness))
        }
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
