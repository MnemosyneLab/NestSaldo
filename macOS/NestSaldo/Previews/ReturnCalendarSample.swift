import Foundation

enum ReturnCalendarSample {
    // Independent synthetic cell, month and year readbacks. The chart never
    // reconstructs a period amount or linked rate from the visible days.
    static let year: ReturnCalendarYear = {
        typealias Value = ReturnCalendarValue
        func observation(_ amount: String?, _ ratio: String?, _ rated: Int, _ total: Int,
                         _ status: Value.AmountStatus = .complete) -> Value {
            Value(amount: amount.map { Money(amount: $0, currency: "CNY") }, amountStatus: status,
                  ratio: ratio, ratedDays: rated, totalDays: total)
        }
        let october = ReturnCalendarYear.Month(
            id: "2026-10", summary: observation("2.5", "0.0025", 2, 2),
            days: ["2026-10-30": observation("2.5", "0.0025", 1, 1), "2026-10-31": observation("0", "0", 1, 1)]
        )
        let flat = observation("0", "0", 1, 1)
        let novemberValues = [
            observation("12.3457", "0.01234567891", 1, 1),
            observation("-4.5", "-0.0045", 1, 1),
            flat,
            observation("2.125", nil, 0, 1, .partial),
            observation(nil, nil, 0, 1, .unavailable),
            observation("1.25", nil, 0, 1),
            flat, observation("4.3", "0.0043", 1, 1), observation("-8", "-0.008", 1, 1),
            observation("15", "0.015", 1, 1), observation("1.5", "0.0015", 1, 1),
            flat, flat, flat, observation("1.25", "0.00125", 1, 1), observation("-2.5", "-0.0025", 1, 1),
            observation("5", "0.005", 1, 1), flat, flat, flat, flat,
            observation("-7", "-0.007", 1, 1), observation("8", "0.008", 1, 1),
            flat, flat, flat, flat, flat, flat, flat,
        ]
        let november = ReturnCalendarYear.Month(
            id: "2026-11", summary: observation("28.7707", "0.02540045157427354013718582819755859137", 27, 30, .partial),
            days: Dictionary(uniqueKeysWithValues: novemberValues.enumerated().map { index, value in
                (String(format: "2026-11-%02d", index + 1), value)
            })
        )
        return ReturnCalendarYear(year: 2026, summary: observation("31.2707", "0.027963952703209223987528792768052487848425", 29, 32, .partial),
                                  months: [october, november])
    }()
}
