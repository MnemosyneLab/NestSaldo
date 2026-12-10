import Foundation

enum DecimalDraftError: Error, Equatable {
    case empty, invalid, negative, integerLimit, fractionLimit
}

struct DecimalDraftRules {
    let allowsNegative: Bool
    let integerDigits: Int
    let fractionDigits: Int

    func parse(_ draft: String, locale: Locale) -> Result<String, DecimalDraftError> {
        DraftDecimalCodec(locale: locale, rules: self).parse(draft)
    }

    func roundsForDisplay(_ exact: String, fractionScale: Int) -> Bool {
        guard let separator = exact.firstIndex(of: ".") else { return false }
        return exact[exact.index(after: separator)...].dropFirst(fractionScale).contains { $0 != "0" }
    }
}

// Draft text uses the input locale. Wire amounts use an ASCII decimal
// point. Ledger display preferences apply only to rendered values.
struct DraftDecimalCodec {
    let locale: Locale
    let rules: DecimalDraftRules

    func parse(_ draft: String) -> Result<String, DecimalDraftError> {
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
        guard rules.allowsNegative || !negative else { return .failure(.negative) }

        let integral = String(parts[0].drop(while: { $0 == "0" }))
        let fraction = parts.count == 2 ? parts[1] : ""
        guard integral.count <= rules.integerDigits else { return .failure(.integerLimit) }
        guard fraction.count <= rules.fractionDigits else { return .failure(.fractionLimit) }

        let sign = negative && (!integral.isEmpty || fraction.contains(where: { $0 != "0" })) ? "-" : ""
        return .success(sign + (integral.isEmpty ? "0" : integral) + (fraction.isEmpty ? "" : "." + fraction))
    }

