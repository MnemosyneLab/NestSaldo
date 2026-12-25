import SwiftUI

extension WealthReportReadingView {
    func waterfallPlot(for value: WealthReportAnalysis, series: WealthReportSeries) -> AssetWaterfallPlot? {
        guard !value.drivers.isEmpty,
              let opening = series.opening.netWorth.money,
              let closing = series.closing.netWorth.money else { return nil }
        let openingState: ChartValueState = series.opening.netWorth.estimated ? .provisional : .verified
        let closingState: ChartValueState = series.closing.netWorth.estimated ? .provisional : .verified
        var steps: [AssetWaterfallStep] = [
            .init(kind: .opening, row: .init(id: "opening", label: strings.asset("beginning"), amount: opening, state: openingState)),
        ]
        for driver in value.drivers {
            steps.append(.init(kind: .change, row: .init(id: driver.key, label: strings.reportDriver(driver.key),
                                                         amount: driver.money, state: driver.money == nil ? .missing : .verified)))
        }
        if let gap = value.attributionGap, MoneyText.direction(of: gap.amount) != 0 {
            steps.append(.init(kind: .change, row: .init(id: "gap", label: strings.asset("attributionGap"),
                                                         amount: gap, state: .partial)))
        }
        steps.append(.init(kind: .closing, row: .init(id: "closing", label: strings.asset("ending"), amount: closing, state: closingState)))
        let plot = AssetWaterfallPlot(steps: steps, currency: series.currency)
        return plot.bars.contains(where: { $0.step.kind == .change && $0.end != nil }) ? plot : nil
    }

