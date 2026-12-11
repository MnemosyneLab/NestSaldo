import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
enum AssetTreemapChecks {
    static func main() {
        let size = CGSize(width: 500, height: 250)
        let layout = AssetTreemapLayout(values: [("cash", 50), ("stock", 30), ("bond", 20),
                                                 ("zero", 0), ("negative", -4), ("missing", .nan)], size: size)
        let area = size.width * size.height
        let expected = ["cash": 0.5, "stock": 0.3, "bond": 0.2]
        precondition(layout.tiles.count == expected.count)
        for tile in layout.tiles {
            let measured = tile.bounds.width * tile.bounds.height / area
            precondition(abs(Double(measured) - expected[tile.id]!) < 1e-12)
            precondition(layout.hit(at: CGPoint(x: tile.bounds.midX, y: tile.bounds.midY)) == tile.id)
        }
        precondition(layout.hit(at: CGPoint(x: 249.999, y: 100)) == "cash")
        precondition(layout.hit(at: CGPoint(x: 250, y: 100)) == "stock")
        precondition(layout.hit(at: CGPoint(x: size.width, y: 100)) == nil)
        precondition(AssetTreemapLayout(values: [], size: size).tiles.isEmpty)
        precondition(AssetTreemapLayout(values: [("zero", 0)], size: size).tiles.isEmpty)
        let tail = (0..<10).map { (id: "tail-\($0)", weight: 5.0) }
        let longTail = AssetTreemapLayout(values: tail + [("cash", 50)], size: size)
        precondition(longTail.tiles.map(\.id) == ["cash"] + tail.map(\.id))
        for tile in longTail.tiles where tile.id != "cash" {
            let width = tile.bounds.width, height = tile.bounds.height
            precondition(abs(width * height / area - 0.05) < 1e-12)
            precondition(max(width / height, height / width) <= 2.5)
        }
        let narrow = AssetTreemapLabelMetrics(tile: CGSize(width: 71, height: 137))!
        let wide = AssetTreemapLabelMetrics(tile: CGSize(width: 280, height: 130))!
        let medium = AssetTreemapLabelMetrics(tile: CGSize(width: 141, height: 53))!
        let short = AssetTreemapLabelMetrics(tile: CGSize(width: 310, height: 28))!
        let tiny = AssetTreemapLabelMetrics(tile: CGSize(width: 48, height: 22))!
        precondition(AssetTreemapLabelMetrics(tile: CGSize(width: 25, height: 180)) == nil)
        precondition(narrow.content.width < 60 && narrow.nameSize < wide.nameSize)
        precondition(narrow.hasShareHeight(for: narrow.nameSize) && wide.hasShareHeight(for: wide.nameSize))
        precondition(narrow.compactNameSize == nil)
        if let compact = medium.compactNameSize {
            precondition(compact >= 11 && compact < medium.nameSize)
            precondition(medium.shareSize(for: compact) >= 10 && medium.hasShareHeight(for: compact))
        } else {
            preconditionFailure("Medium tiles should offer a readable compact candidate")
        }
        precondition(short.nameSize < wide.nameSize && short.fallbackLines == 1 && !short.hasShareHeight(for: short.nameSize))
        precondition(!tiny.hasShareHeight(for: tiny.nameSize) && tiny.compactNameSize == nil)
        print("Treemap area, selection edges, narrow and compact typography, and tiny tile bounds passed.")
    }
}