    func draft(_ exact: String?) -> String {
        (exact ?? "").replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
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

enum LedgerRangeEndpoint: String, CaseIterable {
    case start, end

    var labelKey: String {
        switch self {
        case .start: "catalog.inputStartDate"
        case .end: "catalog.inputEndDate"
        }
    }
}

struct LedgerDateRangeDraft {
    struct Endpoint {
        var day: Date?
        var text: String?
        var browsingDay: Date
    }

    enum Issue: Error, Equatable {
        case invalidStart, invalidEnd, awaitingEnd, outsideBounds, reversed, tooLong
    }

    var start: Endpoint
    var end: Endpoint
    var shortcut: String?

    init(range: LedgerDayRange, shortcut: String?) {
        start = Endpoint(day: range.start, browsingDay: range.start)
        end = Endpoint(day: range.end, browsingDay: range.end)
        self.shortcut = shortcut
    }

    subscript(endpoint: LedgerRangeEndpoint) -> Endpoint {
        get { endpoint == .start ? start : end }
        set {
            switch endpoint {
            case .start: start = newValue
            case .end: end = newValue
            }
        }
    }

    mutating func select(_ day: Date?, text: String? = nil, at endpoint: LedgerRangeEndpoint,
                         bounds: ClosedRange<Date>?) {
        self[endpoint].day = day
        self[endpoint].text = text
        if let day, bounds?.contains(day) != false { self[endpoint].browsingDay = day }
        shortcut = nil
    }

    func selecting(_ day: Date, at endpoint: LedgerRangeEndpoint, dates: LedgerCalendar,
                   bounds: ClosedRange<Date>?, maximumDays: Int?) -> Result<Self, Issue> {
        guard bounds?.contains(day) != false else { return .failure(.outsideBounds) }
        var candidate = self
        candidate.select(day, at: endpoint, bounds: bounds)
        if case .failure(let issue) = candidate.validated(dates: dates, bounds: bounds, maximumDays: maximumDays) {
            switch issue {
            case .outsideBounds, .reversed, .tooLong:
                guard endpoint == .start else { return .failure(issue) }
                // Start a fresh range when the previous end cannot be kept.
                candidate.end = Endpoint(day: nil, browsingDay: day)
            case .awaitingEnd:
                candidate.end.browsingDay = day
            case .invalidStart, .invalidEnd:
                // A calendar selection can repair one field while the other contains incomplete text.
                break
            }
        }
        return .success(candidate)
    }

    func validated(dates: LedgerCalendar, bounds: ClosedRange<Date>?,
                   maximumDays: Int? = nil) -> Result<LedgerDayRange, Issue> {
        guard let first = start.day else { return .failure(.invalidStart) }
        guard bounds?.contains(first) != false else { return .failure(.outsideBounds) }
        guard let last = end.day else { return .failure(end.text == nil ? .awaitingEnd : .invalidEnd) }
        guard bounds?.contains(last) != false else { return .failure(.outsideBounds) }
        guard let range = dates.range(start: first, end: last) else { return .failure(.reversed) }
        if let maximumDays, dates.dayCount(in: range) > maximumDays { return .failure(.tooLong) }
        return .success(range)
    }

    func calendarHighlight(dates: LedgerCalendar, bounds: ClosedRange<Date>?) -> LedgerDayRange? {
        switch validated(dates: dates, bounds: bounds) {
        case .success(let range): range
        case .failure(.awaitingEnd): start.day.map(dates.singleDay)
        case .failure: nil
        }
    }
}

enum LedgerCalendarQuickRange: String, CaseIterable {
    case lastSeven = "1w"
    case lastThirty = "30d"
    case thisMonth = "this-month"
    case lastMonth = "last-month"
    case yearToDate = "ytd"

    var periodWidth: LedgerPeriodWidth? {
        switch self {
        case .lastMonth: .months(1)
        case .lastSeven: .days(7)
        case .lastThirty: .days(30)
        case .thisMonth, .yearToDate: nil
        }
    }

    func range(in dates: LedgerCalendar, through reference: Date) -> LedgerDayRange? {
        let calendar = dates.calendar
        let day = calendar.startOfDay(for: reference)
        switch self {
        case .lastSeven: return dates.ending(on: day, days: 7)
        case .lastThirty: return dates.ending(on: day, days: 30)
        case .thisMonth:
            guard let month = calendar.dateInterval(of: .month, for: day) else { return nil }
            return dates.range(start: month.start, end: day)
        case .lastMonth:
            guard let month = calendar.dateInterval(of: .month, for: day),
                  let last = calendar.date(byAdding: .day, value: -1, to: month.start),
                  let previous = calendar.dateInterval(of: .month, for: last) else { return nil }
            return dates.range(start: previous.start, end: last)
        case .yearToDate:
            guard let year = calendar.dateInterval(of: .year, for: day) else { return nil }
            return dates.range(start: year.start, end: day)
        }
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

    static func civilInputLabel(_ input: String, locale: Locale, pattern: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .widthInsensitive, locale: locale)
        let civil = LedgerCalendar(timeZone: .gmt)
        if civil.day(text) != nil { return text }
        guard pattern != "yyyy-MM-dd" else { return nil }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = civil.calendar
        formatter.timeZone = .gmt
        formatter.dateFormat = pattern
        guard let day = formatter.date(from: text),
              formatter.string(from: day).compare(text, options: [.caseInsensitive], locale: locale) == .orderedSame
        else { return nil }
        let label = civil.label(day)
        return civil.day(label) == nil ? nil : label
    }

    func browsingDay(year: Int, month: Int, within bounds: ClosedRange<Date>, exactMonth: Bool = true) -> Date? {
        guard (1...9999).contains(year), (1...12).contains(month),
              let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)) else { return nil }
        let day = min(max(first, bounds.lowerBound), bounds.upperBound)
        guard calendar.component(.year, from: day) == year,
              !exactMonth || calendar.component(.month, from: day) == month else { return nil }
        return day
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

    func availableRange(_ range: LedgerDayRange, within bounds: ClosedRange<Date>?,
                        maximumDays: Int? = nil) -> LedgerDayRange? {
        let start = bounds.map { max(range.start, $0.lowerBound) } ?? range.start
        let end = bounds.map { min(range.end, $0.upperBound) } ?? range.end
        guard let available = self.range(start: start, end: end),
              maximumDays.map({ dayCount(in: available) <= $0 }) ?? true else { return nil }
        return available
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


enum LedgerTimePrecision {
    case minute, second
}

enum LedgerClockPart: String, CaseIterable, Sendable {
    case hour, minute, second

    func validRange(usesTwelveHourClock: Bool) -> ClosedRange<Int> {
        switch self {
        case .hour: usesTwelveHourClock ? 1...12 : 0...23
        case .minute, .second: 0...59
        }
    }
}

struct LedgerLocalTime: Equatable, Sendable {
    let hour: Int
    let minute: Int
    let second: Int

    static let midnight = Self(validatedHour: 0, minute: 0, second: 0)

    init?(hour: Int, minute: Int, second: Int) {
        guard (0..<24).contains(hour), (0..<60).contains(minute), (0..<60).contains(second) else { return nil }
        self.init(validatedHour: hour, minute: minute, second: second)
    }

    init?(wireValue: String) {
        let parts = wireValue.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), parts.allSatisfy({ part in
            part.utf8.count == 2 && part.utf8.allSatisfy { (48...57).contains($0) }
        }), let hour = Int(parts[0]), let minute = Int(parts[1]) else { return nil }
        let second = parts.count == 3 ? Int(parts[2]) : 0
        guard let second else { return nil }
        self.init(hour: hour, minute: minute, second: second)
    }

    fileprivate init(at instant: Date, calendar: Calendar) {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: instant)
        self.init(validatedHour: parts.hour ?? 0, minute: parts.minute ?? 0, second: parts.second ?? 0)
    }

    private init(validatedHour hour: Int, minute: Int, second: Int) {
        self.hour = hour
        self.minute = minute
        self.second = second
    }

    var wireValue: String {
        String(format: "%02d:%02d:%02d", hour, minute, second)
    }

    var isAfternoon: Bool { hour >= 12 }

    func displayValue(for part: LedgerClockPart, usesTwelveHourClock: Bool) -> Int {
        switch part {
        case .hour:
            guard usesTwelveHourClock else { return hour }
            let withinHalfDay = hour % 12
            return withinHalfDay == 0 ? 12 : withinHalfDay
        case .minute:
            return minute
        case .second:
            return second
        }
    }

    func setting(_ part: LedgerClockPart, to value: Int, usesTwelveHourClock: Bool) -> Self? {
        guard part.validRange(usesTwelveHourClock: usesTwelveHourClock).contains(value) else { return nil }
        switch part {
        case .hour:
            let storedHour = usesTwelveHourClock ? value % 12 + (isAfternoon ? 12 : 0) : value
            return Self(validatedHour: storedHour, minute: minute, second: second)
        case .minute:
            return Self(validatedHour: hour, minute: value, second: second)
        case .second:
            return Self(validatedHour: hour, minute: minute, second: value)
        }
    }

    func stepping(_ part: LedgerClockPart, by offset: Int, usesTwelveHourClock: Bool) -> Self {
        let range = part.validRange(usesTwelveHourClock: usesTwelveHourClock)
        let current = displayValue(for: part, usesTwelveHourClock: usesTwelveHourClock)
        let width = range.upperBound - range.lowerBound + 1
        let wrapped = (current - range.lowerBound + offset % width + width) % width
        return setting(part, to: range.lowerBound + wrapped, usesTwelveHourClock: usesTwelveHourClock) ?? self
    }

    func settingAfternoon(_ value: Bool) -> Self {
        Self(validatedHour: hour % 12 + (value ? 12 : 0), minute: minute, second: second)
    }

    func replacingHourAndMinute(hour: Int, minute: Int) -> Self? {
        Self(hour: hour, minute: minute, second: second)
    }
}

struct LedgerClockDialDraft {
    let original: LedgerLocalTime
    let usesTwelveHourClock: Bool
    var time: LedgerLocalTime
    var mode: LedgerClockPart = .hour
    private(set) var editedSecond = false

