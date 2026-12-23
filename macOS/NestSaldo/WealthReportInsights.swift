import SwiftUI

extension FinancialValueText {
    // Preserve all published decimal places. A small nonzero change or
    // attribution gap must not turn into a signed zero on the report.
    init(reportAmount money: Money?, strings: AppLocalization, signed: Bool, role: FinancialAmountRole = .row,
         colorBySign: Bool = false) {
        let amount = money.map { MoneyText.audit($0, strings: strings, signed: signed) }
        self.init(amount ?? strings.text(.notAvailableMark), role: role,
                  tone: colorBySign ? MoneyText.changeTone(money) : nil, help: money?.exactDescription)
    }

    init(reportRatio decimal: String?, strings: AppLocalization, signed: Bool = false, points: Bool = false,
         role: FinancialAmountRole = .row, tone: ProductTone? = nil) {
        guard let decimal else {
            self.init(strings.text(.notAvailableMark), role: role, tone: tone)
            return
        }
        func label(_ percent: String) -> String {
            points && percent.hasSuffix("%")
                ? strings.history("percentagePoints", String(percent.dropLast())) : percent
        }
        let formatted = MoneyText.ratio(decimal, strings: strings, signed: signed)
        let exact = MoneyText.ratio(decimal, strings: strings, signed: signed, preservesPrecision: true)
        // Tiny share movements can otherwise be presented as +0.00 pp.
        let belowPrecision = MoneyText.direction(of: decimal) != 0 && formatted.hasSuffix("%")
            && !formatted.contains(where: { ($0.wholeNumberValue ?? 0) > 0 })
        self.init(label(belowPrecision ? exact : formatted), role: role, tone: tone, help: label(exact))
    }
}

extension AppLocalization {
    func reportDriver(_ key: String) -> String {
        switch key {
        case "fx_in", "fx_out": wealthReport("driver." + key)
        default: assetLabel("driver", key, fallback: key)
        }
    }

    // Facts, their order and the choice of driver are frozen in the report.
    func reportSummary(_ facts: [WealthReportSummaryFact], currency: String, includeChange: Bool = true) -> String? {
        // Keep the exact amounts in the detail rows, but avoid repeating the
        // same figure three times for a period with one recorded cash flow.
        let change = facts.first { $0.key == "change" }?.money
        let driverAmount = facts.first { $0.key == "driver" }?.money
        let sentences = facts.compactMap { fact -> String? in
            let key = "summary." + fact.key
            switch fact.key {
            case "change", "savings", "driver":
                if fact.key == "change", !includeChange { return nil }
                guard let money = fact.money, money.currency == currency else { return nil }
                if fact.key == "savings", money == change, money == driverAmount { return nil }
                let value = MoneyText.audit(money, strings: self, signed: true)
                if fact.key == "driver" {
                    guard let driver = fact.driver else { return nil }
                    if money == change { return wealthReport("summary.driverName", reportDriver(driver)) }
                    return wealthReport(key, reportDriver(driver), value)
                }
                return wealthReport(key, value)
            case "incomplete", "gap", "scope":
                return wealthReport(key)
            default:
                return nil
            }
        }
        let separator = locale.language.languageCode?.identifier == "en" ? " " : ""
        return sentences.isEmpty ? nil : sentences.joined(separator: separator)
    }

    fileprivate func intervalLabel(_ from: String, _ to: String) -> String {
        from == to ? civilDate(from) : text(.dateRange, civilDate(from), civilDate(to))
    }
}

/// Use the same values for both layouts. In a narrow window or with very long
/// amounts the column headings move next to each value instead of truncating it.
private struct ReportFigures: View {
    struct Row {
        let title: String
        let cells: [FinancialValueText]
    }

