import SwiftUI

struct ReturnCalendarRequest: Equatable {
    let paths: LedgerPaths
    let query: AssetChangesQuery
    let cursor, weekStart: String
    let yearView: Bool
}

struct ReturnCalendarTask: Equatable {
    struct Version: Equatable {
        let revision, retry: Int
    }

    typealias Read<Value> = KeyedRead<ReturnCalendarRequest, Version, Value>

    let request: ReturnCalendarRequest
    let version: Version

    init(request: ReturnCalendarRequest, revision: Int, retry: Int) {
        self.request = request
        version = Version(revision: revision, retry: retry)
    }

    func value<Value>(in read: Read<Value>) -> Value? {
        read.value(for: request, revision: version)
    }

    func failed<Value>(in read: Read<Value>) -> Bool {
        read.failed(for: request, revision: version)
    }

    @MainActor
    func load<Value>(_ read: Binding<Read<Value>>,
                     current: () -> Self?, operation: () async throws -> Value) async {
        guard self == current(), !Task.isCancelled else { return }
        let ticket = read.wrappedValue.begin(request, revision: version, retainingValue: false)
        do {
            let value = try await operation()
            guard !Task.isCancelled, self == current() else { return }
            read.wrappedValue.finish(ticket, value: value)
        } catch {
            guard !Task.isCancelled, self == current() else { return }
            read.wrappedValue.fail(ticket, error: error)
        }
    }

    func moveTarget(in read: Read<ReturnAnalysisCalendarBounds>, forward: Bool) -> String? {
        guard let bounds = value(in: read), bounds.cursor == request.cursor,
              !bounds.firstMonth.isEmpty, !bounds.lastMonth.isEmpty else { return nil }
        if request.yearView { return forward ? bounds.nextYear : bounds.previousYear }
        return forward ? bounds.nextMonth : bounds.previousMonth
    }
}

struct ReturnCalendarPage {
    let request: ReturnCalendarRequest
    let navigation: ReturnAnalysisCalendarBounds
    let gridQuery: AssetChangesQuery?
    let grid: ReturnAnalysisCalendarResult?

    static func periodTitle(cursor: String, yearView: Bool, strings: AppLocalization) -> String {
        guard yearView, let date = ChartCivilDay.date(cursor + "-01") else {
            return ReturnCalendarGrid.monthLabel(cursor, strings: strings)
        }
        return date.formatted(Date.FormatStyle(locale: strings.locale, calendar: ChartCivilDay.calendar,
                                               timeZone: ChartCivilDay.timeZone).year())
    }
}

struct ReturnAnalysisCalendar: View {
    let page: ReturnCalendarPage?
    let failed: Bool
    let strings: AppLocalization
    let context: ReturnAnalysisContext
    @Binding var selectedDay: String?
    let showMonth: (String) -> Void
    let exitYearView: () -> Void
    let retry: () -> Void
    let openDay: (String, AssetChangesQuery) -> Void

    @State private var showsData = false
    @State private var selectedMonth: String?

