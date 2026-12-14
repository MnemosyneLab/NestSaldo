import SwiftUI

struct WealthReportValue: View {
    let amount: WealthReportAmount?
    let strings: AppLocalization
    var change = false
    var role = FinancialAmountRole.rowMedium
    var colorBySign = true

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            FinancialValueText(reportAmount: amount?.money, strings: strings, signed: change, role: role,
                               colorBySign: change && colorBySign)
                .textSelection(.enabled)
            if amount?.status == "partial" {
                Text(change ? strings.wealthReport("comparable") : strings.text(.knownAmount))
                    .font(.caption).financialValueTone(.warning)
            } else if amount?.money == nil {
                Text(strings.text(.unavailable)).font(.caption).foregroundStyle(.secondary)
            }
            if amount?.estimated == true {
                Text(strings.text(.provisional)).font(.caption).financialValueTone(.warning)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private extension WealthReportBalance {
    func value(_ metric: WealthHistoryMetric) -> WealthReportAmount {
        switch metric {
        case .netWorth: netWorth
        case .assets: assets
        case .liabilities: liabilities
        }
    }
}

private extension WealthHistoryMetric {
    var reportTitle: AppText {
        switch self {
        case .netWorth: .netWorth
        case .assets: .assets
        case .liabilities: .liabilities
        }
    }
}

struct WealthReportReadingView: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    let list: WealthReportList
    let row: WealthReportRow
    let weekStart: String
    @ObservedObject var navigation: WealthReportsNavigation
    let series: [WealthReportRow]
    let openHistory: (String, WealthHistoryRange) -> Void
    let openChanges: (AssetChangesQuery) -> Void
    let openReturns: (ReturnAnalysisNavigation.Handoff) -> Void
    let openActivity: (String?, String?, String?) -> Void
    let openAccount: (String) -> Void
    let openMaintenance: (MarketTarget?, WealthHistoryRange?) -> Void

    private struct Request: Equatable {
        let paths: LedgerPaths
        let period: WealthReportPeriod
        let version: Int
    }

    private struct ComparisonRequest: Equatable {
        let paths: LedgerPaths
        let period: WealthReportPeriod
        let from, to: Int
    }

    @State private var read = KeyedRead<Request, Int, WealthReportDetail>()
    @State private var comparison = KeyedRead<ComparisonRequest, Int, WealthReportComparison>()

    private var reading: WealthReportsNavigation.Reading { navigation.reading }
    private var period: WealthReportPeriod { row.period }
    private var request: Request {
        Request(paths: paths, period: period, version: reading.version(for: row))
    }
    private var displayedPeriod: WealthReportPeriod { read.retainedValue(for: request)?.period ?? period }
    private var range: WealthHistoryRange { .init(from: displayedPeriod.from, to: displayedPeriod.to) }
    private var query: AssetChangesQuery {
        var value = AssetChangesQuery(from: range.from, to: range.to)
        if let currency = reading.currency {
            value.currency = currency
            value.valuation = "native"
        }
        return value
    }

    var body: some View {
        let task = ReportReadTask(scope: request, revision: navigation.revision, retry: 0)
        let result = read.retainedValue(for: request)
        let failed = read.failed(for: request, revision: navigation.revision)
        let impact = verification(result)
        if let impact {
            let version = strings.wealthReport("version", strings.count(row.version))
            SemanticBanner(message: version + " · " + strings.wealthReport("stale"),
                           detail: strings.wealthReport("recheck", impact.label(strings)),
                           tone: .warning, symbol: "clock.arrow.circlepath",
                           actionTitle: strings.wealthReport("update"), actionID: "wealth-report-update",
                           action: regenerate)
                .disabled(navigation.busy)
                .padding(.horizontal, MainPageLayout.inset)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("wealth-report-verification")
        }
        MaintenancePageScroll(offset: $navigation.detailOffset, accessibilityID: "wealth-report-detail") {
            VStack(alignment: .leading, spacing: 14) {
                header(result, needsUpdate: impact != nil)
                if !period.available {
                    PanelEmptyState(title: strings.wealthReport("noClosed"), symbol: "calendar")
                } else if row.canCreate && navigation.isGenerating(period) {
                    PanelLoadingState(title: strings.text(.ledgerLoading))
                } else if row.canCreate {
                    SectionPanel {
                        PanelEmptyState(title: strings.wealthReport("missing"), symbol: "doc.badge.plus",
                                        detail: strings.wealthReport("createHint"))
                    }
                } else {
                    if failed {
                        InlineErrorBanner(message: strings.wealthReport("loadFailed"), retryTitle: strings.text(.retry)) {
                            navigation.revision += 1
                        }
                    }
                    if let result {
                        contents(result)
                    } else if !failed {
                        PanelLoadingState(title: strings.text(.ledgerLoading))
                    }
                }
            }
        }
        .id(result != nil)
        .task(id: task) {
            guard task.scope.period.available, task.scope.period.preview || task.scope.version > 0 else { return }
            await task.load($read) {
                if task.scope.period.preview {
                    return try await WealthReportsClient.generate(paths, task.scope.period)
                }
                return try await WealthReportsClient.read(paths, task.scope.period, version: task.scope.version)
            }
        }
    }

    private func header(_ detail: WealthReportDetail?, needsUpdate: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ChartHeader(title: strings.wealthReport(period.kind) + " · " + (detail?.householdName ?? list.householdName),
                        subtitle: strings.reportRange(detail?.period ?? period) + " · " + (detail?.timezone ?? list.timezone)) {
                periodControls(needsUpdate: needsUpdate)
            }
            if period.preview {
                if period.available {
                    Text(strings.wealthReport("asOf", strings.civilDate(period.to)))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if period.from > period.start {
                Text(strings.wealthReport("sinceOpening")).font(.caption).foregroundStyle(.secondary)
            }
            if let detail {
                if !detail.generatedAt.isEmpty {
                    Text(strings.wealthReport("generatedAt", strings.historyTime(detail.generatedAt, timezone: detail.timezone)))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if !detail.verifiedAt.isEmpty, detail.verifiedAt != detail.generatedAt, detail.version == row.version {
                    Text(strings.wealthReport("verifiedAt", strings.historyTime(detail.verifiedAt, timezone: detail.timezone)))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if !period.preview && (detail.versions.count > 1 || detail.version != row.version || detail.staleReason == "history") {
                    versions(detail)
                }
            }
        }
    }

    private func verification(_ detail: WealthReportDetail?) -> WealthReportVerification? {
        guard request.version == row.version, row.version > 0 else { return nil }
        if let detail {
            guard detail.version == row.version, detail.staleReason != "history" else { return nil }
            if detail.stale {
                return WealthReportVerification(reason: detail.staleReason, from: detail.staleFrom)
            }
        }
        return row.stale ? row.verification : nil
    }

    private func regenerate() {
        navigation.generate([period], paths: paths, single: true, comparingTo: row.version > 0 ? row.version : nil)
    }

    private func periodControls(needsUpdate: Bool) -> some View {
        HStack(spacing: 6) {
            if let index = series.firstIndex(where: { $0.period.id == period.id }) {
                step(index + 1, previous: true)
                step(index - 1, previous: false)
            }
            if reading.pinnedVersion != nil {
                Button(strings.wealthReport("viewLatest")) { navigation.reading.followLatest() }
                    .accessibilityIdentifier("wealth-report-view-latest")
            } else if period.available && !needsUpdate {
                Button(strings.wealthReport(period.preview ? "refreshPreview" : row.version > 0 ? "regenerate" : "create")) {
                    if period.preview { navigation.revision += 1 }
                    else { regenerate() }
                }
                .disabled(navigation.busy)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("wealth-report-generate")
            }
        }
    }

    private func step(_ index: Int, previous: Bool) -> some View {
        let label = strings.catalog(previous ? "catalog.inputPreviousPeriod" : "catalog.inputNextPeriod")
        return Button {
            if series.indices.contains(index) { navigation.step(to: series[index]) }
        } label: {
            Label(label, systemImage: previous ? "chevron.backward" : "chevron.forward")
        }
        .labelStyle(.iconOnly)
        .help(label)
        .disabled(!series.indices.contains(index))
        .accessibilityIdentifier(previous ? "wealth-report-previous" : "wealth-report-next")
    }

    private func versions(_ detail: WealthReportDetail) -> some View {
        let choices = detail.versions.sorted(by: >)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker(strings.wealthReport("versions"), selection: Binding(
                    get: { detail.version },
                    set: { navigation.reading.selectVersion($0, latest: choices.first ?? row.version) }
                )) {
                    ForEach(choices, id: \.self) { version in
                        Text(strings.wealthReport("version", strings.count(version))).tag(version)
                    }
                }
                .fixedSize()
                .accessibilityIdentifier("wealth-report-version")
                if choices.count > 1 {
                    Toggle(strings.wealthReport("compare"), isOn: $navigation.reading.compare)
                        .toggleStyle(.button)
                        .accessibilityIdentifier("wealth-report-compare")
                }
            }
            Text(strings.wealthReport("retention")).font(.caption).foregroundStyle(.secondary)
            if detail.version != row.version || detail.staleReason == "history" {
                Text(strings.wealthReport("historical")).font(.callout).financialValueTone(.warning)
            }
        }
    }

    private func contents(_ result: WealthReportDetail) -> some View {
        let balances = result.balances
        let selected = selectedSeries(in: balances)
        let selectedAnalysis = result.analysis(for: reading.currency)
        // The exchange log carries the original amounts on both sides, even on older reports.
        let exchanges = selectedAnalysis?.exchanges ?? result.analysis.exchanges.filter { entry in
            guard let code = reading.currency else { return true }
            return entry.sold.currency == code || entry.bought.currency == code || entry.fee?.currency == code
        }
        return VStack(alignment: .leading, spacing: 14) {
            currencyMenu(balances)
            if let selected {
                summary(selected, analysis: selectedAnalysis)
            } else {
                PanelEmptyState(title: strings.wealthReport("currencyAbsent"), symbol: "creditcard")
            }
            if reading.compare { versionComparison(result) }
            if let selected {
                if let comparisons = result.periodComparisons {
                    WealthReportPeriodComparisons(strings: strings, period: result.period, currency: selected.currency,
                                                  native: reading.currency != nil, comparisons: comparisons)
                }
                trend(selected)
                if reading.currency == nil, result.highlights != nil || result.monthlyHistory != nil {
                    WealthReportInsights(strings: strings, period: result.period, highlights: result.highlights,
                                         monthlyHistory: result.monthlyHistory, openDay: { openHistory($0, range) })
                }
                topics(result, currency: selected.currency)
                if reading.currency == nil, !balances.currencies.isEmpty { currencyList(balances) }
                if let selectedAnalysis {
                    if let code = reading.currency, balances.sources.contains(where: {
                        $0.currency == code && $0.reason == "fx_rate"
                    }) {
                        Text(strings.wealthReport("nativeFXGap"))
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    analysis(selectedAnalysis)
                } else {
                    Text(strings.wealthReport("nativeUnavailable")).font(.callout).foregroundStyle(.secondary)
                    Button(strings.wealthReport("viewChanges")) { openChanges(query) }.buttonStyle(.link)
                }
                if !exchanges.isEmpty { exchangeList(exchanges) }
                evidence(balances)
                links
            }
        }
    }

    private func topics(_ result: WealthReportDetail, currency: String) -> some View {
        WealthReportTopics(strings: strings, detail: result, currency: currency, household: reading.currency == nil,
                           state: $navigation.reading.topics, activityLink: activityLink, openAccount: openAccount,
                           openDay: { openHistory($0, range) }, openChanges: { openChanges(query) },
                           checkFX: { code, day in
                               openMaintenance(.fx(code, list.baseCurrency), .init(from: day, to: day))
                           })
    }

    private func selectedSeries(in balances: WealthReportBalances) -> WealthReportSeries? {
        guard let code = reading.currency else { return balances.household }
        return balances.currencies.first { $0.currency == code }
    }

    private func choose(_ code: String?) {
        navigation.reading.currency = code
        navigation.reading.sourcePage = 0
        navigation.detailOffset = 0
    }

    private func currencyMenu(_ balances: WealthReportBalances) -> some View {
        Menu {
            Button(strings.wealthReport("household", balances.household.currency)) { choose(nil) }
            Divider()
            ForEach(balances.currencies, id: \.currency) { item in
                Button { choose(item.currency) } label: {
                    Text(strings.wealthReport("only", CurrencyBadge.spokenLabel(item.currency, locale: strings.locale)))
                }
            }
        } label: {
            HStack {
                CurrencyBadge(code: reading.currency ?? balances.household.currency)
                Text(reading.currency.map { strings.wealthReport("only", $0) }
                     ?? strings.wealthReport("household", balances.household.currency))
            }
        }
        .fixedSize()
        .accessibilityIdentifier("wealth-report-currency")
    }

    private func summary(_ item: WealthReportSeries, analysis: WealthReportAnalysis?) -> some View {
        SectionPanel(style: .prominent) {
            VStack(alignment: .leading, spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 28) {
                        headline(strings.text(.netWorth), amount: item.closing.netWorth, change: false)
                        headline(strings.asset("change"), amount: item.change.netWorth, change: true)
                    }.fixedSize()
                    VStack(alignment: .leading, spacing: 10) {
                        headline(strings.text(.netWorth), amount: item.closing.netWorth, change: false)
                        headline(strings.asset("change"), amount: item.change.netWorth, change: true)
                    }
                }
                if let rate = item.growthRate {
                    Text(strings.wealthReport("growth", strings.performanceRate(rate)))
                        .font(.callout.monospacedDigit())
                        .accessibilityIdentifier("wealth-report-growth")
                }
                if let facts = analysis?.summary, let summary = strings.reportSummary(facts, currency: item.currency) {
                    Text(summary)
                        .font(.body).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("wealth-report-summary-text")
                }
                Divider()
                let opening = displayedPeriod.openingBasis == "starting_point" ? strings.asset("startingPoint") : strings.civilDate(displayedPeriod.openingDate)
                Text(strings.wealthReport("boundaries", opening, strings.civilDate(item.closing.date)))
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(WealthHistoryMetric.allCases) { metric in
                    balanceRow(strings.text(metric.reportTitle), item: item, metric: metric)
                }
            }
        }
        .accessibilityIdentifier("wealth-report-summary")
    }

    private func headline(_ title: String, amount: WealthReportAmount, change: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            WealthReportValue(amount: amount, strings: strings, change: change, role: change ? .title3 : .title2)
        }
    }

