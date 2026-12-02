import AppKit
import SwiftUI

struct ExactAmountField: View {
    let title: String
    @Binding var draft: String
    let currency: String
    let rules: DecimalDraftRules
    let displayFractionDigits: Int
    let showError: Bool
    let focus: FocusState<Bool>.Binding
    let strings: AppLocalization
    let accessibilityID: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent(title) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    TextField(strings.catalog("catalog.inputAmountPlaceholder"), text: $draft)
                        .labelsHidden()
                        .accessibilityLabel(title)
                        .accessibilityHint(currency)
                        .accessibilityIdentifier(accessibilityID)
                        .font(.body.monospacedDigit())
                        .focused(focus)
                    Text(currency)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            switch rules.parse(draft, locale: strings.locale) {
            case .failure(let error) where showError:
                let message = switch error {
                case .empty: strings.catalog("catalog.inputRequired")
                case .invalid: strings.catalog("catalog.inputDecimalInvalid", strings.locale.decimalSeparator ?? ".")
                case .negative: strings.catalog("catalog.inputNegative")
                case .integerLimit: strings.catalog("catalog.inputWholeLimit", strings.count(rules.integerDigits))
                case .fractionLimit: strings.catalog("catalog.inputFractionLimit", strings.count(rules.fractionDigits))
                }
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier(accessibilityID + "-error")
            case .success(let exact) where rules.roundsForDisplay(exact, fractionScale: displayFractionDigits):
                Text(strings.catalog("catalog.inputRoundsForDisplay"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            default:
                EmptyView()
            }
        }
        .accessibilityElement(children: .contain)
    }
}

struct EntitySearchPicker: View {
    let title: String
    let options: [EntitySearchOption]
    @Binding var selection: String?
    let strings: AppLocalization
    let accessibilityID: String
    var searchPrompt: String? = nil
    var resultsLabel: String? = nil
    var emptySelectionTitle: String? = nil
    var allowsClearing = true

    @State private var presented = false
    @State private var query = ""
    @State private var highlightedID: String?

    private var selected: EntitySearchOption? { options.first { $0.id == selection } }
    private var results: [EntitySearchOption] { EntitySearchOption.matches(query, in: options, locale: strings.locale) }
    private var highlighted: EntitySearchOption? {
        results.first { $0.id == highlightedID && $0.disabledReason == nil }
    }

    var body: some View {
        Button {
            query = ""
            highlightedID = selection
            presented = true
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(selected?.title ?? emptySelectionTitle ?? strings.catalog("catalog.inputChooseEntity"))
                    if let selected, !selected.detail.isEmpty {
                        Text(selected.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier(accessibilityID)
        .accessibilityLabel(title)
        .accessibilityValue(selected.map { $0.detail.isEmpty ? $0.title : "\($0.title), \($0.detail)" } ?? strings.catalog("catalog.inputNone"))
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                EntityPickerSearchField(query: $query, prompt: searchPrompt ?? strings.catalog("catalog.inputSearchEntity"),
                                       accessibilityID: accessibilityID + "-search", move: moveHighlight,
                                       confirm: { _ = chooseHighlighted() }, cancel: { presented = false })
                    .frame(height: 24)
                if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    resultList
                }
                HStack {
                    if allowsClearing {
                        Button(strings.catalog("catalog.inputClear")) {
                            selection = nil
                            presented = false
                        }
                        .disabled(selection == nil)
                        .accessibilityIdentifier(accessibilityID + "-clear")
                    }
                    Spacer()
                    Button(strings.catalog("catalog.inputChoose")) { _ = chooseHighlighted() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(highlighted == nil)
                        .accessibilityIdentifier(accessibilityID + "-choose")
                }
            }
            .padding(12)
            .frame(width: 300, height: 318)
            .onChange(of: query) { _, _ in
                highlightedID = EntitySearchOption.highlight(in: results, keeping: highlightedID)
            }
            .onExitCommand { presented = false }
        }
    }

    private var resultList: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(results) { option in
                        resultButton(option).id(option.id)
                    }
                }
                .padding(3)
            }
            .focusable()
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { key in
                guard key.modifiers.isEmpty else { return .ignored }
                moveHighlight(forward: key.key == .downArrow)
                return .handled
            }
            .onChange(of: highlightedID, initial: true) { _, id in
                if let id { scroll.scrollTo(id) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(resultsLabel ?? title)
            .accessibilityIdentifier(accessibilityID + "-list")
        }
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary).allowsHitTesting(false) }
    }

    private func resultButton(_ option: EntitySearchOption) -> some View {
        let isHighlighted = option.id == highlightedID
        let spokenDetail = [option.detail, option.disabledReason ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
        return Button { highlightedID = option.id } label: {
            resultLabel(option, highlighted: isHighlighted)
        }
        .buttonStyle(.plain)
        .disabled(option.disabledReason != nil)
        .accessibilityLabel(option.title)
        .accessibilityValue(spokenDetail)
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
        .accessibilityIdentifier(accessibilityID + "-row-" + option.id)
    }

    private func resultLabel(_ option: EntitySearchOption, highlighted: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(option.title)
                if !option.detail.isEmpty {
                    Text(option.detail).font(.caption).foregroundStyle(.secondary)
                }
                if let reason = option.disabledReason {
                    Text(reason).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if highlighted {
                Image(systemName: "checkmark").accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedSelection(highlighted, cornerRadius: 4)
        .contentShape(Rectangle())
    }

    private func moveHighlight(forward: Bool) {
        highlightedID = EntitySearchOption.movingHighlight(in: results, from: highlightedID, forward: forward)
    }

    private func chooseHighlighted() -> Bool {
        guard let highlighted else { return false }
        selection = highlighted.id
        presented = false
        return true
    }
}

// AppKit delivers field-editor navigation to the delegate before treating Up/Down as text movement.
private struct EntityPickerSearchField: NSViewRepresentable {
    @Binding var query: String
    let prompt: String
    let accessibilityID: String
    let move: (Bool) -> Void
    let confirm: () -> Void
    let cancel: () -> Void

    final class Field: NSSearchField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                window.makeFirstResponder(self)
            }
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var owner: EntityPickerSearchField
        init(_ owner: EntityPickerSearchField) { self.owner = owner }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            owner.query = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(NSResponder.moveDown(_:)): owner.move(true)
            case #selector(NSResponder.moveUp(_:)): owner.move(false)
            case #selector(NSResponder.insertNewline(_:)): owner.confirm()
            case #selector(NSResponder.cancelOperation(_:)): owner.cancel()
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field(frame: .zero)
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setAccessibilityIdentifier(accessibilityID)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.owner = self
        field.placeholderString = prompt
        field.setAccessibilityLabel(prompt)
        if field.stringValue != query, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            field.stringValue = query
        }
    }
}

