import AppKit
import SwiftUI

// Date values in this field are day carriers in the supplied LedgerCalendar.
struct LedgerDateField: View {
    let title: String
    @Binding var selection: Date?
    let dates: LedgerCalendar
    let strings: AppLocalization
    let clock: () -> Date
    let accessibilityID: String
    var lowerBound: Date? = nil
    var upperBound: Date? = nil
    var allowsClear = false
    var showsInlineEditor = false

    @State private var presented = false
    @State private var referenceDay: Date?

    private var bounds: PickerDayBounds {
        PickerDayBounds(calendar: dates.calendar, lowerBound: lowerBound, upperBound: upperBound)
    }

    private var display: String {
        selection.map { strings.civilDate(dates.label($0)) } ?? strings.catalog("catalog.inputChooseDate")
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                if showsInlineEditor, selection != nil {
                    NativeLedgerDatePicker(
                        value: Binding(
                            get: { selection ?? bounds.clamp(dates.calendar.startOfDay(for: clock())) },
                            set: { selection = dates.calendar.startOfDay(for: $0) }
                        ),
                        elements: .yearMonthDay,
                        calendar: dates.calendar,
                        locale: strings.locale,
                        label: title,
                        identifier: accessibilityID,
                        minimum: bounds.lowerDay,
                        maximum: bounds.upperDay
                    )
                    .fixedSize()
                }
                Button {
                    referenceDay = dates.calendar.startOfDay(for: clock())
                    presented = true
                } label: {
                    if showsInlineEditor, selection != nil {
                        Image(systemName: "calendar")
                    } else {
                        Label(display, systemImage: "calendar")
                    }
                }
                .help(strings.catalog("catalog.inputChooseDate"))
                .accessibilityIdentifier(showsInlineEditor && selection != nil ? accessibilityID + "-calendar" : accessibilityID)
                .accessibilityLabel(showsInlineEditor && selection != nil ? strings.catalog("catalog.inputChooseDate") : title)
                .accessibilityValue(display)
                .popover(isPresented: $presented, arrowEdge: .bottom) {
                    if let referenceDay {
                        VStack(alignment: .leading, spacing: 10) {
                            LedgerCalendarMonthPicker(
                                dates: dates, locale: strings.locale, referenceDay: referenceDay,
                                initialDay: bounds.clamp(selection ?? referenceDay), allowedDays: bounds.closedRange,
                                selection: selection.map(dates.singleDay),
                                previousMonthLabel: strings.catalog("catalog.inputPreviousMonth"),
                                nextMonthLabel: strings.catalog("catalog.inputNextMonth")
                            ) { day in
                                selection = day
                                presented = false
                            }
                            if allowsClear, selection != nil {
                                Button(strings.catalog("catalog.inputClear")) {
                                    selection = nil
                                    presented = false
                                }
                                .accessibilityIdentifier(accessibilityID + "-clear")
                            }
                        }
                        .padding(12)
                        .frame(width: 285)
                        .onExitCommand { presented = false }
                    }
                }
            }
            .disabled(!bounds.isValid)
        }
    }
}

// The existing forms keep their inline AppKit editor and identifier. The adjacent calendar
// uses the same binding, ledger zone, and bounds as the original form.
struct LedgerCivilDateField: View {
    let title: String
    @Binding var date: Date
    let bounds: ClosedRange<Date>
    let dates: LedgerCalendar
    let locale: Locale
    let accessibilityID: String
    var strings: AppLocalization? = nil
    var clock: () -> Date = Date.init

    var body: some View {
        LedgerDateField(
            title: title, selection: Binding(get: { date }, set: { if let day = $0 { date = day } }),
            dates: dates, strings: strings ?? AppLocalization(AppLanguage.resolve(.system, systemLocale: locale.identifier)),
            clock: clock, accessibilityID: accessibilityID,
            lowerBound: bounds.lowerBound, upperBound: bounds.upperBound, showsInlineEditor: true
        )
    }
}

struct LedgerLocalTimeField: View {
    let title: String
    @Binding var time: LedgerLocalTime
    let precision: LedgerTimePrecision
    let strings: AppLocalization
    let accessibilityID: String

    // AppKit edits clock components on this DST-free carrier. Ledger wall-time
    // validation takes place only when a caller combines a separate day and time.
    private let carrier = LedgerCalendar(timeZone: .gmt)

    var body: some View {
        LabeledContent(title) {
            NativeLedgerDatePicker(
                value: Binding(
                    get: {
                        let second = precision == .second ? time.second : 0
                        return Date(timeIntervalSince1970: Double(time.hour * 3600 + time.minute * 60 + second))
                    },
                    set: { value in
                        let edited = carrier.localTime(at: value)
                        switch precision {
                        case .minute:
                            if let updated = time.replacingHourAndMinute(hour: edited.hour, minute: edited.minute) {
                                time = updated
                            }
                        case .second:
                            time = edited
                        }
                    }
                ),
                elements: precision == .second ? .hourMinuteSecond : .hourMinute,
                calendar: carrier.calendar,
                locale: strings.clockLocale,
                label: title,
                identifier: accessibilityID
            )
            .fixedSize()
        }
    }
}

// This binding contains an instant. The popover edits a civil day and wall time
// separately, then resolves both together in the ledger calendar on Apply.
struct LedgerDateTimeField: View {
    let title: String
    @Binding var selection: Date
    let dates: LedgerCalendar
    let strings: AppLocalization
    let clock: () -> Date
    let precision: LedgerTimePrecision
    let accessibilityID: String
    var lowerBound: Date? = nil
    var upperBound: Date? = nil

    @State private var presented = false
    @State private var draft: Draft?