    private func balanceRow(_ title: String, item: WealthReportSeries, metric: WealthHistoryMetric) -> some View {
        let opening = item.opening.value(metric)
        let closing = item.closing.value(metric)
        let change = item.change.value(metric)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                Text(title).frame(minWidth: 88, alignment: .leading).fixedSize()
                balanceCell(strings.asset("beginning"), amount: opening)
                balanceCell(strings.asset("ending"), amount: closing)
                balanceCell(strings.asset("change"), amount: change, change: true)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(title).fontWeight(.medium)
                labeledAmount(strings.asset("beginning"), amount: opening)
                labeledAmount(strings.asset("ending"), amount: closing)
                labeledAmount(strings.asset("change"), amount: change, change: true)
            }
        }
    }

    private func balanceCell(_ title: String, amount: WealthReportAmount, change: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            WealthReportValue(amount: amount, strings: strings, change: change)
        }
        .fixedSize().frame(minWidth: 112, maxWidth: .infinity, alignment: .leading)
    }

    private func labeledAmount(_ title: String, amount: WealthReportAmount, change: Bool = false) -> some View {
        LabeledContent(title) {
            WealthReportValue(amount: amount, strings: strings, change: change)
        }
    }

    private func currencyList(_ balances: WealthReportBalances) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                heading(strings.wealthReport("currencies"))
                Text(strings.wealthReport("nativeHint")).font(.callout).foregroundStyle(.secondary)
                ForEach(balances.currencies, id: \.currency) { item in
                    Button {
                        choose(item.currency)
                    } label: {
                        HStack {
                            CurrencyBadge(code: item.currency)
                            balanceRow(item.currency, item: item, metric: .netWorth)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.forward").foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 4)
                        .interactiveRow(cornerRadius: 8)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(CurrencyBadge.spokenLabel(item.currency, locale: strings.locale))
                    .accessibilityIdentifier("wealth-report-native-" + item.currency)
                }
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
    }

    private func trend(_ item: WealthReportSeries) -> some View {
        let metric = reading.metric
        let label = strings.text(metric.reportTitle)
        let daily = DailyChartPoint.make(item.trend.map { balance in
            let amount = balance.value(metric)
            let state: ChartValueState = switch amount.status {
            case "ok": amount.estimated ? .provisional : .verified
            case "partial": .knownSubtotal
            default: .missing
            }
            return .init(day: balance.date, amount: amount.money, state: state)
        })
        let points = plottedPoints(daily)
        let interval = period.kind == "year" ? "month" : period.kind == "quarter" ? "week" : "day"
        let subtitle = item.currency + " · " + strings.asset("interval." + interval)
        let controls = GlassSegmentedPicker(title: strings.history("trendMetric"), selection: $navigation.reading.metric,
                                            options: WealthHistoryMetric.allCases, accessibilityID: "wealth-report-metric") {
            strings.text($0.reportTitle)
        }
        return ChartPanel(title: strings.wealthReport("trend"), subtitle: subtitle, rows: daily.map(\.row), strings: strings,
                          suppliedSelection: $navigation.reading.selectedDay, suppliedDisclosure: $navigation.reading.trendTable,
                          rowLabel: { strings.civilDate($0.id) }, itemHeading: strings.text(.chartDate), amountHeading: label,
                          headerControls: AnyView(controls)) { selection in
            if let first = daily.first?.date, let last = daily.last?.date,
               points.contains(where: { $0.row.coordinate != nil }) {
                let end = last > first ? last : ChartCivilDay.calendar.date(byAdding: .day, value: 1, to: last) ?? last
                DailyTrendChart(points: points, dates: first...end, valueTitle: label,
                                accessibilityTitle: label + " · " + item.currency, strings: strings,
                                selection: selection, accessibilityID: "wealth-report-trend",
                                groupedDates: interval != "day",
                                connections: DailyChartConnection.make(daily: daily, shown: points))
            } else {
                PanelEmptyState(title: strings.asset("trendNoValues"), symbol: "chart.xyaxis.line")
            }
            if daily.contains(where: { $0.row.coordinate == nil }) {
                Text(strings.history("trendMissing")).font(.caption).foregroundStyle(.secondary)
            }
            if let selected = selection.wrappedValue {
                Button(strings.wealthReport("currentDay", strings.civilDate(selected))) { openHistory(selected, range) }
                    .buttonStyle(.link)
            }
        }
    }

    // Group display points only. The table and gap detection retain every day supplied by Go.
    private func plottedPoints(_ daily: [DailyChartPoint]) -> [DailyChartPoint] {
        guard period.kind == "year" || period.kind == "quarter" else { return daily }
        var calendar = ChartCivilDay.calendar
        calendar.firstWeekday = weekStart == "sunday" ? 1 : 2
        let unit: Calendar.Component = period.kind == "year" ? .month : .weekOfYear
        return daily.enumerated().compactMap { index, point in
            if index + 1 == daily.count { return point }
            return calendar.isDate(point.date, equalTo: daily[index + 1].date, toGranularity: unit) ? nil : point
        }
    }

    private func analysis(_ value: WealthReportAnalysis) -> some View {
        let scopeChanged = value.summary?.contains { $0.key == "scope" } == true
        return VStack(alignment: .leading, spacing: 14) {
            SectionPanel {
                VStack(alignment: .leading, spacing: 10) {
                    let subtitle = scopeChanged ? strings.wealthReport("scopeChanged") : strings.asset("status." + value.status)
                    ChartHeader(title: strings.asset("attribution"), subtitle: subtitle) {
                        Button(strings.wealthReport("viewChanges")) { openChanges(query) }
                            .buttonStyle(.link)
                    }
                    if value.drivers.isEmpty {
                        Text(strings.asset("noDrivers")).foregroundStyle(.secondary)
                    }
                    ForEach(value.drivers, id: \.key) { driver in
                        let name = strings.reportDriver(driver.key)
                        moneyRow(name, money: driver.money, signed: true)
                    }
                    if let total = value.attributedTotal {
                        Divider()
                        moneyRow(strings.asset("attributedTotal"), money: total, signed: true)
                    }
                    if let gap = value.attributionGap, MoneyText.direction(of: gap.amount) != 0 {
                        moneyRow(strings.asset("attributionGap"), money: gap, signed: true)
                            .accessibilityIdentifier("wealth-report-attribution-gap")
                        Text(strings.asset("attributionGapHint"))
                            .font(.callout).financialValueTone(.warning)
                    }
                    if value.residualIssueCount > 0 {
                        Text(strings.asset("residualCount", strings.count(value.residualIssueCount)))
                            .font(.callout).financialValueTone(.warning)
                    }
                }
            }
            SectionPanel {
                VStack(alignment: .leading, spacing: 10) {
                    heading(strings.wealthReport("cashFlow"))
                    if value.status != "ok" {
                        Text(strings.wealthReport(scopeChanged ? "summary.scope" : "partialCashFlow"))
                            .font(.callout).financialValueTone(.warning)
                    }
                    moneyRow(strings.asset("driver.income"), money: value.income)
                    moneyRow(strings.asset("driver.spending"), money: value.expenses)
                    moneyRow(strings.wealthReport("savings"), money: value.savings, signed: true)
                    if let rate = value.savingsRate {
                        LabeledContent(strings.wealthReport("savingsRate")) {
                            FinancialValueText(MoneyText.ratio(rate, strings: strings))
                        }
                    }
                    if let activity = value.activity, !activity.accounts.isEmpty || !activity.top.isEmpty {
                        activityBreakdown(activity)
                    }
                    Divider()
                    ChartHeader(title: strings.text(.returnAnalysis), subtitle: strings.asset("cashIncluded")) {
                        Button(strings.wealthReport("viewReturns")) { openReturns(.init(query: query)) }.buttonStyle(.link)
                    }
                    moneyRow(strings.performance("returnAmount"), money: value.investmentReturn, signed: true)
                    if scopeChanged {
                        Text(strings.wealthReport("scopeChanged")).font(.caption).financialValueTone(.warning)
                    } else if value.returnStatus != "ok" {
                        Text(strings.performance("status." + value.returnStatus)).font(.caption).financialValueTone(.warning)
                    }
                    LabeledContent(strings.performance("returnRate")) {
                        FinancialValueText(strings.performanceRate(value.returnRate))
                    }
                    if value.totalDays > 0 {
                        Text(strings.performanceCoverage(value.ratedDays, value.totalDays))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func moneyRow(_ label: String, money: Money?, signed: Bool = false) -> some View {
        LabeledContent(label) {
            FinancialValueText(reportAmount: money, strings: strings, signed: signed, colorBySign: signed)
        }
    }

    private func activityBreakdown(_ value: WealthReportActivity) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                if !value.top.isEmpty {
                    Text(strings.wealthReport("activity.top")).font(.subheadline.weight(.semibold))
                    ForEach(value.top.indices, id: \.self) { index in
                        let entry = value.top[index]
                        let name = entry.name.isEmpty ? entry.accountId : entry.name
                        LabeledContent {
                            FinancialValueText(reportAmount: entry.money, strings: strings, signed: true, colorBySign: true)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(strings.reportDriver(entry.kind) + " · " + name)
                                activityLink(entry.activityId, date: entry.date)
                            }
                        }
                    }
                }
                if !value.accounts.isEmpty {
                    Text(strings.wealthReport("activity.accounts")).font(.subheadline.weight(.semibold))
                    Text(strings.wealthReport("activity.refund")).font(.caption).foregroundStyle(.secondary)
                    ForEach(value.accounts, id: \.accountId) { account in
                        let name = account.name.isEmpty ? account.accountId : account.name
                        Button(name) { openAccount(account.accountId) }
                            .buttonStyle(.link)
                            .disabled(account.accountId.isEmpty)
                            .help(strings.wealthReport("viewAccount"))
                        moneyRow(strings.asset("driver.income"), money: account.income)
                        moneyRow(strings.asset("driver.spending"), money: account.expenses)
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            Text(strings.wealthReport("activity.details"))
        }
        .disclosureIdentifier("wealth-report-activity")
    }

    private func activityLink(_ id: String, date: String) -> some View {
        // The general ledger route falls back to all entries for an invalid day.
        // A report link should only ever point at the identified transaction.
        let calendar = TimeZone(identifier: list.timezone).map(LedgerCalendar.init(timeZone:))
        return Button(strings.wealthReport("activity", strings.civilDate(date))) {
            openActivity(id, date, list.timezone)
        }
        .buttonStyle(.link)
        .disabled(id.isEmpty || calendar?.day(date) == nil)
    }

    private func exchangeList(_ entries: [WealthReportExchange]) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                heading(strings.wealthReport("exchanges"))
                ForEach(entries, id: \.activityId) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        activityLink(entry.activityId, date: entry.date)
                        moneyRow(strings.wealthReport("sold"), money: entry.sold)
                        moneyRow(strings.wealthReport("bought"), money: entry.bought)
                        if let fee = entry.fee { moneyRow(strings.asset("driver.fee"), money: fee) }
                    }
                }
            }
        }
    }

    private var links: some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                heading(strings.wealthReport("live"))
                Text(strings.wealthReport("liveHint")).font(.callout).foregroundStyle(.secondary)
                Button(strings.wealthReport("currentDay", strings.civilDate(range.to))) { openHistory(range.to, range) }
                if !displayedPeriod.openingDate.isEmpty {
                    Button(strings.wealthReport("currentDay", strings.civilDate(displayedPeriod.openingDate))) {
                        openHistory(displayedPeriod.openingDate, range)
                    }
                }
                Button(strings.asset("periodGaps")) { openMaintenance(nil, range) }
            }
            .buttonStyle(.link)
        }
    }

    @ViewBuilder private func versionComparison(_ detail: WealthReportDetail) -> some View {
        let options = detail.versions.filter { $0 != detail.version }.sorted(by: >)
        let choice = reading.comparisonVersion.flatMap { options.contains($0) ? $0 : nil }
        if let other = choice ?? options.first {
            let pair = ComparisonRequest(paths: paths, period: detail.period, from: min(other, detail.version),
                                         to: max(other, detail.version))
            let task = ReportReadTask(scope: pair, revision: navigation.revision, retry: 0)
            SectionPanel {
                VStack(alignment: .leading, spacing: 12) {
                    ChartHeader(title: strings.wealthReport("compare"), subtitle: strings.wealthReport("compareHint")) {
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
                            navigation.revision += 1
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

    @ViewBuilder private func comparisonContent(_ result: WealthReportComparison) -> some View {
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
                ForEach(result.currencies, id: \.currency) { value in
                    Button {
                        choose(value.currency)
                    } label: {
                        HStack {
                            CurrencyCodeLabel(code: value.currency, locale: strings.locale)
                            Spacer()
                            comparisonDelta(value.closing, currency: value.currency)
                            Image(systemName: "chevron.forward").foregroundStyle(.secondary)
                        }
                        .padding(6)
                        .interactiveRow(cornerRadius: 8)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("wealth-report-compare-" + value.currency)
                }
                Text(strings.wealthReport("currencyCompareHint")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func comparisonRows(_ value: WealthReportSeriesComparison, result: WealthReportComparison) -> some View {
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
                LabeledContent(old, value: strings.performanceRate(value.fromGrowthRate))
                LabeledContent(new, value: strings.performanceRate(value.toGrowthRate))
            }
        }
    }

    private func comparisonRow(_ title: String, amount: WealthReportAmountComparison,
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

    private func comparisonCell(_ title: String, amount: WealthReportAmount?, change: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            comparisonAmount(amount, change: change)
        }
        .fixedSize().frame(minWidth: 112, maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func comparisonAmount(_ amount: WealthReportAmount?, change: Bool) -> some View {
        if let amount {
            WealthReportValue(amount: amount, strings: strings, change: change)
        } else {
            Text(strings.wealthReport("absent")).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func comparisonDelta(_ amount: WealthReportAmountComparison, currency: String) -> some View {
        if amount.status == "comparable", let delta = amount.delta {
            FinancialValueText(reportAmount: Money(amount: delta, currency: currency), strings: strings, signed: true, colorBySign: true)
        } else {
            let key: String = switch amount.status {
            case "added", "removed", "resolved", "incomplete", "estimated", "incompatible": amount.status
            default: "incompatible"
            }
            Text(strings.wealthReport("difference." + key))
                .font(.callout).financialValueTone(key == "resolved" ? .success : .neutral)
        }
    }

    private func evidence(_ balances: WealthReportBalances) -> some View {
        let sources = balances.sources.filter { source in
            reading.currency == nil || source.currency.isEmpty || source.currency == reading.currency
        }
        let page = min(reading.sourcePage, max(0, (sources.count - 1) / 15))
        let issues = sources.filter { !$0.reason.isEmpty }
        return SectionPanel {
            DisclosureGroup(isExpanded: $navigation.reading.sourcesOpen) {
                if sources.isEmpty {
                    Text(strings.text(.unavailable)).foregroundStyle(.secondary)
                } else {
                    let ordered = issues + sources.filter { $0.reason.isEmpty }
                    ForEach(Array(ordered.enumerated().dropFirst(page * 15).prefix(15)), id: \.offset) { _, item in
                        source(item, base: balances.household.currency)
                        Divider().opacity(0.5)
                    }
                    if sources.count > 15 {
                        ChecksPager(strings: strings, previous: page > 0, next: (page + 1) * 15 < sources.count,
                                    pageNumber: page + 1, moveBack: { navigation.reading.sourcePage = page - 1 },
                                    moveForward: { navigation.reading.sourcePage = page + 1 })
                    }
                }
            } label: {
                heading(strings.wealthReport("evidence", strings.count(sources.count), strings.count(issues.count)))
            }
            .disclosureIdentifier("wealth-report-evidence")
        }
    }

    private func source(_ item: WealthReportBalanceSource, base: String) -> some View {
        let account = item.accountName.isEmpty ? item.accountId : item.accountName
        let instrument = item.instrumentName.isEmpty ? item.instrumentId : item.instrumentName
        let label = [account, instrument].filter { !$0.isEmpty }.joined(separator: " · ")
        let date = strings.civilDate(item.date)
        return VStack(alignment: .leading, spacing: 5) {
            Text(item.opening ? strings.wealthReport("opening", date) : date)
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if !label.isEmpty { Text(label).fontWeight(.medium) }
            if !item.role.isEmpty { Text(strings.text(item.role == "liability" ? .liabilities : .assets)).font(.caption) }
            if !item.currency.isEmpty {
                let native = item.nativeAmount.isEmpty ? nil : Money(amount: item.nativeAmount, currency: item.currency)
                moneyRow(strings.wealthReport("only", item.currency), money: native)
                if item.currency != base {
                    let translated = item.baseAmount.isEmpty ? nil : Money(amount: item.baseAmount, currency: base)
                    moneyRow(strings.wealthReport("translated", base), money: translated)
                }
            }
            if !item.priceDate.isEmpty {
                Text(strings.wealthReport("priceDate", strings.civilDate(item.priceDate))).font(.caption).help(item.priceId)
            }
            if !item.fxDate.isEmpty {
                Text(strings.wealthReport("fxDate", strings.civilDate(item.fxDate))).font(.caption).help(item.fxId)
            }
            if item.estimated { Text(strings.text(.provisional)).font(.caption).financialValueTone(.warning) }
            if !item.reason.isEmpty {
                Text(reason(item.reason)).financialValueTone(.warning)
                Button(strings.wealthReport("checkDate", date)) {
                    openMaintenance(target(item, base: base), .init(from: item.date, to: item.date))
                }
                .buttonStyle(.link)
            }
            if !item.accountId.isEmpty {
                Button(strings.wealthReport("viewAccount")) { openAccount(item.accountId) }.buttonStyle(.link)
            }
        }
        .padding(.vertical, 5)
    }

    private func target(_ item: WealthReportBalanceSource, base: String) -> MarketTarget? {
        if item.reason == "fx_rate", !item.currency.isEmpty, item.currency != base {
            return .fx(item.currency, base)
        }
        if item.reason == "instrument_price", !item.instrumentId.isEmpty { return .instrument(item.instrumentId) }
        return nil
    }

    private func reason(_ code: String) -> String {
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