    let columns: [String]
    let rows: [Row]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 9) {
                GridRow {
                    Color.clear.frame(width: 0, height: 0).gridColumnAlignment(.leading)
                    ForEach(columns.indices, id: \.self) { index in
                        Text(columns[index]).font(.caption).foregroundStyle(.secondary)
                    }
                }
                ForEach(rows.indices, id: \.self) { index in
                    let row = rows[index]
                    GridRow {
                        Text(row.title).font(.callout)
                        ForEach(row.cells.indices, id: \.self) { row.cells[$0] }
                    }
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(rows.indices, id: \.self) { index in
                    let row = rows[index]
                    if index > 0 { Divider() }
                    Text(row.title).font(.callout.weight(.medium))
                    ForEach(row.cells.indices, id: \.self) { column in
                        LabeledContent(columns[column]) { row.cells[column] }
                            .font(.callout)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}

struct WealthReportPeriodComparisons: View {
    let strings: AppLocalization
    let period: WealthReportPeriod
    let currency: String
    let native: Bool
    let comparisons: [WealthReportPeriodComparison]

    private var availableComparisons: [(comparison: WealthReportPeriodComparison, metrics: [WealthReportComparisonMetric])] {
        comparisons.compactMap { item in
            let metrics = native ? item.currencies.first { $0.currency == currency }?.metrics ?? [] : item.household
            return metrics.isEmpty ? nil : (item, metrics)
        }
    }

    @ViewBuilder
    var body: some View {
        let items = availableComparisons
        if !items.isEmpty {
            SectionPanel {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(strings.wealthReport("period.current") + " · " + strings.reportRange(period))
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(items.indices, id: \.self) { index in
                            if index > 0 { Divider() }
                            comparisonSection(items[index].comparison, metrics: items[index].metrics)
                        }
                    }
                    .padding(.top, 10)
                } label: {
                    Text(strings.wealthReport("period.title")).font(.headline).accessibilityAddTraits(.isHeader)
                }
                .disclosureIdentifier("wealth-report-period-comparison")
            }
        }
    }

    @ViewBuilder private func comparisonSection(_ item: WealthReportPeriodComparison,
                                                metrics: [WealthReportComparisonMetric]) -> some View {
        let title = strings.wealthReport("period." + item.kind)
        let dates = strings.intervalLabel(item.from, item.to)
        Text(title + " · " + dates).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
        let columns = item.comparable ? ["current", "reference", "delta", "rate"] : ["current", "reference"]
        if !item.comparable {
            StatusBadge(label: strings.wealthReport("period.differentDays"), symbol: "info.circle", tone: .neutral, style: .inline)
                .font(.caption)
        }
        ReportFigures(columns: columns.map { strings.wealthReport("period." + $0) },
                      rows: metrics.compactMap { $0.figures(strings: strings, currency: currency, comparable: item.comparable) })
    }
}

struct WealthReportVersionChanges: View {
    let strings: AppLocalization
    let currency: String
    let previous, latest: String
    let changes: [WealthReportComparisonMetric]

    var body: some View {
        ReportFigures(columns: [previous, latest, strings.wealthReport("delta")],
                      rows: changes.compactMap { $0.figures(strings: strings, currency: currency, comparable: true, versions: true) })
            .accessibilityIdentifier("wealth-report-analysis-changes")
    }
}

private extension WealthReportComparisonMetric {
    @MainActor
    func figures(strings: AppLocalization, currency: String, comparable: Bool, versions: Bool = false) -> ReportFigures.Row? {
        let title: String
        switch key {
        case "netWorth": title = strings.wealthReport("period.closing")
        case "change": title = strings.asset("change")
        case "income": title = strings.asset("driver.income")
        case "expenses": title = strings.asset("driver.spending")
        case "savings", "savingsRate": title = strings.wealthReport(key)
        case "investmentReturn": title = strings.performance("returnAmount")
        case "returnRate": title = strings.performance("returnRate")
        default:
            guard versions, key.hasPrefix("driver.") else { return nil }
            title = strings.reportDriver(String(key.dropFirst("driver.".count)))
        }
        let isRatio = key == "savingsRate" || key == "returnRate"
        func value(_ decimal: String?, delta: Bool = false) -> FinancialValueText {
            if isRatio { return FinancialValueText(reportRatio: decimal, strings: strings, signed: delta, points: delta) }
            let money = decimal.map { Money(amount: $0, currency: currency) }
            return FinancialValueText(reportAmount: money, strings: strings, signed: delta)
        }
        var cells = versions ? [value(reference), value(current)] : [value(current), value(reference)]
        if comparable {
            cells.append(value(delta, delta: true))
            if !versions { cells.append(FinancialValueText(reportRatio: rate, strings: strings, signed: true)) }
        }
        return .init(title: title, cells: cells)
    }
}

struct WealthReportInsights: View {
    let strings: AppLocalization
    let period: WealthReportPeriod
    let highlights: WealthReportHighlights?
    let monthlyHistory: WealthReportMonthlyHistory?
    @Binding var isExpanded: Bool
    let openDay: (String) -> Void

    @State private var selectedContribution: String?
    @State private var selectedHistoryMonth: String?
    @State private var contributionsTableOpen = false
    @State private var historyTableOpen = false

    private var hasContent: Bool {
        if let highlights {
            if !highlights.topDays.isEmpty || highlights.high != nil || highlights.low != nil
                || highlights.drawdown != nil || !highlights.quarters.isEmpty || !highlights.months.isEmpty
                || highlights.validCloses < highlights.totalDays || highlights.comparableDays < highlights.totalDays {
                return true
            }
        }
        return monthlyHistory.map { !$0.months.isEmpty } ?? false
    }

    @ViewBuilder
    var body: some View {
        if hasContent {
            SectionPanel {
                DisclosureGroup(isExpanded: $isExpanded) {
                    VStack(alignment: .leading, spacing: 12) {
                        if let highlights {
                            dailyHighlights(highlights)
                            contributions(highlights)
                        }
                        if let monthlyHistory, !monthlyHistory.months.isEmpty {
                            history(monthlyHistory)
                        }
                    }
                    .padding(.top, 10)
                } label: {
                    Text(strings.wealthReport("highlights." + period.kind))
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                }
                .disclosureIdentifier("wealth-report-highlights")
            }
        }
    }

    @ViewBuilder private func dailyHighlights(_ value: WealthReportHighlights) -> some View {
        if value.validCloses < value.totalDays || value.comparableDays < value.totalDays {
            StatusBadge(label: strings.wealthReport("highlights.coverage", strings.count(value.totalDays),
                                                    strings.count(value.validCloses), strings.count(value.comparableDays)),
                        symbol: "exclamationmark.triangle", tone: .warning, style: .inline)
                .font(.caption)
        }
        if !value.topDays.isEmpty {
            heading("highlights.topDays")
            VStack(spacing: 4) {
                ForEach(value.topDays.indices, id: \.self) { index in
                    day(value.topDays[index], signed: true)
                        .padding(.vertical, 3)
                        .padding(.horizontal, 6)
                        .alternatingDataRow(index, showsDivider: index < value.topDays.count - 1)
                }
            }
        }
        if value.high != nil || value.low != nil {
            VStack(alignment: .leading, spacing: 6) {
                if let high = value.high { day(high, label: "highlights.high") }
                if let low = value.low { day(low, label: "highlights.low") }
            }
        }
        if let drawdown = value.drawdown {
            SectionPanel(style: .inset) {
                VStack(alignment: .leading, spacing: 8) {
                    heading("highlights.drawdown")
                    day(drawdown.peak, label: "highlights.peak")
                    day(drawdown.trough, label: "highlights.trough")
                    LabeledContent(strings.wealthReport("highlights.decline")) {
                        HStack(spacing: 8) {
                            FinancialValueText(reportAmount: drawdown.change, strings: strings, signed: true, colorBySign: true)
                            FinancialValueText(reportRatio: drawdown.rate, strings: strings, tone: .loss)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func day(_ point: WealthReportPoint, label: String? = nil, signed: Bool = false) -> some View {
        let date = strings.civilDate(point.date)
        return LabeledContent {
            FinancialValueText(reportAmount: point.money, strings: strings, signed: signed, colorBySign: signed)
        } label: {
            HStack(spacing: 6) {
                if let label { Text(strings.wealthReport(label)) }
                Button(date) { openDay(point.date) }
                    .buttonStyle(.link)
                    .help(strings.wealthReport("currentDay", date))
            }
        }
    }

    @ViewBuilder private func contributions(_ value: WealthReportHighlights) -> some View {
        if !value.quarters.isEmpty {
            Divider().opacity(0.6)
            heading("highlights.quarters")
            contributionChartAndList(value.quarters, highest: nil, lowest: nil, rankedCount: nil)
        }
        if !value.months.isEmpty {
            Divider().opacity(0.6)
            HStack(spacing: 8) {
                heading("highlights.months")
                if value.comparableMonths < value.months.count {
                    Text(strings.wealthReport("highlights.ranked", strings.count(value.comparableMonths)))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            contributionChartAndList(value.months, highest: value.highestMonth, lowest: value.lowestMonth,
                                     rankedCount: value.comparableMonths)
        }
    }

    @ViewBuilder private func contributionChartAndList(_ items: [WealthReportContribution],
                                                       highest: WealthReportContribution?,
                                                       lowest: WealthReportContribution?,
                                                       rankedCount: Int?) -> some View {
        let chartRows = items.map { item -> FinancialChartRow in
            let state: ChartValueState = item.change == nil ? .missing : (item.comparable ? .verified : .partial)
            return FinancialChartRow(id: item.from, label: shortPeriodLabel(item.from, item.to),
                                     amount: item.change, state: state)
        }
        let plottableCount = chartRows.filter { $0.coordinate != nil }.count
        if plottableCount >= 2 {
            CategoryBarChart(rows: chartRows, orientation: .vertical, strings: strings, selection: $selectedContribution)
            ChartDataDisclosure(isExpanded: $contributionsTableOpen, accessibilityID: "wealth-report-contributions-table") {
                Text(strings.catalog("catalog.charts.data"))
            } accessory: {
                EmptyView()
            } content: {
                contributionRows(items, highest: highest, lowest: lowest)
            }
        } else {
            contributionRows(items, highest: highest, lowest: lowest)
        }
    }

    private func contributionRows(_ items: [WealthReportContribution],
                                  highest: WealthReportContribution?,
                                  lowest: WealthReportContribution?) -> some View {
        VStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                let isHighest = highest?.from == item.from && highest?.to == item.to
                let isLowest = lowest?.from == item.from && lowest?.to == item.to && !isHighest
                contribution(item, highest: isHighest, lowest: isLowest)
                    .padding(.vertical, 5)
                    .padding(.horizontal, 6)
                    .alternatingDataRow(index, showsDivider: index < items.count - 1)
            }
        }
    }

    private func contribution(_ item: WealthReportContribution, highest: Bool = false, lowest: Bool = false) -> some View {
        LabeledContent {
            FinancialValueText(reportAmount: item.change, strings: strings, signed: true, colorBySign: true)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(strings.intervalLabel(item.from, item.to))
                    if highest {
                        StatusBadge(label: strings.wealthReport("highestBadge"), symbol: "arrow.up", tone: .success)
                            .font(.caption2)
                    } else if lowest {
                        StatusBadge(label: strings.wealthReport("lowestBadge"), symbol: "arrow.down", tone: .loss)
                            .font(.caption2)
                    }
                }
                if !item.comparable && item.change != nil {
                    Text(strings.wealthReport("highlights.partial")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func shortPeriodLabel(_ from: String, _ to: String) -> String {
        if from.count >= 7, to.count >= 7, from.prefix(7) == to.prefix(7) {
            return String(from.prefix(7))
        }
        return strings.intervalLabel(from, to)
    }

    private func heading(_ key: String) -> some View {
        Text(strings.wealthReport(key)).font(.subheadline.weight(.semibold)).padding(.top, 2)
            .accessibilityAddTraits(.isHeader)
    }

    private func history(_ value: WealthReportMonthlyHistory) -> some View {
        func row(_ title: String, _ amounts: [Money?]) -> ReportFigures.Row {
            .init(title: title, cells: amounts.map {
                FinancialValueText(reportAmount: $0, strings: strings, signed: true, colorBySign: true)
            })
        }
        var rows = value.months.map {
            row(strings.intervalLabel($0.from, $0.to), [$0.change, $0.savings, $0.investmentReturn])
        }
        let averages = [value.averageChange, value.averageSavings, value.averageInvestmentReturn]
        if averages.contains(where: { $0 != nil }) {
            rows.append(row(strings.wealthReport("history.average"), averages))
        }
        let chartRows = value.months.map { month in
            FinancialChartRow(id: month.from, label: shortPeriodLabel(month.from, month.to),
                              amount: month.change, state: month.change == nil ? .missing : .verified)
        }
        let plottable = chartRows.filter { $0.coordinate != nil }.count >= 2
        return VStack(alignment: .leading, spacing: 10) {
            Divider().opacity(0.6)
            HStack(spacing: 6) {
                heading("history.months")
                ReportInfoHint(text: strings.wealthReport("history.hint"), label: strings.wealthReport("about"))
            }
            if plottable {
                CategoryBarChart(rows: chartRows, orientation: .vertical, strings: strings, selection: $selectedHistoryMonth)
                if let avgChange = value.averageChange {
                    HStack(spacing: 16) {
                        LabeledContent(strings.wealthReport("history.average")) {
                            FinancialValueText(reportAmount: avgChange, strings: strings, signed: true, colorBySign: true)
                        }
                    }
                    .font(.callout)
                }
                ChartDataDisclosure(isExpanded: $historyTableOpen, accessibilityID: "wealth-report-history-table") {
                    Text(strings.catalog("catalog.charts.data"))
                } accessory: {
                    EmptyView()
                } content: {
                    ReportFigures(columns: [strings.asset("change"), strings.wealthReport("savings"),
                                            strings.performance("returnAmount")], rows: rows)
                }
            } else {
                ReportFigures(columns: [strings.asset("change"), strings.wealthReport("savings"),
                                        strings.performance("returnAmount")], rows: rows)
            }
        }
    }
}
