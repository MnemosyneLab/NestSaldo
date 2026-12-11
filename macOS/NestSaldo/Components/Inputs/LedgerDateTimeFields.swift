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
                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(quickActions) { action in
                            Button(action.title) {
                                onSelect(action.date)
                                onClose()
                            }
                            .ledgerCalendarGlassButton()
                            .accessibilityIdentifier(action.id)
                        }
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
                .ledgerCalendarGlassButton()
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

    private var display: String {
        let hour = time.displayValue(for: .hour, usesTwelveHourClock: strings.usesTwelveHourClock)
        let base = precision == .second
            ? String(format: strings.usesTwelveHourClock ? "%d:%02d:%02d" : "%02d:%02d:%02d",
                     hour, time.minute, time.second)
            : String(format: strings.usesTwelveHourClock ? "%d:%02d" : "%02d:%02d",
                     hour, time.minute)
        guard strings.usesTwelveHourClock else { return base }
        let periods = strings.clockPeriods
        return base + " " + (time.isAfternoon ? periods.afternoon : periods.morning)
    }

    var body: some View {
        LabeledContent(title) { trigger }
    }

    @ViewBuilder private var trigger: some View {
        let help = strings.catalog("catalog.inputChooseTime")
        if let embeddedDialOpen {
            LedgerPickerTrigger(title: display, label: title, value: display, accessibilityID: accessibilityID,
                                symbol: "clock", help: help, appearance: .form,
                                presentation: .action { embeddedDialOpen.wrappedValue = true })
                .help(help)
                .focused($dialTriggerFocused)
                .onChange(of: embeddedDialOpen.wrappedValue) { wasOpen, isOpen in
                    if wasOpen && !isOpen { dialTriggerFocused = true }
                }
        } else {
            LedgerPickerTrigger(title: display, label: title, value: display, accessibilityID: accessibilityID,
                                symbol: "clock", help: help, appearance: .form, presentation: .popover { popover in
                AnyView(LedgerClockDialEditor(title: title, time: $time, strings: strings,
                                             accessibilityID: accessibilityID + "-dial", onSecondEdit: onSecondEdit,
                                             close: popover.close))
            })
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
        @Environment(\.themePalette) private var palette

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
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(palette.textTone(.loss))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(accessibilityID + "-error")
                }
                Divider()
                GlassEffectContainer(spacing: 6) {
                    HStack {
                        Button(strings.catalog("catalog.cancel"), role: .cancel, action: close)
                            .ledgerCalendarGlassButton()
                            .keyboardShortcut(.cancelAction)
                        Spacer()
                        if allowsClear, draft.original != nil {
                            Button(strings.catalog("catalog.inputClear")) {
                                if draft.original == selection {
                                    selection = nil
                                    close()
                                }
                            }
                            .ledgerCalendarGlassButton()
                            .accessibilityIdentifier(accessibilityID + "-clear")
                            .disabled(draft.original != selection)
                        }
                        Button(strings.catalog("catalog.inputApply")) {
                            if draft.original == selection, let instant = self.result.instant {
                                selection = instant
                                close()
                            }
                        }
                        .ledgerCalendarGlassButton(prominent: true)
                        .accessibilityIdentifier(accessibilityID + "-apply")
                        .disabled(result.instant == nil || draft.original != selection)
                    }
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
