import Foundation

@main
enum LedgerDateRangeChecks {
    static func main() throws {
        let calendar = LedgerCalendar(timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        func day(_ label: String) -> Date { calendar.day(label)! }
        let bounds = day("2018-02-12")...day("2026-10-15")
        let original = calendar.range(start: day("2024-12-31"), end: day("2025-01-01"))!
        var draft = LedgerDateRangeDraft(range: original, shortcut: "preset")

        draft[.start].browsingDay = calendar.browsingDay(year: 2018, month: 12, within: bounds)!
        draft[.end].browsingDay = calendar.browsingDay(year: 2026, month: 10, within: bounds)!
        let browsed = try draft.validated(dates: calendar, bounds: bounds, maximumDays: 2).get()
        precondition(browsed == original && draft.shortcut == "preset")
        precondition(calendar.browsingDay(year: 2018, month: 1, within: bounds) == nil)
        precondition(calendar.browsingDay(year: 2018, month: 1, within: bounds, exactMonth: false) == bounds.lowerBound)
        precondition(calendar.browsingDay(year: 2026, month: 11, within: bounds, exactMonth: false) == bounds.upperBound)
        precondition(calendar.browsingDay(year: 2017, month: 1, within: bounds, exactMonth: false) == nil)

        draft.select(day("2018-12-24"), at: .start, bounds: bounds)
        let multiYear = try draft.validated(dates: calendar, bounds: bounds).get()
        precondition(calendar.label(multiYear.start) == "2018-12-24" && multiYear.end == original.end)
        precondition(draft[.end].browsingDay == day("2026-10-01") && draft.shortcut == nil)
        precondition(draft.validated(dates: calendar, bounds: bounds, maximumDays: 2) == .failure(.tooLong))

        draft.select(day("2018-10-31"), at: .end, bounds: bounds)
        precondition(draft.validated(dates: calendar, bounds: bounds) == .failure(.reversed))
        precondition(draft.start.day == day("2018-12-24") && draft.end.day == day("2018-10-31"))
        draft.select(day("2018-12-24"), at: .end, bounds: bounds)
        let sameDay = try draft.validated(dates: calendar, bounds: bounds, maximumDays: 1).get()
        precondition(sameDay == calendar.singleDay(day("2018-12-24")))

        let locale = Locale(identifier: "en_US")
        let typed = LedgerCalendar.civilInputLabel(" 01/03/2025 ", locale: locale, pattern: "MM/dd/yyyy")
        let iso = LedgerCalendar.civilInputLabel("２０２５-０１-０３", locale: locale, pattern: "dd/MM/yyyy")
        precondition(typed == "2025-01-03" && iso == typed)
        precondition(LedgerCalendar.civilInputLabel("31/04/2025", locale: locale, pattern: "dd/MM/yyyy") == nil)
        draft.select(typed.flatMap(calendar.day), text: "01/03/2025", at: .end, bounds: bounds)
        precondition(draft.end.day == day("2025-01-03"))
        draft.select(nil, text: "2025-01-", at: .end, bounds: bounds)
        precondition(draft.validated(dates: calendar, bounds: bounds) == .failure(.invalidEnd))
        precondition(draft.end.browsingDay == day("2025-01-03") && draft.end.text == "2025-01-")
        draft.select(day("2027-01-01"), at: .end, bounds: bounds)
        precondition(draft.validated(dates: calendar, bounds: bounds) == .failure(.outsideBounds))
        precondition(draft.end.browsingDay == day("2025-01-03"))

        let recent = calendar.ending(on: day("2026-03-09"), days: 7)!
        draft = LedgerDateRangeDraft(range: recent, shortcut: "last-7")
        let preset = try draft.validated(dates: calendar, bounds: bounds, maximumDays: 7).get()
        precondition(calendar.label(preset.start) == "2026-03-03" && draft.shortcut == "last-7")
        precondition(calendar.calendar.dateComponents([.hour], from: preset.start, to: preset.end).hour == 143)
        precondition(original.start == day("2024-12-31") && original.end == day("2025-01-01"))
        print("Independent range browsing, dates, bounds, reversal, presets and DST day limits passed.")
    }
}
