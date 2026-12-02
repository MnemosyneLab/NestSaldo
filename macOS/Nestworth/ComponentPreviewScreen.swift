import SwiftUI

enum CatalogGroup: String, CaseIterable {
    case foundation, forms, tables, flows, finance, charts

    var key: String { "catalog.group." + rawValue }
}

enum CatalogExample: String, CaseIterable, Identifiable {
    case systemControls, productStates, valuation, account, dateTime, ledger, trend, bars, donut, waterfall, calendar, sankey

    var id: Self { self }
    var key: String { "catalog.example." + rawValue }

    var group: CatalogGroup {
        switch self {
        case .systemControls: .foundation
        case .productStates: .flows
        case .valuation: .finance
        case .account, .dateTime: .forms
        case .ledger: .tables
        case .trend, .bars, .donut, .waterfall, .calendar, .sankey: .charts
        }
    }

    var systemControl: Bool { self == .systemControls }
}

@MainActor
final class ComponentPreviewNavigation: ObservableObject {
    @Published var selected: CatalogExample? = .systemControls
    @Published var query = ""
}

struct ComponentPreviewScreen: View {
    let strings: AppLocalization
    @ObservedObject var navigation: ComponentPreviewNavigation
    @State private var revision = 0

    private var matches: [CatalogExample] {
        let search = navigation.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return CatalogExample.allCases.filter {
            search.isEmpty || [strings.catalog($0.key), strings.catalog($0.key + ".detail"),
                               strings.catalog($0.group.key)].contains {
                $0.range(of: search, options: [.caseInsensitive, .diacriticInsensitive], locale: strings.locale) != nil
            }
        }
    }

    private var active: CatalogExample? {
        navigation.selected.flatMap { matches.contains($0) ? $0 : nil } ?? matches.first
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                Text(strings.catalog("catalog.subtitle"))
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, MainPageLayout.inset)
                .padding(.top, MainPageLayout.inset)
                .padding(.bottom, 12)
                TextField(strings.catalog("catalog.search"), text: $navigation.query)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("catalog-search")
                    .padding(.horizontal, MainPageLayout.inset)
                    .padding(.bottom, 10)
                Divider()
                if matches.isEmpty {
                    ProductStateView(title: strings.catalog("catalog.noMatches"), symbol: "magnifyingglass",
                                     detail: strings.catalog("catalog.searchAgain")) {
                        Button(strings.catalog("catalog.clear")) { navigation.query = "" }
                    }
                } else if geometry.size.width >= 740 {
                    HStack(spacing: 0) {
                        List(selection: $navigation.selected) {
                            ForEach(CatalogGroup.allCases, id: \.self) { group in
                                let items = matches.filter { $0.group == group }
                                if !items.isEmpty {
                                    Section(strings.catalog(group.key)) {
                                        ForEach(items) { item in
                                            Text(strings.catalog(item.key)).tag(item)
                                                .accessibilityIdentifier("catalog-" + item.rawValue)
                                        }
                                    }
                                }
                            }
                        }
                        .frame(width: 188)
                        Divider()
                        detail
                    }
                } else {
                    VStack(spacing: 0) {
                        Picker(strings.catalog("catalog.title"), selection: Binding(
                            get: { active }, set: { navigation.selected = $0 }
                        )) {
                            ForEach(CatalogGroup.allCases, id: \.self) { group in
                                let items = matches.filter { $0.group == group }
                                if !items.isEmpty {
                                    Section(strings.catalog(group.key)) {
                                        ForEach(items) { item in
                                            Text(strings.catalog(item.key)).tag(item)
                                        }
                                    }
                                }
                            }
                        }
                        .labelsHidden()
                        .accessibilityLabel(strings.catalog("catalog.title"))
                        .accessibilityIdentifier("catalog-picker")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)
                        Divider()
                        detail
                    }
                }
            }
        }
        .mainPage(strings: strings) {
            Button { revision += 1 } label: {
                PageActionLabel(title: strings.catalog("catalog.reset"), symbol: "arrow.counterclockwise", iconOnly: true)
            }
            .help(strings.catalog("catalog.reset"))
            .disabled(active == nil)
            .accessibilityIdentifier("catalog-reset")
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let item = active {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.catalog(item.key)).font(.headline).accessibilityAddTraits(.isHeader)
                    Text(strings.catalog(item.systemControl ? "catalog.kind.native" : "catalog.kind.shared"))
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Text(strings.catalog(item.key + ".detail")).font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 11)
                Divider()
                example(item).id(revision).id(item)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func example(_ item: CatalogExample) -> some View {
        switch item {
        case .systemControls: SystemControlExamples(strings: strings)
        case .productStates: ProductStateExamples(strings: strings)
        case .valuation: ValuationExamples(strings: strings)
        case .account:
            ScrollView {
                SectionPanel { AccountCatalogDemo(strings: strings) }
                    .frame(maxWidth: 680)
                    .padding(20)
                    .frame(maxWidth: .infinity)
            }
        case .dateTime: DateTimePickerExamples(strings: strings)
        case .ledger:
            LedgerCatalogDemo(strings: strings).padding(16)
        case .trend:
            TrendChartExample(strings: strings)
        case .bars:
            ScrollView { BarChartExample(strings: strings).padding(20) }
        case .donut:
            ScrollView { DonutChartExample(strings: strings).padding(20) }
        case .sankey:
            ScrollView { AssetSankeyExample(strings: strings).padding(20) }
        case .calendar:
            ScrollView { ReturnCalendarExample(strings: strings).padding(20) }
        case .waterfall:
            ScrollView { WaterfallChartExample(strings: strings).padding(20) }
        }

    }
}

