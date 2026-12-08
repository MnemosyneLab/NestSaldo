import Foundation

@main
enum Benchmark {
    static func main() {
        let epoch = Date(timeIntervalSinceReferenceDate: 800_000_000)
        for count in [365, 1_460] {
            let dates = (0..<count).map { (date: epoch.addingTimeInterval(Double($0) * 86_400), value: $0) }
            let index = ChartDateIndex(dates)
            let hits = (0..<50_000).map {
                epoch.addingTimeInterval(Double(($0 * 97) % (count * 167)) * 500)
            }
            let linear = hits.map { hit in
                dates.min(by: { abs($0.date.timeIntervalSince(hit)) < abs($1.date.timeIntervalSince(hit)) })?.value
            }
            precondition(linear == hits.map { index.nearest(to: $0)?.value })
            let clock = ContinuousClock()
            var linearRuns: [Duration] = [], indexedRuns: [Duration] = []
            var sum = 0
            for _ in 0..<7 {
                linearRuns.append(clock.measure {
                    for hit in hits {
                        sum += dates.min(by: { abs($0.date.timeIntervalSince(hit)) < abs($1.date.timeIntervalSince(hit)) })?.value ?? 0
                    }
                })
                indexedRuns.append(clock.measure {
                    for hit in hits { sum += index.nearest(to: hit)?.value ?? 0 }
                })
            }
            var indexBuilds: [Duration] = []
            for _ in 0..<7 {
                indexBuilds.append(clock.measure {
                    for step in 0..<2_000 { sum += ChartDateIndex(dates).nearest(to: hits[step])?.value ?? 0 }
                })
            }
            print("\(count) days, \(hits.count) lookups: linear median \(linearRuns.sorted()[3]), indexed median \(indexedRuns.sorted()[3]), 2000 build+lookup median \(indexBuilds.sorted()[3]); checksum \(sum)")
        }
    }
}