struct LedgerCivilDateField: View {
    let title: String
    @Binding var date: Date
    let bounds: ClosedRange<Date>
    let dates: LedgerCalendar
    let locale: Locale
    let accessibilityID: String

    var body: some View {
        LabeledContent(title) {
            NativeDateField(date: $date, bounds: bounds, calendar: dates.calendar, locale: locale,
                            label: title, identifier: accessibilityID)
                .fixedSize()
        }
    }

    private struct NativeDateField: NSViewRepresentable {
        @Binding var date: Date
        let bounds: ClosedRange<Date>
        let calendar: Calendar
        let locale: Locale
        let label, identifier: String

        func makeCoordinator() -> Coordinator { Coordinator(date: $date) }

        func makeNSView(context: Context) -> NSDatePicker {
            let picker = NSDatePicker()
            picker.datePickerStyle = .textFieldAndStepper
            picker.datePickerElements = .yearMonthDay
            picker.target = context.coordinator
            picker.action = #selector(Coordinator.changed(_:))
            picker.setAccessibilityLabel(label)
            picker.setAccessibilityIdentifier(identifier)
            return picker
        }

        func updateNSView(_ picker: NSDatePicker, context: Context) {
            context.coordinator.date = $date
            // Set the native picker's zone explicitly. The SwiftUI environment
            // can leave the text field using the machine's zone on macOS.
            if picker.calendar != calendar { picker.calendar = calendar }
            if picker.locale != locale { picker.locale = locale }
            if picker.timeZone != calendar.timeZone { picker.timeZone = calendar.timeZone }
            if picker.minDate != bounds.lowerBound { picker.minDate = bounds.lowerBound }
            if picker.maxDate != bounds.upperBound { picker.maxDate = bounds.upperBound }
            if !calendar.isDate(picker.dateValue, inSameDayAs: date) { picker.dateValue = date }
            picker.setAccessibilityLabel(label)
        }

        final class Coordinator: NSObject {
            var date: Binding<Date>

            init(date: Binding<Date>) { self.date = date }

            @MainActor @objc func changed(_ picker: NSDatePicker) {
                date.wrappedValue = picker.dateValue
            }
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

    @State private var edit: LedgerDayRange?
    @State private var editShortcut: String?
    @State private var presented = false

    private var draft: LedgerDayRange { edit ?? dates.singleDay(referenceDay) }

