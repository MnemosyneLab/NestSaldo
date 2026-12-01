import Foundation

enum DecimalDraftError: Error, Equatable {
    case empty, invalid, negative, integerLimit, fractionLimit
}

struct DecimalDraftRules {
    let allowsNegative: Bool
    let integerDigits: Int
    let fractionDigits: Int

    func parse(_ draft: String, locale: Locale) -> Result<String, DecimalDraftError> {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .widthInsensitive, locale: locale)
        guard !text.isEmpty else { return .failure(.empty) }
        var digits = text[...]
        let negative = digits.first == "-" || digits.first == "−"
        if negative || digits.first == "+" { digits.removeFirst() }

        let separator = (locale.decimalSeparator ?? ".").folding(options: .widthInsensitive, locale: locale)
        let parts = digits.components(separatedBy: separator)
        guard (1...2).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else {
            return .failure(.invalid)
        }
        guard allowsNegative || !negative else { return .failure(.negative) }

        let integral = String(parts[0].drop(while: { $0 == "0" }))
        let fraction = parts.count == 2 ? parts[1] : ""
        guard integral.count <= integerDigits else { return .failure(.integerLimit) }
        guard fraction.count <= fractionDigits else { return .failure(.fractionLimit) }

        let sign = negative && (!integral.isEmpty || fraction.contains(where: { $0 != "0" })) ? "-" : ""
        return .success(sign + (integral.isEmpty ? "0" : integral) + (fraction.isEmpty ? "" : "." + fraction))
    }

    func roundsForDisplay(_ exact: String, fractionScale: Int) -> Bool {
        guard let separator = exact.firstIndex(of: ".") else { return false }
        return exact[exact.index(after: separator)...].dropFirst(fractionScale).contains { $0 != "0" }
    }
}

struct LedgerDayRange: Equatable {
    let start: Date
    let end: Date

    fileprivate init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }
}

enum LedgerPeriodWidth {
    case days(Int)
    case months(Int)
    case entireHistory
}

struct LedgerCalendar: Sendable {
    let calendar: Calendar

    init(timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
    }

    func day(_ civilLabel: String) -> Date? {
        let bytes = Array(civilLabel.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45,
              bytes.enumerated().allSatisfy({ [4, 7].contains($0.offset) || (48...57).contains($0.element) }),
              let year = Int(String(decoding: bytes[0..<4], as: UTF8.self)), year > 0,
              let month = Int(String(decoding: bytes[5..<7], as: UTF8.self)),
              let day = Int(String(decoding: bytes[8..<10], as: UTF8.self)),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              label(date) == civilLabel else { return nil }
        return calendar.startOfDay(for: date)
    }

    func label(_ day: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    func singleDay(_ date: Date) -> LedgerDayRange {
        let day = calendar.startOfDay(for: date)
        return LedgerDayRange(start: day, end: day)
    }

    func range(start: Date, end: Date) -> LedgerDayRange? {
        let first = calendar.startOfDay(for: start)
        let last = calendar.startOfDay(for: end)
        guard first <= last else { return nil }
        return LedgerDayRange(start: first, end: last)
    }

    func ending(on date: Date, days: Int) -> LedgerDayRange? {
        guard days > 0,
              let start = calendar.date(byAdding: .day, value: 1 - days, to: date) else { return nil }
        return range(start: start, end: date)
    }

    func adjacent(to range: LedgerDayRange, forward: Bool, width: LedgerPeriodWidth? = nil) -> LedgerDayRange? {
        if let width {
            switch width {
            case .entireHistory:
                return nil
            case .days(let count):
                if forward, let start = calendar.date(byAdding: .day, value: 1, to: range.end),
                   let end = calendar.date(byAdding: .day, value: count - 1, to: start) {
                    return self.range(start: start, end: end)
                }
                if !forward, let end = calendar.date(byAdding: .day, value: -1, to: range.start) {
                    return ending(on: end, days: count)
                }
                return nil
            case .months(let count):
                if forward, let start = calendar.date(byAdding: .day, value: 1, to: range.end),
                   let next = calendar.date(byAdding: .month, value: count, to: start),
                   let end = calendar.date(byAdding: .day, value: -1, to: next) {
                    return self.range(start: start, end: end)
                }
                if !forward, let start = calendar.date(byAdding: .month, value: -count, to: range.start),
                   let end = calendar.date(byAdding: .day, value: -1, to: range.start) {
                    return self.range(start: start, end: end)
                }
                return nil
            }
        }

        let days = (calendar.dateComponents([.day], from: range.start, to: range.end).day ?? 0) + 1
        let offset = forward ? days : -days
        guard let start = calendar.date(byAdding: .day, value: offset, to: range.start),
              let end = calendar.date(byAdding: .day, value: offset, to: range.end) else { return nil }
        return self.range(start: start, end: end)
    }
}

struct EntitySearchOption: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    var disabledReason: String? = nil

    // Filtering changes the pending highlight only. The picker commits a value on confirmation.
    static func highlight(in results: [Self], keeping previous: String?) -> String? {
        let enabled = results.filter { $0.disabledReason == nil }
        if enabled.contains(where: { $0.id == previous }) { return previous }
        return enabled.count == 1 ? enabled[0].id : nil
    }

    static func movingHighlight(in results: [Self], from previous: String?, forward: Bool) -> String? {
        let enabled = results.filter { $0.disabledReason == nil }
        guard let index = enabled.firstIndex(where: { $0.id == previous }) else {
            return forward ? enabled.first?.id : enabled.last?.id
        }
        let next = forward ? min(index + 1, enabled.count - 1) : max(index - 1, 0)
        return enabled[next].id
    }

    static func matches(_ query: String, in options: [Self], locale: Locale) -> [Self] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return options }
        let searchOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return options.filter { option in
            let text = option.title + " " + option.detail
            return terms.allSatisfy { term in
                // Treat an institution suffix such as "B" in "Bank B" as a whole word.
                if terms.count > 1, term.utf8.count == 1 {
                    return text.split { !$0.isLetter && !$0.isNumber }.contains {
                        $0.compare(term, options: searchOptions, locale: locale) == .orderedSame
                    }
                }
                return text.range(of: term, options: searchOptions, locale: locale) != nil
            }
        }
    }
}