    private struct Draft {
        let referenceDay: Date
        let original: Date
        var day: Date
        var time: LedgerLocalTime
    }

    private var bounds: PickerDayBounds {
        PickerDayBounds(calendar: dates.calendar, lowerBound: lowerBound, upperBound: upperBound)
    }

    private func result(for draft: Draft) -> (instant: Date?, error: String?) {
        switch dates.resolve(day: draft.day, time: draft.time, preserving: draft.original) {
        case .nonexistent:
            return (nil, strings.catalog("catalog.inputMissingLocalTime"))
        case .ambiguous:
            return (nil, strings.catalog("catalog.inputRepeatedLocalTime"))
        case .unique(let instant):
            if lowerBound.map({ instant < $0 }) == true || upperBound.map({ instant > $0 }) == true {
                return (nil, strings.catalog("catalog.inputDateTimeBounds"))
            }
            return (instant, nil)
        }
    }

    var body: some View {
        LabeledContent(title) {
            let display = strings.withTimeZone(dates.calendar.timeZone).timestamp(selection, precision: precision)
            Button {
                draft = Draft(referenceDay: dates.calendar.startOfDay(for: clock()), original: selection,
                              day: dates.calendar.startOfDay(for: selection), time: dates.localTime(at: selection))
                presented = true
            } label: {
                Label(display, systemImage: "calendar.badge.clock")
            }
            .accessibilityIdentifier(accessibilityID)
            .accessibilityLabel(title)
            .accessibilityValue(display)
            .disabled(!bounds.isValid)
            .popover(isPresented: $presented, arrowEdge: .bottom) {
                if let draft {
                    editor(draft)
                }
            }
        }
    }

    private func editor(_ value: Draft) -> some View {
        let result = result(for: value)
        return VStack(alignment: .leading, spacing: 10) {
            LedgerCalendarMonthPicker(
                dates: dates, locale: strings.locale, referenceDay: value.referenceDay,
                initialDay: bounds.clamp(value.day), allowedDays: bounds.closedRange,
                selection: dates.singleDay(value.day),
                previousMonthLabel: strings.catalog("catalog.inputPreviousMonth"),
                nextMonthLabel: strings.catalog("catalog.inputNextMonth")
            ) { day in
                draft?.day = day
            }
            LedgerLocalTimeField(
                title: strings.catalog("catalog.inputTime"),
                time: Binding(get: { draft?.time ?? value.time }, set: { draft?.time = $0 }),
                precision: precision, strings: strings, accessibilityID: accessibilityID + "-time"
            )
            if let error = result.error {
                Text(error)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(accessibilityID + "-error")
            }
            Divider()
            HStack {
                Button(strings.catalog("catalog.cancel"), role: .cancel) { presented = false }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(strings.catalog("catalog.inputApply")) {
                    if let draft, draft.original == selection, let instant = self.result(for: draft).instant {
                        selection = instant
                        presented = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier(accessibilityID + "-apply")
                .disabled(result.instant == nil || value.original != selection)
            }
        }
        .padding(12)
        .frame(width: 285)
        .onExitCommand { presented = false }
    }
}

private struct PickerDayBounds {
    let calendar: Calendar
    let lowerBound: Date?
    let upperBound: Date?

    var isValid: Bool {
        guard let lowerBound, let upperBound else { return true }
        return lowerBound <= upperBound
    }

    var lowerDay: Date? { lowerBound.map { calendar.startOfDay(for: $0) } }
    var upperDay: Date? { upperBound.map { calendar.startOfDay(for: $0) } }

    var closedRange: ClosedRange<Date>? {
        guard isValid, lowerBound != nil || upperBound != nil else { return nil }
        let first = lowerDay ?? min(.distantPast, upperDay ?? .distantPast)
        let distantLast = calendar.date(from: DateComponents(year: 9999, month: 12, day: 31)) ?? .distantFuture
        let last = upperDay ?? max(distantLast, first)
        return first...last
    }

    func clamp(_ date: Date) -> Date {
        guard let closedRange else { return date }
        return min(max(date, closedRange.lowerBound), closedRange.upperBound)
    }
}

private struct NativeLedgerDatePicker: NSViewRepresentable {
    @Binding var value: Date
    let elements: NSDatePicker.ElementFlags
    let calendar: Calendar
    let locale: Locale
    let label: String
    let identifier: String
    var minimum: Date? = nil
    var maximum: Date? = nil

    func makeCoordinator() -> Coordinator { Coordinator(value: $value) }

    func makeNSView(context: Context) -> NSDatePicker {
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = elements
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.changed(_:))
        picker.setAccessibilityIdentifier(identifier)
        return picker
    }

    func updateNSView(_ picker: NSDatePicker, context: Context) {
        context.coordinator.value = $value
        // Explicitly configure AppKit, which can otherwise inherit the device's zone.
        if picker.calendar != calendar { picker.calendar = calendar }
        if picker.locale != locale { picker.locale = locale }
        if picker.timeZone != calendar.timeZone { picker.timeZone = calendar.timeZone }
        if picker.datePickerElements != elements { picker.datePickerElements = elements }
        if picker.minDate != minimum || picker.maxDate != maximum {
            picker.minDate = nil
            picker.maxDate = maximum
            picker.minDate = minimum
        }
        if picker.dateValue != value { picker.dateValue = value }
        picker.isEnabled = context.environment.isEnabled
        picker.setAccessibilityLabel(label)
    }

    final class Coordinator: NSObject {
        var value: Binding<Date>

        init(value: Binding<Date>) { self.value = value }

        @MainActor @objc func changed(_ picker: NSDatePicker) {
            value.wrappedValue = picker.dateValue
        }
    }
}
