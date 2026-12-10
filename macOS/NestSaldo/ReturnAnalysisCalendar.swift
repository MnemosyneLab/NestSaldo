import SwiftUI

struct ReturnAnalysisCalendar: View {
    let paths: LedgerPaths
    let query: AssetChangesQuery
    let strings: AppLocalization
    let context: ReturnAnalysisContext
    let revision: Int
    let weekStart: String
    @Binding var month: String
    @Binding var yearView: Bool
    @Binding var selectedDay: String?
    let applyRange: (WealthHistoryRange) -> Void
    let displayRange: (WealthHistoryRange?) -> Void
    let openDay: (String, AssetChangesQuery) -> Void

    private struct Request: Equatable {
        let paths: LedgerPaths
        let query: AssetChangesQuery
        let cursor, weekStart: String
        let yearView: Bool

        var hasAppliedRange: Bool { !query.from.isEmpty && !query.to.isEmpty }
    }

    private struct Read: Equatable {
        let request: Request
        let revision, retry: Int
    }

    private struct CalendarPage {
        let request: Request
        let navigation: ReturnAnalysisCalendarBounds
        let gridQuery: AssetChangesQuery?
        let grid: ReturnAnalysisCalendarResult?
    }

    @State private var page: CalendarPage?
    @State private var failure: Request?
    @State private var retry = 0
    @State private var showsData = false

    private var request: Request {
        Request(paths: paths, query: query, cursor: month.isEmpty ? context.defaultMonth : month,
                weekStart: weekStart == "sunday" ? "sunday" : "monday", yearView: yearView)
    }

    var body: some View {
        let request = request
        let visible = page.flatMap { $0.request == request ? $0 : nil }
        SectionPanel {
            VStack(alignment: .leading, spacing: 13) {
                controls(request, navigation: visible?.navigation,
                         period: visible.flatMap { $0.request.yearView ? $0.navigation.year : $0.navigation.month },
                         hasAppliedRange: visible?.request.hasAppliedRange == true,
                         currentRange: visible?.request.query.range ?? request.query.range)
                if let visible {
                    calendar(visible)
                }
                if failure == request {
                    HStack {
                        Label(strings.performance("calendarLoadError"), systemImage: "exclamationmark.circle")
                        Spacer(minLength: 4)
                        Button(strings.text(.retry)) { retry += 1 }
                    }
                    .font(.callout)
                    .accessibilityIdentifier("return-calendar-error")
                } else if visible == nil {
                    ProgressView(strings.performance("loading"))
                        .frame(maxWidth: .infinity, minHeight: 140)
                        .accessibilityIdentifier("return-calendar-loading")
                }
            }
        }
        .task(id: Read(request: request, revision: revision, retry: retry)) { await load(request) }
        .accessibilityIdentifier("return-calendar")
    }