private struct DateTimePickerExamples: View {
    let strings: AppLocalization

    private static let dates = LedgerCalendar(timeZone: TimeZone(identifier: "America/Los_Angeles") ?? .gmt)
    // 2026-03-10 06:30 UTC is still March 9 in this ledger.
    private static let referenceDay = Date(timeIntervalSince1970: 1_773_124_200)
    private static let initialDay = dates.singleDay(referenceDay).start
    private static let firstDay = dates.day("2026-02-15") ?? referenceDay
    private static let lastDay = dates.day("2026-11-15") ?? referenceDay
    private static let lastInstant = dates.calendar.date(bySettingHour: 23, minute: 59, second: 59, of: lastDay) ?? lastDay
    private static let initialRange = dates.day("2026-02-27").flatMap { start in
        dates.day("2026-03-01").flatMap { dates.range(start: start, end: $0) }
    }

    @State private var day: Date? = DateTimePickerExamples.initialDay
    @State private var range = DateTimePickerExamples.initialRange
    @State private var time = LedgerLocalTime(hour: 23, minute: 59, second: 58)!
    // 2026-03-07 02:30:45 in the ledger, one day before the spring DST gap.
    @State private var instant = Date(timeIntervalSince1970: 1_772_879_445)
    @State private var disabled = false

