import Foundation

@main
enum AssetStructureChecks {
    static func main() {
        let cash = AssetStructureData.Point.Asset(key: "cash", amount: "12", percent: "60", provisional: false)
        let equity = AssetStructureData.Point.Asset(key: "stock", amount: "8", percent: "40", provisional: false)
        let equityOnly = AssetStructureData.Point.Asset(key: "stock", amount: "5", percent: "100", provisional: true)
        let dates = [
            point("01", run: 0, assets: [equity, cash]),
            point("02", run: 0, assets: [equityOnly]),
            point("03", run: 0, assets: [], gap: "incomplete"),
            point("04", run: 1, assets: [equity, cash]),
        ]
        let amounts = AssetStructureStack(points: dates, percentage: false)
        let percentages = AssetStructureStack(points: dates, percentage: true)
        precondition(amounts.categories == ["cash", "stock"])
        precondition(amounts.bands.map(\.id) == percentages.bands.map(\.id))
        precondition(amounts.bands.map(\.upper) == [12, 20, 0, 5, 12, 20])
        precondition(percentages.bands.map(\.upper) == [60, 100, 0, 100, 60, 100])
        precondition(amounts.bands.map(\.run) == [0, 0, 0, 0, 1, 1] && amounts.singleSampleRuns == [1])
        precondition(AssetStructureStack(points: [dates[2]], percentage: false).bands.isEmpty)
        print("Allocation stack amounts and shares align, with stable order, zero for absent categories in valid closes, and no gap bridging.")
    }

    private static func point(_ label: String, run: Int, assets: [AssetStructureData.Point.Asset], gap: String? = nil) -> AssetStructureData.Point {
        let date = "2026-12-" + label
        return .init(period: date, date: date, bucketEnd: date, quality: gap == nil ? "verified" : "missing",
                     gapReason: gap, positive: nil, negative: nil, bucketGaps: nil, missingDays: gap == nil ? 0 : 1,
                     continuityRun: run, revision: 1, assets: assets)
    }
}
