import Foundation

// Explicit ticks give every amount label the same unit and precision. They
// affect only chart geometry, never the underlying observations.
struct AmountAxis {
    let ticks: [Double]
    let scale: Double
    let suffix: String
    let precision: Int

    init?(values: [Double]) {
        let finite = values.filter(\.isFinite)
        guard let low = finite.min(), let high = finite.max() else { return nil }
        let span = high - low
        let padding = span > 0 ? span * 0.1 : max(abs(low) * 0.01, 1)
        let lower = low - padding, upper = high + padding
        guard lower.isFinite, upper.isFinite, upper > lower else { return nil }

        let fallbackStep = (upper - lower) / 3
        guard fallbackStep.isFinite, fallbackStep > 0 else { return nil }

        let candidate: (ticks: [Double], scale: Double, suffix: String, precision: Int)? = Self.niceTicks(
            low: low, high: high, lower: lower, upper: upper
        )
        if let candidate {
            ticks = candidate.ticks
            scale = candidate.scale
            suffix = candidate.suffix
            precision = candidate.precision
        } else {
            ticks = (0...3).map { lower + Double($0) * fallbackStep }
            let largest = max(abs(lower), abs(upper))
            let unit = [(1e12, "T"), (1e9, "B"), (1e6, "M"), (1e3, "K")].first {
                largest >= $0.0 && fallbackStep / $0.0 >= 1e-11 && largest / fallbackStep < 1e9
            }
            scale = unit?.0 ?? 1
            suffix = unit?.1 ?? ""
            precision = min(12, max(2, Int(ceil(-log10(fallbackStep / scale))) + 1))
        }
    }

    private static func niceTicks(low: Double, high: Double, lower: Double, upper: Double)
        -> (ticks: [Double], scale: Double, suffix: String, precision: Int)? {
        let span = upper - lower
        let rawStep = span / 3
        guard rawStep > 0, rawStep.isFinite else { return nil }
        let exponent = floor(log10(rawStep))
        let base = pow(10, exponent)
        let fraction = rawStep / base
        let niceFraction: Double = fraction <= 1.1 ? 1 : fraction <= 2.1 ? 2 : fraction <= 2.6 ? 2.5 : fraction <= 5.2 ? 5 : 10
        let step = niceFraction * base
        guard step.isFinite, step > 0 else { return nil }

        let start = floor(low / step) * step
        let end = ceil(high / step) * step
        let count = Int(((end - start) / step).rounded())
        guard count >= 1, count <= 6 else { return nil }

        var ticks = (0...count).map { start + Double($0) * step }
        if ticks.count == 2 {
            ticks = [start - step, start, end]
        } else if ticks.count > 5 {
            return nil
        }

        let largest = max(abs(ticks.first ?? lower), abs(ticks.last ?? upper))
        guard largest / step < 1e6 else { return nil }

        let unit = [(1e12, "T"), (1e9, "B"), (1e6, "M"), (1e3, "K")].first {
            largest >= $0.0 && step / $0.0 >= 1e-6
        }
        let scale = unit?.0 ?? 1
        let suffix = unit?.1 ?? ""
        let scaledStep = step / scale
        let rawDigits = -log10(scaledStep)
        var precision = rawDigits > 0 ? Int(ceil(rawDigits)) : 0
        if niceFraction == 2.5, scaledStep < 10 {
            precision = max(precision, Int(ceil(-log10(scaledStep))) + (scaledStep >= 1 ? 1 : 0))
        }
        precision = min(8, max(0, precision))
        let strings = AppLocalization(.english)
        let rendered = ticks.map {
            let scaled = $0 / scale
            let canonical = String(format: "%.\(precision)f", locale: Locale(identifier: "en_US_POSIX"), scaled)
            return canonical + suffix
        }
        guard Set(rendered).count == ticks.count,
              ticks.first! <= low, ticks.last! >= high else { return nil }
        _ = strings
        return (ticks, scale, suffix, precision)
    }
}

enum ChartValueState: Equatable {
    case verified, provisional, knownSubtotal, partial, missing

    static func valuation(hasAmount: Bool, missingCount: Int, provisionalCount: Int) -> Self {
        if !hasAmount { return .missing }
        if missingCount > 0 { return .partial }
        return provisionalCount > 0 ? .provisional : .verified
    }

