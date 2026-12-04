import SwiftUI

struct ReturnCalendarChart: View {
    let data: ReturnCalendarYear
    let strings: AppLocalization
    @State private var chosenMonth: String?
    @State private var yearView = false
    @State private var metric = ReturnCalendarValue.Metric.amount

    private var month: ReturnCalendarYear.Month? {
        data.months.first { $0.id == chosenMonth } ?? data.months.last
    }

    private var observations: [(id: String, value: ReturnCalendarValue)] {
        if yearView { return data.months.map { ($0.id, $0.summary) } }
        guard let month else { return [] }
        return month.dayIDs().compactMap { day in month.days[day].map { (day, $0) } }
    }

    private var metricLabel: String {
        strings.catalog(metric == .amount ? "catalog.calendar.amount" : "catalog.calendar.rate")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { scopePicker.fixedSize(); metricPicker.fixedSize() }
                VStack(alignment: .leading, spacing: 6) { scopePicker; metricPicker }
            }
            if !yearView, let month {
                Picker(strings.catalog("catalog.calendar.month"), selection: Binding(
                    get: { month.id }, set: { chosenMonth = $0 }
                )) {
                    ForEach(data.months) { month in Text(monthLabel(month.id)).tag(month.id) }
                }
                .fixedSize()
                .accessibilityIdentifier("calendar-month-picker")
            }

            let entries = observations
            ChartPanel(title: yearView ? String(data.year) : month.map { monthLabel($0.id) } ?? strings.catalog("catalog.calendar.month"),
                       subtitle: metricLabel,
                       rows: entries.map { $0.value.row(id: $0.id, metric: metric) }, strings: strings) { _ in
                VStack(alignment: .leading, spacing: 12) {
                    if let summary = yearView ? data.summary : month?.summary {
                        details(summary)
                        Divider()
                    }
                    if yearView {
                        let months = Dictionary(uniqueKeysWithValues: data.months.map { ($0.id, $0.summary) })
                        ReturnCalendarGrid(period: .year(data.year), values: months, metric: metric, strings: strings,
                                           selected: nil, canOpen: { months[$0] != nil },
                                           onSelect: { chosenMonth = $0; yearView = false })
                    } else if let month {
                        ReturnCalendarGrid(period: .month(month.id), values: month.days, metric: metric, strings: strings,
                                           selected: nil, canOpen: { _ in false }, onSelect: { _ in })
                    }
                }
            }
        }
    }

    private var scopePicker: some View {
        GlassSegmentedPicker(title: strings.text(.previewPeriod), selection: $yearView,
                             options: [false, true], accessibilityID: "calendar-period") {
            strings.catalog($0 ? "catalog.calendar.year" : "catalog.calendar.month")
        }
    }

    private var metricPicker: some View {
        Picker(strings.catalog("catalog.charts.unit"), selection: $metric) {
            Text(strings.catalog("catalog.calendar.amount")).tag(ReturnCalendarValue.Metric.amount)
            Text(strings.catalog("catalog.calendar.rate")).tag(ReturnCalendarValue.Metric.rate)
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("calendar-metric")
    }

    private func monthLabel(_ id: String, includeYear: Bool = true) -> String {
        ReturnCalendarGrid.monthLabel(id, strings: strings, includeYear: includeYear)
    }

    private func exact(_ value: ReturnCalendarValue, _ metric: ReturnCalendarValue.Metric) -> String {
        let row = value.row(id: "", metric: metric)
        if let percent = row.percentage { return MoneyText.percentage(percent, strings: strings) }
        if let money = row.amount { return money.display(strings) }
        return strings.text(.unavailable)
    }

    private func coverage(_ value: ReturnCalendarValue) -> String {
        strings.catalog("catalog.calendar.coverage", strings.count(value.ratedDays), strings.count(value.totalDays))
    }

    private func details(_ value: ReturnCalendarValue) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) { amountDetail(value).fixedSize(); rateDetail(value).fixedSize() }
            VStack(alignment: .leading, spacing: 8) { amountDetail(value); rateDetail(value) }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func amountDetail(_ value: ReturnCalendarValue) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(strings.catalog("catalog.calendar.amount")).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: exact(value, .amount)).font(.headline).monospacedDigit()
            Text(strings.text(value.row(id: "", metric: .amount).state.label)).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func rateDetail(_ value: ReturnCalendarValue) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(strings.catalog("catalog.calendar.rate")).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: exact(value, .rate)).font(.headline).monospacedDigit()
            Text(coverage(value)).font(.caption).foregroundStyle(.secondary)
        }
    }

}