    var body: some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 12) {
                if let page {
                    calendar(page)
                }
                if failed {
                    InlineErrorBanner(message: strings.performance("calendarLoadError"),
                                      retryTitle: strings.text(.retry), retry: retry)
                        .accessibilityIdentifier("return-calendar-error")
                } else if page == nil {
                    ProgressView(strings.performance("loading"))
                        .frame(maxWidth: .infinity, minHeight: 160)
                        .accessibilityIdentifier("return-calendar-loading")
                }
            }
        }
        .accessibilityIdentifier("return-calendar")
    }

    private func calendar(_ page: ReturnCalendarPage) -> some View {
        let request = page.request
        let values = request.yearView
            ? observations(page.grid?.months ?? [])
            : observations(page.grid?.cells ?? [], estimatedRates: page.grid?.partialDailyRates ?? [:])
        let year = Int(request.cursor.prefix(4)) ?? 0
        let period: ReturnCalendarGrid.Period = request.yearView ? .year(year) : .month(request.cursor)
        let selection = request.yearView ? Binding<String?>(
            get: { selectedMonth ?? request.cursor }, set: { selectedMonth = $0 }
        ) : $selectedDay
        let canOpen: (String) -> Bool = { id in
            if request.yearView {
                return !page.navigation.firstMonth.isEmpty && id >= page.navigation.firstMonth && id <= page.navigation.lastMonth
            }
            guard let query = page.gridQuery else { return false }
            return values[id] != nil && id >= query.from && id <= query.to && id < context.catalog.today
        }
        let activate: (String) -> Void = { id in
            guard canOpen(id) else { return }
            if request.yearView {
                showMonth(id)
                exitYearView()
            } else if let query = page.gridQuery {
                selectedDay = id
                openDay(id, query)
            }
        }
        return VStack(alignment: .leading, spacing: 9) {
            ReturnCalendarGrid(period: period, values: values, strings: strings,
                               selected: selection.wrappedValue,
                               weekStart: request.weekStart, ledgerToday: context.catalog.today,
                               openDayTitle: strings.performance("calendarOpenDay"), includesAdjacentDays: true,
                               range: nil, amountStyle: .compact, canOpen: canOpen, onSelect: activate)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("return-calendar-grid")

            if page.gridQuery == nil {
                Text(strings.performance("calendarNoClosed"))
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("return-calendar-no-closed")
            } else if values.isEmpty {
                Text(strings.performance("calendarNoValues"))
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("return-calendar-no-values")
            }

            if !values.isEmpty {
                Divider().opacity(0.6)
                let tableRows = calendarDataRows(values, yearView: request.yearView)
                ChartDataDisclosure(isExpanded: $showsData, accessibilityID: "return-calendar-data-toggle") {
                    Text(strings.catalog("catalog.charts.data"))
                } accessory: {
                    ChartCopyButton(strings: strings) {
                        let dateHeading = strings.text(.chartDate)
                        let amountHeading = strings.catalog("catalog.calendar.amount")
                        let rateHeading = strings.catalog("catalog.calendar.rate")
                        let qualityHeading = strings.catalog("catalog.charts.quality")
                        return [[dateHeading, amountHeading, rateHeading, qualityHeading]] + tableRows.map { row in
                            var quality = strings.text(row.amount.state.label)
                            if row.rate.state == .provisional {
                                quality += " · " + strings.catalog("catalog.calendar.estimatedRate")
                            }
                            return [row.date, row.amount.amount?.exactDescription ?? row.amount.hoverValue(strings),
                                    row.exportedRate ?? strings.text(.notAvailableMark), quality]
                        }
                    }
                } content: {
                    dataTable(tableRows, selection: selection, activate: activate)
                }
            }
        }
        .onChange(of: request) { selectedMonth = nil }
    }

    private func calendarDataRows(_ values: [String: ReturnCalendarValue], yearView: Bool) -> [CalendarDataRow] {
        values.sorted { $0.key < $1.key }.map { id, value in
            CalendarDataRow(id: id, date: yearView ? ReturnCalendarGrid.monthLabel(id, strings: strings) : strings.civilDate(id),
                            amount: value.row(id: id, metric: .amount), rate: value.row(id: id, metric: .rate),
                            rawRatio: value.ratio,
                            exportedRate: ReturnCalendarValue.exportedRate(value.ratio))
        }
    }

    private func dataTable(_ rows: [CalendarDataRow], selection: Binding<String?>,
                           activate: @escaping (String) -> Void) -> some View {
        let dateHeading = strings.text(.chartDate)
        let amountHeading = strings.catalog("catalog.calendar.amount")
        let rateHeading = strings.catalog("catalog.calendar.rate")
        let qualityHeading = strings.catalog("catalog.charts.quality")
        return LedgerDataTable(rows: rows, columns: [
            .init(dateHeading, text: { $0.date }, sortValue: { .key($0.id) }),
            .init(amountHeading, numeric: true, financial: true, cell: {
                dataValue($0.amount, rawSortValue: .decimal($0.amount.amount?.amount))
            }),
            .init(rateHeading, numeric: true, cell: {
                dataValue($0.rate, rawSortValue: .decimal($0.rawRatio))
            }),
            .init(qualityHeading, text: { strings.text($0.amount.state.label) })
        ], selection: selection, accessibilityID: "chart-data-table",
           rowIdentifier: { "chart-row-" + $0.id }, openRow: { activate($0.id) })
    }

    private struct CalendarDataRow: Identifiable {
        let id, date: String
        let amount, rate: FinancialChartRow
        let rawRatio: String?
        let exportedRate: String?
    }

    private func dataValue(_ row: FinancialChartRow, rawSortValue: LedgerDataSortValue?) -> LedgerDataCell {
        let estimate = row.state == .provisional
        let help = row.amount?.exactDescription ?? (estimate ? strings.catalog("catalog.calendar.estimatedRate") :
            row.percentage ?? strings.text(row.state.label))
        return .init((estimate ? "≈ " : "") + row.hoverValue(strings, style: .compact), help: help,
                     tone: MoneyText.changeTone(for: row.percentage ?? row.amount?.amount),
                     rawSortValue: rawSortValue)
    }

    private func observations<T: ReturnAnalysisObservation & Identifiable>(_ items: [T],
        estimatedRates: [String: String] = [:]) -> [String: ReturnCalendarValue] where T.ID == String {
        Dictionary(items.map { item in
            let amountStatus: ReturnCalendarValue.AmountStatus = switch item.amountStatus {
            case "complete": .complete
            case "partial": .partial
            default: .unavailable
            }
            let estimate = item.returnRate == nil ? estimatedRates[item.id] : nil
            let value = ReturnCalendarValue(amount: item.returnAmount, amountStatus: amountStatus,
                                            ratio: item.returnRate ?? estimate, ratedDays: item.ratedDays,
                                            totalDays: item.totalDays, isEstimatedRate: estimate != nil)
            return (item.id, value)
        }, uniquingKeysWith: { first, _ in first })
    }
}
