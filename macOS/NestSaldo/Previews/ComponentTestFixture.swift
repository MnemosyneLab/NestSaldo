#if DEBUG
import SwiftUI

/// One isolated UI test scenario selected by the QA launcher.
enum ComponentTestFixture: String {
    case account, ledger, dateTime, trend, longChartTable, bars, donut, waterfall, calendar, sankey, maintenanceWork

    @MainActor
    @ViewBuilder
    func fixture(strings: AppLocalization) -> some View {
        switch self {
        case .account: ScrollView { SectionPanel { AccountCatalogDemo(strings: strings) }.padding(20) }
        case .ledger: LedgerCatalogDemo(strings: strings).padding(16)
        case .dateTime: DateTimePickerExamples(strings: strings)
        case .trend: TrendChartExample(strings: strings)
        case .longChartTable:
            ScrollView {
                FinancialChartDataTable(
                    rows: (1...60).map { index in
                        .init(id: String(index), label: "Observation \(index)",
                              amount: Money(amount: String(index), currency: "CNY"))
                    },
                    strings: strings
                )
                .padding(20)
            }
        case .bars: ScrollView { BarChartExample(strings: strings).padding(20) }
        case .donut: ScrollView { DonutChartExample(strings: strings).padding(20) }
        case .waterfall: ScrollView { WaterfallChartExample(strings: strings).padding(20) }
        case .calendar: ScrollView { ReturnCalendarExample(strings: strings).padding(20) }
        case .sankey: ScrollView { AssetSankeyExample(strings: strings).padding(20) }
        case .maintenanceWork: MaintenanceWorkExample(strings: strings)
        }
    }
}

struct ComponentFixtureHost: ViewModifier {
    let fixture: ComponentTestFixture?
    let strings: AppLocalization
    @State private var showing = false

    func body(content: Content) -> some View {
        if let fixture {
            VStack(spacing: 0) {
                if showing {
                    fixture.fixture(strings: strings)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    content
                }
                Button(showing ? "Close test fixture" : "Open test fixture") { showing.toggle() }
                    .accessibilityIdentifier("qa-toggle-fixture")
                    .padding(4)
            }
        } else {
            content
        }
    }
}

private struct MaintenanceWorkExample: View {
    let strings: AppLocalization
    @State private var showingDetails = false

    private let blockers: [MarketBlocker] = (1...3).map {
        MarketBlocker(targetKey: "issue-\($0)", code: "unavailable", reason: "snapshot_incomplete",
                      label: "Synthetic issue \($0)", startDate: "2026-03-09", endDate: "2026-03-09")
    }

    private let items: [MarketWork] = (1...24).map {
        MarketWork(targetKey: "quote-\($0)", kind: "history", status: "fetched", label: "Synthetic quote \($0)",
                   symbol: nil, startDate: "2026-03-08", endDate: "2026-03-09", detail: nil, provider: nil)
    }

    var body: some View {
        Button(strings.maintenance("workDetails")) { showingDetails = true }
            .accessibilityIdentifier("maintenance-work-details")
            .popover(isPresented: $showingDetails) {
                MarketWorkDetails(strings: strings, catalog: nil, items: items, blockers: blockers)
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
    private static let rangeFirstDay = dates.day("2018-01-01") ?? firstDay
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
                                          allowedDays: Self.rangeFirstDay...Self.lastDay)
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
#endif
