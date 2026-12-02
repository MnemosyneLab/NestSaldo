import AppKit
import SwiftUI

/// One month of selectable days in the caller's Gregorian ledger calendar.
struct LedgerCalendarMonthPicker: View {
    let dates: LedgerCalendar
    let locale: Locale
    let referenceDay: Date
    let initialDay: Date
    let allowedDays: ClosedRange<Date>?
    let selection: LedgerDayRange?
    let previousMonthLabel: String
    let nextMonthLabel: String
    let onSelect: (Date) -> Void
    var keyboardFocusRequest: UUID? = nil

    @State private var visibleDay: Date?
    @State private var requestedFocus: Date?
    @FocusState private var focusedDay: Date?
    @Environment(\.themePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    private let columns = Array(repeating: GridItem(.flexible(minimum: 22), spacing: 2), count: 7)
    private var bounds: ClosedRange<Date>? { dates.dayBounds(allowedDays) }

    var body: some View {
        let firstFocus = clampedDay(initialDay)
        if let month = dates.month(containing: clampedDay(visibleDay ?? firstFocus), locale: locale) {
            let dayFormatter = formatter(template: "yMMMMEEEEd")
            VStack(spacing: 6) {
                HStack(spacing: 4) {
                    monthButton(month: month, offset: -1, title: previousMonthLabel)
                    Text(formatter(template: "yMMMM").string(from: month.start))
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("ledger-calendar-month")
                    monthButton(month: month, offset: 1, title: nextMonthLabel)
                }
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(month.weekdaySymbols.indices, id: \.self) { index in
                        Text(month.weekdaySymbols[index])
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .accessibilityHidden(true)
                    }
                    ForEach(month.days.indices, id: \.self) { index in
                        if let day = month.days[index] {
                            dayButton(day, spokenDate: dayFormatter.string(from: day))
                        } else {
                            Color.clear
                                .frame(height: 26)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            .defaultFocus($focusedDay, firstFocus)
            .onDisappear {
                visibleDay = nil
                requestedFocus = nil
            }
            .onChange(of: initialDay) { _, day in
                visibleDay = clampedDay(day)
                if focusedDay != nil { requestedFocus = visibleDay }
            }
            .onChange(of: keyboardFocusRequest, initial: true) { _, request in
                if request != nil { requestedFocus = clampedDay(visibleDay ?? firstFocus) }
            }
            .task(id: requestedFocus) {
                guard let requestedFocus else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                focusedDay = requestedFocus
                self.requestedFocus = nil
            }
        }
    }

    private func dayButton(_ day: Date, spokenDate: String) -> some View {
        let isEndpoint = selection.map { day == $0.start || day == $0.end } ?? false
        let isInRange = selection.map { ($0.start...$0.end).contains(day) } ?? false
        let isReferenceDay = dates.calendar.isDate(day, inSameDayAs: referenceDay)
        let enabled = isEnabled && (bounds?.contains(day) ?? true)
        let outline = RoundedRectangle(cornerRadius: 5)
        return Button { onSelect(day) } label: {
            Text(dates.calendar.component(.day, from: day), format: .number.locale(locale))
                .font(.callout.monospacedDigit().weight(isEndpoint || isReferenceDay ? .semibold : .regular))
                .foregroundStyle(dayTextColor(endpoint: isEndpoint, enabled: enabled))
                .frame(maxWidth: .infinity, minHeight: 26)
                .background(isEndpoint && enabled ? palette.primaryFill : isInRange ? palette.selectionFill : .clear,
                            in: outline)
                .overlay {
                    if (isReferenceDay && !isEndpoint && enabled) || focusedDay == day {
                        outline.strokeBorder(palette.selectionOutline, lineWidth: focusedDay == day ? 2 : 1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .focused($focusedDay, equals: day)
        .accessibilityLabel(spokenDate)
        .accessibilityIdentifier("ledger-calendar-day-" + dates.label(day))
        .accessibilityAddTraits(isInRange ? .isSelected : [])
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
            guard enabled, press.modifiers.isEmpty else { return .ignored }
            let offset: Int
            switch press.key {
            case .leftArrow: offset = -1
            case .rightArrow: offset = 1
            case .upArrow: offset = -7
            case .downArrow: offset = 7
            default: return .ignored
            }
            moveFocus(from: day, by: offset)
            return .handled
        }
        .onKeyPress(.return, phases: .down) { press in
            guard enabled, press.modifiers.isEmpty else { return .ignored }
            onSelect(day)
            return .handled
        }
    }

    private func dayTextColor(endpoint: Bool, enabled: Bool) -> Color {
        if !enabled { return Color(nsColor: .disabledControlTextColor) }
        return endpoint ? palette.primaryText : .primary
    }

    private func monthButton(month: LedgerCalendarMonth, offset: Int, title: String) -> some View {
        let target = adjacentMonth(to: month, offset: offset)
        return Button {
            if let target { visibleDay = target }
        } label: {
            Label(title, systemImage: offset < 0 ? "chevron.left" : "chevron.right")
                .labelStyle(.iconOnly)
        }
        .help(title)
        .accessibilityLabel(title)
        .disabled(target == nil)
    }

    private func adjacentMonth(to month: LedgerCalendarMonth, offset: Int) -> Date? {
        let calendar = dates.calendar
        guard let date = calendar.date(byAdding: .month, value: offset, to: month.start) else { return nil }
        let target = clampedDay(date)
        return calendar.isDate(date, equalTo: target, toGranularity: .month) ? target : nil
    }

    private func moveFocus(from day: Date, by offset: Int) {
        guard let moved = dates.calendar.date(byAdding: .day, value: offset, to: day) else { return }
        let target = clampedDay(moved)
        guard target != day else { return }
        visibleDay = target
        requestedFocus = target
    }

    private func clampedDay(_ day: Date) -> Date {
        let normalized = dates.calendar.startOfDay(for: day)
        guard let bounds else { return normalized }
        return min(max(normalized, bounds.lowerBound), bounds.upperBound)
    }

    private func formatter(template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = dates.calendar
        formatter.timeZone = dates.calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }
}

// A SwiftUI popover containing only buttons can leave its source window's
// AppKit field editor in charge of the keyboard. Scope the handoff and event
// guard to these two date popovers and to the window that opened them.
struct LedgerCalendarPopoverKeyboard: NSViewRepresentable {
    let sourceWindow: NSWindow?
    let focusCalendar: () -> Void
    let cancel: () -> Void

    func makeNSView(context: Context) -> Scope {
        Scope(owner: self)
    }

    func updateNSView(_ view: Scope, context: Context) {
        view.owner = self
    }

    static func dismantleNSView(_ view: Scope, coordinator: ()) {
        view.stop()
    }

    final class Scope: NSView {
        var owner: LedgerCalendarPopoverKeyboard
        private var monitor: Any?

        init(owner: LedgerCalendarPopoverKeyboard) {
            self.owner = owner
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let shouldDeliver = MainActor.assumeIsolated {
                    guard let self else { return true }
                    return self.shouldDeliver(event)
                }
                return shouldDeliver ? event : nil
            }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window, self.monitor != nil else { return }
                self.focus(in: window)
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func focus(in window: NSWindow) {
            if !window.isKeyWindow { window.makeKey() }
            window.makeFirstResponder(self)
            owner.focusCalendar()
        }

        private func shouldDeliver(_ event: NSEvent) -> Bool {
            guard let window, window.isVisible, let eventWindow = event.window ?? NSApp.keyWindow,
                  eventWindow === window || eventWindow === owner.sourceWindow else { return true }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.keyCode == 53, modifiers.isEmpty { // Escape
                owner.cancel()
                return false
            }
            if eventWindow !== window || (window === owner.sourceWindow && window.firstResponder is NSTextView) {
                // A date-only popover has no text editor. If a key was still
                // delivered to the source editor, reclaim focus before it can edit.
                focus(in: window)
                return false
            }
            if event.keyCode == 48, modifiers.isEmpty || modifiers == .shift { // Tab or Shift-Tab
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, let window, self.window === window, self.monitor != nil else { return }
                    if self.owner.sourceWindow?.isKeyWindow == true &&
                        (self.owner.sourceWindow !== window || window.firstResponder is NSTextView) {
                        self.focus(in: window)
                    }
                }
            }
            return true
        }
    }
}

struct LedgerDateRangePicker: View {
    @Environment(\.compactPageActions) private var compactPageActions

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

    @State private var opening: LedgerDateRangeOpening?
    @State private var returningFocus: UUID?
    @FocusState private var triggerFocused: Bool

    var body: some View {
        Button {
            triggerFocused = false
            opening = LedgerDateRangeOpening(range: selection, shortcut: selectedShortcut?.wrappedValue,
                                             referenceDay: referenceDay, sourceWindow: NSApp.keyWindow)
        } label: {
            if compactPageActions {
                Label(title, systemImage: "calendar").labelStyle(.iconOnly)
            } else {
                Label(selection.map(label) ?? strings.catalog("catalog.inputChooseDates"), systemImage: "calendar")
            }
        }
        .focused($triggerFocused)
        .accessibilityIdentifier(accessibilityID)
        .accessibilityLabel(title)
        .accessibilityValue(selection.map(label) ?? strings.catalog("catalog.inputNone"))
        .popover(item: $opening, arrowEdge: .bottom) { opening in
            LedgerDateRangeEditor(opening: opening, selection: $selection, dates: dates, strings: strings,
                                  accessibilityID: accessibilityID, allowedDays: allowedDays, rangeHint: rangeHint,
                                  maximumDays: maximumDays, shortcuts: shortcuts, selectedShortcut: selectedShortcut,
                                  allowsClearing: allowsClearing, dismiss: { close(opening) })
                .id(opening.id)
                .onDisappear { restoreTrigger(after: opening) }
        }
    }

    private func close(_ item: LedgerDateRangeOpening) {
        guard opening?.id == item.id else { return }
        returningFocus = item.id
        opening = nil
    }

    private func restoreTrigger(after item: LedgerDateRangeOpening) {
        guard returningFocus == item.id else { return }
        returningFocus = nil
        DispatchQueue.main.async {
            guard opening == nil else { return }
            if let window = item.sourceWindow, window.isVisible {
                if !window.isKeyWindow { window.makeKey() }
                window.makeFirstResponder(nil)
            }
            triggerFocused = true
        }
    }

    private func label(_ range: LedgerDayRange) -> String {
        let start = strings.civilDate(dates.label(range.start))
        let end = strings.civilDate(dates.label(range.end))
        return start == end ? start : strings.text(.dateRange, start, end)
    }
}

private struct LedgerDateRangeOpening: Identifiable {
    let id = UUID()
    let range: LedgerDayRange?
    let shortcut: String?
    let referenceDay: Date
    let sourceWindow: NSWindow?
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
    let dismiss: () -> Void

    private struct Edit {
        let range: LedgerDayRange
        let shortcut: String?
    }

    @State private var edit: Edit?
    @State private var anchor: Date?
    @State private var initialCalendarDay: Date?
    @State private var calendarRevision = 0
    @State private var keyboardFocusRequest: UUID?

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
                                      onSelect: pick, keyboardFocusRequest: keyboardFocusRequest)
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
                        dismiss()
                    }
                    .accessibilityIdentifier(accessibilityID + "-clear")
                }
                Spacer(minLength: 0)
                Button(strings.catalog("catalog.cancel"), role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier(accessibilityID + "-cancel")
                Button(strings.catalog("catalog.inputApply")) {
                    selection = draft
                    selectedShortcut?.wrappedValue = editShortcut
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier(accessibilityID + "-apply")
                .disabled(exceedsLimit)
            }
        }
        .padding(12)
        .frame(width: 300)
        .environment(\.calendar, dates.calendar)
        .environment(\.timeZone, dates.calendar.timeZone)
        .environment(\.locale, strings.locale)
        .background {
            LedgerCalendarPopoverKeyboard(sourceWindow: opening.sourceWindow,
                                          focusCalendar: { keyboardFocusRequest = UUID() }, cancel: dismiss)
                .accessibilityHidden(true)
        }
        .focusSection()
        .onExitCommand(perform: dismiss)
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
