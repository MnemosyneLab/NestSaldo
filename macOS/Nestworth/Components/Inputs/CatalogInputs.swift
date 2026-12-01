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
                TextField(strings.catalog("catalog.inputAmountPlaceholder"), text: $draft)
                    .labelsHidden()
                    .accessibilityLabel(title)
                    .accessibilityIdentifier(accessibilityID)
                    .font(.body.monospacedDigit())
                    .focused(focus)
                Text(currency)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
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
                Text(strings.catalog("catalog.inputDecimalHelp", strings.locale.decimalSeparator ?? "."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct EntitySearchPicker: View {
    let title: String
    let options: [EntitySearchOption]
    @Binding var selection: String?
    let strings: AppLocalization
    let accessibilityID: String

    @State private var presented = false
    @State private var query = ""
    @State private var highlightedID: String?
    @FocusState private var searchFocused: Bool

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
                    Text(selected?.title ?? strings.catalog("catalog.inputChooseEntity"))
                    if let selected {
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
        .accessibilityValue(selected.map { "\($0.title), \($0.detail)" } ?? strings.catalog("catalog.inputNone"))
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                TextField(strings.catalog("catalog.inputSearchEntity"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($searchFocused)
                    .accessibilityIdentifier(accessibilityID + "-search")
                if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(results, selection: $highlightedID) { option in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.title)
                            Text(option.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let reason = option.disabledReason {
                                Text(reason).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .tag(option.id)
                        .disabled(option.disabledReason != nil)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier(accessibilityID + "-row-" + option.id)
                    }
                    .listStyle(.bordered(alternatesRowBackgrounds: true))
                    .onKeyPress(.return) {
                        chooseHighlighted() ? .handled : .ignored
                    }
                    .accessibilityIdentifier(accessibilityID + "-list")
                }
                HStack {
                    Button(strings.catalog("catalog.inputClear")) {
                        selection = nil
                        presented = false
                    }
                    .disabled(selection == nil)
                    .accessibilityIdentifier(accessibilityID + "-clear")
                    Spacer()
                    Button(strings.catalog("catalog.inputChoose")) { _ = chooseHighlighted() }
                        .buttonStyle(.borderedProminent)
                        .disabled(highlighted == nil)
                        .accessibilityIdentifier(accessibilityID + "-choose")
                }
            }
            .padding(12)
            .frame(width: 300, height: 318)
            .onAppear { searchFocused = true }
            .onChange(of: query) { _, _ in
                if !results.contains(where: { $0.id == highlightedID }) { highlightedID = nil }
            }
            .onExitCommand { presented = false }
        }
    }

    private func chooseHighlighted() -> Bool {
        guard let highlighted else { return false }
        selection = highlighted.id
        presented = false
        return true
    }
}

struct LedgerDateRangePicker: View {
    let title: String
    @Binding var selection: LedgerDayRange?
    let dates: LedgerCalendar
    let referenceDay: Date
    let strings: AppLocalization
    let accessibilityID: String

    @State private var edit: LedgerDayRange?
    @State private var presented = false

    var body: some View {
        Button {
            edit = selection ?? dates.range(start: referenceDay, end: referenceDay)
            presented = true
        } label: {
            Label(selection.map(label) ?? strings.catalog("catalog.inputChooseDates"), systemImage: "calendar")
        }
        .accessibilityIdentifier(accessibilityID)
        .accessibilityLabel(title)
        .accessibilityValue(selection.map(label) ?? strings.catalog("catalog.inputNone"))
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            if let edit {
                VStack(alignment: .leading, spacing: 12) {
                    DatePicker(strings.catalog("catalog.inputStartDate"), selection: startBinding, in: ...edit.end, displayedComponents: .date)
                        .accessibilityIdentifier(accessibilityID + "-start")
                    DatePicker(strings.catalog("catalog.inputEndDate"), selection: endBinding, in: edit.start..., displayedComponents: .date)
                        .accessibilityIdentifier(accessibilityID + "-end")

                    HStack(spacing: 6) {
                        shiftButton(forward: false)
                        shiftButton(forward: true)
                        Spacer()
                        Menu(strings.catalog("catalog.inputQuickRanges")) {
                            ForEach([7, 30], id: \.self) { count in
                                Button(strings.catalog("catalog.inputLastDays", strings.count(count))) {
                                    self.edit = dates.ending(on: referenceDay, days: count)
                                }
                            }
                        }
                    }
                    Divider()
                    HStack {
                        Button(strings.catalog("catalog.inputClear")) {
                            selection = nil
                            presented = false
                        }
                        Spacer()
                        Button(strings.catalog("catalog.inputApply")) {
                            selection = self.edit
                            presented = false
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier(accessibilityID + "-apply")
                    }
                }
                .padding(12)
                .frame(width: 300)
                .environment(\.calendar, dates.calendar)
                .environment(\.timeZone, dates.calendar.timeZone)
                .onExitCommand { presented = false }
            }
        }
    }

    private var startBinding: Binding<Date> {
        Binding {
            edit?.start ?? referenceDay
        } set: { day in
            edit = dates.range(start: day, end: edit?.end ?? referenceDay) ?? edit
        }
    }

    private var endBinding: Binding<Date> {
        Binding {
            edit?.end ?? referenceDay
        } set: { day in
            edit = dates.range(start: edit?.start ?? referenceDay, end: day) ?? edit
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
            if let edit { self.edit = dates.adjacent(to: edit, forward: forward) }
        } label: {
            Label(title, systemImage: forward ? "chevron.right" : "chevron.left")
                .labelStyle(.iconOnly)
        }
        .help(title)
        .accessibilityLabel(title)
    }
}
