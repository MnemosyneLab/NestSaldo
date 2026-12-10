import Foundation

/// A display projection of a Go calendar cell, month, or period summary.
/// The period amount and linked rate are supplied independently of visible cells.
struct ReturnCalendarValue {
    enum AmountStatus { case complete, partial, unavailable }
    enum Metric: CaseIterable { case amount, rate }

    let amount: Money?
    let amountStatus: AmountStatus
    let ratio: String?
    let ratedDays: Int
    let totalDays: Int
    var isEstimatedRate = false

    // The wire rate is a decimal ratio. Move the decimal point two places
    // as text so even very small rates and long exact digits survive.
    var percentage: String? { Self.percentage(ratio) }

    static func exportedRate(_ ratio: String?) -> String? {
        percentage(ratio).map { $0 + "%" }
    }

    static func percentage(_ ratio: String?) -> String? {
        guard let ratio else { return nil }
        let negative = ratio.hasPrefix("-")
        let unsigned = negative ? ratio.dropFirst() : ratio[...]
        let parts = unsigned.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        let integer = (String(parts[0]) + String((fraction + "00").prefix(2))).drop(while: { $0 == "0" })
        let remainder = fraction.dropFirst(2)
        let digits = (integer.isEmpty ? "0" : String(integer)) + (remainder.isEmpty ? "" : "." + remainder)
        return negative && MoneyText.direction(of: digits) != 0 ? "-" + digits : digits
    }

    func row(id: String, metric: Metric) -> FinancialChartRow {
        switch metric {
        case .amount:
            let state: ChartValueState = amount == nil || amountStatus == .unavailable
                ? .missing : amountStatus == .partial ? .partial : .verified
            return FinancialChartRow(id: id, label: id, amount: state == .missing ? nil : amount, state: state)
        case .rate:
            let percent = percentage
            let state: ChartValueState = percent == nil ? .missing : isEstimatedRate ? .provisional : ratedDays < totalDays ? .partial : .verified
            return FinancialChartRow(id: id, label: id, amount: nil, state: state, percentage: percent)
        }
    }
}

struct ReturnCalendarYear {
    struct Month: Identifiable {
        let id: String // YYYY-MM in the ledger's civil calendar
        let summary: ReturnCalendarValue
        let days: [String: ReturnCalendarValue]

        func dayIDs() -> [String] {
            guard let first = ChartCivilDay.date(id + "-01"),
                  let days = ChartCivilDay.calendar.range(of: .day, in: .month, for: first) else { return [] }
            return days.map { id + String(format: "-%02d", $0) }
        }

        func leadingSpaces(firstWeekday: Int) -> Int {
            guard let date = ChartCivilDay.date(id + "-01") else { return 0 }
            return (ChartCivilDay.calendar.component(.weekday, from: date) - firstWeekday + 7) % 7
        }
    }

    let year: Int
    let summary: ReturnCalendarValue
    let months: [Month]
}