    var body: some View {
        Form {
            Section {
                LabeledContent(strings.catalog("catalog.preferences.timezone"), value: Self.dates.calendar.timeZone.identifier)
                Toggle(strings.catalog("catalog.state.disabled"), isOn: $disabled)
                    .accessibilityIdentifier("preview-date-time-disabled")
            }
            Section {
                LedgerDateField(title: strings.text(.previewDate), selection: $day,
                                dates: Self.dates, strings: strings, clock: { Self.referenceDay },
                                accessibilityID: "preview-date", lowerBound: Self.firstDay, upperBound: Self.lastDay,
                                allowsClear: true)
                LabeledContent(strings.catalog("catalog.inputDateRange")) {
                    LedgerDateRangePicker(title: strings.catalog("catalog.inputDateRange"), selection: $range,
                                          dates: Self.dates, referenceDay: Self.referenceDay, strings: strings,
                                          accessibilityID: "preview-date-range",
                                          allowedDays: Self.firstDay...Self.lastDay)
                }
                LedgerLocalTimeField(title: strings.catalog("catalog.inputTime"), time: $time, precision: .second,
                                     strings: strings, accessibilityID: "preview-time")
                LedgerDateTimeField(title: strings.catalog("catalog.inputDateTime"), selection: $instant,
                                    dates: Self.dates, strings: strings, clock: { Self.referenceDay },
                                    precision: .second, accessibilityID: "preview-date-time",
                                    lowerBound: Self.firstDay, upperBound: Self.lastInstant)
            }
            .disabled(disabled)
        }
        .formStyle(.grouped)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ProductStateExamples: View {
    private enum Example: String, CaseIterable {
        case ready, disabled, loading, refreshing, unconfigured, empty, noMatches, partial, failure, refreshed

        var key: String { "catalog.state." + rawValue }
    }

    let strings: AppLocalization
    @State private var state = Example.ready

    var body: some View {
        VStack(spacing: 12) {
            Picker(strings.catalog("catalog.state.label"), selection: $state) {
                ForEach(Example.allCases, id: \.self) { state in
                    Text(strings.catalog(state.key)).tag(state)
                }
            }
            .padding([.horizontal, .top], 20)

            switch state {
            case .ready, .disabled:
                Button(strings.text(.previewShowAlert)) { state = .refreshed }
                    .buttonStyle(.borderedProminent)
                    .disabled(state == .disabled)
            case .loading:
                ProgressView(strings.catalog(state.key)).controlSize(.large)
                Button(strings.catalog("catalog.cancel")) { state = .ready }
            case .refreshing:
                VStack(spacing: 9) {
                    ProgressView(strings.catalog(state.key))
                    priorValue
                    HStack {
                        Button(strings.catalog("catalog.cancel")) { state = .ready }
                        Button(strings.catalog("catalog.state.finishRefresh")) { state = .refreshed }
                    }
                }
                .padding(.horizontal, 20)
            case .unconfigured, .empty, .noMatches, .failure:
                ProductStateView(title: strings.catalog(state.key),
                                 symbol: state == .failure ? "exclamationmark.triangle" : "tray",
                                 detail: strings.catalog(state.key + ".detail")) {
                    if state == .failure {
                        Button(strings.text(.retry)) { state = .refreshed }
                    } else if state == .noMatches {
                        Button(strings.catalog("catalog.clear")) { state = .ready }
                    }
                }
            case .partial:
                StatusBadge(label: strings.text(.partial), symbol: "exclamationmark.circle", tone: .warning)
                priorValue.padding(.horizontal, 20)
                Text(strings.catalog("catalog.state.partial.detail")).foregroundStyle(.secondary)
            case .refreshed:
                StatusBadge(label: strings.catalog(state.key), symbol: "checkmark.circle.fill", tone: .success)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var priorValue: some View {
        LabeledContent(strings.text(.netWorth)) {
            Text(Money(amount: "115", currency: "CNY").display(strings)).monospacedDigit()
        }
        .frame(maxWidth: 280)
    }
}

private struct ValuationExamples: View {
    let strings: AppLocalization

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                SectionPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        MetricCard(title: strings.text(.netWorth),
                                   value: valuation(total: "1234.255", coverage: "verified"),
                                   id: "catalog-value-complete", strings: strings)
                        ValuationQualityView(quality: valuation(total: "1234.255", coverage: "verified").quality,
                                             complete: true, strings: strings)
                        ReferenceDateLabel(label: strings.text(.priceDate),
                                           value: ReferenceDates(oldest: "2026-11-29", newest: "2026-12-01").label(strings),
                                           id: "catalog-value-date", strings: strings)
                    }
                }
                SectionPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        MetricCard(title: strings.text(.assets), value: valuation(known: "120", coverage: "partial", missing: 2),
                                   id: "catalog-value-known", strings: strings)
                        MetricCard(title: strings.text(.liabilities), value: valuation(total: "-5", coverage: "provisional"),
                                   id: "catalog-value-provisional", strings: strings)
                        MetricCard(title: strings.text(.assetStock), value: valuation(coverage: "partial", missing: 1),
                                   id: "catalog-value-unavailable", strings: strings)
                    }
                }
                SectionPanel {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(strings.catalog("catalog.finance.change")).font(.headline)
                        ChangeText(value: Money(amount: "123.4560", currency: "CNY"), strings: strings)
                        ChangeText(value: Money(amount: "-0.001", currency: "USD"), strings: strings)
                        ChangeText(value: Money(amount: "0", currency: "JPY"), strings: strings)
                        LabeledContent(strings.catalog("catalog.finance.return")) {
                            Text(MoneyText.percentage("-0.125", strings: strings)).monospacedDigit()
                        }
                    }
                }
                SectionPanel {
                    HStack(spacing: 12) {
                        EntityIcon(artwork: .brand(Image(.brandMark)))
                        EntityIcon(artwork: .symbol("building.columns"))
                        EntityIcon(artwork: .emoji("🌏"))
                        EntityIcon(artwork: .initials("SA"))
                        Text(strings.catalog("catalog.finance.entities")).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(20)
        }
    }

