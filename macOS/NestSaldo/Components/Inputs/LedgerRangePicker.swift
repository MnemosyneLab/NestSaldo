import AppKit
import SwiftUI

struct LedgerDateRangePicker: View {
    static let wideWindowMinimumWidth: CGFloat = 600
    static let wideCalendarsWidth: CGFloat = 520

    struct Shortcut: Identifiable {
        let id, title: String
        let range: LedgerDayRange
        let width: LedgerPeriodWidth?
    }

    let title: String
    @Binding var selection: LedgerDayRange?
    let dates: LedgerCalendar
    let referenceDay: Date
    let strings: AppLocalization
    let accessibilityID: String
    var allowedDays: ClosedRange<Date>? = nil
    var rangeHint: String? = nil
    var maximumDays: Int? = nil
    var shortcuts: [Shortcut]? = nil
    var selectedShortcut: Binding<String?>? = nil
    var allowsClearing = true
    var glass = false
    // A filter panel can host the editor instead of opening another popover.
    var embeddedEditing: Binding<Bool>? = nil

    var body: some View {
        let display = selection.map(label) ?? strings.catalog("catalog.inputChooseDates")
        let value = selection.map(label) ?? strings.catalog("catalog.inputNone")
        if let embeddedEditing {
            if embeddedEditing.wrappedValue {
                editor { embeddedEditing.wrappedValue = false }
            } else {
                LedgerPickerTrigger(title: display, label: title, value: value, accessibilityID: accessibilityID, appearance: .form,
                                    presentation: .action { embeddedEditing.wrappedValue = true })
            }
        } else {
            LedgerPickerTrigger(title: display, label: title, value: value, accessibilityID: accessibilityID,
                                appearance: glass ? .glass : .automatic, presentation: .popover { popover in
                AnyView(editor(popover: popover, close: popover.close))
            })
        }
    }

    private func editor(popover: LedgerPickerPopoverSession? = nil, close: @escaping () -> Void) -> some View {
        let opening = LedgerDateRangeOpening(range: selection, shortcut: selectedShortcut?.wrappedValue, referenceDay: referenceDay)
        return LedgerDateRangeEditor(opening: opening, selection: $selection, dates: dates, strings: strings,
                                     accessibilityID: accessibilityID, allowedDays: allowedDays, rangeHint: rangeHint,
                                     maximumDays: maximumDays, shortcuts: shortcuts, selectedShortcut: selectedShortcut,
                                     allowsClearing: allowsClearing, popover: popover, close: close)
    }

    private func label(_ range: LedgerDayRange) -> String {
        let start = strings.civilDate(dates.label(range.start))
        let end = strings.civilDate(dates.label(range.end))
        return start == end ? start : strings.text(.dateRange, start, end)
    }
}

private struct LedgerDateRangeOpening {
    let range: LedgerDayRange?
    let shortcut: String?
    let referenceDay: Date
}

private struct LedgerDateRangeEditor: View {
    let opening: LedgerDateRangeOpening
    @Binding var selection: LedgerDayRange?
    let dates: LedgerCalendar
    let strings: AppLocalization
    let accessibilityID: String
    let allowedDays: ClosedRange<Date>?
    let rangeHint: String?
    let maximumDays: Int?
    let shortcuts: [LedgerDateRangePicker.Shortcut]?
    let selectedShortcut: Binding<String?>?
    let allowsClearing: Bool
    let popover: LedgerPickerPopoverSession?
    let close: () -> Void

    @State private var edit: LedgerDateRangeDraft?
    @State private var visibleEndpoint: LedgerRangeEndpoint = .start
    @State private var sourceWidth: CGFloat?
    @FocusState private var focusedField: LedgerRangeEditorFocus?

    private var bounds: ClosedRange<Date>? { dates.dayBounds(allowedDays) }

    private var draft: LedgerDateRangeDraft {
        edit ?? LedgerDateRangeDraft(range: opening.range.flatMap(intersection) ?? dates.singleDay(draftReferenceDay),
                                     shortcut: opening.shortcut)
    }

