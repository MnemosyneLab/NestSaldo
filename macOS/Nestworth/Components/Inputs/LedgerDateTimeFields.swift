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

    @State private var opening: Opening?
    @State private var keyboardFocusRequest: UUID?
    @State private var returningFocus: UUID?
    @FocusState private var triggerFocused: Bool

    private struct Opening: Identifiable {
        let id = UUID()
        let referenceDay: Date
        let selection: Date?
        let sourceWindow: NSWindow?
    }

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
                    triggerFocused = false
                    keyboardFocusRequest = nil
                    opening = Opening(referenceDay: dates.calendar.startOfDay(for: clock()),
                                      selection: selection, sourceWindow: NSApp.keyWindow)
                } label: {
                    if showsInlineEditor, selection != nil {
                        Image(systemName: "calendar")
                    } else {
                        Label(display, systemImage: "calendar")
                    }
                }
                .focused($triggerFocused)
                .help(strings.catalog("catalog.inputChooseDate"))
                .accessibilityIdentifier(showsInlineEditor && selection != nil ? accessibilityID + "-calendar" : accessibilityID)
                .accessibilityLabel(showsInlineEditor && selection != nil ? strings.catalog("catalog.inputChooseDate") : title)
                .accessibilityValue(display)
                .popover(item: $opening, arrowEdge: .bottom) { day in
                    VStack(alignment: .leading, spacing: 10) {
                        LedgerCalendarMonthPicker(
                            dates: dates, locale: strings.locale, referenceDay: day.referenceDay,
                            initialDay: bounds.clamp(day.selection ?? day.referenceDay), allowedDays: bounds.closedRange,
                            selection: day.selection.map(dates.singleDay),
                            previousMonthLabel: strings.catalog("catalog.inputPreviousMonth"),
                            nextMonthLabel: strings.catalog("catalog.inputNextMonth"),
                            onSelect: { chosen in
                                selection = chosen
                                close(day)
                            },
                            keyboardFocusRequest: keyboardFocusRequest
                        )
                        if allowsClear, day.selection != nil {
                            Button(strings.catalog("catalog.inputClear")) {
                                selection = nil
                                close(day)
                            }
                            .accessibilityIdentifier(accessibilityID + "-clear")
                        }
                    }
                    .padding(12)
                    .frame(width: 285)
                    .background {
                        LedgerCalendarPopoverKeyboard(sourceWindow: day.sourceWindow,
                                                      focusCalendar: { keyboardFocusRequest = UUID() },
                                                      cancel: { close(day) })
                            .accessibilityHidden(true)
                    }
                    .focusSection()
                    .onExitCommand { close(day) }
                    .onDisappear { restoreTrigger(after: day) }
                }
            }
            .disabled(!bounds.isValid)
        }
    }

    private func close(_ day: Opening) {
        guard opening?.id == day.id else { return }
        returningFocus = day.id
        opening = nil
    }

    private func restoreTrigger(after day: Opening) {
        guard returningFocus == day.id else { return }
        returningFocus = nil
        DispatchQueue.main.async {
            guard opening == nil else { return }
            if let window = day.sourceWindow, window.isVisible {
                if !window.isKeyWindow { window.makeKey() }
                window.makeFirstResponder(nil)
            }
            triggerFocused = true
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
    var onCancel: (() -> Void)? = nil

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 3) {
                segment(.hour, label: "catalog.inputClockHour", suffix: "hour")
                separator
                segment(.minute, label: "catalog.inputClockMinute", suffix: "minute")
                if precision == .second {
                    separator
                    segment(.second, label: "catalog.inputClockSecond", suffix: "second")
                }
                if strings.usesTwelveHourClock {
                    let periods = strings.clockPeriods
                    Picker(strings.catalog("catalog.inputClockPeriod"), selection: Binding(
                        get: { time.isAfternoon },
                        set: { time = time.settingAfternoon($0) }
                    )) {
                        Text(periods.morning).tag(false)
                        Text(periods.afternoon).tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                    .accessibilityIdentifier(accessibilityID + "-period")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(accessibilityID)
        }
    }

    private var separator: some View {
        Text(":").accessibilityHidden(true)
    }

    private func segment(_ part: LedgerClockPart, label: String, suffix: String) -> some View {
        NativeLedgerClockPartField(
            time: $time, part: part, usesTwelveHourClock: strings.usesTwelveHourClock,
            locale: strings.locale, label: strings.catalog(label), identifier: accessibilityID + "-" + suffix,
            onCancel: onCancel
        )
        .frame(width: 32)
    }
}

// Each clock segment keeps its own AppKit field editor. A value change in one
// segment does not replace the field editor or move the window's first responder.
private struct NativeLedgerClockPartField: NSViewRepresentable {
    @Binding var time: LedgerLocalTime
    let part: LedgerClockPart
    let usesTwelveHourClock: Bool
    let locale: Locale
    let label: String
    let identifier: String
    let onCancel: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(frame: .zero)
        field.isEditable = true
        field.isSelectable = true
        field.alignment = .center
        field.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        field.delegate = context.coordinator
        field.setAccessibilityIdentifier(identifier)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.owner = self
        context.coordinator.render(field)
        if field.isEnabled != context.environment.isEnabled { field.isEnabled = context.environment.isEnabled }
        field.setAccessibilityLabel(label)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var owner: NativeLedgerClockPartField
        private var renderedValue: Int?

        init(owner: NativeLedgerClockPartField) { self.owner = owner }

        private var value: Int {
            owner.time.displayValue(for: owner.part, usesTwelveHourClock: owner.usesTwelveHourClock)
        }

        private var formattedValue: String { String(format: "%02d", value) }

        func render(_ field: NSTextField) {
            guard renderedValue != value else { return }
            if let editor = field.currentEditor() as? NSTextView {
                guard !editor.hasMarkedText() else { return }
                replaceText(in: editor)
            } else {
                field.stringValue = formattedValue
            }
            renderedValue = value
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField,
                  let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText() else { return }
            let input = editor.string.folding(options: .widthInsensitive, locale: owner.locale)
            if input.isEmpty || (input == "0" && owner.part == .hour && owner.usesTwelveHourClock) { return }
            guard input.utf8.count <= 2, input.utf8.allSatisfy({ (48...57).contains($0) }),
                  let number = Int(input),
                  let updated = owner.time.setting(owner.part, to: number, usesTwelveHourClock: owner.usesTwelveHourClock)
            else {
                replaceText(in: editor)
                return
            }
            renderedValue = number
            if updated != owner.time { owner.time = updated }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            field.stringValue = formattedValue
            renderedValue = value
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            let offset: Int
            switch commandSelector {
            case #selector(NSResponder.moveUp(_:)): offset = 1
            case #selector(NSResponder.moveDown(_:)): offset = -1
            case #selector(NSResponder.cancelOperation(_:)):
                guard let cancel = owner.onCancel else { return false }
                cancel()
                return true
            default: return false
            }
            owner.time = owner.time.stepping(owner.part, by: offset, usesTwelveHourClock: owner.usesTwelveHourClock)
            renderedValue = value
            replaceText(in: textView)
            return true
        }

        private func replaceText(in editor: NSTextView) {
            let display = formattedValue
            if editor.string != display {
                editor.string = display
                editor.didChangeText()
            }
            editor.setSelectedRange(NSRange(location: 0, length: display.utf16.count))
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

    @State private var opening: Draft?

    private struct Draft: Identifiable {
        let id = UUID()
        let referenceDay: Date
        let original: Date
        var day: Date
        var time: LedgerLocalTime
    }

    private var bounds: PickerDayBounds {
        PickerDayBounds(calendar: dates.calendar, lowerBound: lowerBound, upperBound: upperBound)
    }

    var body: some View {
        LabeledContent(title) {
            let display = strings.withTimeZone(dates.calendar.timeZone).timestamp(selection, precision: precision)
            Button {
                let original = selection
                opening = Draft(referenceDay: dates.calendar.startOfDay(for: clock()), original: original,
                                day: dates.calendar.startOfDay(for: original), time: dates.localTime(at: original))
            } label: {
                Label(display, systemImage: "calendar.badge.clock")
            }
            .accessibilityIdentifier(accessibilityID)
            .accessibilityLabel(title)
            .accessibilityValue(display)
            .disabled(!bounds.isValid)
            .popover(item: $opening, arrowEdge: .bottom) { draft in
                Editor(selection: $selection, dates: dates, strings: strings, precision: precision,
                       accessibilityID: accessibilityID, bounds: bounds, draft: draft,
                       close: { opening = nil })
                    .id(draft.id)
            }
        }
    }

    private struct Editor: View {
        @Binding var selection: Date
        let dates: LedgerCalendar
        let strings: AppLocalization
        let precision: LedgerTimePrecision
        let accessibilityID: String
        let bounds: PickerDayBounds
        @State var draft: Draft
        let close: () -> Void

        private var result: (instant: Date?, error: String?) {
            switch dates.resolve(day: draft.day, time: draft.time, preserving: draft.original) {
            case .nonexistent:
                return (nil, strings.catalog("catalog.inputMissingLocalTime"))
            case .ambiguous:
                return (nil, strings.catalog("catalog.inputRepeatedLocalTime"))
            case .unique(let instant):
                if bounds.lowerBound.map({ instant < $0 }) == true || bounds.upperBound.map({ instant > $0 }) == true {
                    return (nil, strings.catalog("catalog.inputDateTimeBounds"))
                }
                return (instant, nil)
            }
        }

        var body: some View {
            let result = self.result
            VStack(alignment: .leading, spacing: 10) {
                LedgerCalendarMonthPicker(
                    dates: dates, locale: strings.locale, referenceDay: draft.referenceDay,
                    initialDay: bounds.clamp(draft.day), allowedDays: bounds.closedRange,
                    selection: dates.singleDay(draft.day),
                    previousMonthLabel: strings.catalog("catalog.inputPreviousMonth"),
                    nextMonthLabel: strings.catalog("catalog.inputNextMonth")
                ) { draft.day = $0 }
                LedgerLocalTimeField(title: strings.catalog("catalog.inputTime"), time: $draft.time,
                                     precision: precision, strings: strings,
                                     accessibilityID: accessibilityID + "-time", onCancel: close)
                if let error = result.error {
                    Text(error)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(accessibilityID + "-error")
                }
                Divider()
                HStack {
                    Button(strings.catalog("catalog.cancel"), role: .cancel, action: close)
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(strings.catalog("catalog.inputApply")) {
                        if draft.original == selection, let instant = self.result.instant {
                            selection = instant
                            close()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier(accessibilityID + "-apply")
                    .disabled(result.instant == nil || draft.original != selection)
                }
            }
            .padding(12)
            .frame(width: 285)
            .onExitCommand(perform: close)
        }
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
        picker.datePickerElements = .yearMonthDay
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
