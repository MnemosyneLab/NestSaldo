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
         role: FinancialAmountRole = .row) {
        guard let decimal else {
            self.init(strings.text(.notAvailableMark), role: role)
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
        self.init(label(belowPrecision ? exact : formatted), role: role, help: label(exact))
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
    func reportSummary(_ facts: [WealthReportSummaryFact], currency: String) -> String? {
        // Keep the exact amounts in the detail rows, but avoid repeating the
        // same figure three times for a period with one recorded cash flow.
        let change = facts.first { $0.key == "change" }?.money
        let driverAmount = facts.first { $0.key == "driver" }?.money
        let sentences = facts.compactMap { fact -> String? in
            let key = "summary." + fact.key
            switch fact.key {
            case "change", "savings", "driver":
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

    var body: some View {
        SectionPanel {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 12) {
                    Text(strings.wealthReport("period.current") + " · " + strings.reportRange(period))
                        .font(.callout)
                    if comparisons.isEmpty { unavailable }
                    ForEach(comparisons, id: \.kind) { comparison in
                        Divider()
                        comparisonSection(comparison)
                    }
                }
                .padding(.top, 10)
            } label: {
                Text(strings.wealthReport("period.title")).font(.headline)
            }
            .disclosureIdentifier("wealth-report-period-comparison")
        }
    }

    private var unavailable: some View {
        Text(strings.wealthReport("period.unavailable")).font(.callout).foregroundStyle(.secondary)
    }

    @ViewBuilder private func comparisonSection(_ item: WealthReportPeriodComparison) -> some View {
        let title = strings.wealthReport("period." + item.kind)
        let dates = strings.intervalLabel(item.from, item.to)
        let metrics = native ? item.currencies.first { $0.currency == currency }?.metrics ?? [] : item.household
        Text(title + " · " + dates).font(.subheadline.weight(.semibold))
        if metrics.isEmpty {
            unavailable
        } else {
            let columns = item.comparable ? ["current", "reference", "delta", "rate"] : ["current", "reference"]
            if !item.comparable {
                Text(strings.wealthReport("period.differentDays")).font(.callout).foregroundStyle(.secondary)
            }
            ReportFigures(columns: columns.map { strings.wealthReport("period." + $0) },
                          rows: metrics.compactMap { $0.figures(strings: strings, currency: currency, comparable: item.comparable) })
        }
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
    let openDay: (String) -> Void

    var body: some View {
        SectionPanel {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 10) {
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
                Text(strings.wealthReport("highlights." + period.kind)).font(.headline)
            }
            .disclosureIdentifier("wealth-report-highlights")
        }
    }

    @ViewBuilder private func dailyHighlights(_ value: WealthReportHighlights) -> some View {
        Text(strings.wealthReport("highlights.coverage", strings.count(value.totalDays),
                                  strings.count(value.validCloses), strings.count(value.comparableDays)))
            .font(.callout).foregroundStyle(.secondary)
        if !value.topDays.isEmpty {
            heading("highlights.topDays")
            ForEach(value.topDays, id: \.date) { point in
                day(point, signed: true)
            }
        }
        if let high = value.high { day(high, label: "highlights.high") }
        if let low = value.low { day(low, label: "highlights.low") }
        if let drawdown = value.drawdown {
            heading("highlights.drawdown")
            day(drawdown.peak, label: "highlights.peak")
            day(drawdown.trough, label: "highlights.trough")
            LabeledContent(strings.wealthReport("highlights.decline")) {
                FinancialValueText(reportAmount: drawdown.change, strings: strings, signed: true, colorBySign: true)
                FinancialValueText(reportRatio: drawdown.rate, strings: strings)
            }
        }
    }

    private func day(_ point: WealthReportPoint, label: String? = nil, signed: Bool = false) -> some View {
        let date = strings.civilDate(point.date)
        return LabeledContent {
            FinancialValueText(reportAmount: point.money, strings: strings, signed: signed, colorBySign: signed)
        } label: {
            HStack {
                if let label { Text(strings.wealthReport(label)) }
                Button(date) { openDay(point.date) }
                    .buttonStyle(.link)
                    .help(strings.wealthReport("currentDay", date))
            }
        }
    }

    @ViewBuilder private func contributions(_ value: WealthReportHighlights) -> some View {
        if !value.quarters.isEmpty {
            heading("highlights.quarters")
            ForEach(value.quarters, id: \.from) { contribution($0) }
        }
        if !value.months.isEmpty {
            heading("highlights.months")
            Text(strings.wealthReport("highlights.ranked", strings.count(value.comparableMonths)))
                .font(.caption).foregroundStyle(.secondary)
            if let highest = value.highestMonth { contribution(highest, label: "highlights.highest") }
            if let lowest = value.lowestMonth { contribution(lowest, label: "highlights.lowest") }
            Divider()
            ForEach(value.months, id: \.from) { contribution($0) }
        }
    }

    private func contribution(_ item: WealthReportContribution, label: String? = nil) -> some View {
        LabeledContent {
            FinancialValueText(reportAmount: item.change, strings: strings, signed: true, colorBySign: true)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                if let label { Text(strings.wealthReport(label)).font(.subheadline.weight(.semibold)) }
                Text(strings.intervalLabel(item.from, item.to))
                if !item.comparable && item.change != nil {
                    Text(strings.wealthReport("highlights.partial")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func heading(_ key: String) -> some View {
        Text(strings.wealthReport(key)).font(.subheadline.weight(.semibold)).padding(.top, 4)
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
        return VStack(alignment: .leading, spacing: 10) {
            Divider()
            heading("history.months")
            Text(strings.wealthReport("history.hint")).font(.caption).foregroundStyle(.secondary)
            ReportFigures(columns: [strings.asset("change"), strings.wealthReport("savings"),
                                    strings.performance("returnAmount")], rows: rows)
        }
    }
}
