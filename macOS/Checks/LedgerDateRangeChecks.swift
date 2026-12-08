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

        let hover = try draft.selecting(day("2026-03-08"), at: .end, dates: calendar,
                                        bounds: bounds, maximumDays: 7).get()
        precondition(draft.end.day == day("2026-03-09") && draft.shortcut == "last-7")
        precondition(hover.start.day == draft.start.day && hover.end.day == day("2026-03-08") && hover.shortcut == nil)
        if case .failure(.reversed) = draft.selecting(day("2026-03-02"), at: .end, dates: calendar,
                                                      bounds: bounds, maximumDays: 7) {} else {
            preconditionFailure("Reversed calendar selection must leave the draft untouched.")
        }
        if case .failure(.outsideBounds) = draft.selecting(day("2026-10-16"), at: .end, dates: calendar,
                                                           bounds: bounds, maximumDays: nil) {} else {
            preconditionFailure("Calendar selection must respect the caller's bounds.")
        }
        if case .failure(.tooLong) = draft.selecting(day("2026-03-10"), at: .end, dates: calendar,
                                                     bounds: bounds, maximumDays: 7) {} else {
            preconditionFailure("The inclusive day limit must apply to calendar selection.")
        }
        let editedStart = try draft.selecting(day("2026-03-04"), at: .start, dates: calendar,
                                               bounds: bounds, maximumDays: 7).get()
        precondition(editedStart.end.day == draft.end.day && draft.start.day == day("2026-03-03"))
        precondition(calendar.dayCount(in: multiYear) > 2_000)
        precondition(calendar.dayCount(in: original) == 2)
        precondition(calendar.dayCount(in: preset) == 7)
        let fall = calendar.range(start: day("2026-10-31"), end: day("2026-11-02"))!
        precondition(calendar.dayCount(in: fall) == 3)
        let previousMonth = LedgerCalendarQuickRange.lastMonth.range(in: calendar, through: day("2024-03-05"))!
        precondition(previousMonth.start == day("2024-02-01") && previousMonth.end == day("2024-02-29"))
        precondition(calendar.dayCount(in: previousMonth) == 29)
        let previousYear = LedgerCalendarQuickRange.lastMonth.range(in: calendar, through: day("2025-01-04"))!
        precondition(previousYear.start == day("2024-12-01") && previousYear.end == day("2024-12-31"))
        let closed = day("2024-03-08")
        let closedBounds = day("2024-02-26")...closed
        let year = LedgerCalendarQuickRange.yearToDate.range(in: calendar, through: closed)!
        precondition(calendar.availableRange(year, within: closedBounds, maximumDays: 12)?.start == closedBounds.lowerBound)
        precondition(calendar.availableRange(year, within: closedBounds, maximumDays: 11) == nil)
        let month = LedgerCalendarQuickRange.thisMonth.range(in: calendar, through: closed)!
        precondition(month.start == day("2024-03-01") && month.end == closed)
        let thirty = LedgerCalendarQuickRange.lastThirty.range(in: calendar, through: closed)!
        precondition(calendar.dayCount(in: thirty) == 30 && thirty.end == closed)

        precondition(original.start == day("2024-12-31") && original.end == day("2025-01-01"))
        print("Independent browsing, endpoint previews and rejection, closed-day presets and inclusive day counts passed.")
    }
}
