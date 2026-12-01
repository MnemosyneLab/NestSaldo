import SwiftUI

struct ReturnCalendarChart: View {
    let data: ReturnCalendarYear
    let strings: AppLocalization
    @State private var chosenMonth: String?
    @State private var yearView = false
    @State private var metric = ReturnCalendarValue.Metric.amount
    @Environment(\.colorScheme) private var scheme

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
                       rows: entries.map { $0.value.row(id: $0.id, metric: metric) }, strings: strings) { selection in
                VStack(alignment: .leading, spacing: 12) {
                    if let summary = yearView ? data.summary : month?.summary {
                        details(summary)
                        Divider()
                    }
                    if yearView {
                        yearGrid(selection)
                    } else if let month {
                        monthGrid(month, selection)
                    }
                    if let entry = entries.first(where: { $0.id == selection.wrappedValue }) {
                        Divider()
                        Text(verbatim: entry.id).font(.headline)
                        details(entry.value)
                            .accessibilityIdentifier("calendar-selected-detail")
                        if yearView {
                            Button(strings.catalog("catalog.calendar.openMonth")) {
                                chosenMonth = entry.id
                                yearView = false
                            }
                            .accessibilityIdentifier("calendar-open-month")
                        }
                    }
                }
            }
        }
    }

    private var scopePicker: some View {
        Picker(strings.text(.previewPeriod), selection: $yearView) {
            Text(strings.catalog("catalog.calendar.month")).tag(false)
            Text(strings.catalog("catalog.calendar.year")).tag(true)
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("calendar-period")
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
        guard let date = NetWorthTrend.date(id + "-01") else { return id }
        var style = Date.FormatStyle().month(.wide).locale(strings.locale)
        style.timeZone = NetWorthTrend.civilTimeZone
        return date.formatted(includeYear ? style.year() : style)
    }

    private func exact(_ value: ReturnCalendarValue, _ metric: ReturnCalendarValue.Metric) -> String {
        let row = value.row(id: "", metric: metric)
        if let percent = row.percentage { return MoneyText.percentage(percent, strings: strings) }
        if let money = row.amount { return money.amount + " " + money.currency }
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

    private func yearGrid(_ selection: Binding<String?>) -> some View {
        LazyVGrid(columns: [.init(.adaptive(minimum: 98), spacing: 5)], spacing: 5) {
            ForEach(1...12, id: \.self) { index in
                let id = String(format: "%04d-%02d", data.year, index)
                cell(id, label: monthLabel(id, includeYear: false), value: data.months.first { $0.id == id }?.summary,
                     selection: selection)
            }
        }
    }

    private func monthGrid(_ month: ReturnCalendarYear.Month, _ selection: Binding<String?>) -> some View {
        var calendar = NetWorthTrend.civilCalendar
        calendar.locale = strings.locale
        let first = calendar.firstWeekday
        let weekdays = calendar.shortStandaloneWeekdaySymbols
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 4), count: 7)
        return LazyVGrid(columns: columns, spacing: 4) {
            ForEach(0..<7, id: \.self) { offset in
                Text(weekdays[(first - 1 + offset) % 7]).font(.caption.weight(.medium))
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            ForEach(0..<month.leadingSpaces(firstWeekday: first), id: \.self) { _ in
                Color.clear.frame(height: 1).accessibilityHidden(true)
            }
            ForEach(month.dayIDs(), id: \.self) { id in
                cell(id, label: String(Int(id.suffix(2)) ?? 0), value: month.days[id], selection: selection)
            }
        }
    }

    private func cell(_ id: String, label: String, value: ReturnCalendarValue?, selection: Binding<String?>) -> some View {
        let row = value?.row(id: id, metric: metric)
        let digits = row?.percentage ?? row?.amount?.amount
        let sign = digits.map(MoneyText.direction)
        let tone: ProductTone = sign == 1 ? .success : sign == -1 ? .loss : .neutral
        let color = tone.color(in: scheme)
        let compact = sign == 1 ? "↑" : sign == -1 ? "↓" : sign == 0 ? "0" : "—"
        let shown = digits.map { (sign == 1 ? "+" : "") + $0 + (metric == .rate ? "%" : "") } ?? "—"
        let selected = id == selection.wrappedValue
        let shape = RoundedRectangle(cornerRadius: 6)
        return Button {
            selection.wrappedValue = id
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 1) {
                    Text(label).lineLimit(1)
                    Spacer(minLength: 0)
                    if row?.state == .partial { Image(systemName: "circle.lefthalf.filled") }
                }
                .font(.caption)
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: shown).fixedSize()
                    Text(verbatim: compact)
                }
                .font(.caption.weight(.semibold)).monospacedDigit()
                .foregroundStyle(color)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(value == nil ? 0.04 : 0.12), in: shape)
            .overlay { if selected { shape.strokeBorder(Color.accentColor, lineWidth: 2) } }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(value == nil)
        .accessibilityLabel(cellDescription(id, value: value))
        .help(cellDescription(id, value: value))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("calendar-cell-" + id)
    }

    private func cellDescription(_ id: String, value: ReturnCalendarValue?) -> String {
        guard let value else { return id + " · " + strings.catalog("catalog.calendar.noObservation") }
        return [id, strings.text(.labeledValue, strings.catalog("catalog.calendar.amount"), exact(value, .amount)),
                strings.text(value.row(id: id, metric: .amount).state.label),
                strings.text(.labeledValue, strings.catalog("catalog.calendar.rate"), exact(value, .rate)),
                coverage(value)].joined(separator: " · ")
    }
}
