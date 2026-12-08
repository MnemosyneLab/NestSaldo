import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
enum LedgerClockDialChecks {
    static func main() throws {
        let hours = LedgerClockDialScale(mode: .hour, usesTwelveHourClock: false)
        let halfDay = LedgerClockDialScale(mode: .hour, usesTwelveHourClock: true)
        let minutes = LedgerClockDialScale(mode: .minute, usesTwelveHourClock: false)
        let seconds = LedgerClockDialScale(mode: .second, usesTwelveHourClock: true)

        for scale in [hours, halfDay, minutes, seconds] {
            for value in scale.values {
                let mark = scale.point(for: value)
                precondition(scale.acceptsPointerStart(at: mark))
                precondition(scale.value(at: mark) == value, "Incorrect hit for \(value) on the \(scale.mode) dial")
            }
            precondition(!scale.acceptsPointerStart(at: CGPoint(x: 0.5, y: 0.5)))
            precondition(!scale.acceptsPointerStart(at: .zero))
            precondition(scale.value(at: CGPoint(x: 0.5, y: 0.5)) == nil)
        }

        let original = LedgerLocalTime(wireValue: "18:23:37")!
        let midnight = original.setting(.hour, to: hours.value(at: hours.point(for: 0))!, usesTwelveHourClock: false)!
        precondition(midnight.wireValue == "00:23:37")
        let twelve = halfDay.value(at: halfDay.point(for: 12))!
        precondition(midnight.setting(.hour, to: twelve, usesTwelveHourClock: true)?.wireValue == "00:23:37")
        precondition(original.setting(.hour, to: twelve, usesTwelveHourClock: true)?.wireValue == "12:23:37")
        precondition(midnight.settingAfternoon(true).wireValue == "12:23:37")
        precondition(original.setting(.minute, to: 17, usesTwelveHourClock: false)?.wireValue == "18:17:37")

        let lateHour = midnight.setting(.hour, to: 23, usesTwelveHourClock: false)!
        let late = lateHour.setting(.minute, to: minutes.value(at: minutes.point(for: 59))!, usesTwelveHourClock: false)!
        precondition(late.wireValue == "23:59:37")
        precondition(late.stepping(.minute, by: 1, usesTwelveHourClock: false).wireValue == "23:00:37")
        precondition(late.stepping(.hour, by: 1, usesTwelveHourClock: false).wireValue == "00:59:37")
        precondition(midnight.stepping(.hour, by: 1, usesTwelveHourClock: true).wireValue == "01:23:37")

        let opening = LedgerLocalTime(wireValue: "23:59:58")!
        var draft = LedgerClockDialDraft(time: opening, usesTwelveHourClock: false)
        draft.confirm(23)
        precondition(draft.mode == .minute && draft.selection == 59)
        draft.step(by: 1)
        precondition(draft.mode == .minute && draft.time.wireValue == "23:00:58")
        draft.step(by: -1)
        draft.confirm(draft.selection)
        precondition(draft.mode == .second && draft.time == opening && !draft.editedSecond)
        draft.confirm(seconds.value(at: seconds.point(for: 0))!)
        precondition(draft.mode == .second && draft.time.wireValue == "23:59:00" && draft.editedSecond)
        draft.confirm(59)
        precondition(draft.mode == .second && draft.time.wireValue == "23:59:59")

        draft = LedgerClockDialDraft(time: opening, usesTwelveHourClock: true)
        draft.mode = .second
        draft.mode = .hour
        precondition(draft.selection == 11 && draft.time.isAfternoon && !draft.editedSecond)
        draft.confirm(12)
        draft.confirm(minutes.value(at: minutes.point(for: 59))!)
        precondition(draft.mode == .second && draft.time.wireValue == "12:59:58" && !draft.editedSecond)
        draft.step(by: 1)
        precondition(draft.mode == .second && draft.time.wireValue == "12:59:59" && draft.editedSecond)

        let calendar = LedgerCalendar(timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        let civilDay = calendar.day("2026-12-07")!
        let expected = try Date.ISO8601FormatStyle().parse("2026-12-08T07:59:37Z")
        precondition(calendar.resolve(day: civilDay, time: late, preserving: nil) == .unique(expected))
        precondition(calendar.label(expected) == "2026-12-07" && calendar.localTime(at: expected) == late)

        let originalInstant = expected.addingTimeInterval(21.625)
        precondition(calendar.localTime(at: originalInstant) == opening)
        draft = LedgerClockDialDraft(time: opening, usesTwelveHourClock: false)
        draft.mode = .minute
        draft.confirm(57)
        precondition(calendar.resolve(day: civilDay, time: draft.time, preserving: originalInstant,
                                      editedSecond: draft.editedSecond) == .unique(originalInstant.addingTimeInterval(-120)))
        let nextDay = calendar.day("2026-12-08")!
        precondition(calendar.resolve(day: nextDay, time: draft.time, preserving: originalInstant)
                     == .unique(originalInstant.addingTimeInterval(86_400 - 120)))
        draft.confirm(58)
        precondition(calendar.resolve(day: civilDay, time: draft.time, preserving: originalInstant,
                                      editedSecond: draft.editedSecond) == .unique(originalInstant.addingTimeInterval(-120.625)))
        precondition(calendar.resolve(day: civilDay, time: opening, preserving: originalInstant,
                                      editedSecond: true) == .unique(originalInstant.addingTimeInterval(-0.625)))
        let gapDay = calendar.day("2026-03-08")!
        let gapTime = LedgerLocalTime(wireValue: "02:30:59")!
        precondition(calendar.resolve(day: gapDay, time: gapTime, preserving: originalInstant) == .nonexistent)
        precondition(calendar.resolve(day: gapDay, time: gapTime, preserving: originalInstant,
                                      editedSecond: true) == .nonexistent)
        print("Clock dial hits, hour cycles, confirmation, optional seconds and ledger instant resolution passed.")
    }
}