    var label: AppText {
        switch self {
        case .verified: .complete
        case .provisional: .provisional
        case .knownSubtotal: .knownAmount
        case .partial: .partial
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
    var shareRatio: String? = nil
    var shareBps: Int? = nil
    var hasProvisionalValue = false
    var qualityDescription: String? = nil

    var exactDisplayValue: String? { percentage ?? amount?.exactDescription }

    func shareText(_ strings: AppLocalization) -> String? {
        if let ratio = shareRatio { return MoneyText.ratio(ratio, strings: strings) }
        if let basisPoints = shareBps { return MoneyText.basisPoints(basisPoints, strings: strings) }
        return nil
    }

    func qualityText(_ strings: AppLocalization) -> String {
        let quality = qualityDescription ?? strings.text(state.label)
        if state == .partial && hasProvisionalValue {
            return strings.text(.joinedDetails, quality, strings.text(.provisional))
        }
        return quality
    }

    func qualityText(_ strings: AppLocalization, showsProvisional: Bool) -> String? {
        if showsProvisional { return qualityText(strings) }
        return state == .provisional ? nil : strings.text(state.label)
    }

    // Floating point is confined to plot geometry. Table/detail keep the input strings.
    var coordinate: Double? {
        guard state != .missing, state != .knownSubtotal, let input = percentage ?? amount?.amount,
              let value = Double(input), value.isFinite else { return nil }
        return value
    }
}

enum CategoryDonutSide {
    case assets, liabilities, debtMagnitudes

    fileprivate func sectorSize(_ value: Double) -> Double? {
        switch self {
        case .assets, .debtMagnitudes: value > 0 ? value : nil
        case .liabilities: value < 0 ? abs(value) : nil
        }
    }
}

struct CategoryDonutPlot {
    struct Slice: Identifiable {
        let row: FinancialChartRow
        let sectorSize: Double
        var id: String { row.id }
    }

    let slices: [Slice]
    let zeroCount: Int
    let unplottedCount: Int

    init(rows: [FinancialChartRow], side: CategoryDonutSide) {
        slices = rows.compactMap { row -> Slice? in
            guard let coordinate = row.coordinate, let size = side.sectorSize(coordinate) else { return nil }
            return Slice(row: row, sectorSize: size)
        }
        zeroCount = rows.filter { $0.coordinate == 0 }.count
        unplottedCount = rows.count - zeroCount - slices.count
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
            guard let date = ChartCivilDay.date(observation.day) else {
                segment += 1
                return nil
            }
            if let previous, ChartCivilDay.calendar.date(byAdding: .day, value: 1, to: previous) != date {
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
        ChartDateIndex(points.map { ($0.date, $0.id) }).nearest(to: date)?.value
    }
}

// Omitted days used for grouped presentation still participate in the
// continuity check. Missing data breaks a run; provisional/partial data connects with dashed edges.
struct DailyChartConnection: Identifiable {
    let start, end: DailyChartPoint
    var id: String { start.id + "/" + end.id }
    var provisional: Bool { start.row.state != .verified || end.row.state != .verified }

    static func make(daily: [DailyChartPoint], shown: [DailyChartPoint],
                     requiresConsecutiveDays: Bool = true,
                     connectsFromPrevious: (DailyChartPoint) -> Bool = { _ in true }) -> [Self] {
        let calendar = ChartCivilDay.calendar
        var runByID: [String: Int] = [:]
        var run = 0
        var previous: Date?
        for point in daily {
            guard point.row.coordinate != nil, point.row.state != .missing else {
                previous = nil
                continue
            }
            if previous == nil || !connectsFromPrevious(point) ||
                (requiresConsecutiveDays && previous.flatMap({ calendar.date(byAdding: .day, value: 1, to: $0) }) != point.date) {
                run += 1
            }
            runByID[point.id] = run
            previous = point.date
        }
        return zip(shown, shown.dropFirst()).compactMap { start, end in
            guard let left = runByID[start.id], left == runByID[end.id], start.date < end.date else { return nil }
            return Self(start: start, end: end)
        }
    }
}

enum ChartDataExport {
    static func tabSeparated(_ records: [[String]]) -> String {
        records.map { record in
            record.map { field in
                guard field.utf8.contains(where: { $0 == 9 || $0 == 10 || $0 == 13 || $0 == 34 }) else { return field }
                return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    static func selectedOrAll<Row: Identifiable>(_ rows: [Row], selectedID: Row.ID?) -> [Row] {
        guard let selectedID, let row = rows.first(where: { $0.id == selectedID }) else { return rows }
        return [row]
    }
}