    func analysis(_ value: WealthReportAnalysis, series: WealthReportSeries) -> some View {
        let scopeChanged = value.summary?.contains { $0.key == "scope" } == true
        let plot = waterfallPlot(for: value, series: series)
        return VStack(alignment: .leading, spacing: 14) {
            SectionPanel {
                VStack(alignment: .leading, spacing: 12) {
                    let subtitle = scopeChanged ? strings.wealthReport("scopeChanged") : strings.asset("status." + value.status)
                    ChartHeader(title: strings.asset("attribution"), subtitle: subtitle) {
                        Button(strings.wealthReport("viewChanges")) { openChanges(query) }
                            .buttonStyle(.link)
                    }
                    if value.drivers.isEmpty {
                        PanelEmptyState(title: strings.asset("noDrivers"), symbol: "chart.bar", minHeight: 68)
                    } else if let plot {
                        AssetWaterfallChart(plot: plot, strings: strings, selection: $waterfallSelection,
                                            selectable: { _ in false })
                        Divider().opacity(0.6)
                        ChartDataDisclosure(isExpanded: $attributionTableOpen, accessibilityID: "wealth-report-attribution-table") {
                            Text(strings.catalog("catalog.charts.data"))
                        } accessory: {
                            EmptyView()
                        } content: {
                            attributionRows(value)
                        }
                    } else {
                        attributionRows(value)
                    }
                    if let gap = value.attributionGap, MoneyText.direction(of: gap.amount) != 0 {
                        SemanticBanner(message: strings.asset("attributionGapHint"), tone: .warning,
                                       symbol: "exclamationmark.triangle")
                            .accessibilityIdentifier("wealth-report-attribution-gap")
                    }
                    if value.residualIssueCount > 0 {
                        StatusBadge(label: strings.asset("residualCount", strings.count(value.residualIssueCount)),
                                    symbol: "exclamationmark.circle", tone: .warning, style: .inline)
                            .font(.caption)
                    }
                }
            }
            .accessibilityIdentifier("wealth-report-attribution")

            SectionPanel {
                VStack(alignment: .leading, spacing: 10) {
                    heading(strings.wealthReport("cashFlow"))
                    if value.status != "ok" {
                        SemanticBanner(message: strings.wealthReport(scopeChanged ? "summary.scope" : "partialCashFlow"),
                                       tone: .warning, symbol: "exclamationmark.triangle")
                    }
                    if let income = value.income, let spending = value.expenses,
                       let incVal = Double(income.amount), let expVal = Double(spending.amount),
                       incVal > 0 || expVal > 0 {
                        cashFlowBar(income: max(0, incVal), spending: max(0, expVal))
                    }
                    moneyRow(strings.asset("driver.income"), money: value.income)
                    moneyRow(strings.asset("driver.spending"), money: value.expenses)
                    Divider().opacity(0.5)
                    moneyRow(strings.wealthReport("savings"), money: value.savings, signed: true)
                    if let rate = value.savingsRate {
                        LabeledContent(strings.wealthReport("savingsRate")) {
                            FinancialValueText(MoneyText.ratio(rate, strings: strings))
                        }
                    }
                    if let activity = value.activity, !activity.accounts.isEmpty || !activity.top.isEmpty {
                        Divider().opacity(0.5)
                        activityBreakdown(activity)
                    }
                }
            }
            .accessibilityIdentifier("wealth-report-cash-flow")

            SectionPanel {
                VStack(alignment: .leading, spacing: 10) {
                    ChartHeader(title: strings.text(.returnAnalysis), subtitle: strings.asset("cashIncluded")) {
                        Button(strings.wealthReport("viewReturns")) { openReturns(.init(query: query)) }.buttonStyle(.link)
                    }
                    if scopeChanged {
                        StatusBadge(label: strings.wealthReport("scopeChanged"), symbol: "exclamationmark.triangle",
                                    tone: .warning, style: .inline)
                            .font(.caption)
                    } else if value.returnStatus != "ok" {
                        StatusBadge(label: strings.performance("status." + value.returnStatus),
                                    symbol: "exclamationmark.circle", tone: .warning, style: .inline)
                            .font(.caption)
                    }
                    moneyRow(strings.performance("returnAmount"), money: value.investmentReturn, signed: true)
                    LabeledContent(strings.performance("returnRate")) {
                        FinancialValueText(strings.performanceRate(value.returnRate))
                    }
                    if value.totalDays > 0 {
                        Text(strings.performanceCoverage(value.ratedDays, value.totalDays))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityIdentifier("wealth-report-returns")
        }
    }

    func attributionRows(_ value: WealthReportAnalysis) -> some View {
        VStack(spacing: 0) {
            ForEach(value.drivers.indices, id: \.self) { index in
                let driver = value.drivers[index]
                moneyRow(strings.reportDriver(driver.key), money: driver.money, signed: true)
                    .padding(.vertical, 5)
                    .padding(.horizontal, 6)
                    .alternatingDataRow(index, showsDivider: index < value.drivers.count - 1)
            }
            if let total = value.attributedTotal {
                Divider().padding(.vertical, 4)
                moneyRow(strings.asset("attributedTotal"), money: total, signed: true)
                    .padding(.horizontal, 6)
            }
            if let gap = value.attributionGap, MoneyText.direction(of: gap.amount) != 0 {
                moneyRow(strings.asset("attributionGap"), money: gap, signed: true)
                    .padding(.top, 4)
                    .padding(.horizontal, 6)
            }
        }
    }

    func cashFlowBar(income: Double, spending: Double) -> some View {
        let total = income + spending
        let incomeShare = total > 0 ? income / total : 0
        return GeometryReader { proxy in
            HStack(spacing: 2) {
                if income > 0 {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(palette.chartTone(.success))
                        .frame(width: max(4, (proxy.size.width - (spending > 0 ? 2 : 0)) * incomeShare))
                }
                if spending > 0 {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(palette.chartTone(.loss))
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }

    func moneyRow(_ label: String, money: Money?, signed: Bool = false) -> some View {
        LabeledContent(label) {
            FinancialValueText(reportAmount: money, strings: strings, signed: signed, colorBySign: signed)
        }
    }

    func activityBreakdown(_ value: WealthReportActivity) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                if !value.top.isEmpty {
                    Text(strings.wealthReport("activity.top")).font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    VStack(spacing: 0) {
                        ForEach(value.top.indices, id: \.self) { index in
                            let entry = value.top[index]
                            let name = entry.name.isEmpty ? strings.text(.unavailable) : entry.name
                            LabeledContent {
                                FinancialValueText(reportAmount: entry.money, strings: strings, signed: true, colorBySign: true)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(strings.reportDriver(entry.kind) + " · " + name)
                                    activityLink(entry.activityId, date: entry.date)
                                }
                            }
                            .padding(.vertical, 5)
                            .padding(.horizontal, 6)
                            .alternatingDataRow(index, showsDivider: index < value.top.count - 1)
                        }
                    }
                }
                if !value.accounts.isEmpty {
                    HStack(spacing: 6) {
                        Text(strings.wealthReport("activity.accounts")).font(.subheadline.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        ReportInfoHint(text: strings.wealthReport("activity.refund"), label: strings.wealthReport("about"))
                    }
                    ForEach(value.accounts, id: \.accountId) { account in
                        let name = account.name.isEmpty ? strings.text(.unavailable) : account.name
                        SectionPanel(style: .inset) {
                            VStack(alignment: .leading, spacing: 6) {
                                Button(name) { openAccount(account.accountId) }
                                    .buttonStyle(.link)
                                    .font(.callout.weight(.medium))
                                    .disabled(account.accountId.isEmpty)
                                    .help(strings.wealthReport("viewAccount"))
                                moneyRow(strings.asset("driver.income"), money: account.income)
                                moneyRow(strings.asset("driver.spending"), money: account.expenses)
                            }
                        }
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            Text(strings.wealthReport("activity.details"))
        }
        .disclosureIdentifier("wealth-report-activity")
    }

    func activityLink(_ id: String, date: String) -> some View {
        // The general ledger route falls back to all entries for an invalid day.
        // A report link should only ever point at the identified transaction.
        let zone = displayedTimezone
        let calendar = TimeZone(identifier: zone).map(LedgerCalendar.init(timeZone:))
        return Button(strings.wealthReport("activity", strings.civilDate(date))) {
            openActivity(id, date, zone)
        }
        .buttonStyle(.link)
        .disabled(id.isEmpty || calendar?.day(date) == nil)
    }

    func exchangeList(_ entries: [WealthReportExchange]) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                heading(strings.wealthReport("exchanges"))
                ForEach(entries, id: \.activityId) { entry in
                    SectionPanel(style: .inset) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                CurrencyCodeLabel(code: entry.sold.currency, locale: strings.locale)
                                Image(systemName: "arrow.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                                CurrencyCodeLabel(code: entry.bought.currency, locale: strings.locale)
                                Spacer(minLength: 8)
                                activityLink(entry.activityId, date: entry.date)
                            }
                            .font(.callout.weight(.medium))
                            moneyRow(strings.wealthReport("sold"), money: entry.sold)
                            moneyRow(strings.wealthReport("bought"), money: entry.bought)
                            if let fee = entry.fee { moneyRow(strings.asset("driver.fee"), money: fee) }
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("wealth-report-exchanges")
    }

    var links: some View {
        SectionPanel(style: .inset) {
            VStack(alignment: .leading, spacing: 8) {
                Text(strings.wealthReport("live")).font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { linkButtons }
                    VStack(alignment: .leading, spacing: 6) { linkButtons }
                }
                .buttonStyle(.link)
                .font(.callout)
            }
        }
        .accessibilityIdentifier("wealth-report-links")
    }

    @ViewBuilder var linkButtons: some View {
        Button(strings.wealthReport("currentDay", strings.civilDate(range.to))) { openHistory(range.to, range) }
        if !displayedPeriod.openingDate.isEmpty {
            Button(strings.wealthReport("currentDay", strings.civilDate(displayedPeriod.openingDate))) {
                openHistory(displayedPeriod.openingDate, range)
            }
        }
        Button(strings.asset("periodGaps")) { openMaintenance(nil, range) }
    }

    @ViewBuilder func versionComparison(_ detail: WealthReportDetail) -> some View {
        let options = detail.versions.filter { $0 != detail.version }.sorted(by: >)
        let choice = reading.comparisonVersion.flatMap { options.contains($0) ? $0 : nil }
        if let other = choice ?? options.first {
            let pair = ComparisonRequest(paths: paths, period: detail.period, from: min(other, detail.version),
                                         to: max(other, detail.version))
            let task = ReportReadTask(scope: pair, revision: navigation.revision, retry: comparisonRetry)
            SectionPanel {
                VStack(alignment: .leading, spacing: 12) {
                    ChartHeader(title: strings.wealthReport("compare")) {
                        if options.count > 1 {
                            Picker(strings.wealthReport("compareWith"), selection: Binding(
                                get: { other }, set: { navigation.reading.comparisonVersion = $0 }
                            )) {
                                ForEach(options, id: \.self) { version in
                                    Text(strings.wealthReport("version", strings.count(version))).tag(version)
                                }
                            }
                            .fixedSize()
                            .accessibilityIdentifier("wealth-report-compare-with")
                        }
                    }
                    if let result = comparison.retainedValue(for: pair) {
                        comparisonContent(result)
                    } else if comparison.failed(for: pair, revision: navigation.revision) {
                        InlineErrorBanner(message: strings.wealthReport("loadFailed"), retryTitle: strings.text(.retry)) {
                            comparisonRetry += 1
                        }
                    } else {
                        PanelLoadingState(title: strings.text(.ledgerLoading))
                    }
                }
            }
            .accessibilityIdentifier("wealth-report-differences")
            .task(id: task) {
                await task.load($comparison) {
                    try await WealthReportsClient.compare(paths, detail.period, fromVersion: pair.from, toVersion: pair.to)
                }
            }
        }
    }

    @ViewBuilder func comparisonContent(_ result: WealthReportComparison) -> some View {
        if let code = reading.currency {
            if let value = result.currencies.first(where: { $0.currency == code }) {
                comparisonRows(value, result: result)
            } else {
                Text(strings.wealthReport("currencyAbsent")).foregroundStyle(.secondary)
            }
        } else {
            comparisonRows(result.household, result: result)
            if !result.currencies.isEmpty {
                Divider()
                heading(strings.wealthReport("currencies"))
                VStack(spacing: 0) {
                    ForEach(result.currencies.indices, id: \.self) { index in
                        let value = result.currencies[index]
                        Button {
                            choose(value.currency)
                        } label: {
                            HStack {
                                CurrencyCodeLabel(code: value.currency, locale: strings.locale)
                                Spacer()
                                comparisonDelta(value.closing, currency: value.currency)
                                Image(systemName: "chevron.forward")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.vertical, 7)
                            .padding(.horizontal, 6)
                            .interactiveRow(cornerRadius: 8)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .alternatingDataRow(index, showsDivider: index < result.currencies.count - 1)
                        .accessibilityIdentifier("wealth-report-compare-" + value.currency)
                    }
                }
            }
        }
    }

    func comparisonRows(_ value: WealthReportSeriesComparison, result: WealthReportComparison) -> some View {
        let old = strings.wealthReport("version", strings.count(result.fromVersion))
        let new = strings.wealthReport("version", strings.count(result.toVersion))
        return VStack(alignment: .leading, spacing: 12) {
            if let changes = value.analysisChanges, !changes.isEmpty {
                WealthReportVersionChanges(strings: strings, currency: value.currency, previous: old, latest: new, changes: changes)
                Divider()
            }
            comparisonRow(strings.asset("beginning"), amount: value.opening, before: old, after: new, currency: value.currency)
            comparisonRow(strings.asset("ending"), amount: value.closing, before: old, after: new, currency: value.currency)
            comparisonRow(strings.asset("change"), amount: value.change, before: old, after: new, currency: value.currency, change: true)
            if value.fromGrowthRate != nil || value.toGrowthRate != nil {
                Text(strings.asset("trendChangeRate")).font(.subheadline.weight(.medium))
                    .accessibilityAddTraits(.isHeader)
                LabeledContent(old) { FinancialValueText(strings.performanceRate(value.fromGrowthRate)) }
                LabeledContent(new) { FinancialValueText(strings.performanceRate(value.toGrowthRate)) }
            }
        }
    }

    func comparisonRow(_ title: String, amount: WealthReportAmountComparison,
                               before: String, after: String, currency: String, change: Bool = false) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                Text(title).frame(minWidth: 88, alignment: .leading).fixedSize()
                comparisonCell(before, amount: amount.before, change: change)
                comparisonCell(after, amount: amount.after, change: change)
                VStack(alignment: .leading, spacing: 3) {
                    Text(strings.wealthReport("delta")).font(.caption).foregroundStyle(.secondary)
                    comparisonDelta(amount, currency: currency)
                }
                .fixedSize().frame(minWidth: 112, maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(title).fontWeight(.medium)
                LabeledContent(before) { comparisonAmount(amount.before, change: change) }
                LabeledContent(after) { comparisonAmount(amount.after, change: change) }
                LabeledContent(strings.wealthReport("delta")) { comparisonDelta(amount, currency: currency) }
            }
        }
    }

    func comparisonCell(_ title: String, amount: WealthReportAmount?, change: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            comparisonAmount(amount, change: change)
        }
        .fixedSize().frame(minWidth: 112, maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder func comparisonAmount(_ amount: WealthReportAmount?, change: Bool) -> some View {
        if let amount {
            WealthReportValue(amount: amount, strings: strings, change: change)
        } else {
            Text(strings.wealthReport("absent")).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder func comparisonDelta(_ amount: WealthReportAmountComparison, currency: String) -> some View {
        if amount.status == "comparable", let delta = amount.delta {
            FinancialValueText(reportAmount: Money(amount: delta, currency: currency), strings: strings, signed: true, colorBySign: true)
        } else {
            let key: String = switch amount.status {
            case "added", "removed", "resolved", "incomplete", "estimated", "incompatible": amount.status
            default: "incompatible"
            }
            let tone: ProductTone = key == "resolved" ? .success : (key == "incomplete" || key == "estimated" ? .warning : .neutral)
            let symbol = key == "resolved" ? "checkmark.circle.fill" : (tone == .warning ? "exclamationmark.circle" : "info.circle")
            StatusBadge(label: strings.wealthReport("difference." + key), symbol: symbol, tone: tone)
                .font(.caption)
        }
    }

    @ViewBuilder func evidence(_ balances: WealthReportBalances) -> some View {
        let sources = balances.sources.filter { source in
            reading.currency == nil || source.currency.isEmpty || source.currency == reading.currency
        }
        if !sources.isEmpty {
            let page = min(reading.sourcePage, max(0, (sources.count - 1) / 15))
            let issues = sources.filter { !$0.reason.isEmpty }
            let ordered = issues + sources.filter { $0.reason.isEmpty }
            let visible = Array(ordered.dropFirst(page * 15).prefix(15))
            SectionPanel {
                DisclosureGroup(isExpanded: $navigation.reading.sourcesOpen) {
                    VStack(spacing: 0) {
                        ForEach(visible.indices, id: \.self) { index in
                            source(visible[index], base: balances.household.currency)
                                .padding(.horizontal, 4)
                                .alternatingDataRow(index, showsDivider: index < visible.count - 1)
                        }
                        if sources.count > 15 {
                            ChecksPager(strings: strings, previous: page > 0, next: (page + 1) * 15 < sources.count,
                                        pageNumber: page + 1, moveBack: { navigation.reading.sourcePage = page - 1 },
                                        moveForward: { navigation.reading.sourcePage = page + 1 })
                                .padding(.top, 8)
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    HStack(spacing: 8) {
                        heading(strings.wealthReport("evidenceTitle"))
                        Text(strings.count(sources.count))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if !issues.isEmpty {
                            StatusBadge(label: strings.wealthReport("toCheck", strings.count(issues.count)),
                                        symbol: "exclamationmark.triangle", tone: .warning)
                                .font(.caption)
                        }
                    }
                }
                .disclosureIdentifier("wealth-report-evidence")
            }
        }
    }

    func source(_ item: WealthReportBalanceSource, base: String) -> some View {
        let label = [item.accountName, item.instrumentName].filter { !$0.isEmpty }.joined(separator: " · ")
        let date = strings.civilDate(item.date)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(item.opening ? strings.wealthReport("opening", date) : date)
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if !item.role.isEmpty {
                    Text(strings.text(item.role == "liability" ? .liabilities : .assets))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if item.estimated {
                    StatusBadge(label: strings.text(.provisional), symbol: "clock", tone: .warning, style: .inline)
                        .font(.caption)
                }
            }
            if !label.isEmpty { Text(label).fontWeight(.medium) }
            if !item.currency.isEmpty {
                let native = item.nativeAmount.isEmpty ? nil : Money(amount: item.nativeAmount, currency: item.currency)
                LabeledContent {
                    FinancialValueText(reportAmount: native, strings: strings, signed: false)
                } label: {
                    CurrencyCodeLabel(code: item.currency, locale: strings.locale)
                }
                if item.currency != base {
                    let translated = item.baseAmount.isEmpty ? nil : Money(amount: item.baseAmount, currency: base)
                    moneyRow(strings.wealthReport("translated", base), money: translated)
                }
            }
            if !item.priceDate.isEmpty {
                Text(strings.wealthReport("priceDate", strings.civilDate(item.priceDate)))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !item.fxDate.isEmpty {
                Text(strings.wealthReport("fxDate", strings.civilDate(item.fxDate)))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !item.reason.isEmpty {
                HStack(spacing: 10) {
                    StatusBadge(label: reason(item.reason), symbol: "exclamationmark.triangle", tone: .warning, style: .inline)
                        .font(.caption)
                    Button(strings.wealthReport("checkDate", date)) {
                        openMaintenance(target(item, base: base), .init(from: item.date, to: item.date))
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
            if !item.accountId.isEmpty {
                Button(strings.wealthReport("viewAccount")) { openAccount(item.accountId) }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
        .padding(.vertical, 6)
    }

    func target(_ item: WealthReportBalanceSource, base: String) -> MarketTarget? {
        if item.reason == "fx_rate", !item.currency.isEmpty, item.currency != base {
            return .fx(item.currency, base)
        }
        if item.reason == "instrument_price", !item.instrumentId.isEmpty { return .instrument(item.instrumentId) }
        return nil
    }

    func reason(_ code: String) -> String {
        switch code {
        case "fx_rate": strings.maintenance("issue.missing_fx_history")
        case "instrument_price": strings.maintenance("issue.missing_instrument_history")
        case "account_value": strings.maintenance("issue.missing_account_value")
        case "snapshot": strings.maintenance("issue.snapshot_missing")
        case "unknown_currency": strings.wealthReport("unknownCurrency")
        case "holding_amount": strings.wealthReport("holdingAmount")
        default: strings.wealthReport("verify")
        }
    }
}
