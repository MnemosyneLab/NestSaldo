import AppKit
import SwiftUI

enum LedgerRangeEditorFocus: Hashable {
    case day(LedgerRangeEndpoint)
    case year(LedgerRangeEndpoint)
}

struct LedgerCalendarRangeNavigation {
    let endpoint: LedgerRangeEndpoint
    let browsingDay: Binding<Date>
    let focus: FocusState<LedgerRangeEditorFocus?>.Binding
    let strings: AppLocalization
    let identifier: String
    let preview: LedgerDayRange?
    let nativeFocus: Bool?
    let requestedFocus: UUID?
    let onPreview: (Date?) -> Void
    let onKeyboardPreview: (Date) -> Void
}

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
    var popover: LedgerPickerPopoverSession? = nil
    var rangeNavigation: LedgerCalendarRangeNavigation? = nil

    @Namespace private var gridSpace
    @State private var visibleDay: Date?
    @State private var yearText: String?
    @State private var nativeFocused = false
    @State private var requestedFocus: Date?
    @State private var hoveredIndex: Int?
    @State private var cellFrames: [Int: CGRect] = [:]
    @FocusState private var focusedDay: Date?
    @Environment(\.themePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private let columns = Array(repeating: GridItem(.flexible(minimum: 22), spacing: 2), count: 7)
    private var bounds: ClosedRange<Date>? { dates.dayBounds(allowedDays) }
    private var navigationBounds: ClosedRange<Date>? {
        if let bounds { return bounds }
        guard rangeNavigation != nil, let first = dates.day("0001-01-01"), let last = dates.day("9999-12-31")
        else { return nil }
        return first...last
    }

    private var activeDay: Date { clampedDay(rangeNavigation?.browsingDay.wrappedValue ?? visibleDay ?? initialDay) }

    var body: some View {
        let firstFocus = clampedDay(initialDay)
        let cursor = activeDay
        if let month = dates.month(containing: cursor, locale: locale) {
            let dayFormatter = formatter(template: "yMMMMEEEEd")
            VStack(spacing: 6) {
                GlassEffectContainer(spacing: 4) {
                    HStack(spacing: 4) {
                        monthButton(month: month, offset: -1, title: previousMonthLabel)
                        if let rangeNavigation, let navigationBounds {
                            pageControls(rangeNavigation, month: month, bounds: navigationBounds)
                        } else {
                            Text(formatter(template: "yMMMM").string(from: month.start))
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityIdentifier("ledger-calendar-month")
                        }
                        monthButton(month: month, offset: 1, title: nextMonthLabel)
                    }
                }
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(month.weekdaySymbols.indices, id: \.self) { index in
                        Text(month.weekdaySymbols[index])
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .accessibilityHidden(true)
                            .onHover { inside in
                                if inside { clearHover(in: month) }
                            }
                    }
                    ForEach(month.days.indices, id: \.self) { index in
                        if let day = month.days[index] {
                            dayButton(day, index: index, month: month, spokenDate: dayFormatter.string(from: day), cursor: cursor)
                        } else {
                            Color.clear
                                .frame(height: 26)
                                .accessibilityHidden(true)
                                .onHover { inside in
                                    if inside { clearHover(in: month) }
                                }
                        }
                    }
                }
                .background(alignment: .topLeading) {
                    activeGlassPill(for: month)
                }
                .coordinateSpace(.named(gridSpace))
                .onHover { inside in
                    if !inside { clearHover(in: month) }
                }
                .onChange(of: month.start) { _, _ in
                    clearHover(in: month)
                }
            }
            .defaultFocus($focusedDay, firstFocus)
            .onDisappear {
                visibleDay = nil
                requestedFocus = nil
                hoveredIndex = nil
                cellFrames = [:]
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
                        select: { onSelect(activeDay) },
                        isEditingText: { rangeNavigation?.focus.wrappedValue != nil }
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
            .task(id: rangeNavigation?.requestedFocus) {
                guard let rangeNavigation, rangeNavigation.nativeFocus == nil,
                      rangeNavigation.requestedFocus != nil else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                focusedDay = activeDay
            }
        }
    }

    @ViewBuilder
    private func dayButton(_ day: Date, index: Int, month: LedgerCalendarMonth, spokenDate: String, cursor: Date) -> some View {
        let preview = rangeNavigation?.preview
        let displayRange = preview ?? selection
        let isEndpoint = displayRange.map { day == $0.start || day == $0.end } ?? false
        let isHighlighted = displayRange.map { ($0.start...$0.end).contains(day) } ?? false
        let isInRange = selection.map { ($0.start...$0.end).contains(day) } ?? false
        let isReferenceDay = dates.calendar.isDate(day, inSameDayAs: referenceDay)
        let enabled = isEnabled && (bounds?.contains(day) ?? true)
        let space = gridSpace
        let shape = Capsule()
        let nativeFocus = rangeNavigation?.nativeFocus ?? popover.map { _ in nativeFocused }
        let focused = nativeFocus.map { $0 && cursor == day } ?? (focusedDay == day)
        let isHovered = hoveredIndex == index
        let filledEndpoint = isEndpoint && enabled && (preview == nil || !isHovered)
        let glassIndex = activeGlassIndex(in: month)
        let isGlassHost = glassIndex == index
        let isSingleDaySelection = displayRange.map { $0.start == $0.end } ?? false
        let glassMovedAwayFromSelected = filledEndpoint && !isGlassHost && isSingleDaySelection
        let button = Button {
            if let popover {
                browse(day)
                popover.calendar?.takeFocus()
            }
            onSelect(day)
        } label: {
            Text(dates.calendar.component(.day, from: day), format: .number.locale(locale))
                .font(.callout.monospacedDigit().weight(isEndpoint || isReferenceDay ? .semibold : .regular))
                .foregroundStyle(dayTextColor(endpoint: filledEndpoint,
                                              glassMovedAway: glassMovedAwayFromSelected,
                                              enabled: enabled))
                .frame(maxWidth: .infinity, minHeight: 26)
                .background(dayBackground(filledEndpoint: filledEndpoint,
                                          isGlassHost: isGlassHost,
                                          glassMovedAway: glassMovedAwayFromSelected,
                                          isHighlighted: isHighlighted,
                                          isHovered: isHovered),
                            in: shape)
                .overlay {
                    if (isReferenceDay && !isEndpoint && enabled) || focused {
                        shape.strokeBorder(palette.selectionOutline, lineWidth: focused ? 2 : 1)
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
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { frame in
            cellFrames[index] = frame
        }
        .onHover { inside in
            if enabled {
                if inside {
                    setHoveredIndex(index, in: month)
                    rangeNavigation?.onPreview(day)
                }
            } else if inside {
                clearHover(in: month)
            }
        }
        if nativeFocus != nil {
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

    private func dayTextColor(endpoint: Bool, glassMovedAway: Bool, enabled: Bool) -> Color {
        if !enabled { return Color(nsColor: .disabledControlTextColor) }
        if glassMovedAway { return palette.accent }
        return endpoint ? palette.primaryText : .primary
    }

    private func singleSelectedIndex(in month: LedgerCalendarMonth) -> Int? {
        guard rangeNavigation?.preview == nil, let selection else { return nil }
        var match: Int?
        for (index, day) in month.days.enumerated() {
            guard let day else { continue }
            let enabled = isEnabled && (bounds?.contains(day) ?? true)
            guard enabled, day == selection.start || day == selection.end else { continue }
            if match != nil { return nil }
            match = index
        }
        return match
    }

    private func activeGlassIndex(in month: LedgerCalendarMonth) -> Int? {
        if let hoveredIndex,
           month.days.indices.contains(hoveredIndex),
           month.days[hoveredIndex] != nil,
           cellFrames[hoveredIndex] != nil {
            return hoveredIndex
        }
        if let selectedIndex = singleSelectedIndex(in: month),
           cellFrames[selectedIndex] != nil {
            return selectedIndex
        }
        return nil
    }

    @ViewBuilder
    private func activeGlassPill(for month: LedgerCalendarMonth) -> some View {
        if let activeIndex = activeGlassIndex(in: month),
           let day = month.days[activeIndex],
           let frame = cellFrames[activeIndex] {
            let isSelectedEndpoint = rangeNavigation?.preview == nil
                && (selection.map { day == $0.start || day == $0.end } ?? false)
            let isHovered = hoveredIndex == activeIndex
            Capsule()
                .fill(reduceTransparency
                    ? (isSelectedEndpoint ? palette.primaryFill : Color.primary.opacity(0.08))
                    : .clear)
                .glassEffect(reduceTransparency
                    ? .identity
                    : (isSelectedEndpoint ? .regular.tint(palette.primaryFill).interactive() : .regular.interactive()),
                    in: .capsule)
                .shadow(color: reduceTransparency || !isHovered ? .clear : .black.opacity(0.08), radius: 3, y: 1)
                .frame(width: frame.width, height: frame.height)
                .scaleEffect(isHovered && !reduceMotion ? 1.08 : 1)
                .offset(x: frame.minX, y: frame.minY)
                .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.22), value: activeIndex)
                .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.22), value: isHovered)
                .transition(.opacity.combined(with: .scale(scale: 0.88)))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func setHoveredIndex(_ index: Int, in month: LedgerCalendarMonth) {
        if hoveredIndex == nil && singleSelectedIndex(in: month) == nil {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                hoveredIndex = index
            }
        } else if hoveredIndex != index {
            hoveredIndex = index
        }
    }

    private func clearHover(in month: LedgerCalendarMonth) {
        rangeNavigation?.onPreview(nil)
        guard hoveredIndex != nil else { return }
        if singleSelectedIndex(in: month) == nil {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                hoveredIndex = nil
            }
        } else {
            hoveredIndex = nil
        }
    }

    private func dayBackground(filledEndpoint: Bool, isGlassHost: Bool, glassMovedAway: Bool,
                               isHighlighted: Bool, isHovered: Bool) -> Color {
        if filledEndpoint {
            if isGlassHost { return .clear }
            return glassMovedAway ? palette.selectionFill : palette.primaryFill
        }
        if isHovered {
            return .clear
        }
        if isHighlighted {
            return palette.selectionFill
        }
        return .clear
    }

    private func monthButton(month: LedgerCalendarMonth, offset: Int, title: String) -> some View {
        let target = adjacentMonth(to: month, offset: offset)
        return Button {
            if let target { browse(target) }
        } label: {
            Label(title, systemImage: offset < 0 ? "chevron.left" : "chevron.right")
                .labelStyle(.iconOnly)
        }
        .ledgerCalendarGlassButton()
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
        browse(target)
        rangeNavigation?.onKeyboardPreview(target)
        if popover == nil { requestedFocus = target }
    }

    private func clampedDay(_ day: Date) -> Date {
        let normalized = dates.calendar.startOfDay(for: day)
        guard let navigationBounds else { return normalized }
        return min(max(normalized, navigationBounds.lowerBound), navigationBounds.upperBound)
    }

    private func browse(_ day: Date) {
        if let rangeNavigation {
            rangeNavigation.browsingDay.wrappedValue = day
        } else {
            visibleDay = day
        }
    }

    private func pageControls(_ navigation: LedgerCalendarRangeNavigation, month: LedgerCalendarMonth,
                              bounds: ClosedRange<Date>) -> some View {
        var calendar = dates.calendar
        calendar.locale = locale
        let year = calendar.component(.year, from: month.start)
        let monthNumber = calendar.component(.month, from: month.start)
        let yearLabel = navigation.strings.catalog("catalog.calendar.year")
        let monthLabel = navigation.strings.catalog("catalog.calendar.month")
        let names = calendar.standaloneMonthSymbols
        return HStack(spacing: 4) {
            Menu {
                ForEach(1...12, id: \.self) { value in
                    let available = dates.browsingDay(year: year, month: value, within: bounds) != nil
                    Button {
                        if let day = dates.browsingDay(year: year, month: value, within: bounds) { browse(day) }
                    } label: {
                        if value == monthNumber {
                            Label(names[value - 1], systemImage: "checkmark")
                        } else {
                            Text(names[value - 1])
                        }
                    }
                    .disabled(!available)
                    .accessibilityIdentifier(navigation.identifier + "-month-" + String(value))
                }
            } label: {
                HStack(spacing: 4) {
                    Text(names[monthNumber - 1])
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .ledgerCalendarGlassButton()
            .help(monthLabel)
            .accessibilityLabel(monthLabel)
            .accessibilityValue(names[monthNumber - 1])
            .accessibilityIdentifier(navigation.identifier + "-month")

            TextField(yearLabel, text: Binding(get: { yearText ?? String(year) }, set: { yearText = $0 }))
                .textFieldStyle(.plain)
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .frame(width: 54)
                .background(.quaternary.opacity(0.45), in: Capsule())
                .overlay {
                    let yearFocused = navigation.focus.wrappedValue == .year(navigation.endpoint)
                    Capsule()
                        .strokeBorder(yearFocused ? palette.selectionOutline : .primary.opacity(0.1),
                                      lineWidth: yearFocused ? 1.5 : 0.5)
                        .allowsHitTesting(false)
                }
                .help(yearLabel)
                .accessibilityIdentifier(navigation.identifier + "-year")
                .focused(navigation.focus, equals: .year(navigation.endpoint))
                .onSubmit {
                    let input = yearText?.trimmingCharacters(in: .whitespacesAndNewlines)
                        .folding(options: .widthInsensitive, locale: locale) ?? ""
                    if let targetYear = Int(input),
                       let day = dates.browsingDay(year: targetYear, month: monthNumber, within: bounds, exactMonth: false) {
                        browse(day)
                    }
                    yearText = nil
                }
                .onChange(of: year) { _, _ in yearText = nil }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ledger-calendar-month")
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

extension View {
    @ViewBuilder
    func ledgerCalendarGlassButton(prominent: Bool = false) -> some View {
        if prominent {
            self
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
        } else {
            self
                .buttonStyle(.glass)
                .tint(nil)
                .buttonBorderShape(.capsule)
        }
    }
}