    private func controls(_ request: Request, navigation: ReturnAnalysisCalendarBounds?,
                          period: WealthHistoryRange?, hasAppliedRange: Bool, currentRange: WealthHistoryRange) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 10) {
                paging(request, navigation: navigation, period: period,
                       hasAppliedRange: hasAppliedRange, currentRange: currentRange)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                options.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 7) {
                paging(request, navigation: navigation, period: period,
                       hasAppliedRange: hasAppliedRange, currentRange: currentRange)
                options
            }
        }
    }

    private var options: some View {
        GlassSegmentedPicker(title: strings.performance("calendarPeriod"), selection: $yearView,
                             options: [false, true], accessibilityID: "return-calendar-period") {
            strings.catalog($0 ? "catalog.calendar.year" : "catalog.calendar.month")
        }
    }

    private func paging(_ request: Request, navigation: ReturnAnalysisCalendarBounds?,
                        period: WealthHistoryRange?, hasAppliedRange: Bool, currentRange: WealthHistoryRange) -> some View {
        let previous = navigation.flatMap { moveTarget(request, navigation: $0, forward: false) }
        let next = navigation.flatMap { moveTarget(request, navigation: $0, forward: true) }
        return HStack(spacing: 6) {
            pageButton(target: previous, forward: false)
            Text(periodTitle(request))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("return-calendar-title")
            pageButton(target: next, forward: true)
            Button(strings.performance("calendarToday")) { showMonth(context.defaultMonth) }
                .controlSize(.small)
                .disabled(request.cursor == context.defaultMonth)
                .accessibilityIdentifier("return-calendar-today")
            if let period, !hasAppliedRange || currentRange != period {
                Button(strings.performance("calendarUsePeriod")) { applyRange(period) }
                    .controlSize(.small)
                    .accessibilityIdentifier("return-calendar-use-period")
            }
        }
    }

    private func pageButton(target: String?, forward: Bool) -> some View {
        let title = strings.performance(forward ? "calendarNext" : "calendarPrevious")
        return Button {
            if let target { showMonth(target) }
        } label: {
            Image(systemName: forward ? "chevron.right" : "chevron.left")
        }
        .controlSize(.small)
        .disabled(target == nil)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(forward ? "return-calendar-next" : "return-calendar-previous")
    }

    private func calendar(_ page: CalendarPage) -> some View {
        let request = page.request
        let values = request.yearView
            ? observations(page.grid?.months ?? [])
            : observations(page.grid?.cells ?? [], estimatedRates: page.grid?.partialDailyRates ?? [:])
        let year = Int(request.cursor.prefix(4)) ?? 0
        let period: ReturnCalendarGrid.Period = request.yearView ? .year(year) : .month(request.cursor)
        let selectedRange = request.hasAppliedRange ? request.query.range : nil
        return VStack(alignment: .leading, spacing: 9) {
            ReturnCalendarGrid(period: period, values: values, strings: strings,
                               selected: request.yearView ? request.cursor : selectedDay,
                               weekStart: request.weekStart, ledgerToday: context.catalog.today,
                               openDayTitle: strings.performance("calendarOpenDay"), includesAdjacentDays: true,
                               range: request.yearView ? nil : selectedRange, amountStyle: .compact, canOpen: { id in
                if request.yearView {
                    return !page.navigation.firstMonth.isEmpty && id >= page.navigation.firstMonth && id <= page.navigation.lastMonth
                }
                guard let query = page.gridQuery else { return false }
                return values[id] != nil && id >= query.from && id <= query.to && id < context.catalog.today
            }, onSelect: { id in
                if request.yearView {
                    showMonth(id)
                    yearView = false
                } else if let query = page.gridQuery {
                    selectedDay = id
                    openDay(id, query)
                }
            })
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
                DisclosureGroup(strings.catalog("catalog.charts.data"), isExpanded: $showsData) {
                    dataTable(values, yearView: request.yearView)
                }
                .disclosureIdentifier("return-calendar-data-toggle")
            }
        }
    }

    private func dataTable(_ values: [String: ReturnCalendarValue], yearView: Bool) -> some View {
        let rows = values.sorted { $0.key < $1.key }.map { id, value in
            CalendarDataRow(id: id, date: yearView ? ReturnCalendarGrid.monthLabel(id, strings: strings) : strings.civilDate(id),
                            amount: value.row(id: id, metric: .amount), rate: value.row(id: id, metric: .rate),
                            exportedRate: ReturnCalendarValue.exportedRate(value.ratio))
        }
        let dateHeading = strings.text(.chartDate)
        let amountHeading = strings.catalog("catalog.calendar.amount")
        let rateHeading = strings.catalog("catalog.calendar.rate")
        let qualityHeading = strings.catalog("catalog.charts.quality")
        return LedgerDataTable(rows: rows, columns: [
            .init(dateHeading, text: { $0.date }),
            .init(amountHeading, numeric: true, financial: true, cell: { dataValue($0.amount) }),
            .init(rateHeading, numeric: true, cell: { dataValue($0.rate) }),
            .init(qualityHeading, text: { strings.text($0.amount.state.label) })
        ], accessibilityID: "chart-data-table", rowIdentifier: { "chart-row-" + $0.id })
        .chartDataCopy(strings) {
            [[dateHeading, amountHeading, rateHeading, qualityHeading]] + rows.map { row in
                var quality = strings.text(row.amount.state.label)
                if row.rate.state == .provisional {
                    quality += " · " + strings.catalog("catalog.calendar.estimatedRate")
                }
                return [row.date, row.amount.amount?.exactDescription ?? row.amount.hoverValue(strings),
                        row.exportedRate ?? strings.text(.notAvailableMark), quality]
            }
        }
    }

    private struct CalendarDataRow: Identifiable {
        let id, date: String
        let amount, rate: FinancialChartRow
        let exportedRate: String?
    }

    private func dataValue(_ row: FinancialChartRow) -> LedgerDataCell {
        let estimate = row.state == .provisional
        let help = row.amount?.exactDescription ?? (estimate ? strings.catalog("catalog.calendar.estimatedRate") :
            row.percentage ?? strings.text(row.state.label))
        return .init((estimate ? "≈ " : "") + row.hoverValue(strings, style: .compact), help: help,
                     tone: MoneyText.changeTone(for: row.percentage ?? row.amount?.amount))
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

    private func periodTitle(_ request: Request) -> String {
        guard request.yearView, let date = ChartCivilDay.date(request.cursor + "-01") else {
            return ReturnCalendarGrid.monthLabel(request.cursor, strings: strings)
        }
        return date.formatted(Date.FormatStyle(locale: strings.locale, calendar: ChartCivilDay.calendar,
                                               timeZone: ChartCivilDay.timeZone).year())
    }

    private func moveTarget(_ request: Request, navigation: ReturnAnalysisCalendarBounds, forward: Bool) -> String? {
        guard !navigation.firstMonth.isEmpty, !navigation.lastMonth.isEmpty else { return nil }
        let previous = request.yearView ? navigation.previousYear : navigation.previousMonth
        let next = request.yearView ? navigation.nextYear : navigation.nextMonth
        return forward ? next : previous
    }

    private func showMonth(_ cursor: String) {
        month = cursor
        selectedDay = nil
    }

    private func load(_ request: Request) async {
        failure = nil
        do {
            // Paging and explicitly applying the visible month/year use the whole closed ledger.
            // When a filter is active, Go separately intersects the dates of the actual cells.
            var wholeLedger = request.query
            wholeLedger.from = ""
            wholeLedger.to = ""
            let bounds = try await ReturnAnalysisClient.calendarBounds(request.paths, wholeLedger,
                                                                       cursor: request.cursor, weekStart: request.weekStart)
            let selected = if request.hasAppliedRange {
                try await ReturnAnalysisClient.calendarBounds(request.paths, request.query,
                                                               cursor: request.cursor, weekStart: request.weekStart)
            } else { bounds }
            let range = request.yearView ? selected.year : selected.grid
            let gridQuery = range.map { range in
                var value = request.query
                value.from = range.from
                value.to = range.to
                return value
            }
            let grid: ReturnAnalysisCalendarResult? = if let gridQuery {
                try await ReturnAnalysisClient.calendar(request.paths, gridQuery, cursor: "")
            } else { nil }
            try Task.checkCancellation()
            guard request == self.request else { return }
            page = CalendarPage(request: request, navigation: bounds, gridQuery: gridQuery, grid: grid)
            if !request.hasAppliedRange { displayRange(request.yearView ? bounds.year : bounds.month) }
        } catch {
            if !Task.isCancelled { failure = request }
        }
    }
}