    init(time: LedgerLocalTime, usesTwelveHourClock: Bool) {
        self.original = time
        self.time = time
        self.usesTwelveHourClock = usesTwelveHourClock
    }

    var selection: Int { time.displayValue(for: mode, usesTwelveHourClock: usesTwelveHourClock) }

    mutating func step(by offset: Int) {
        time = time.stepping(mode, by: offset, usesTwelveHourClock: usesTwelveHourClock)
        if mode == .second { editedSecond = true }
    }

    mutating func confirm(_ value: Int) {
        guard let updated = time.setting(mode, to: value, usesTwelveHourClock: usesTwelveHourClock) else { return }
        time = updated
        switch mode {
        case .hour: mode = .minute
        case .minute: mode = .second
        case .second: editedSecond = true
        }
    }
}

struct LedgerClockDialScale {
    let mode: LedgerClockPart
    let usesTwelveHourClock: Bool

    var values: ClosedRange<Int> { mode.validRange(usesTwelveHourClock: usesTwelveHourClock) }
    var labels: [Int] { mode == .hour ? Array(values) : Array(stride(from: 0, to: 60, by: 5)) }

    private var positions: Int { mode == .hour ? 12 : 60 }
    private var hasInnerRing: Bool { mode == .hour && !usesTwelveHourClock }
    private let outerRadius: CGFloat = 0.413
    private let innerRadius: CGFloat = 0.265

