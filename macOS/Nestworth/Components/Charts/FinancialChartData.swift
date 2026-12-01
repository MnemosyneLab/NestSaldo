import Foundation

enum ChartValueState: Equatable {
    case verified, provisional, knownSubtotal, missing

    var label: AppText {
        switch self {
        case .verified: .complete
        case .provisional: .provisional
        case .knownSubtotal: .knownAmount
        case .missing: .unavailable
        }
    }
}

struct FinancialChartRow: Identifiable {
    let id: String
    let label: String
    let amount: Money?
    var state: ChartValueState = .verified
    var percentage: String? = nil

    // Floating point is confined to plot geometry. Table/detail keep the input strings.
    var coordinate: Double? {
        guard state != .missing, state != .knownSubtotal, let input = percentage ?? amount?.amount,
              let value = Double(input), value.isFinite else { return nil }
        return value
    }
}

struct DailyChartPoint: Identifiable {
    let date: Date
    let row: FinancialChartRow
    let segment: Int
    var id: String { row.id }

    struct Observation {
        let day: String
        let amount: Money?
        let state: ChartValueState
    }

    static func make(_ observations: [Observation]) -> [Self] {
        var segment = 0
        var previous: Date?
        return observations.compactMap { observation in
            guard let date = NetWorthTrend.date(observation.day) else {
                segment += 1
                return nil
            }
            if let previous, NetWorthTrend.civilCalendar.date(byAdding: .day, value: 1, to: previous) != date {
                segment += 1
            }
            previous = date
            let row = FinancialChartRow(id: observation.day, label: observation.day, amount: observation.amount,
                                        state: observation.state)
            let point = Self(date: date, row: row, segment: segment)
            if row.state != .verified || row.coordinate == nil { segment += 1 }
            return point
        }
    }

    static func nearestID(to date: Date, in points: [Self]) -> String? {
        points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }?.id
    }
}

extension NetWorthTrend {
    var chartPoints: [DailyChartPoint] {
        DailyChartPoint.make(points.map { point in
            let valuation = point.displayValuation.netWorth
            if point.verifiedAmount != nil {
                return .init(day: point.localDate, amount: point.netWorth, state: .verified)
            }
            if let total = valuation.total, point.status != "missing" {
                return .init(day: point.localDate, amount: total, state: .provisional)
            }
            if let known = valuation.knownSubtotal, point.status != "missing" {
                // A known subtotal does not describe the missing part of the net worth series.
                return .init(day: point.localDate, amount: known, state: .knownSubtotal)
            }
            return .init(day: point.localDate, amount: nil, state: .missing)
        })
    }
}