    private var popoverWidth: CGFloat? {
        guard let popover else { return nil }
        let width = sourceWidth ?? popover.sourceWindow?.frame.width ?? 0
        return width >= LedgerDateRangePicker.wideWindowMinimumWidth
            ? LedgerDateRangePicker.wideCalendarsWidth + 32 : 300
    }

    var body: some View {
        let validation = draft.validated(dates: dates, bounds: bounds, maximumDays: maximumDays)
        let selection = try? draft.validated(dates: dates, bounds: bounds).get()
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    panel(.start, selection: selection, keyboard: popover)
                    panel(.end, selection: selection)
                }
                .frame(width: LedgerDateRangePicker.wideCalendarsWidth)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        endpointField(.start)
                        endpointField(.end)
                    }
                    GlassSegmentedPicker(title: strings.catalog("catalog.inputDateRange"),
                                         selection: $visibleEndpoint, options: LedgerRangeEndpoint.allCases,
                                         accessibilityID: accessibilityID + "-endpoint") {
                        strings.catalog($0.labelKey)
                    }
                    calendar(visibleEndpoint, selection: selection, keyboard: popover)
                        .id(visibleEndpoint)
                }
            }

            HStack(spacing: 6) {
                shiftButton(forward: false)
                shiftButton(forward: true)
                Spacer(minLength: 0)
                presetMenu
            }
            if case .failure(let issue) = validation {
                Text(issueMessage(issue))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(accessibilityID + "-error")
            } else if let rangeHint {
                Text(rangeHint).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack(spacing: 6) {
                if allowsClearing {
                    Button(strings.catalog("catalog.inputClear")) {
                        selectedShortcut?.wrappedValue = nil
                        self.selection = nil
                        close()
                    }
                    .accessibilityIdentifier(accessibilityID + "-clear")
                }
                Spacer(minLength: 0)
                Button(strings.catalog("catalog.cancel"), role: .cancel, action: close)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier(accessibilityID + "-cancel")
                Button(strings.catalog("catalog.inputApply")) {
                    if case .success(let range) = validation {
                        self.selection = range
                        selectedShortcut?.wrappedValue = draft.shortcut
                        close()
                    }
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier(accessibilityID + "-apply")
                .disabled((try? validation.get()) == nil)
            }
        }
        .padding(popover == nil ? 0 : 12)
        .frame(width: popoverWidth)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { notification in
            guard let source = popover?.sourceWindow, (notification.object as? NSWindow) === source else { return }
            sourceWidth = source.frame.width
        }
        .environment(\.calendar, dates.calendar)
        .environment(\.timeZone, dates.calendar.timeZone)
        .environment(\.locale, strings.locale)
        .focusSection()
        .onExitCommand(perform: close)
    }

    private func panel(_ endpoint: LedgerRangeEndpoint, selection: LedgerDayRange?,
                       keyboard: LedgerPickerPopoverSession? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            endpointField(endpoint)
            calendar(endpoint, selection: selection, keyboard: keyboard)
        }
        .frame(maxWidth: .infinity)
    }

    private func calendar(_ endpoint: LedgerRangeEndpoint, selection: LedgerDayRange?,
                          keyboard: LedgerPickerPopoverSession?) -> some View {
        let identifier = accessibilityID + "-" + endpoint.rawValue
        let current = draft[endpoint]
        let browse = Binding(get: { draft[endpoint].browsingDay }, set: { day in
            var updated = draft
            updated[endpoint].browsingDay = day
            edit = updated
        })
        return LedgerCalendarMonthPicker(dates: dates, locale: strings.locale, referenceDay: opening.referenceDay,
                                         initialDay: current.browsingDay, allowedDays: bounds, selection: selection,
                                         previousMonthLabel: strings.catalog("catalog.inputPreviousMonth"),
                                         nextMonthLabel: strings.catalog("catalog.inputNextMonth"),
                                         onSelect: { select($0, at: endpoint) }, popover: keyboard,
                                         rangeNavigation: LedgerCalendarRangeNavigation(endpoint: endpoint,
                                                                                       browsingDay: browse,
                                                                                       focus: $focusedField,
                                                                                       strings: strings,
                                                                                       identifier: identifier))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(strings.catalog(endpoint.labelKey))
            .accessibilityIdentifier(identifier + "-calendar")
    }

    private func endpointField(_ endpoint: LedgerRangeEndpoint) -> some View {
        let title = strings.catalog(endpoint.labelKey)
        let identifier = accessibilityID + "-" + endpoint.rawValue
        let text = Binding(get: {
            let current = draft[endpoint]
            return current.text ?? current.day.map { strings.civilDate(dates.label($0)) } ?? ""
        }, set: { input in
            select(strings.civilDateInputLabel(input).flatMap(dates.day), text: input, at: endpoint)
        })
        return VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(title, text: text)
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .help(strings.catalog("catalog.inputRangeDateEntryHelp"))
                .accessibilityIdentifier(identifier + "-input")
                .focused($focusedField, equals: .day(endpoint))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityValue(text.wrappedValue)
        .accessibilityIdentifier(identifier)
    }

    private func issueMessage(_ issue: LedgerDateRangeDraft.Issue) -> String {
        switch issue {
        case .invalidStart: strings.catalog("catalog.inputRangeInvalidDate", strings.catalog(LedgerRangeEndpoint.start.labelKey))
        case .invalidEnd: strings.catalog("catalog.inputRangeInvalidDate", strings.catalog(LedgerRangeEndpoint.end.labelKey))
        case .outsideBounds: strings.catalog("catalog.inputRangeOutsideBounds")
        case .reversed: strings.catalog("catalog.inputRangeReversed")
        case .tooLong: rangeHint ?? strings.catalog("catalog.inputRangeTooLong", strings.count(maximumDays ?? 0))
        }
    }

    private var presetMenu: some View {
        Menu(strings.catalog("catalog.inputQuickRanges")) {
            if let shortcuts {
                ForEach(shortcuts) { shortcut in
                    let range = intersection(of: shortcut.range)
                    Button(shortcut.title) {
                        if let range { show(range, shortcut: shortcut.id) }
                    }
                    .disabled(range == nil)
                }
            } else {
                ForEach([7, 30], id: \.self) { count in
                    let range = dates.ending(on: draftReferenceDay, days: count).flatMap(intersection)
                    Button(strings.catalog("catalog.inputLastDays", strings.count(count))) {
                        if let range { show(range, shortcut: nil) }
                    }
                    .disabled(range == nil)
                }
            }
        }
        .accessibilityIdentifier(accessibilityID + "-shortcuts")
    }

    private var draftReferenceDay: Date {
        let day = dates.calendar.startOfDay(for: opening.referenceDay)
        guard let bounds else { return day }
        return min(max(day, bounds.lowerBound), bounds.upperBound)
    }

    private func select(_ day: Date?, text: String? = nil, at endpoint: LedgerRangeEndpoint) {
        var updated = draft
        updated.select(day, text: text, at: endpoint, bounds: bounds)
        edit = updated
    }

    private func show(_ range: LedgerDayRange, shortcut: String?) {
        edit = LedgerDateRangeDraft(range: range, shortcut: shortcut)
    }

    private func shiftButton(forward: Bool) -> some View {
        let title = strings.catalog(forward ? "catalog.inputNextPeriod" : "catalog.inputPreviousPeriod")
        let next = shiftedRange(forward: forward)
        return Button {
            if let next { show(next, shortcut: draft.shortcut) }
        } label: {
            Label(title, systemImage: forward ? "chevron.right" : "chevron.left")
                .labelStyle(.iconOnly)
        }
        .help(title)
        .accessibilityLabel(title)
        .disabled(next == nil)
    }

    private func shiftedRange(forward: Bool) -> LedgerDayRange? {
        guard let range = try? draft.validated(dates: dates, bounds: bounds).get() else { return nil }
        let width = shortcuts?.first(where: { $0.id == draft.shortcut })?.width
        return dates.adjacent(to: range, forward: forward, width: width).flatMap(intersection)
    }

    private func intersection(of range: LedgerDayRange) -> LedgerDayRange? {
        guard let bounds else { return range }
        let start = max(range.start, bounds.lowerBound)
        let end = min(range.end, bounds.upperBound)
        return dates.range(start: start, end: end)
    }
}
