import Foundation

enum ReturnCalendarChecks {
    static func run() {
        let sample = ReturnCalendarSample.year
        let november = sample.months[1]
        precondition(november.leadingSpaces(firstWeekday: 1) == 0)
        precondition(november.leadingSpaces(firstWeekday: 2) == 6)
        precondition(november.dayIDs().count == 30 && november.dayIDs().last == "2026-11-30")
        let february = ReturnCalendarYear.Month(id: "2024-02", summary: november.summary, days: [:])
        precondition(february.dayIDs().last == "2024-02-29")
        precondition(sample.summary.amount?.amount == "31.2707" && november.summary.amount?.amount == "28.7707")
        precondition(november.summary.row(id: november.id, metric: .rate).state == .partial)
        precondition(november.summary.percentage == "2.540045157427354013718582819755859137")
        precondition(sample.summary.percentage == "2.7963952703209223987528792768052487848425")
        precondition(sample.summary.ratedDays == 29 && sample.summary.totalDays == 32)
        precondition(november.summary.ratedDays == 27 && november.summary.totalDays == 30)
        let dayIDs = november.dayIDs()
        let first = november.days[dayIDs[0]]!
        precondition(first.row(id: dayIDs[0], metric: .amount).amount?.amount == "12.3457")
        precondition(first.row(id: dayIDs[0], metric: .rate).percentage == "1.234567891")
        precondition(november.days[dayIDs[1]]?.percentage == "-0.45")
        precondition(november.days[dayIDs[2]]?.percentage == "0")
        precondition(november.days[dayIDs[3]]?.row(id: dayIDs[3], metric: .amount).state == .partial)
        precondition(november.days[dayIDs[4]]?.row(id: dayIDs[4], metric: .amount).state == .missing)
        let withoutRate = november.days[dayIDs[5]]!
        precondition(withoutRate.row(id: dayIDs[5], metric: .amount).state == .verified)
        let rate = withoutRate.row(id: dayIDs[5], metric: .rate)
        precondition(rate.state == .missing && rate.amount == nil && rate.percentage == nil && rate.coordinate == nil)
        let tiny = ReturnCalendarValue(amount: nil, amountStatus: .unavailable,
                                       ratio: "-0.00000000000000000000000000000000000000000001", ratedDays: 1, totalDays: 1)
        precondition(tiny.percentage == "-0.000000000000000000000000000000000000000001")
        precondition(ReturnCalendarValue.exportedRate(tiny.ratio) == "-0.000000000000000000000000000000000000000001%")
        precondition(ReturnCalendarValue.exportedRate("0.10") == "10%")
        precondition(ReturnCalendarValue.exportedRate("0") == "0%")
        precondition(ReturnCalendarValue.exportedRate(nil) == nil)
        let estimated = ReturnCalendarValue(amount: nil, amountStatus: .unavailable,
                                            ratio: "0.0012", ratedDays: 0, totalDays: 1, isEstimatedRate: true)
        precondition(ReturnCalendarValue.exportedRate(estimated.ratio) == "0.12%")
        precondition(estimated.row(id: "estimated", metric: .rate).state == .provisional)
    }
}
