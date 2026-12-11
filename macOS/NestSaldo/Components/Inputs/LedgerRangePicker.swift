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
    var includesCalendarShortcuts = false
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
                                     maximumDays: maximumDays, shortcuts: shortcuts,
                                     includesCalendarShortcuts: includesCalendarShortcuts, selectedShortcut: selectedShortcut,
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
    let includesCalendarShortcuts: Bool
    let selectedShortcut: Binding<String?>?
    let allowsClearing: Bool
    let popover: LedgerPickerPopoverSession?
    let close: () -> Void

    @State private var edit: LedgerDateRangeDraft?
    @State private var activeEndpoint: LedgerRangeEndpoint = .start
    @State private var previewTarget: (endpoint: LedgerRangeEndpoint, day: Date)?
    @State private var rejectedSelection: LedgerDateRangeDraft.Issue?
    @State private var nativeFocused = false
    @State private var calendarFocusRequest: UUID?
    @State private var sourceWidth: CGFloat?
    @FocusState private var focusedField: LedgerRangeEditorFocus?
    @Environment(\.themePalette) private var palette

    private var bounds: ClosedRange<Date>? { dates.dayBounds(allowedDays) }

    private var draft: LedgerDateRangeDraft {
        let openingRange = opening.range.flatMap { dates.availableRange($0, within: bounds) }
        return edit ?? LedgerDateRangeDraft(range: openingRange ?? dates.singleDay(draftReferenceDay), shortcut: opening.shortcut)
    }

    private var previewRange: LedgerDayRange? {
        guard let previewTarget,
              let candidate = try? draft.selecting(previewTarget.day, at: previewTarget.endpoint, dates: dates,
                                                   bounds: bounds, maximumDays: maximumDays).get() else { return nil }
        return candidate.calendarHighlight(dates: dates, bounds: bounds)
    }

    private var popoverWidth: CGFloat? {
        guard let popover else { return nil }
        let width = sourceWidth ?? popover.sourceWindow?.frame.width ?? 0
        return width >= LedgerDateRangePicker.wideWindowMinimumWidth
            ? LedgerDateRangePicker.wideCalendarsWidth + 32 : 300
    }

    var body: some View {
        let validation = draft.validated(dates: dates, bounds: bounds, maximumDays: maximumDays)
        let selectedRange = try? draft.validated(dates: dates, bounds: bounds).get()
        let highlight = draft.calendarHighlight(dates: dates, bounds: bounds)
        let preview = previewRange
        let validationIssue: LedgerDateRangeDraft.Issue? = switch validation {
        case .failure(let issue): issue
        case .success: nil
        }
        let issue = rejectedSelection ?? validationIssue
        VStack(alignment: .leading, spacing: 10) {
            presetControls
            HStack(alignment: .top, spacing: 8) {
                endpointField(.start)
                endpointField(.end)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    calendar(.start, selection: highlight, preview: preview)
                    calendar(.end, selection: highlight, preview: preview)
                }
                .frame(width: LedgerDateRangePicker.wideCalendarsWidth)
                calendar(activeEndpoint, selection: highlight, preview: preview)
                    .id(activeEndpoint)
            }

            HStack(spacing: 6) {
                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        shiftButton(forward: false)
                        shiftButton(forward: true)
                    }
                }
                if let selectedRange { summary(selectedRange) }
            }
            if let issue {
                Label(issueMessage(issue), systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(palette.textTone(.loss))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(accessibilityID + "-error")
            } else if let rangeHint {
                Text(rangeHint).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    if allowsClearing {
                        Button(strings.catalog("catalog.inputClear")) {
                            selectedShortcut?.wrappedValue = nil
                            self.selection = nil
                            close()
                        }
                        .ledgerCalendarGlassButton()
                        .accessibilityIdentifier(accessibilityID + "-clear")
                    }
                    Spacer(minLength: 0)
                    Button(strings.catalog("catalog.cancel"), role: .cancel, action: close)
                        .ledgerCalendarGlassButton()
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier(accessibilityID + "-cancel")
                    Button(strings.catalog("catalog.inputApply")) {
                        if issue == nil, case .success(let range) = validation {
                            self.selection = range
                            selectedShortcut?.wrappedValue = draft.shortcut
                            close()
                        }
                    }
                    .ledgerCalendarGlassButton(prominent: true)
                    .accessibilityIdentifier(accessibilityID + "-apply")
                    .disabled(issue != nil)
                }
            }
        }
        .background {
            if let popover {
                let cursor = draft[activeEndpoint].browsingDay
                LedgerCalendarPopoverKeyboard(
                    session: popover, dateLabel: cursor.formatted(Date.FormatStyle(
                        date: .complete, locale: strings.locale, calendar: dates.calendar, timeZone: dates.calendar.timeZone
                    )),
                    focusChanged: {
                        nativeFocused = $0
                        if !$0 { previewTarget = nil }
                    },
                    move: moveCalendarFocus,
                    select: { confirm(draft[activeEndpoint].browsingDay, at: activeEndpoint) },
                    isEditingText: { focusedField != nil }
                )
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
        .onChange(of: focusedField) { _, focus in
            if case .day(let endpoint) = focus { activate(endpoint) }
        }
        .focusSection()
        .onExitCommand(perform: close)
    }

    private func calendar(_ endpoint: LedgerRangeEndpoint, selection: LedgerDayRange?,
                          preview: LedgerDayRange?) -> some View {
        let identifier = accessibilityID + "-" + endpoint.rawValue
        let current = draft[endpoint]
        let browse = Binding(get: { draft[endpoint].browsingDay }, set: { day in
            var updated = draft
            updated[endpoint].browsingDay = day
            edit = updated
            previewTarget = nil
        })
        let navigation = LedgerCalendarRangeNavigation(
            endpoint: endpoint, browsingDay: browse, focus: $focusedField, strings: strings, identifier: identifier,
            preview: preview, nativeFocus: popover == nil ? nil : nativeFocused && activeEndpoint == endpoint,
            requestedFocus: activeEndpoint == endpoint ? calendarFocusRequest : nil,
            onPreview: { day in
                if let day {
                    previewTarget = (endpoint, day)
                } else if previewTarget?.endpoint == endpoint {
                    previewTarget = nil
                }
            },
            onKeyboardPreview: { day in
                activate(endpoint)
                previewTarget = (endpoint, day)
            }
        )
        return LedgerCalendarMonthPicker(dates: dates, locale: strings.locale, referenceDay: opening.referenceDay,
                                         initialDay: current.browsingDay, allowedDays: bounds, selection: selection,
                                         previousMonthLabel: strings.catalog("catalog.inputPreviousMonth"),
                                         nextMonthLabel: strings.catalog("catalog.inputNextMonth"),
                                         onSelect: { confirm($0, at: endpoint) },
                                         rangeNavigation: navigation)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(strings.catalog(endpoint.labelKey))
            .accessibilityIdentifier(identifier + "-calendar")
            .frame(maxWidth: .infinity)
    }

    private func endpointField(_ endpoint: LedgerRangeEndpoint) -> some View {
        let title = strings.catalog(endpoint.labelKey)
        let identifier = accessibilityID + "-" + endpoint.rawValue
        let text = Binding(get: {
            let current = draft[endpoint]
            return current.text ?? current.day.map { strings.civilDate(dates.label($0)) } ?? ""
        }, set: { input in
            var updated = draft
            updated.select(strings.civilDateInputLabel(input).flatMap(dates.day), text: input, at: endpoint, bounds: bounds)
            edit = updated
            previewTarget = nil
            rejectedSelection = nil
        })
        let active = activeEndpoint == endpoint
        return VStack(alignment: .leading, spacing: 2) {
            Button {
                activate(endpoint)
                focusCalendar()
            } label: {
                Label(title, systemImage: active ? "circle.inset.filled" : "circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(active ? palette.accent : .secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier(accessibilityID + "-endpoint-" + endpoint.rawValue)
            TextField(title, text: text)
                .textFieldStyle(.plain)
                .monospacedDigit()
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.quaternary.opacity(0.45), in: Capsule())
                .overlay {
                    let fieldFocused = focusedField == .day(endpoint)
                    Capsule()
                        .strokeBorder(fieldFocused || active ? palette.selectionOutline : .primary.opacity(0.1),
                                      lineWidth: fieldFocused ? 1.5 : (active ? 1 : 0.5))
                        .allowsHitTesting(false)
                }
                .help(strings.catalog("catalog.inputRangeDateEntryHelp"))
                .accessibilityIdentifier(identifier + "-input")
                .focused($focusedField, equals: .day(endpoint))
                .onSubmit {
                    if endpoint == .start, case .success = draft.validated(dates: dates, bounds: bounds, maximumDays: maximumDays) {
                        focusedField = .day(.end)
                    }
                }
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
        case .awaitingEnd: strings.catalog("catalog.inputRangeChooseEnd")
        case .outsideBounds: strings.catalog("catalog.inputRangeOutsideBounds")
        case .reversed: strings.catalog("catalog.inputRangeReversed")
        case .tooLong: rangeHint ?? strings.catalog("catalog.inputRangeTooLong", strings.count(maximumDays ?? 0))
        }
    }

    @ViewBuilder private var presetControls: some View {
        let options = availableShortcuts
        if !options.isEmpty {
            ViewThatFits(in: .horizontal) {
                presetRow(Array(options.prefix(5)), more: Array(options.dropFirst(5)))
                presetRow(Array(options.prefix(2)), more: Array(options.dropFirst(2)))
                presetRow(Array(options.prefix(1)), more: Array(options.dropFirst(1)))
            }
        }
    }

    private func presetRow(_ visible: [LedgerDateRangePicker.Shortcut],
                           more: [LedgerDateRangePicker.Shortcut]) -> some View {
        GlassEffectContainer(spacing: 5) {
            HStack(spacing: 5) {
                ForEach(visible) { shortcut in
                    let selected = draft.shortcut == shortcut.id
                    Button {
                        show(shortcut.range, shortcut: shortcut.id)
                    } label: {
                        Text(shortcut.title).font(.callout.weight(selected ? .semibold : .regular))
                    }
                    .ledgerCalendarGlassButton(prominent: selected)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier(accessibilityID + "-preset-" + shortcut.id)
                }
                if !more.isEmpty {
                    Menu {
                        ForEach(more) { shortcut in
                            Button {
                                show(shortcut.range, shortcut: shortcut.id)
                            } label: {
                                if draft.shortcut == shortcut.id {
                                    Label(shortcut.title, systemImage: "checkmark")
                                } else {
                                    Text(shortcut.title)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .ledgerCalendarGlassButton()
                    .help(strings.catalog("catalog.inputQuickRanges"))
                    .accessibilityLabel(strings.catalog("catalog.inputQuickRanges"))
                    .accessibilityIdentifier(accessibilityID + "-shortcuts")
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var availableShortcuts: [LedgerDateRangePicker.Shortcut] {
        let supplied = shortcuts ?? []
        let common = LedgerCalendarQuickRange.allCases.compactMap { preset -> LedgerDateRangePicker.Shortcut? in
            if let existing = supplied.first(where: { $0.id == preset.rawValue }) { return existing }
            guard shortcuts == nil || includesCalendarShortcuts,
                  let range = preset.range(in: dates, through: draftReferenceDay) else { return nil }
            let title = switch preset {
            case .lastSeven: strings.catalog("catalog.inputLastDays", strings.count(7))
            case .lastThirty: strings.catalog("catalog.inputLastDays", strings.count(30))
            case .thisMonth: strings.catalog("catalog.inputThisMonth")
            case .lastMonth: strings.catalog("catalog.inputLastMonth")
            case .yearToDate: strings.catalog("catalog.inputYearToDate")
            }
            return .init(id: preset.rawValue, title: title, range: range, width: preset.periodWidth)
        }
        return (common + supplied.filter { LedgerCalendarQuickRange(rawValue: $0.id) == nil }).compactMap { shortcut in
            dates.availableRange(shortcut.range, within: bounds, maximumDays: maximumDays).map {
                .init(id: shortcut.id, title: shortcut.title, range: $0, width: shortcut.width)
            }
        }
    }

    private func summary(_ range: LedgerDayRange) -> some View {
        let start = strings.civilDate(dates.label(range.start))
        let end = strings.civilDate(dates.label(range.end))
        let count = dates.dayCount(in: range)
        return VStack(alignment: .trailing, spacing: 2) {
            Text(strings.text(.dateRange, start, end))
                .font(.callout.monospacedDigit())
                .accessibilityIdentifier(accessibilityID + "-summary")
            Text(strings.catalog(count == 1 ? "catalog.inputRangeDay" : "catalog.inputRangeDays",
                                 strings.count(count)))
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(accessibilityID + "-day-count")
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var draftReferenceDay: Date {
        let day = dates.calendar.startOfDay(for: opening.referenceDay)
        guard let bounds else { return day }
        return min(max(day, bounds.lowerBound), bounds.upperBound)
    }

    private func activate(_ endpoint: LedgerRangeEndpoint) {
        guard activeEndpoint != endpoint else { return }
        activeEndpoint = endpoint
        previewTarget = nil
        rejectedSelection = nil
    }

    private func focusCalendar() {
        focusedField = nil
        if let popover {
            popover.calendar?.takeFocus()
        } else {
            calendarFocusRequest = UUID()
        }
    }

    private func confirm(_ day: Date, at endpoint: LedgerRangeEndpoint) {
        activate(endpoint)
        previewTarget = nil
        switch draft.selecting(day, at: endpoint, dates: dates, bounds: bounds, maximumDays: maximumDays) {
        case .success(let updated):
            edit = updated
            rejectedSelection = nil
            if endpoint == .start { activate(.end) }
        case .failure(let issue):
            rejectedSelection = issue
        }
        focusCalendar()
    }

    private func moveCalendarFocus(by offset: Int) {
        let cursor = draft[activeEndpoint].browsingDay
        guard let moved = dates.calendar.date(byAdding: .day, value: offset, to: cursor) else { return }
        let target = bounds.map { min(max(moved, $0.lowerBound), $0.upperBound) } ?? moved
        guard target != cursor else { return }
        var updated = draft
        updated[activeEndpoint].browsingDay = target
        edit = updated
        previewTarget = (activeEndpoint, target)
    }

    private func show(_ range: LedgerDayRange, shortcut: String?) {
        edit = LedgerDateRangeDraft(range: range, shortcut: shortcut)
        activate(.start)
        previewTarget = nil
        rejectedSelection = nil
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
        .ledgerCalendarGlassButton()
        .help(title)
        .accessibilityLabel(title)
        .disabled(next == nil)
    }

    private func shiftedRange(forward: Bool) -> LedgerDayRange? {
        guard let range = try? draft.validated(dates: dates, bounds: bounds).get() else { return nil }
        let width = availableShortcuts.first(where: { $0.id == draft.shortcut })?.width
        return dates.adjacent(to: range, forward: forward, width: width).flatMap {
            dates.availableRange($0, within: bounds, maximumDays: maximumDays)
        }
    }

}