struct ReturnCalendarGrid: View {
    enum Period: Equatable {
        case month(String)
        case year(Int)
    }

    let period: Period
    let values: [String: ReturnCalendarValue]
    let metric: ReturnCalendarValue.Metric
    let strings: AppLocalization
    let selected: String?
    var weekStart: String? = nil
    var ledgerToday: String? = nil
    var openDayTitle: String? = nil
    var includesAdjacentDays = false
    var range: WealthHistoryRange? = nil
    let canOpen: (String) -> Bool
    let onSelect: (String) -> Void

    @Environment(\.themePalette) private var palette
    @Namespace private var hoverSpace
    @State private var hover: ChartHover?

    var body: some View {
        Group {
            switch period {
            case .month(let month): monthGrid(month)
            case .year(let year): yearGrid(year)
            }
        }
        .coordinateSpace(name: hoverSpace)
        .chartHoverCard(hover)
        .onChange(of: period) { hover = nil }
        .onChange(of: metric) { hover = nil }
    }

    static func monthLabel(_ id: String, strings: AppLocalization, includeYear: Bool = true) -> String {
        guard let date = NetWorthTrend.date(id + "-01") else { return id }
        var style = Date.FormatStyle().month(.wide).locale(strings.locale)
        style.timeZone = NetWorthTrend.civilTimeZone
        return date.formatted(includeYear ? style.year() : style)
    }

