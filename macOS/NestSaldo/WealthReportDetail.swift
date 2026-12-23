import SwiftUI

struct ReportInfoHint: View {
    let text: String
    let label: String

    var body: some View {
        Image(systemName: "info.circle")
            .font(.caption)
            .foregroundStyle(.secondary)
            .help(text)
            .accessibilityLabel(label)
            .accessibilityValue(text)
    }
}

struct WealthReportValue: View {
    let amount: WealthReportAmount?
    let strings: AppLocalization
    var change = false
    var role = FinancialAmountRole.rowMedium
    var colorBySign = true
    var selectable = true

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            let valueText = FinancialValueText(reportAmount: amount?.money, strings: strings, signed: change, role: role,
                                               colorBySign: change && colorBySign)
                .help(amount?.money?.exactDescription ?? strings.text(.unavailable))
            if amount?.money == nil {
                valueText.accessibilityLabel(strings.text(.unavailable))
            } else if selectable {
                valueText.textSelection(.enabled)
            } else {
                valueText
            }
            if amount?.status == "partial" {
                StatusBadge(label: change ? strings.wealthReport("comparable") : strings.text(.knownAmount),
                            symbol: "exclamationmark.circle", tone: .warning, style: .inline)
                    .font(.caption)
            }
            if amount?.estimated == true {
                StatusBadge(label: strings.text(.provisional), symbol: "clock", tone: .warning, style: .inline)
                    .font(.caption)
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
    @State private var detailRetry = 0
    @State private var comparisonRetry = 0
    @State private var waterfallSelection: String?
    @State private var attributionTableOpen = false
    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var colorScheme

    private var reading: WealthReportsNavigation.Reading { navigation.reading }
    private var period: WealthReportPeriod { row.period }
    private var request: Request {
        Request(paths: paths, period: period, version: reading.version(for: row))
    }
    private var cachedGenerated: WealthReportDetail? {
        reading.pinnedVersion == nil ? navigation.generatedDetails[period.id] : nil
    }
    private var displayedDetail: WealthReportDetail? {
        read.retainedValue(for: request) ?? cachedGenerated
    }
    private var displayedPeriod: WealthReportPeriod { displayedDetail?.period ?? period }
    private var displayedTimezone: String { displayedDetail?.timezone ?? list.timezone }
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
        let task = ReportReadTask(scope: request, revision: navigation.revision, retry: detailRetry)
        let result = displayedDetail
        let failed = read.failed(for: request, revision: navigation.revision)
        let impact = verification(result)
        VStack(alignment: .leading, spacing: 0) {
            if let impact {
                let version = strings.wealthReport("version", strings.count(row.version))
                SemanticBanner(message: version + " · " + strings.wealthReport("stale"),
                               detail: strings.wealthReport("recheck", impact.label(strings)),
                               tone: .warning, symbol: "clock.arrow.circlepath",
                               actionTitle: strings.wealthReport("update"), actionID: "wealth-report-update",
                               action: regenerate)
                    .disabled(navigation.busy)
                    .padding(.horizontal, MainPageLayout.inset)
                    .padding(.bottom, 8)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("wealth-report-verification")
            }
            MaintenancePageScroll(offset: $navigation.detailOffset, accessibilityID: "wealth-report-detail") {
                VStack(alignment: .leading, spacing: 14) {
                    header(result, needsUpdate: impact != nil)
                    if !period.available {
                        PanelEmptyState(title: strings.wealthReport("noClosed"), symbol: "calendar")
                    } else if let result {
                        if failed {
                            InlineErrorBanner(message: strings.wealthReport("loadFailed"), retryTitle: strings.text(.retry)) {
                                detailRetry += 1
                            }
                        }
                        contents(result)
                    } else if row.canCreate && navigation.isGenerating(period) {
                        PanelLoadingState(title: strings.text(.ledgerLoading))
                    } else if row.canCreate {
                        SectionPanel {
                            PanelEmptyState(title: strings.wealthReport("missing"), symbol: "doc.badge.plus",
                                            detail: strings.wealthReport("createHint"))
                        }
                    } else if failed {
                        InlineErrorBanner(message: strings.wealthReport("loadFailed"), retryTitle: strings.text(.retry)) {
                            detailRetry += 1
                        }
                    } else {
                        PanelLoadingState(title: strings.text(.ledgerLoading))
                    }
                }
            }
        }
        .task(id: task) {
            guard task.scope.period.available, task.scope.period.preview || task.scope.version > 0 else { return }
            await task.load($read) {
                if task.scope.period.preview {
                    return try await WealthReportsClient.generate(paths, task.scope.period)
                }
                return try await WealthReportsClient.read(paths, task.scope.period, version: task.scope.version)
            }
        }
        .onChange(of: result?.versions.count) { _, count in
            if let count, count <= 1, navigation.reading.compare {
                navigation.reading.compare = false
            }
        }
    }

