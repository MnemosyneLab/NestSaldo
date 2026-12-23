import SwiftUI

struct ReturnCalendarChart: View {
    let data: ReturnCalendarYear
    let strings: AppLocalization
    @State private var chosenMonth: String?
    @State private var yearView = false

    private var month: ReturnCalendarYear.Month? {
        data.months.first { $0.id == chosenMonth } ?? data.months.last
    }

    private var observations: [(id: String, value: ReturnCalendarValue)] {
        if yearView { return data.months.map { ($0.id, $0.summary) } }
        guard let month else { return [] }
        return month.dayIDs().compactMap { day in month.days[day].map { (day, $0) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            scopePicker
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
                       rows: entries.map { $0.value.row(id: $0.id, metric: .amount) }, strings: strings,
                       amountHeading: strings.catalog("catalog.calendar.amount"),
                       dataColumns: [ChartDataColumn(title: strings.catalog("catalog.calendar.rate"),
                           values: Dictionary(uniqueKeysWithValues: entries.map { ($0.id, exact($0.value, .rate)) }),
                           sortValues: Dictionary(uniqueKeysWithValues: entries.compactMap { entry in
                               LedgerDataSortValue.decimal(entry.value.ratio).map { (entry.id, $0) }
                           }))]) { selection in
                VStack(alignment: .leading, spacing: 12) {
                    if let summary = yearView ? data.summary : month?.summary {
                        details(summary)
                        Divider()
                    }
                    if yearView {
                        let months = Dictionary(uniqueKeysWithValues: data.months.map { ($0.id, $0.summary) })
                        ReturnCalendarGrid(period: .year(data.year), values: months, strings: strings,
                                           selected: selection.wrappedValue, canOpen: { months[$0] != nil },
                                           onSelect: { chosenMonth = $0; yearView = false })
                    } else if let month {
                        ReturnCalendarGrid(period: .month(month.id), values: month.days, strings: strings,
                                           selected: selection.wrappedValue, canOpen: { month.days[$0] != nil },
                                           onSelect: { selection.wrappedValue = $0 })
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

    private func monthLabel(_ id: String, includeYear: Bool = true) -> String {
        ReturnCalendarGrid.monthLabel(id, strings: strings, includeYear: includeYear)
    }

    private func exact(_ value: ReturnCalendarValue, _ metric: ReturnCalendarValue.Metric) -> String {
        let row = value.row(id: "", metric: metric)
        if let percent = row.percentage { return MoneyText.percentage(percent, strings: strings, preservesPrecision: true) }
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
        let row = value.row(id: "", metric: .amount)
        return VStack(alignment: .leading, spacing: 3) {
            Text(strings.catalog("catalog.calendar.amount")).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: exact(value, .amount))
                .font(.financialAmount(.headline))
                .financialValueTone(MoneyText.changeTone(row.amount))
            Text(strings.text(row.state.label)).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func rateDetail(_ value: ReturnCalendarValue) -> some View {
        let row = value.row(id: "", metric: .rate)
        return VStack(alignment: .leading, spacing: 3) {
            Text(strings.catalog("catalog.calendar.rate")).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: exact(value, .rate))
                .font(.financialAmount(.headline))
                .financialValueTone(MoneyText.changeTone(for: row.percentage))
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
    let strings: AppLocalization
    let selected: String?
    var weekStart: String? = nil
    var ledgerToday: String? = nil
    var openDayTitle: String? = nil
    var includesAdjacentDays = false
    var range: WealthHistoryRange? = nil
    var amountStyle: MoneyText.Style = .full
    let canOpen: (String) -> Bool
    let onSelect: (String) -> Void

    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var hoverSpace
    @State private var hover: ChartHover?
    @State private var gridWidth: CGFloat = 0

    // A single denomination can move to the header when seven currency
    // prefixes would crowd the daily amounts. Hover and AX keep full values.
    private var sharedCurrency: String? {
        guard case .month = period, gridWidth > 0, gridWidth < 650 else { return nil }
        let codes = Set(values.values.compactMap { $0.amount?.currency })
        return codes.count == 1 ? codes.first : nil
    }

    var body: some View {
        let magnitude = maxMagnitude
        Group {
            switch period {
            case .month(let month):
                let currency = sharedCurrency
                VStack(alignment: .leading, spacing: 6) {
                    if let currency {
                        Text(strings.catalog("catalog.calendar.amount") + " · " + currency)
                            .font(.caption).foregroundStyle(.secondary)
                            .accessibilityIdentifier("return-calendar-currency")
                    }
                    monthGrid(month, magnitude: magnitude, compact: currency != nil)
                }
            case .year(let year): yearGrid(year, magnitude: magnitude)
            }
        }
        .coordinateSpace(name: hoverSpace)
        .chartHoverCard(hover)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
        .onChange(of: period) { hover = nil }
    }

    nonisolated static func monthLabel(_ id: String, strings: AppLocalization, includeYear: Bool = true) -> String {
        guard let date = ChartCivilDay.date(id + "-01") else { return id }
        var style = Date.FormatStyle().month(.wide).locale(strings.locale)
        style.timeZone = ChartCivilDay.timeZone
        return date.formatted(includeYear ? style.year() : style)
    }

    private func yearGrid(_ year: Int, magnitude: Double) -> some View {
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 8), count: gridWidth > 0 && gridWidth < 500 ? 3 : 4)
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(1...12, id: \.self) { index in
                let id = String(format: "%04d-%02d", year, index)
                cell(id, label: Self.monthLabel(id, strings: strings, includeYear: false), dimmed: false,
                     height: 98, magnitude: magnitude)
            }
        }
    }

    private func monthGrid(_ monthID: String, magnitude: Double, compact: Bool) -> some View {
        var calendar = ChartCivilDay.calendar
        calendar.locale = strings.locale
        let first = weekStart.map { $0 == "sunday" ? 1 : 2 } ?? calendar.firstWeekday
        let weekdays = calendar.shortStandaloneWeekdaySymbols
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 4), count: 7)
        let civil = LedgerCalendar(timeZone: ChartCivilDay.timeZone)
        let month = civil.day(monthID + "-01")
        let days = month.flatMap { calendar.range(of: .day, in: .month, for: $0)?.count } ?? 0
        let leading = month.map { (calendar.component(.weekday, from: $0) - first + 7) % 7 } ?? 0
        let slots = includesAdjacentDays ? ((leading + days + 6) / 7) * 7 : leading + days
        return LazyVGrid(columns: columns, spacing: 4) {
            ForEach(0..<7, id: \.self) { offset in
                Text(weekdays[(first - 1 + offset) % 7]).font(.caption.weight(.medium))
                    .foregroundStyle(palette.increasedContrast ? palette.chartText : Color.secondary).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, compact ? 3 : 7)
            }
            ForEach(0..<slots, id: \.self) { index in
                if (includesAdjacentDays || index >= leading), let month,
                   let date = calendar.date(byAdding: .day, value: index - leading, to: month) {
                    let id = civil.label(date)
                    cell(id, label: strings.count(calendar.component(.day, from: date)), dimmed: !id.hasPrefix(monthID),
                         height: 69, magnitude: magnitude, compact: compact)
                } else {
                    Color.clear.frame(height: 1).accessibilityHidden(true)
                }
            }
        }
    }

    private var maxMagnitude: Double {
        values.values.compactMap {
            ($0.amount.flatMap { Double($0.amount) } ?? $0.ratio.flatMap(Double.init)).map(abs)
        }.filter(\.isFinite).max() ?? 0
    }

    private func heatmapOpacity(for value: ReturnCalendarValue?, maxMagnitude: Double) -> Double {
        guard let value else { return 0.03 }
        let magnitude = (value.amount.flatMap { Double($0.amount) } ?? value.ratio.flatMap(Double.init)).map(abs) ?? 0
        guard magnitude.isFinite, maxMagnitude > 0 else { return 0.10 }
        let ratio = min(1, magnitude / maxMagnitude)
        return palette.increasedContrast ? 0.04 + 0.25 * sqrt(ratio) : 0.06 + 0.24 * sqrt(ratio)
    }

    private func cell(_ id: String, label: String, dimmed: Bool, height: CGFloat, magnitude: Double, compact: Bool = false) -> some View {
        let value = values[id]
        let amount = value?.row(id: id, metric: .amount)
        let rate = value?.row(id: id, metric: .rate)
        let digits = amount?.amount?.amount ?? rate?.percentage
        let tone = MoneyText.changeTone(for: digits) ?? .neutral
        let open = id == ledgerToday
        let future = id.count == 10 && ledgerToday.map { id > $0 } == true
        let isSelected = id == selected
        let isHovered = id == hover?.detail.id
        let inRange = range.map { id >= $0.from && id <= $0.to } ?? false
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let contents = VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 1) {
                Text(label).lineLimit(1).foregroundStyle(dimmed ? Color.secondary : Color.primary)
                Spacer(minLength: 0)
                if open || future { Image(systemName: future ? "calendar.badge.clock" : "clock").imageScale(.small).foregroundStyle(.secondary) }
                else if amount?.state == .partial || rate?.state == .partial || rate?.state == .provisional {
                    Image(systemName: "circle.lefthalf.filled")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            Spacer(minLength: 0)
            metricText(amount, font: .financialAmount(compact ? .caption : .callout),
                       minimumScale: compact ? 0.72 : 0.82, showsCurrency: !compact)
            if value != nil {
                metricText(rate, font: .caption.weight(.medium), minimumScale: 0.72)
            }
        }
        .padding(.horizontal, compact ? 3 : 7)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: height, alignment: .topLeading)
        .background(palette.chartTone(tone).opacity(heatmapOpacity(for: value, maxMagnitude: magnitude)), in: shape)
        .overlay {
            if isHovered || isSelected {
                shape.strokeBorder(palette.selectionOutline, lineWidth: 2)
            } else if open || future {
                shape.strokeBorder(open ? palette.chartNeutral : palette.chartNeutral.opacity(0.35),
                                   style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            } else if inRange {
                shape.strokeBorder(palette.selectionOutline.opacity(0.45), lineWidth: 1)
            } else {
                shape.strokeBorder(palette.panelBorder, lineWidth: 0.5)
            }
        }
        .opacity(dimmed && !isHovered && !isSelected ? (palette.increasedContrast ? 0.74 : 0.55) : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isSelected)
        .contentShape(shape)
        let description = Text(verbatim: cellDescription(id, value: value))
        return Group {
            if canOpen(id) {
                Button { onSelect(id) } label: { contents }
                    .buttonStyle(.plain)
                    .accessibilityLabel(description)
            } else {
                contents.accessibilityElement(children: .ignore)
                    .accessibilityLabel(description)
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("calendar-cell-" + id)
        .chartItemHover(cellHover(id, value: value), in: hoverSpace, hover: $hover)
    }

    private func metricText(_ row: FinancialChartRow?, font: Font, minimumScale: CGFloat = 0.72, showsCurrency: Bool = true) -> some View {
        let digits = row?.percentage ?? row?.amount?.amount
        let tone = MoneyText.changeTone(for: digits)
        let shown = if let rate = row?.percentage {
            (row?.state == .provisional ? "≈ " : "") + MoneyText.percentage(rate, strings: strings, signed: true)
        } else if let money = row?.amount {
            MoneyText.format(money.amount, currency: money.currency, strings: strings,
                             style: amountStyle, signed: true, showsCurrency: showsCurrency)
        } else {
            strings.text(.notAvailableMark)
        }
        return Text(verbatim: shown)
            .font(font).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(minimumScale)
            .foregroundStyle(tone.map { palette.textTone($0) } ?? palette.chartNeutral)
    }

    private func cellHover(_ id: String, value: ReturnCalendarValue?) -> ChartHoverDetail {
        let title = id.count == 7 ? Self.monthLabel(id, strings: strings) : strings.civilDate(id)
        guard let value else {
            let status = id == ledgerToday ? openDayTitle : (id.count == 10 && ledgerToday.map { id > $0 } == true ? strings.catalog("catalog.calendar.futureDay") : nil)
            return .init(id: id, title: title,
                         status: .init(status ?? strings.catalog("catalog.calendar.noObservation"), tone: .neutral))
        }
        let amount = value.row(id: id, metric: .amount)
        let rate = value.row(id: id, metric: .rate)
        let quality: String? = value.isEstimatedRate ? strings.catalog("catalog.calendar.estimatedRate")
            : (amount.state == .verified ? nil : strings.text(amount.state.label))
        let hasAmount = amount.amount != nil
        let primary = hasAmount
            ? ChartHoverDetail.Value(amount.hoverValue(strings, style: amountStyle), tone: MoneyText.changeTone(amount.amount))
            : nil
        var rows: [ChartHoverDetail.Row] = []
        if !hasAmount {
            rows.append(.init(strings.catalog("catalog.calendar.amount"), amount.hoverValue(strings, style: amountStyle)))
        }
        rows.append(.init(strings.catalog("catalog.calendar.rate"), rate.hoverValue(strings),
                          tone: MoneyText.changeTone(for: rate.percentage)))
        return .init(id: id, title: title, primary: primary, rows: rows,
                     status: quality.map { .init($0, tone: amount.state == .missing && !value.isEstimatedRate ? .neutral : .warning) })
    }

    private func cellDescription(_ id: String, value: ReturnCalendarValue?) -> String {
        let date = id.count == 7 ? Self.monthLabel(id, strings: strings) : strings.civilDate(id)
        guard let value else {
            let status = id == ledgerToday ? openDayTitle : (id.count == 10 && ledgerToday.map { id > $0 } == true ? strings.catalog("catalog.calendar.futureDay") : nil)
            return date + " · " + (status ?? strings.catalog("catalog.calendar.noObservation"))
        }
        let currency = value.amount.map { amountStyle == .compact ? $0.exactDescription : $0.display(strings) }
            ?? strings.text(.unavailable)
        let rate = value.percentage.map { MoneyText.percentage($0, strings: strings, preservesPrecision: true) }
            ?? strings.text(.unavailable)
        let rateLabel = strings.catalog(value.isEstimatedRate ? "catalog.calendar.estimatedRate" : "catalog.calendar.rate")
        return [date, strings.text(.labeledValue, strings.catalog("catalog.calendar.amount"), currency),
                strings.text(value.row(id: id, metric: .amount).state.label),
                strings.text(.labeledValue, rateLabel, rate),
                strings.catalog("catalog.calendar.coverage", strings.count(value.ratedDays), strings.count(value.totalDays))]
            .joined(separator: " · ")
    }
}