    var body: some View {
        Button {
            edit = selection
            editShortcut = selectedShortcut?.wrappedValue
            presented = true
        } label: {
            if compactPageActions {
                Label(title, systemImage: "calendar").labelStyle(.iconOnly)
            } else {
                Label(selection.map(label) ?? strings.catalog("catalog.inputChooseDates"), systemImage: "calendar")
            }
        }
        .accessibilityIdentifier(accessibilityID)
        .accessibilityLabel(title)
        .accessibilityValue(selection.map(label) ?? strings.catalog("catalog.inputNone"))
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                LedgerCivilDateField(title: strings.catalog("catalog.inputStartDate"), date: startBinding,
                                     bounds: (allowedDays?.lowerBound ?? .distantPast)...draft.end,
                                     dates: dates, locale: strings.locale, accessibilityID: accessibilityID + "-start")
                LedgerCivilDateField(title: strings.catalog("catalog.inputEndDate"), date: endBinding,
                                     bounds: draft.start...(allowedDays?.upperBound ?? .distantFuture),
                                     dates: dates, locale: strings.locale, accessibilityID: accessibilityID + "-end")

                HStack(spacing: 6) {
                    shiftButton(forward: false)
                    shiftButton(forward: true)
                    Spacer()
                    Menu(strings.catalog("catalog.inputQuickRanges")) {
                        if let shortcuts {
                            ForEach(shortcuts) { shortcut in
                                Button(shortcut.title) {
                                    edit = shortcut.range
                                    editShortcut = shortcut.id
                                }
                            }
                        } else {
                            ForEach([7, 30], id: \.self) { count in
                                Button(strings.catalog("catalog.inputLastDays", strings.count(count))) {
                                    if let recent = dates.ending(on: referenceDay, days: count) {
                                        self.edit = dates.range(start: max(recent.start, allowedDays?.lowerBound ?? recent.start),
                                                                end: recent.end)
                                    }
                                }
                            }
                        }
                    }
                }
                if let rangeHint {
                    Text(rangeHint).font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                HStack {
                    Button(strings.catalog("catalog.inputClear")) {
                        selectedShortcut?.wrappedValue = nil
                        selection = nil
                        presented = false
                    }
                    Spacer()
                    Button(strings.catalog("catalog.inputApply")) {
                        selection = draft
                        selectedShortcut?.wrappedValue = editShortcut
                        presented = false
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
            .onExitCommand { presented = false }
        }
    }

    private var exceedsLimit: Bool {
        guard let maximumDays else { return false }
        let calendar = LedgerCalendar(timeZone: .gmt)
        guard let first = calendar.day(dates.label(draft.start)), let last = calendar.day(dates.label(draft.end)),
              let distance = calendar.calendar.dateComponents([.day], from: first, to: last).day else { return true }
        return distance >= maximumDays
    }

    private var startBinding: Binding<Date> {
        Binding {
            draft.start
        } set: { day in
            editShortcut = nil
            edit = dates.range(start: day, end: draft.end) ?? edit
        }
    }

    private var endBinding: Binding<Date> {
        Binding {
            draft.end
        } set: { day in
            editShortcut = nil
            edit = dates.range(start: draft.start, end: day) ?? edit
        }
    }

    private func label(_ range: LedgerDayRange) -> String {
        let start = dates.label(range.start)
        let end = dates.label(range.end)
        return start == end ? start : strings.text(.dateRange, start, end)
    }

    private func shiftButton(forward: Bool) -> some View {
        let title = strings.catalog(forward ? "catalog.inputNextPeriod" : "catalog.inputPreviousPeriod")
        return Button {
            edit = shiftedRange(forward: forward) ?? draft
        } label: {
            Label(title, systemImage: forward ? "chevron.right" : "chevron.left")
                .labelStyle(.iconOnly)
        }
        .help(title)
        .accessibilityLabel(title)
        .disabled(shiftedRange(forward: forward) == nil)
    }

    private func shiftedRange(forward: Bool) -> LedgerDayRange? {
        let width = shortcuts?.first(where: { $0.id == editShortcut })?.width
        guard let next = dates.adjacent(to: draft, forward: forward, width: width) else { return nil }
        guard let allowedDays else { return next }
        let start = max(next.start, allowedDays.lowerBound)
        let end = min(next.end, allowedDays.upperBound)
        return dates.range(start: start, end: end)
    }
}

/// Keeps a group of editing rows aligned to the same label column.
struct ResponsiveFormRows<Content: View>: View {
    var labelWidth: CGFloat = 132
    var minimumSideBySideWidth: CGFloat = 395
    @ViewBuilder var content: () -> Content
    @State private var stacked = false
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let threshold = minimumSideBySideWidth
        let stackedBinding = $stacked
        return content()
            .labeledContentStyle(FormRowStyle(labelWidth: labelWidth, stacked: stacked || textSize.isAccessibilitySize))
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: Bool.self) { $0.size.width < threshold } action: { stackedBinding.wrappedValue = $0 }
    }

    private struct FormRowStyle: LabeledContentStyle {
        let labelWidth: CGFloat
        let stacked: Bool

        func makeBody(configuration: Configuration) -> some View {
            let layout = stacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
            layout {
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: stacked ? nil : labelWidth, alignment: .leading)
                HStack(alignment: .firstTextBaseline, spacing: 6) { configuration.content }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct LanguageMenu: View {
    @Binding var language: AppLanguage
    let strings: AppLocalization
    var showsSelection = false
    let accessibilityID: String

    var body: some View {
        let title = strings.text(.language)
        Menu {
            Picker(title, selection: $language) {
                ForEach(AppLanguage.allCases, id: \.self) { option in
                    Text(strings.text(option.menuKey)).tag(option)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 7) {
                if let icon = NSImage(systemSymbolName: "character.bubble", accessibilityDescription: title) {
                    Image(nsImage: icon).frame(width: 18)
                }
                if showsSelection { Text(strings.text(language.menuKey)).lineLimit(1) }
            }
        }
        .menuIndicator(showsSelection ? .visible : .hidden)
        .menuStyle(.borderlessButton)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(strings.text(language.menuKey))
        .accessibilityIdentifier(accessibilityID)
    }
}