    private func header(_ detail: WealthReportDetail?, needsUpdate: Bool) -> some View {
        let rangeText = strings.reportRange(detail?.period ?? period)
        let tz = detail?.timezone ?? list.timezone
        let subtitle = tz != list.timezone ? rangeText + " · " + tz : rangeText
        var metaParts: [String] = []
        if let detail, detail.version > 0 {
            metaParts.append(strings.wealthReport("version", strings.count(detail.version)))
        }
        if let detail, !detail.generatedAt.isEmpty {
            metaParts.append(strings.wealthReport("generatedAt", strings.historyTime(detail.generatedAt, timezone: detail.timezone)))
        }
        let verifiedTooltip: String? = {
            guard let detail, !detail.verifiedAt.isEmpty, detail.verifiedAt != detail.generatedAt,
                  detail.version == row.version else { return nil }
            return strings.wealthReport("verifiedAt", strings.historyTime(detail.verifiedAt, timezone: detail.timezone))
        }()
        return VStack(alignment: .leading, spacing: 10) {
            PageHeader(title: strings.wealthReport(period.kind) + " · " + (detail?.householdName ?? list.householdName),
                       subtitle: subtitle) {
                periodControls(needsUpdate: needsUpdate)
            }
            if period.preview && period.available || period.from > period.start || !metaParts.isEmpty {
                HStack(spacing: 8) {
                    if period.preview && period.available {
                        StatusBadge(label: strings.wealthReport("asOf", strings.civilDate(period.to)),
                                    symbol: "clock", tone: .neutral)
                            .font(.caption)
                    }
                    if period.from > period.start {
                        StatusBadge(label: strings.wealthReport("sinceOpening"), symbol: "calendar", tone: .neutral)
                            .font(.caption)
                    }
                    if !metaParts.isEmpty {
                        Text(metaParts.joined(separator: " · "))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .help(verifiedTooltip ?? "")
                    }
                }
            }
            if let detail, !period.preview && (detail.versions.count > 1 || detail.version != row.version || detail.staleReason == "history") {
                versions(detail)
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
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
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
                ReportInfoHint(text: strings.wealthReport("retention"), label: strings.wealthReport("about"))
            }
            if detail.version != row.version || detail.staleReason == "history" {
                SemanticBanner(message: strings.wealthReport("historical"), tone: .warning,
                               symbol: "clock.arrow.circlepath")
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
                                         monthlyHistory: result.monthlyHistory,
                                         isExpanded: $navigation.reading.highlightsOpen,
                                         openDay: { openHistory($0, range) })
                }
                topics(result, currency: selected.currency)
                if reading.currency == nil, !balances.currencies.isEmpty { currencyList(balances) }
                if let selectedAnalysis {
                    if let code = reading.currency, balances.sources.contains(where: {
                        $0.currency == code && $0.reason == "fx_rate"
                    }) {
                        SemanticBanner(message: strings.wealthReport("nativeFXGap"), tone: .neutral, symbol: "info.circle")
                    }
                    analysis(selectedAnalysis, series: selected)
                } else {
                    SemanticBanner(message: strings.wealthReport("nativeUnavailable"), tone: .neutral,
                                   symbol: "info.circle", actionTitle: strings.wealthReport("viewChanges"),
                                   actionSymbol: nil) {
                        openChanges(query)
                    }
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
                               openMaintenance(.fx(code, result.balances.household.currency), .init(from: day, to: day))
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
            Button {
                choose(nil)
            } label: {
                if let image = EntityIcon.menuImage(artwork: .currency(balances.household.currency), appearance: colorScheme) {
                    Label { Text(strings.wealthReport("household", balances.household.currency)) } icon: { Image(nsImage: image) }
                } else {
                    Text(strings.wealthReport("household", balances.household.currency))
                }
            }
            Divider()
            ForEach(balances.currencies, id: \.currency) { item in
                Button { choose(item.currency) } label: {
                    let text = strings.wealthReport("only", CurrencyBadge.spokenLabel(item.currency, locale: strings.locale))
                    if let image = EntityIcon.menuImage(artwork: .currency(item.currency), appearance: colorScheme) {
                        Label { Text(text) } icon: { Image(nsImage: image) }
                    } else {
                        Text(text)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                CurrencyBadge(code: reading.currency ?? balances.household.currency)
                Text(reading.currency.map { strings.wealthReport("only", $0) }
                     ?? strings.wealthReport("household", balances.household.currency))
            }
        }
        .fixedSize()
        .accessibilityIdentifier("wealth-report-currency")
    }

    private func summary(_ item: WealthReportSeries, analysis: WealthReportAnalysis?) -> some View {
        let opening = displayedPeriod.openingBasis == "starting_point"
            ? strings.asset("startingPoint") : strings.civilDate(displayedPeriod.openingDate)
        return SectionPanel(style: .prominent) {
            VStack(alignment: .leading, spacing: 14) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: 24) {
                        heroNetWorth(item.closing.netWorth)
                        Spacer(minLength: 12)
                        heroChange(item.change.netWorth, growthRate: item.growthRate)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        heroNetWorth(item.closing.netWorth)
                        heroChange(item.change.netWorth, growthRate: item.growthRate)
                    }
                }
                if let facts = analysis?.summary,
                   let narrative = strings.reportSummary(facts, currency: item.currency, includeChange: false) {
                    Text(narrative)
                        .font(.callout).foregroundStyle(.secondary).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("wealth-report-summary-text")
                }
                Divider().opacity(0.6)
                Text(strings.wealthReport("boundaries", opening, strings.civilDate(item.closing.date)))
                    .font(.caption).foregroundStyle(.secondary)
                SectionPanel(style: .inset) {
                    VStack(spacing: 0) {
                        ForEach(WealthHistoryMetric.allCases.indices, id: \.self) { index in
                            let metric = WealthHistoryMetric.allCases[index]
                            balanceRow(strings.text(metric.reportTitle), item: item, metric: metric)
                                .padding(.vertical, 6)
                                .padding(.horizontal, 4)
                                .alternatingDataRow(index, showsDivider: index < WealthHistoryMetric.allCases.count - 1)
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("wealth-report-summary")
    }

    private func heroNetWorth(_ amount: WealthReportAmount) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(strings.text(.netWorth)).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            if let money = amount.money {
                FinancialAmountText(formatted: MoneyText.audit(money, strings: strings),
                                    decimalSeparator: strings.decimalSeparator, size: 34)
                    .textSelection(.enabled)
                    .exactAmountHelp(money)
            } else {
                FinancialValueText(strings.text(.notAvailableMark), role: .title2)
                    .help(strings.text(.unavailable))
            }
            if amount.status == "partial" {
                StatusBadge(label: strings.text(.knownAmount), symbol: "exclamationmark.circle", tone: .warning, style: .inline)
                    .font(.caption)
            }
            if amount.estimated {
                StatusBadge(label: strings.text(.provisional), symbol: "clock", tone: .warning, style: .inline)
                    .font(.caption)
            }
        }
    }

    private func heroChange(_ amount: WealthReportAmount, growthRate: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(strings.asset("change")).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                if let money = amount.money {
                    let direction = MoneyText.direction(of: money.amount)
                    let tone: ProductTone = direction > 0 ? .success : direction < 0 ? .loss : .neutral
                    let symbol = direction > 0 ? "arrow.up.right" : direction < 0 ? "arrow.down.right" : "minus"
                    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                    HStack(spacing: 5) {
                        Image(systemName: symbol)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.textTone(tone))
                            .accessibilityHidden(true)
                        FinancialValueText(reportAmount: money, strings: strings, signed: true, role: .title3, colorBySign: true)
                            .textSelection(.enabled)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(palette.pillBackground(tone), in: shape)
                    .overlay {
                        shape.strokeBorder(palette.pillBorder(tone), lineWidth: palette.increasedContrast ? 1 : 0.5)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                } else {
                    WealthReportValue(amount: amount, strings: strings, change: true, role: .title3)
                }
            }
            if let rate = growthRate {
                Text(strings.wealthReport("growth", strings.performanceRate(rate)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("wealth-report-growth")
            }
            if amount.status == "partial" {
                StatusBadge(label: strings.wealthReport("comparable"), symbol: "exclamationmark.circle", tone: .warning, style: .inline)
                    .font(.caption)
            }
            if amount.estimated {
                StatusBadge(label: strings.text(.provisional), symbol: "clock", tone: .warning, style: .inline)
                    .font(.caption)
            }
        }
    }

    private func balanceRow(_ title: String, item: WealthReportSeries, metric: WealthHistoryMetric,
                            selectable: Bool = true) -> some View {
        let opening = item.opening.value(metric)
        let closing = item.closing.value(metric)
        let change = item.change.value(metric)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                Text(title).fontWeight(.medium).frame(minWidth: 88, alignment: .leading).fixedSize()
                balanceCell(strings.asset("beginning"), amount: opening, selectable: selectable)
                balanceCell(strings.asset("ending"), amount: closing, selectable: selectable)
                balanceCell(strings.asset("change"), amount: change, change: true, selectable: selectable)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(title).fontWeight(.medium)
                labeledAmount(strings.asset("beginning"), amount: opening, selectable: selectable)
                labeledAmount(strings.asset("ending"), amount: closing, selectable: selectable)
                labeledAmount(strings.asset("change"), amount: change, change: true, selectable: selectable)
            }
        }
    }

    private func balanceCell(_ title: String, amount: WealthReportAmount, change: Bool = false,
                             selectable: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            WealthReportValue(amount: amount, strings: strings, change: change, selectable: selectable)
        }
        .fixedSize().frame(minWidth: 112, maxWidth: .infinity, alignment: .leading)
    }

