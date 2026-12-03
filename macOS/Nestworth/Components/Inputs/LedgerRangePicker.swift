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
    var popover: LedgerCalendarPopoverSession? = nil

    @State private var visibleDay: Date?
    @State private var nativeFocused = false
    @State private var requestedFocus: Date?
    @FocusState private var focusedDay: Date?
    @Environment(\.themePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    private let columns = Array(repeating: GridItem(.flexible(minimum: 22), spacing: 2), count: 7)
    private var bounds: ClosedRange<Date>? { dates.dayBounds(allowedDays) }
    private var activeDay: Date { clampedDay(visibleDay ?? initialDay) }

    var body: some View {
        let firstFocus = clampedDay(initialDay)
        let cursor = activeDay
        if let month = dates.month(containing: cursor, locale: locale) {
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
                            dayButton(day, spokenDate: dayFormatter.string(from: day), cursor: cursor)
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
            .background {
                if let popover {
                    LedgerCalendarPopoverKeyboard(
                        session: popover, dateLabel: dayFormatter.string(from: cursor),
                        focusChanged: { nativeFocused = $0 },
                        move: { moveFocus(from: activeDay, by: $0) },
                        select: { onSelect(activeDay) }
                    )
                }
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

    @ViewBuilder
    private func dayButton(_ day: Date, spokenDate: String, cursor: Date) -> some View {
        let isEndpoint = selection.map { day == $0.start || day == $0.end } ?? false
        let isInRange = selection.map { ($0.start...$0.end).contains(day) } ?? false
        let isReferenceDay = dates.calendar.isDate(day, inSameDayAs: referenceDay)
        let enabled = isEnabled && (bounds?.contains(day) ?? true)
        let outline = RoundedRectangle(cornerRadius: 5)
        let focused = popover == nil ? focusedDay == day : nativeFocused && cursor == day
        let button = Button {
            if let popover {
                visibleDay = day
                popover.calendar?.takeFocus()
            }
            onSelect(day)
        } label: {
            Text(dates.calendar.component(.day, from: day), format: .number.locale(locale))
                .font(.callout.monospacedDigit().weight(isEndpoint || isReferenceDay ? .semibold : .regular))
                .foregroundStyle(dayTextColor(endpoint: isEndpoint, enabled: enabled))
                .frame(maxWidth: .infinity, minHeight: 26)
                .background(isEndpoint && enabled ? palette.primaryFill : isInRange ? palette.selectionFill : .clear,
                            in: outline)
                .overlay {
                    if (isReferenceDay && !isEndpoint && enabled) || focused {
                        outline.strokeBorder(palette.selectionOutline, lineWidth: focused ? 2 : 1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .accessibilityLabel(spokenDate)
        .accessibilityIdentifier("ledger-calendar-day-" + dates.label(day))
        .accessibilityAddTraits(isInRange ? .isSelected : [])
        if popover != nil {
            button.focusable(false)
        } else {
            button
                .focused($focusedDay, equals: day)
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
        if popover == nil { requestedFocus = target }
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

// The two date-only popovers own their AppKit trigger and close lifecycle so
// the source window can restore the actual responder after the popover closes.
struct LedgerCalendarPopoverTrigger: NSViewRepresentable {
    let title: String
    let label: String
    let value: String
    let accessibilityID: String
    let iconOnly: Bool
    var help: String? = nil
    var glass = false
    let content: (LedgerCalendarPopoverSession) -> AnyView

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeNSView(context: Context) -> Trigger {
        let button = Trigger(frame: .zero)
        button.bezelStyle = .rounded
        button.setButtonType(.momentaryPushIn)
        button.image = NSImage(systemSymbolName: "calendar", accessibilityDescription: nil)
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.target = context.coordinator
        button.action = #selector(Coordinator.activate(_:))
        return button
    }

    func updateNSView(_ button: Trigger, context: Context) {
        context.coordinator.owner = self
        context.coordinator.environment = context.environment
        button.isBordered = !glass && !context.environment.isPageAction
        let displayedTitle = iconOnly ? "" : title
        if button.title != displayedTitle { button.title = displayedTitle }
        button.imagePosition = iconOnly ? .imageOnly : .imageLeading
        button.toolTip = help
        if button.isEnabled != context.environment.isEnabled { button.isEnabled = context.environment.isEnabled }
        button.setAccessibilityIdentifier(accessibilityID)
        button.setAccessibilityLabel(label)
        button.setAccessibilityValue(value)
    }

    static func dismantleNSView(_ button: Trigger, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    final class Trigger: NSButton {
        override var intrinsicContentSize: NSSize {
            let size = super.intrinsicContentSize
            return isBordered ? size : NSSize(width: max(22, size.width), height: 28)
        }

        override func accessibilityFrame() -> NSRect {
            guard !isBordered, let window else { return super.accessibilityFrame() }
            return window.convertToScreen(convert(bounds, to: nil))
        }

        override var alignmentRectInsets: NSEdgeInsets {
            isBordered ? super.alignmentRectInsets : NSEdgeInsets()
        }

        override var acceptsFirstResponder: Bool { isEnabled }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 49, calendarKeyModifiers(event).isEmpty { // Space
                if !event.isARepeat { performClick(nil) }
                return
            }
            super.keyDown(with: event)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSPopoverDelegate {
        var owner: LedgerCalendarPopoverTrigger
        var environment = EnvironmentValues()

        private var popover: NSPopover?
        private var session: LedgerCalendarPopoverSession?
        private weak var trigger: Trigger?
        private var returnFocusOnClose = false
        private var presentationID = UUID()

        init(owner: LedgerCalendarPopoverTrigger) { self.owner = owner }

        @objc func activate(_ button: Trigger) {
            if let popover, popover.isShown {
                session?.close()
                return
            }
            guard let source = button.window, button.isEnabled else { return }
            let popover = NSPopover()
            let session = LedgerCalendarPopoverSession(sourceWindow: source)
            session.close = { [weak self, weak popover] in
                guard let self, let popover, self.popover === popover else { return }
                self.returnFocusOnClose = true
                popover.performClose(nil)
            }

            let view = owner.content(session)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { [weak popover] size in
                    guard let popover, size.width > 0, size.height > 0, popover.contentSize != size else { return }
                    popover.contentSize = size
                }
                .environment(\.themePalette, environment.themePalette)
                .environment(\.colorScheme, environment.colorScheme)
                .environment(\.locale, environment.locale)
                .environment(\.calendar, environment.calendar)
                .environment(\.timeZone, environment.timeZone)
                .tint(environment.themePalette.accent)
                .disclosureGroupStyle(FullWidthDisclosureStyle())
            let hosting = NSHostingController(rootView: view)
            popover.behavior = .transient
            popover.contentViewController = hosting
            popover.contentSize = hosting.view.fittingSize
            popover.delegate = self
            self.popover = popover
            self.session = session
            trigger = button
            returnFocusOnClose = false
            presentationID = UUID()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        }

        func popoverDidShow(_ notification: Notification) {
            guard (notification.object as? NSPopover) === popover else { return }
            session?.calendar?.takeFocus()
        }

        func popoverDidClose(_ notification: Notification) {
            guard (notification.object as? NSPopover) === popover else { return }
            let sourceWindow = session?.sourceWindow
            let button = trigger
            let closedID = presentationID
            let restore = returnFocusOnClose
            popover = nil
            session = nil
            trigger = nil
            returnFocusOnClose = false
            guard restore else { return }
            // Wait for AppKit to finish its close dispatch before overriding
            // the old responder it may have saved when this popover opened.
            DispatchQueue.main.async { [weak self, weak sourceWindow, weak button] in
                guard let self, self.presentationID == closedID, self.popover == nil,
                      let sourceWindow, sourceWindow.isVisible, let button,
                      button.window === sourceWindow, button.isEnabled, !button.isHiddenOrHasHiddenAncestor else { return }
                if !sourceWindow.isKeyWindow { sourceWindow.makeKey() }
                if sourceWindow.firstResponder !== button { sourceWindow.makeFirstResponder(button) }
            }
        }

        func tearDown() {
            returnFocusOnClose = false
            popover?.close()
        }
    }
}

@MainActor
final class LedgerCalendarPopoverSession {
    weak var sourceWindow: NSWindow?
    weak var calendar: LedgerCalendarPopoverKeyboard.CalendarButton?
    var close: () -> Void = {}

    init(sourceWindow: NSWindow) { self.sourceWindow = sourceWindow }
}

@MainActor
private func calendarKeyModifiers(_ event: NSEvent) -> NSEvent.ModifierFlags {
    event.modifierFlags.intersection([.command, .control, .option, .shift])
}

// One native keyboard and AX control for the currently active date. The SwiftUI
// day cells keep their original drawing and click/VoiceOver actions.
struct LedgerCalendarPopoverKeyboard: NSViewRepresentable {
    let session: LedgerCalendarPopoverSession
    let dateLabel: String
    let focusChanged: (Bool) -> Void
    let move: (Int) -> Void
    let select: () -> Void

    func makeNSView(context: Context) -> CalendarButton {
        CalendarButton(owner: self)
    }

    func updateNSView(_ view: CalendarButton, context: Context) {
        view.owner = self
        view.setAccessibilityLabel(dateLabel)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CalendarButton, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height, width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    static func dismantleNSView(_ view: CalendarButton, coordinator: ()) {
        view.stop()
    }

    final class CalendarButton: NSButton {
        var owner: LedgerCalendarPopoverKeyboard
        private var monitor: Any?

        init(owner: LedgerCalendarPopoverKeyboard) {
            self.owner = owner
            super.init(frame: .zero)
            title = ""
            isBordered = false
            focusRingType = .none
            setButtonType(.momentaryPushIn)
            target = self
            action = #selector(selectDay)
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityIdentifier("ledger-calendar-active-day")
            setAccessibilityLabel(owner.dateLabel)
        }

        required init?(coder: NSCoder) { nil }

        override var acceptsFirstResponder: Bool { true }

        // This control represents keyboard focus for the grid. Pointer clicks
        // still go to each visible day cell.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            reportFocus()
            return accepted
        }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            reportFocus()
            return resigned
        }

        override func keyDown(with event: NSEvent) {
            if !handleCalendarKey(event) { super.keyDown(with: event) }
        }

        private func handleCalendarKey(_ event: NSEvent) -> Bool {
            guard calendarKeyModifiers(event).isEmpty else { return false }
            switch event.keyCode {
            case 123: owner.move(-1) // Left
            case 124: owner.move(1)  // Right
            case 125: owner.move(7)  // Down
            case 126: owner.move(-7) // Up
            case 36, 49, 76: // Return, Space, keypad Enter
                if !event.isARepeat { performClick(nil) }
            default: return false
            }
            return true
        }

        @objc private func selectDay() { owner.select() }

        private func reportFocus() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.owner.focusChanged(self.window?.firstResponder === self)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            owner.session.calendar = self
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let shouldDeliver = MainActor.assumeIsolated {
                    guard let self else { return true }
                    return self.shouldDeliver(event)
                }
                return shouldDeliver ? event : nil
            }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window, self.monitor != nil else { return }
                self.takeFocus()
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            if owner.session.calendar === self { owner.session.calendar = nil }
        }

        func takeFocus() {
            guard let window, window.isVisible else { return }
            if !window.isKeyWindow { window.makeKey() }
            if window.firstResponder !== self { window.makeFirstResponder(self) }
        }

        private func shouldDeliver(_ event: NSEvent) -> Bool {
            let source = owner.session.sourceWindow
            guard let window, window.isVisible, let eventWindow = event.window ?? NSApp.keyWindow,
                  eventWindow === window || eventWindow === source else { return true }
            let modifiers = calendarKeyModifiers(event)
            if event.keyCode == 53, modifiers.isEmpty { // Escape
                owner.session.close()
                return false
            }
            let targetsBackground = eventWindow !== window || (window === source && window.firstResponder is NSTextView)
            if targetsBackground { takeFocus() }
            // An event addressed to the source window will not reach the
            // calendar's keyDown after focus moves. Handle it once here.
            if window.firstResponder === self, handleCalendarKey(event) { return false }
            if targetsBackground { return false }
            if event.keyCode == 48, modifiers.isEmpty || modifiers == .shift { // Tab or Shift-Tab
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, let window, self.window === window, self.monitor != nil else { return }
                    let source = self.owner.session.sourceWindow
                    if source?.isKeyWindow == true && (source !== window || window.firstResponder is NSTextView) {
                        self.takeFocus()
                    }
                }
            }
            return true
        }
    }
}

struct LedgerDateRangePicker: View {
    @Environment(\.isPageAction) private var isPageAction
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
                Button { embeddedEditing.wrappedValue = true } label: {
                    Label(display, systemImage: "calendar")
                }
                .accessibilityLabel(title)
                .accessibilityValue(value)
                .accessibilityIdentifier(accessibilityID)
            }
        } else {
            let trigger = LedgerCalendarPopoverTrigger(title: display, label: title, value: value,
                                         accessibilityID: accessibilityID, iconOnly: compactPageActions, glass: glass) { popover in
                AnyView(editor(popover: popover, close: popover.close))
            }
            if glass || isPageAction {
                trigger.fixedSize(horizontal: true, vertical: false)
                    .pageActionGlass(horizontalInset: compactPageActions ? 5 : 10)
            } else {
                trigger.fixedSize(horizontal: true, vertical: false)
            }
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
