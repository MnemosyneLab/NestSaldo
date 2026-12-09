import AppKit
import SwiftUI

struct LedgerDateQuickAction: Identifiable {
    let id: String
    let title: String
    let date: Date
}

struct LedgerSingleDatePopoverContent: View {
    let title: String
    let selection: Date?
    let dates: LedgerCalendar
    let strings: AppLocalization
    let referenceDay: Date
    let lowerBound: Date?
    let upperBound: Date?
    let accessibilityID: String
    var allowsClear = false
    var quickActions: [LedgerDateQuickAction] = []
    var popover: LedgerPickerPopoverSession? = nil
    let onSelect: (Date) -> Void
    var onClear: (() -> Void)? = nil
    let onClose: () -> Void

    private var bounds: PickerDayBounds {
        PickerDayBounds(calendar: dates.calendar, lowerBound: lowerBound, upperBound: upperBound)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LedgerCalendarMonthPicker(
                dates: dates, locale: strings.locale, referenceDay: referenceDay,
                initialDay: bounds.clamp(selection ?? referenceDay), allowedDays: bounds.closedRange,
                selection: selection.map(dates.singleDay),
                previousMonthLabel: strings.catalog("catalog.inputPreviousMonth"),
                nextMonthLabel: strings.catalog("catalog.inputNextMonth"),
                onSelect: { chosen in
                    onSelect(chosen)
                    onClose()
                },
                popover: popover
            )
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
            .accessibilityIdentifier(accessibilityID)

            if !quickActions.isEmpty {
                Divider().opacity(0.6)
                HStack(spacing: 6) {
                    ForEach(quickActions) { action in
                        Button(action.title) {
                            onSelect(action.date)
                            onClose()
                        }
                        .accessibilityIdentifier(action.id)
                    }
                }
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if allowsClear, selection != nil, let onClear {
                Button(strings.catalog("catalog.inputClear")) {
                    onClear()
                    onClose()
                }
                .accessibilityIdentifier(accessibilityID + "-clear")
            }
        }
        .padding(12)
        .frame(width: 285)
        .focusSection()
        .onExitCommand(perform: onClose)
        .environment(\.calendar, dates.calendar)
        .environment(\.timeZone, dates.calendar.timeZone)
    }
}

// Date values in this field are day carriers in the supplied LedgerCalendar.
struct LedgerDateField: View {
    let title: String
    @Binding var selection: Date?
    let dates: LedgerCalendar
    let strings: AppLocalization
    let clock: () -> Date
    let accessibilityID: String
    let lowerBound: Date?
    let upperBound: Date?
    let allowsClear: Bool

    init(title: String, selection: Binding<Date?>, dates: LedgerCalendar, strings: AppLocalization,
         clock: @escaping () -> Date = Date.init, accessibilityID: String,
         lowerBound: Date? = nil, upperBound: Date? = nil, allowsClear: Bool = false) {
        self.title = title
        self._selection = selection
        self.dates = dates
        self.strings = strings
        self.clock = clock
        self.accessibilityID = accessibilityID
        self.lowerBound = lowerBound
        self.upperBound = upperBound
        self.allowsClear = allowsClear
    }

    init(title: String, date: Binding<Date>, bounds: ClosedRange<Date>,
         dates: LedgerCalendar, strings: AppLocalization, clock: @escaping () -> Date = Date.init,
         accessibilityID: String) {
        self.init(title: title, selection: Binding(
            get: { date.wrappedValue },
            set: { if let day = $0 { date.wrappedValue = day } }
        ), dates: dates, strings: strings, clock: clock, accessibilityID: accessibilityID,
            lowerBound: bounds.lowerBound, upperBound: bounds.upperBound)
    }

    private var bounds: PickerDayBounds {
        PickerDayBounds(calendar: dates.calendar, lowerBound: lowerBound, upperBound: upperBound)
    }

    private var display: String {
        selection.map { strings.civilDate(dates.label($0)) } ?? strings.catalog("catalog.inputChooseDate")
    }

    var body: some View {
        LabeledContent(title) { trigger }
            .disabled(!bounds.isValid)
    }

