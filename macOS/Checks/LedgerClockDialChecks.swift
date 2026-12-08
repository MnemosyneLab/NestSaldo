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

        for scale in [hours, halfDay, minutes] {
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

        let calendar = LedgerCalendar(timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        let civilDay = calendar.day("2026-12-07")!
        let expected = try Date.ISO8601FormatStyle().parse("2026-12-08T07:59:37Z")
        precondition(calendar.resolve(day: civilDay, time: late, preserving: nil) == .unique(expected))
        precondition(calendar.label(expected) == "2026-12-07" && calendar.localTime(at: expected) == late)
        print("Clock dial hit areas, hour cycles, minute stepping and second-accurate ledger time passed.")
    }
}