    // Coordinates are fractions of the dial diameter, with zero at twelve o'clock.
    func point(for value: Int) -> CGPoint {
        let angle = CGFloat(value % positions) * 2 * .pi / CGFloat(positions)
        let radius = hasInnerRing && (value == 0 || value > 12) ? innerRadius : outerRadius
        return CGPoint(x: 0.5 + radius * sin(angle), y: 0.5 - radius * cos(angle))
    }

    func acceptsPointerStart(at point: CGPoint) -> Bool {
        (0.16...0.5).contains(radius(at: point))
    }

    func value(at point: CGPoint) -> Int? {
        let radius = radius(at: point)
        guard radius >= 0.16 else { return nil }
        let angle = atan2(point.x - 0.5, 0.5 - point.y)
        let spoke = Int((angle * CGFloat(positions) / (2 * .pi)).rounded())
        let wrapped = (spoke + positions) % positions
        if mode != .hour { return wrapped }
        if hasInnerRing && radius < (innerRadius + outerRadius) / 2 {
            return wrapped == 0 ? 0 : wrapped + 12
        }
        return wrapped == 0 ? 12 : wrapped
    }

    private func radius(at point: CGPoint) -> CGFloat {
        hypot(point.x - 0.5, point.y - 0.5)
    }
}

enum LedgerLocalDateTimeResolution: Equatable {
    case unique(Date)
    case nonexistent
    case ambiguous(earlier: Date, later: Date)
}

struct LedgerCalendarMonth {
    let start: Date
    let end: Date
    let days: [Date?]
    let weekdaySymbols: [String]
}

extension LedgerCalendar {
    func localTime(at instant: Date) -> LedgerLocalTime {
        LedgerLocalTime(at: instant, calendar: calendar)
    }

    func resolve(day: Date, time: LedgerLocalTime, preserving original: Date? = nil,
                 editedSecond: Bool = false) -> LedgerLocalDateTimeResolution {
        resolve(civilDate: label(day), time: time, preserving: original, editedSecond: editedSecond)
    }

    func resolve(civilDate: String, time: LedgerLocalTime,
                 preserving original: Date? = nil, editedSecond: Bool = false) -> LedgerLocalDateTimeResolution {
        if let original, label(original) == civilDate, localTime(at: original) == time {
            let wholeSecond = floor(original.timeIntervalSinceReferenceDate)
            return .unique(editedSecond ? Date(timeIntervalSinceReferenceDate: wholeSecond) : original)
        }
        let originalSeconds = original?.timeIntervalSinceReferenceDate ?? 0
        let fraction = editedSecond ? 0 : originalSeconds - floor(originalSeconds)
        let civil = LedgerCalendar(timeZone: .gmt)
        guard let neutralDay = civil.day(civilDate) else { return .nonexistent }
        let seconds = (time.hour * 60 + time.minute) * 60 + time.second
        let neutralTime = neutralDay.addingTimeInterval(TimeInterval(seconds))

        // Like the Go transaction validator, consider offsets on both sides
        // of local time changes, then require an exact civil and clock match.
        let offsets = Set(stride(from: -36 * 60, through: 36 * 60, by: 15).map { minutes in
            calendar.timeZone.secondsFromGMT(for: neutralTime.addingTimeInterval(TimeInterval(minutes * 60)))
        })
        let matches = offsets.compactMap { offset -> Date? in
            let candidate = neutralTime.addingTimeInterval(-TimeInterval(offset))
            return label(candidate) == civilDate && localTime(at: candidate) == time
                ? candidate.addingTimeInterval(fraction) : nil
        }.sorted()
        guard let earlier = matches.first, let later = matches.last else { return .nonexistent }
        return earlier == later ? .unique(earlier) : .ambiguous(earlier: earlier, later: later)
    }

    func dayBounds(_ bounds: ClosedRange<Date>?) -> ClosedRange<Date>? {
        bounds.map { calendar.startOfDay(for: $0.lowerBound)...calendar.startOfDay(for: $0.upperBound) }
    }

    func orderedRange(_ first: Date, _ second: Date) -> LedgerDayRange {
        let start = calendar.startOfDay(for: min(first, second))
        let end = calendar.startOfDay(for: max(first, second))
        return LedgerDayRange(start: start, end: end)
    }

