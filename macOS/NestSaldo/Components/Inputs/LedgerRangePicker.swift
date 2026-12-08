import SwiftUI

struct LedgerDateRangePicker: View {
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
                                appearance: glass ? .glass : .automatic, presentation: .calendar { popover in
                AnyView(editor(popover: popover, close: popover.close))
            })
        }
    }

    private func editor(popover: LedgerCalendarPopoverSession? = nil, close: @escaping () -> Void) -> some View {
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
    let popover: LedgerCalendarPopoverSession?
    let close: () -> Void

    private struct Edit {
        let range: LedgerDayRange
        let shortcut: String?
    }

    @State private var edit: Edit?
    @State private var anchor: Date?
    @State private var initialCalendarDay: Date?
    @State private var calendarRevision = 0

    private var bounds: ClosedRange<Date>? { dates.dayBounds(allowedDays) }

    private var openedRange: LedgerDayRange {
        opening.range.flatMap(intersection) ?? dates.singleDay(draftReferenceDay)
    }

    private var draft: LedgerDayRange {
        guard let edit else { return openedRange }
        return intersection(of: edit.range) ?? dates.singleDay(draftReferenceDay)
    }

    private var editShortcut: String? {
        if let edit { return edit.shortcut }
        return opening.shortcut
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LedgerCalendarMonthPicker(dates: dates, locale: strings.locale, referenceDay: opening.referenceDay,
                                      initialDay: initialCalendarDay ?? openedRange.start, allowedDays: bounds,
                                      selection: draft,
                                      previousMonthLabel: strings.catalog("catalog.inputPreviousMonth"),
                                      nextMonthLabel: strings.catalog("catalog.inputNextMonth"),
                                      onSelect: pick, popover: popover)
                .id(calendarRevision)
            draftDates
            HStack(spacing: 6) {
                shiftButton(forward: false)
                shiftButton(forward: true)
                Spacer()
                presetMenu
            }
            if let rangeHint {
                Text(rangeHint).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack(spacing: 6) {
                if allowsClearing {
                    Button(strings.catalog("catalog.inputClear")) {
                        selectedShortcut?.wrappedValue = nil
                        selection = nil
                        close()
                    }
                    .accessibilityIdentifier(accessibilityID + "-clear")
                }
                Spacer(minLength: 0)
                Button(strings.catalog("catalog.cancel"), role: .cancel, action: close)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier(accessibilityID + "-cancel")
                Button(strings.catalog("catalog.inputApply")) {
                    selection = draft
                    selectedShortcut?.wrappedValue = editShortcut
                    close()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier(accessibilityID + "-apply")
                .disabled(exceedsLimit)
            }
        }
        .padding(popover == nil ? 0 : 12)
        .frame(width: popover == nil ? nil : 300)
        .environment(\.calendar, dates.calendar)
        .environment(\.timeZone, dates.calendar.timeZone)
        .environment(\.locale, strings.locale)
        .focusSection()
        .onExitCommand(perform: close)
    }

    private var draftDates: some View {
        HStack(alignment: .top, spacing: 8) {
            endpoint(strings.catalog("catalog.inputStartDate"), date: draft.start,
                     identifier: accessibilityID + "-start", next: anchor == nil)
            endpoint(strings.catalog("catalog.inputEndDate"), date: draft.end,
                     identifier: accessibilityID + "-end", next: anchor != nil)
        }
    }

    private func endpoint(_ title: String, date: Date, identifier: String, next: Bool) -> some View {
        let formatted = strings.civilDate(dates.label(date))
        return VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.weight(next ? .semibold : .regular))
                .foregroundStyle(.secondary)
            Text(formatted)
                .font(.callout.monospacedDigit())
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(formatted)
        .accessibilityIdentifier(identifier)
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
    }

    private var draftReferenceDay: Date {
        let day = dates.calendar.startOfDay(for: opening.referenceDay)
        guard let bounds else { return day }
        return min(max(day, bounds.lowerBound), bounds.upperBound)
    }

    private var exceedsLimit: Bool {
        guard let maximumDays else { return false }
        return dates.dayCount(in: draft) > maximumDays
    }

    private func pick(_ day: Date) {
        if let anchor {
            edit = Edit(range: dates.orderedRange(anchor, day), shortcut: nil)
            self.anchor = nil
        } else {
            edit = Edit(range: dates.singleDay(day), shortcut: nil)
            anchor = day
        }
    }

    private func show(_ range: LedgerDayRange, shortcut: String?) {
        edit = Edit(range: range, shortcut: shortcut)
        anchor = nil
        initialCalendarDay = range.start
        calendarRevision += 1
    }

    private func shiftButton(forward: Bool) -> some View {
        let title = strings.catalog(forward ? "catalog.inputNextPeriod" : "catalog.inputPreviousPeriod")
        let next = shiftedRange(forward: forward)
        return Button {
            if let next { show(next, shortcut: editShortcut) }
        } label: {
            Label(title, systemImage: forward ? "chevron.right" : "chevron.left")
                .labelStyle(.iconOnly)
        }
        .help(title)
        .accessibilityLabel(title)
        .disabled(next == nil)
    }

    private func shiftedRange(forward: Bool) -> LedgerDayRange? {
        let width = shortcuts?.first(where: { $0.id == editShortcut })?.width
        return dates.adjacent(to: draft, forward: forward, width: width).flatMap(intersection)
    }

    private func intersection(of range: LedgerDayRange) -> LedgerDayRange? {
        guard let bounds else { return range }
        let start = max(range.start, bounds.lowerBound)
        let end = min(range.end, bounds.upperBound)
        return dates.range(start: start, end: end)
    }
}
