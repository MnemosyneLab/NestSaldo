import Foundation

struct AssetStructureData: Decodable, Sendable {
    struct Point: Decodable, Identifiable, Sendable {
        struct Asset: Decodable, Sendable {
            let key, amount, percent: String
            let provisional: Bool
        }

        let period, date, bucketEnd, quality: String
        let gapReason, positive, negative: String?
        let bucketGaps: [String]?
        let missingDays, continuityRun, revision: Int
        let assets: [Asset]
        var id: String { period }
        var isPlottable: Bool { gapReason == nil && !assets.isEmpty }
    }

    let currency, timezone, openingBasis: String
    let points: [Point]
}

struct AssetStructureStack {
    struct Band: Identifiable {
        let period, key: String
        let run: Int
        let lower, upper: Double
        var id: String { period + "/" + key }
        var series: String { String(run) + "/" + key }
    }

    let categories: [String]
    let bands: [Band]
    let singleSampleRuns: Set<Int>

    init(points: [AssetStructureData.Point], percentage: Bool) {
        let valid = points.filter(\.isPlottable)
        categories = Set(valid.flatMap { $0.assets.map(\.key) }).sorted { left, right in
            let a = AllocationClassStyle.index(left), b = AllocationClassStyle.index(right)
            return a == b ? left < right : a < b
        }
        let keys = categories
        singleSampleRuns = Set(Dictionary(grouping: valid, by: \.continuityRun).compactMap { run, samples in
            samples.count == 1 ? run : nil
        })
        bands = valid.flatMap { point in
            let values = Dictionary(uniqueKeysWithValues: point.assets.map { ($0.key, $0) })
            var base = 0.0
            return keys.map { key in
                let value = values[key].flatMap { Double(percentage ? $0.percent : $0.amount) } ?? 0
                let start = base
                base += value
                return Band(period: point.period, key: key, run: point.continuityRun, lower: start, upper: base)
            }
        }
    }
}