    func dayCount(in range: LedgerDayRange) -> Int {
        let civil = LedgerCalendar(timeZone: .gmt)
        guard let first = civil.day(label(range.start)), let last = civil.day(label(range.end)),
              let distance = civil.calendar.dateComponents([.day], from: first, to: last).day else { return Int.max }
        return distance + 1
    }

    func month(containing date: Date, locale: Locale) -> LedgerCalendarMonth? {
        // Build cells from civil labels so a skipped local day leaves its
        // weekday column empty and subsequent dates retain their columns.
        let civil = LedgerCalendar(timeZone: .gmt)
        var displayCalendar = civil.calendar
        displayCalendar.locale = locale
        guard let neutralDay = civil.day(label(date)),
              let interval = displayCalendar.dateInterval(of: .month, for: neutralDay),
              let numbers = displayCalendar.range(of: .day, in: .month, for: neutralDay) else { return nil }

        let firstWeekday = displayCalendar.firstWeekday
        let weekday = displayCalendar.component(.weekday, from: interval.start)
        let symbols = displayCalendar.veryShortStandaloneWeekdaySymbols
        let weekdaySymbols = (0..<7).map { symbols[($0 + firstWeekday - 1) % 7] }
        let leading = (weekday - firstWeekday + 7) % 7
        let prefix = String(civil.label(interval.start).prefix(8))
        let dates = numbers.map { day(prefix + String(format: "%02d", $0)) }
        let available = dates.compactMap { $0 }
        guard let start = available.first, let end = available.last else { return nil }
        return LedgerCalendarMonth(start: start, end: end, days: Array(repeating: nil, count: leading) + dates,
                                   weekdaySymbols: weekdaySymbols)
    }
}

struct SearchMatcher {
    enum Mode { case allTerms, phrase, entityTerms, systemPhrase }

    let terms: [Substring]
    private let phrase: String
    private let mode: Mode
    private let options: String.CompareOptions
    private let locale: Locale

    init(_ query: String, locale: Locale, mode: Mode = .allTerms, ignoresWidth: Bool = false) {
        self.locale = locale
        self.mode = mode
        phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
        terms = query.split(whereSeparator: \.isWhitespace)
        options = ignoresWidth ? [.caseInsensitive, .diacriticInsensitive, .widthInsensitive] :
            [.caseInsensitive, .diacriticInsensitive]
    }

    func matches(_ fields: [String]) -> Bool {
        if terms.isEmpty { return true }
        switch mode {
        case .systemPhrase:
            return fields.contains { $0.localizedStandardContains(phrase) }
        case .phrase:
            return fields.contains { $0.range(of: phrase, options: options, locale: locale) != nil }
        case .allTerms, .entityTerms:
            return terms.allSatisfy { term in
                fields.contains { field in
                    // A suffix such as "B" in "Bank B" is a whole word.
                    if mode == .entityTerms, terms.count > 1, term.utf8.count == 1 {
                        return field.split { !$0.isLetter && !$0.isNumber }.contains {
                            $0.compare(term, options: options, locale: locale) == .orderedSame
                        }
                    }
                    return field.range(of: term, options: options, locale: locale) != nil
                }
            }
        }
    }
}

struct EntitySearchOption: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    var searchTerms: [String] = []
    var disabledReason: String? = nil
    var currencyCode: String? = nil

    static func currency(_ code: String, locale: Locale) -> Self {
        let name = locale.localizedString(forCurrencyCode: code) ?? code
        return Self(id: code, title: name, detail: name == code ? "" : code, currencyCode: code)
    }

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
        let matcher = SearchMatcher(query, locale: locale, mode: .entityTerms, ignoresWidth: true)
        return options.filter { matcher.matches([$0.title, $0.detail] + $0.searchTerms) }
    }
}

struct EntitySelectionDraft {
    private(set) var ids: Set<String>
    let maximum: Int?

    init(ids: Set<String> = [], maximum: Int? = nil) {
        self.ids = ids
        self.maximum = maximum
    }

    func canToggle(_ id: String) -> Bool {
        ids.contains(id) || maximum.map { ids.count < $0 } != false
    }

    mutating func toggle(_ id: String) {
        guard canToggle(id) else { return }
        if ids.remove(id) == nil { ids.insert(id) }
    }

    mutating func clear() { ids.removeAll() }

    static func orderedIDs(_ ids: Set<String>, preserving previous: [String]) -> [String] {
        var remaining = ids
        let retained = previous.filter { remaining.remove($0) != nil }
        return retained + remaining.sorted()
    }
}