    private var trigger: some View {
        LedgerPickerTrigger(title: display, label: title, value: display, accessibilityID: accessibilityID,
                            help: strings.catalog("catalog.inputChooseDate"), appearance: .form,
                            presentation: .popover { popover in
            let referenceDay = dates.calendar.startOfDay(for: clock())
            return AnyView(
                LedgerSingleDatePopoverContent(
                    title: title,
                    selection: selection,
                    dates: dates,
                    strings: strings,
                    referenceDay: referenceDay,
                    lowerBound: lowerBound,
                    upperBound: upperBound,
                    accessibilityID: accessibilityID + "-calendar",
                    allowsClear: allowsClear,
                    popover: popover,
                    onSelect: { selection = $0 },
                    onClear: { selection = nil },
                    onClose: popover.close
                )
            )
        })
    }
}

struct LedgerLocalTimeField: View {
    let title: String
    @Binding var time: LedgerLocalTime
    let precision: LedgerTimePrecision
    let strings: AppLocalization
    let accessibilityID: String
    var onCancel: (() -> Void)? = nil
    var onSecondEdit: (() -> Void)? = nil
    // The combined editor hosts its dial in the same popover as its date draft.
    var embeddedDialOpen: Binding<Bool>? = nil

    @FocusState private var dialTriggerFocused: Bool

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
                dialTrigger
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(accessibilityID)
        }
    }

    @ViewBuilder private var dialTrigger: some View {
        let identifier = accessibilityID + "-dial"
        let label = strings.catalog("catalog.inputChooseTime")
        if let embeddedDialOpen {
            LedgerPickerTrigger(title: "", label: label, value: "", accessibilityID: identifier,
                                symbol: "clock", appearance: .form,
                                presentation: .action { embeddedDialOpen.wrappedValue = true })
                .help(label)
                .environment(\.fillsFormControlColumn, false)
                .focused($dialTriggerFocused)
                .onChange(of: embeddedDialOpen.wrappedValue) { wasOpen, isOpen in
                    if wasOpen && !isOpen { dialTriggerFocused = true }
                }
        } else {
            LedgerPickerTrigger(title: "", label: label, value: "", accessibilityID: identifier,
                                symbol: "clock", help: label, appearance: .form, presentation: .popover { popover in
                AnyView(LedgerClockDialEditor(title: title, time: $time, strings: strings,
                                             accessibilityID: identifier, onSecondEdit: onSecondEdit,
                                             close: popover.close))
            })
            .environment(\.fillsFormControlColumn, false)
        }
    }

    private var separator: some View {
        Text(":").accessibilityHidden(true)
    }

    private func segment(_ part: LedgerClockPart, label: String, suffix: String) -> some View {
        NativeLedgerClockPartField(
            time: $time, part: part, usesTwelveHourClock: strings.usesTwelveHourClock,
            locale: strings.locale, label: strings.catalog(label), identifier: accessibilityID + "-" + suffix,
            onCancel: onCancel, onEdit: part == .second ? onSecondEdit : nil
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
    let onEdit: (() -> Void)?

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
        private var isRendering = false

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
            guard !isRendering, let field = notification.object as? NSTextField,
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
            owner.onEdit?()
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
            owner.onEdit?()
            renderedValue = value
            replaceText(in: textView)
            return true
        }

        private func replaceText(in editor: NSTextView) {
            let display = formattedValue
            if editor.string != display {
                isRendering = true
                defer { isRendering = false }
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
    @Binding var selection: Date?
    let dates: LedgerCalendar
    let strings: AppLocalization
    let clock: () -> Date
    let precision: LedgerTimePrecision
    let accessibilityID: String
    let lowerBound: Date?
    let upperBound: Date?
    let allowsClear: Bool

    @State private var opening: Draft?

    init(title: String, selection: Binding<Date?>, dates: LedgerCalendar, strings: AppLocalization,
         clock: @escaping () -> Date, precision: LedgerTimePrecision, accessibilityID: String,
         lowerBound: Date? = nil, upperBound: Date? = nil, allowsClear: Bool = false) {
        self.title = title
        self._selection = selection
        self.dates = dates
        self.strings = strings
        self.clock = clock
        self.precision = precision
        self.accessibilityID = accessibilityID
        self.lowerBound = lowerBound
        self.upperBound = upperBound
        self.allowsClear = allowsClear
    }

    init(title: String, selection: Binding<Date>, dates: LedgerCalendar, strings: AppLocalization,
         clock: @escaping () -> Date, precision: LedgerTimePrecision, accessibilityID: String,
         lowerBound: Date? = nil, upperBound: Date? = nil) {
        self.init(title: title, selection: Binding<Date?>(
            get: { selection.wrappedValue },
            set: { if let instant = $0 { selection.wrappedValue = instant } }
        ), dates: dates, strings: strings, clock: clock, precision: precision, accessibilityID: accessibilityID,
            lowerBound: lowerBound, upperBound: upperBound)
    }

    private struct Draft: Identifiable {
        let id = UUID()
        let referenceDay: Date
        let original: Date?
        var day: Date
        var time: LedgerLocalTime
        var editedSecond = false
    }

    private var bounds: PickerDayBounds {
        PickerDayBounds(calendar: dates.calendar, lowerBound: lowerBound, upperBound: upperBound)
    }

    var body: some View {
        LabeledContent(title) {
            let display = selection.map { strings.withTimeZone(dates.calendar.timeZone).timestamp($0, precision: precision) }
                ?? strings.catalog("catalog.inputNone")
            LedgerPickerTrigger(title: display, label: title, value: display, accessibilityID: accessibilityID,
                                symbol: "calendar.badge.clock", appearance: .form, presentation: .action {
                let original = selection
                let now = clock()
                let initial = original ?? max(lowerBound ?? .distantPast, min(now, upperBound ?? .distantFuture))
                opening = Draft(referenceDay: dates.calendar.startOfDay(for: now), original: original,
                                day: dates.calendar.startOfDay(for: initial), time: dates.localTime(at: initial))
            })
            .disabled(!bounds.isValid)
            .popover(item: $opening, arrowEdge: .bottom) { draft in
                Editor(selection: $selection, dates: dates, strings: strings, precision: precision,
                       accessibilityID: accessibilityID, bounds: bounds, allowsClear: allowsClear, draft: draft,
                       close: { opening = nil })
                    .id(draft.id)
            }
        }
    }

    private struct Editor: View {
        @Binding var selection: Date?
        let dates: LedgerCalendar
        let strings: AppLocalization
        let precision: LedgerTimePrecision
        let accessibilityID: String
        let bounds: PickerDayBounds
        let allowsClear: Bool
        @State var draft: Draft
        let close: () -> Void
        @State var dialOpen = false

        private var result: (instant: Date?, error: String?) {
            switch dates.resolve(day: draft.day, time: draft.time, preserving: draft.original,
                                 editedSecond: draft.editedSecond) {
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
            ZStack(alignment: .topLeading) {
                // Keep the calendar mounted so its browsing position survives the dial.
                dateAndTime
                    .opacity(dialOpen ? 0 : 1)
                    .disabled(dialOpen)
                    .accessibilityHidden(dialOpen)
                if dialOpen {
                    LedgerClockDialEditor(title: strings.catalog("catalog.inputTime"), time: $draft.time,
                                          strings: strings, accessibilityID: accessibilityID + "-time-dial",
                                          focusOnAppear: true, onSecondEdit: { draft.editedSecond = true },
                                          close: { dialOpen = false })
                }
            }
            .onExitCommand {
                if dialOpen { dialOpen = false } else { close() }
            }
        }

        private var dateAndTime: some View {
            let result = self.result
            return VStack(alignment: .leading, spacing: 10) {
                LedgerCalendarMonthPicker(
                    dates: dates, locale: strings.locale, referenceDay: draft.referenceDay,
                    initialDay: bounds.clamp(draft.day), allowedDays: bounds.closedRange,
                    selection: dates.singleDay(draft.day),
                    previousMonthLabel: strings.catalog("catalog.inputPreviousMonth"),
                    nextMonthLabel: strings.catalog("catalog.inputNextMonth")
                ) { draft.day = $0 }
                LedgerLocalTimeField(title: strings.catalog("catalog.inputTime"), time: $draft.time,
                                     precision: precision, strings: strings,
                                     accessibilityID: accessibilityID + "-time", onCancel: close,
                                     onSecondEdit: { draft.editedSecond = true },
                                     embeddedDialOpen: $dialOpen)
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
                    if allowsClear, draft.original != nil {
                        Button(strings.catalog("catalog.inputClear")) {
                            if draft.original == selection {
                                selection = nil
                                close()
                            }
                        }
                        .accessibilityIdentifier(accessibilityID + "-clear")
                        .disabled(draft.original != selection)
                    }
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
