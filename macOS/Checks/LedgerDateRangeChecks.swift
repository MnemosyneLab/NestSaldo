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
        for (reference, previousStart, previousEnd) in [
            ("2024-03-05", "2024-01-01", "2024-01-31"), ("2026-12-10", "2026-10-01", "2026-10-31")
        ] {
            let shortcut = LedgerCalendarQuickRange.lastMonth
            let selected = shortcut.range(in: calendar, through: day(reference))!
            let prior = calendar.adjacent(to: selected, forward: false, width: shortcut.periodWidth)!
            precondition(prior.start == day(previousStart) && prior.end == day(previousEnd))
            precondition(calendar.adjacent(to: prior, forward: true, width: shortcut.periodWidth) == selected)
        }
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

        try checkNewRange(dates: calendar)
        precondition(original.start == day("2024-12-31") && original.end == day("2025-01-01"))
        print("Independent browsing, disjoint range replacement, endpoint previews and rejection, closed-day presets and inclusive day counts passed.")
    }

    private static func checkNewRange(dates: LedgerCalendar) throws {
        func day(_ label: String) -> Date { dates.day("2026-" + label)! }
        let bounds = day("11-01")...day("12-14")
        let november = dates.range(start: day("11-02"), end: day("11-08"))!
        let december = dates.range(start: day("12-01"), end: day("12-07"))!

        func select(_ label: String, at endpoint: LedgerRangeEndpoint, in draft: LedgerDateRangeDraft)
            -> Result<LedgerDateRangeDraft, LedgerDateRangeDraft.Issue> {
            draft.selecting(day(label), at: endpoint, dates: dates, bounds: bounds, maximumDays: 7)
        }

        for (applied, newStart, newEnd, expected) in [
            (november, "12-01", "12-07", december), // The old end precedes the new start.
            (december, "11-02", "11-08", november), // Keeping the old end would exceed the limit.
        ] {
            let opening = LedgerDateRangeDraft(range: applied, shortcut: "1w")
            let pending = try select(newStart, at: .start, in: opening).get()
            precondition(pending.start.day == day(newStart) && pending.end.day == nil)
            precondition(pending.end.text == nil && pending.end.browsingDay == day(newStart) && pending.shortcut == nil)
            precondition(pending.validated(dates: dates, bounds: bounds, maximumDays: 7) == .failure(.awaitingEnd))
            precondition(pending.calendarHighlight(dates: dates, bounds: bounds) == dates.singleDay(day(newStart)))

            let completed = try select(newEnd, at: .end, in: pending).get()
            precondition(completed.validated(dates: dates, bounds: bounds, maximumDays: 7) == .success(expected))
            precondition(pending.end.day == nil && opening.validated(dates: dates, bounds: bounds) == .success(applied))
        }

        let opening = LedgerDateRangeDraft(range: november, shortcut: "1w")
        let pending = try select("12-01", at: .start, in: opening).get()
        for (label, expectedIssue) in [
            ("11-30", LedgerDateRangeDraft.Issue.reversed), ("12-08", .tooLong), ("12-15", .outsideBounds),
        ] {
            guard case .failure(let issue) = select(label, at: .end, in: pending), issue == expectedIssue else {
                preconditionFailure("Expected \(expectedIssue) for pending end \(label)")
            }
        }
        guard case .failure(.outsideBounds) = select("12-15", at: .start, in: opening) else {
            preconditionFailure("An out-of-bounds start cannot create a draft.")
        }

        let movedAnchor = try select("12-02", at: .start, in: pending).get()
        precondition(movedAnchor.end.day == nil && movedAnchor.end.browsingDay == day("12-02"))
        let shorter = try select("11-03", at: .start, in: opening).get()
        precondition(shorter.end.day == november.end)
        let editedEnd = try select("11-05", at: .end, in: opening).get()
        precondition(editedEnd.start.day == november.start)
    }
}