    private func yearGrid(_ year: Int) -> some View {
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 8), count: 4)
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(1...12, id: \.self) { index in
                let id = String(format: "%04d-%02d", year, index)
                cell(id, label: Self.monthLabel(id, strings: strings, includeYear: false), dimmed: false, height: 98)
            }
        }
    }

    private func monthGrid(_ monthID: String) -> some View {
        var calendar = NetWorthTrend.civilCalendar
        calendar.locale = strings.locale
        let first = weekStart.map { $0 == "sunday" ? 1 : 2 } ?? calendar.firstWeekday
        let weekdays = calendar.shortStandaloneWeekdaySymbols
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 4), count: 7)
        let civil = LedgerCalendar(timeZone: NetWorthTrend.civilTimeZone)
        let month = civil.day(monthID + "-01")
        let days = month.flatMap { calendar.range(of: .day, in: .month, for: $0)?.count } ?? 0
        let leading = month.map { (calendar.component(.weekday, from: $0) - first + 7) % 7 } ?? 0
        let slots = includesAdjacentDays ? ((leading + days + 6) / 7) * 7 : leading + days
        return LazyVGrid(columns: columns, spacing: 4) {
            ForEach(0..<7, id: \.self) { offset in
                Text(weekdays[(first - 1 + offset) % 7]).font(.caption.weight(.medium))
                    .foregroundStyle(palette.chartText).lineLimit(1)
            }
            ForEach(0..<slots, id: \.self) { index in
                if (includesAdjacentDays || index >= leading), let month,
                   let date = calendar.date(byAdding: .day, value: index - leading, to: month) {
                    let id = civil.label(date)
                    cell(id, label: strings.count(calendar.component(.day, from: date)), dimmed: !id.hasPrefix(monthID),
                         height: 69)
                } else {
                    Color.clear.frame(height: 1).accessibilityHidden(true)
                }
            }
        }
    }

    private func cell(_ id: String, label: String, dimmed: Bool, height: CGFloat) -> some View {
        let value = values[id]
        let amount = value?.row(id: id, metric: .amount)
        let rate = value?.row(id: id, metric: .rate)
        let row = metric == .amount ? amount : rate
        let digits = row?.percentage ?? row?.amount?.amount
        let tone = MoneyText.changeTone(for: digits) ?? .neutral
        let open = id == ledgerToday
        let isSelected = id == selected
        let isHovered = id == hover?.detail.id
        let inRange = range.map { id >= $0.from && id <= $0.to } ?? false
        let shape = RoundedRectangle(cornerRadius: 6)
        let contents = VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 1) {
                Text(label).lineLimit(1).foregroundStyle(dimmed ? palette.chartText : Color.primary)
                Spacer(minLength: 0)
                if open { Image(systemName: "clock").imageScale(.small).foregroundStyle(palette.chartText) }
                else if row?.state == .partial { Image(systemName: "circle.lefthalf.filled") }
            }
            .font(.caption)
            Spacer(minLength: 0)
            metricText(amount, font: .callout.weight(.semibold))
            if value != nil {
                metricText(rate, font: .caption.weight(.medium))
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: height, alignment: .topLeading)
        .background(palette.chartTone(tone).opacity(value == nil ? 0.04 : 0.16), in: shape)
        .overlay {
            if isHovered || isSelected || inRange {
                shape.strokeBorder(palette.selectionOutline.opacity(isHovered || isSelected ? 1 : 0.32),
                                   lineWidth: isHovered || isSelected ? 2 : 1)
            }
        }
        .contentShape(shape)
        return Group {
            if canOpen(id) {
                Button { onSelect(id) } label: { contents }.buttonStyle(.plain)
            } else {
                contents.accessibilityElement(children: .ignore)
            }
        }
        .accessibilityLabel(cellDescription(id, value: value))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("calendar-cell-" + id)
        .chartItemHover(cellHover(id, value: value), in: hoverSpace, hover: $hover)
    }

    private func metricText(_ row: FinancialChartRow?, font: Font) -> some View {
        let digits = row?.percentage ?? row?.amount?.amount
        let tone = MoneyText.changeTone(for: digits)
        let shown = if let rate = row?.percentage {
            MoneyText.percentage(rate, strings: strings, signed: true)
        } else if let money = row?.amount {
            (tone == .success ? "+" : "") + money.display(strings)
        } else {
            strings.text(.notAvailableMark)
        }
        return Text(verbatim: shown)
            .font(font).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.65)
            .foregroundStyle(tone.map { palette.textTone($0) } ?? palette.chartNeutral)
    }

    private func cellHover(_ id: String, value: ReturnCalendarValue?) -> ChartHoverDetail {
        let title = id.count == 7 ? Self.monthLabel(id, strings: strings) : strings.civilDate(id)
        guard let value else {
            let status = id == ledgerToday ? openDayTitle : nil
            return .init(id: id, title: title, lines: [status ?? strings.catalog("catalog.calendar.noObservation")])
        }
        let amount = value.row(id: id, metric: .amount)
        let rate = value.row(id: id, metric: .rate)
        return .init(id: id, title: title, lines: [
            strings.text(.labeledValue, strings.catalog("catalog.calendar.amount"), amount.hoverValue(strings)),
            strings.text(.labeledValue, strings.catalog("catalog.calendar.rate"), rate.hoverValue(strings)),
            strings.text((metric == .rate ? rate : amount).state.label)
        ])
    }

    private func cellDescription(_ id: String, value: ReturnCalendarValue?) -> String {
        let date = id.count == 7 ? Self.monthLabel(id, strings: strings) : strings.civilDate(id)
        guard let value else {
            let status = id == ledgerToday ? openDayTitle : nil
            return date + " · " + (status ?? strings.catalog("catalog.calendar.noObservation"))
        }
        let currency = value.amount.map { $0.display(strings) } ?? strings.text(.unavailable)
        let rate = value.percentage.map { MoneyText.percentage($0, strings: strings) } ?? strings.text(.unavailable)
        return [date, strings.text(.labeledValue, strings.catalog("catalog.calendar.amount"), currency),
                strings.text(value.row(id: id, metric: .amount).state.label),
                strings.text(.labeledValue, strings.catalog("catalog.calendar.rate"), rate),
                strings.catalog("catalog.calendar.coverage", strings.count(value.ratedDays), strings.count(value.totalDays))]
            .joined(separator: " · ")
    }
}
