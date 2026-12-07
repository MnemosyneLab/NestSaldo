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
        print("Treemap proportional area, shared edges, outside selection, and empty data passed.")
    }
}