    private func valuation(total: String? = nil, known: String? = nil, coverage: String, missing: Int = 0) -> Valuation {
        Valuation(total: total.map { Money(amount: $0, currency: "CNY") },
                  knownSubtotal: known.map { Money(amount: $0, currency: "CNY") },
                  quality: Valuation.Quality(availability: total == nil ? "partial" : "full",
                                             coverage: coverage, unpricedCount: missing, provisionalCount: 0, carriedCount: nil))
    }
}

private struct SystemControlExamples: View {
    let strings: AppLocalization

    private enum Period { case monthly, yearly }

    @State private var showingAlert = false
    @State private var name = ""
    @State private var samplePassword = ""
    @State private var quantity = 1
    @State private var notes = ""
    @State private var currency = "CNY"
    @State private var period = Period.monthly
    @State private var includeClosed = false

    var body: some View {
        Form {
            Section(strings.text(.previewButtons)) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { buttons }
                    VStack(alignment: .leading, spacing: 8) { buttons }
                }
            }
            Section(strings.text(.previewTextInput)) {
                TextField(strings.text(.previewAccountName), text: $name,
                          prompt: Text(strings.text(.previewAccountPrompt)))
                    .accessibilityIdentifier("preview-name")

                SecureField(strings.catalog("catalog.native.password"), text: $samplePassword)
                TextField(strings.text(.previewNotes), text: $notes,
                          prompt: Text(strings.text(.previewNotesPrompt)), axis: .vertical)
                    .lineLimit(2...4)
                    .accessibilityIdentifier("preview-notes")
            }
            Section(strings.text(.previewChoices)) {
                ResponsiveFormRows {
                    VStack(alignment: .leading, spacing: 9) {
                        LabeledContent(strings.text(.previewCurrency)) {
                            Picker(strings.text(.previewCurrency), selection: $currency) {
                                ForEach(["CNY", "USD", "HKD"], id: \.self) { code in
                                    Text(code).tag(code)
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .accessibilityIdentifier("preview-currency")
                        }

                        LabeledContent(strings.text(.previewPeriod)) {
                            Picker(strings.text(.previewPeriod), selection: $period) {
                                Text(strings.text(.previewMonthly)).tag(Period.monthly)
                                Text(strings.text(.previewYearly)).tag(Period.yearly)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .accessibilityIdentifier("preview-period")
                        }
                    }
                }

                Toggle(strings.text(.previewIncludeClosed), isOn: $includeClosed)
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("preview-include-closed")
                Stepper(strings.catalog("catalog.native.quantity", strings.count(quantity)), value: $quantity, in: 1...10)
                DisclosureGroup(strings.catalog("catalog.native.more")) {
                    LabeledContent(strings.text(.previewCurrency), value: currency)
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert(strings.text(.previewAlertTitle), isPresented: $showingAlert) {
            Button(strings.text(.previewDismiss), role: .cancel) {}
                .accessibilityIdentifier("preview-dismiss-alert")
        }
    }

    @ViewBuilder
    private var buttons: some View {
        Button(strings.text(.previewShowAlert)) { showingAlert = true }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("preview-show-alert")

        Button(strings.text(.previewReset), action: reset)
            .buttonStyle(.bordered)
            .accessibilityIdentifier("preview-reset")

        Button(strings.text(.previewGlassButton)) { showingAlert = true }
            .buttonStyle(.glass)
            .accessibilityIdentifier("preview-glass")

        Button(strings.text(.previewDisabled)) {}
            .buttonStyle(.bordered)
            .disabled(true)
            .accessibilityIdentifier("preview-disabled")
    }

    private func reset() {
        name = ""
        samplePassword = ""
        quantity = 1
        notes = ""
        currency = "CNY"
        period = .monthly
        includeClosed = false
    }
}