    private func labeledAmount(_ title: String, amount: WealthReportAmount, change: Bool = false,
                               selectable: Bool = true) -> some View {
        LabeledContent(title) {
            WealthReportValue(amount: amount, strings: strings, change: change, selectable: selectable)
        }
    }

    private func currencyList(_ balances: WealthReportBalances) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                heading(strings.wealthReport("currencies"))
                VStack(spacing: 0) {
                    ForEach(balances.currencies.indices, id: \.self) { index in
                        let item = balances.currencies[index]
                        Button {
                            choose(item.currency)
                        } label: {
                            HStack(spacing: 10) {
                                CurrencyCodeLabel(code: item.currency, locale: strings.locale)
                                    .font(.callout.weight(.medium))
                                    .frame(minWidth: 74, alignment: .leading)
                                ViewThatFits(in: .horizontal) {
                                    HStack(alignment: .top, spacing: 12) {
                                        balanceCell(strings.asset("beginning"), amount: item.opening.netWorth, selectable: false)
                                        balanceCell(strings.asset("ending"), amount: item.closing.netWorth, selectable: false)
                                        balanceCell(strings.asset("change"), amount: item.change.netWorth, change: true, selectable: false)
                                    }
                                    VStack(alignment: .leading, spacing: 4) {
                                        labeledAmount(strings.asset("ending"), amount: item.closing.netWorth, selectable: false)
                                        labeledAmount(strings.asset("change"), amount: item.change.netWorth, change: true, selectable: false)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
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
                        .alternatingDataRow(index, showsDivider: index < balances.currencies.count - 1)
                        .help(CurrencyBadge.spokenLabel(item.currency, locale: strings.locale))
                        .accessibilityIdentifier("wealth-report-native-" + item.currency)
                    }
                }
            }
        }
        .accessibilityIdentifier("wealth-report-currencies")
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

    private func waterfallPlot(for value: WealthReportAnalysis, series: WealthReportSeries) -> AssetWaterfallPlot? {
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

    private func analysis(_ value: WealthReportAnalysis, series: WealthReportSeries) -> some View {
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

    private func attributionRows(_ value: WealthReportAnalysis) -> some View {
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

    private func cashFlowBar(income: Double, spending: Double) -> some View {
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

    private func moneyRow(_ label: String, money: Money?, signed: Bool = false) -> some View {
        LabeledContent(label) {
            FinancialValueText(reportAmount: money, strings: strings, signed: signed, colorBySign: signed)
        }
    }

    private func activityBreakdown(_ value: WealthReportActivity) -> some View {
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

    private func activityLink(_ id: String, date: String) -> some View {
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

    private func exchangeList(_ entries: [WealthReportExchange]) -> some View {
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

    private var links: some View {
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

    @ViewBuilder private var linkButtons: some View {
        Button(strings.wealthReport("currentDay", strings.civilDate(range.to))) { openHistory(range.to, range) }
        if !displayedPeriod.openingDate.isEmpty {
            Button(strings.wealthReport("currentDay", strings.civilDate(displayedPeriod.openingDate))) {
                openHistory(displayedPeriod.openingDate, range)
            }
        }
        Button(strings.asset("periodGaps")) { openMaintenance(nil, range) }
    }

    @ViewBuilder private func versionComparison(_ detail: WealthReportDetail) -> some View {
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
                    .accessibilityAddTraits(.isHeader)
                LabeledContent(old) { FinancialValueText(strings.performanceRate(value.fromGrowthRate)) }
                LabeledContent(new) { FinancialValueText(strings.performanceRate(value.toGrowthRate)) }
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
            let tone: ProductTone = key == "resolved" ? .success : (key == "incomplete" || key == "estimated" ? .warning : .neutral)
            let symbol = key == "resolved" ? "checkmark.circle.fill" : (tone == .warning ? "exclamationmark.circle" : "info.circle")
            StatusBadge(label: strings.wealthReport("difference." + key), symbol: symbol, tone: tone)
                .font(.caption)
        }
    }

    @ViewBuilder private func evidence(_ balances: WealthReportBalances) -> some View {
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

    private func source(_ item: WealthReportBalanceSource, base: String) -> some View {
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
