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

extension WealthReportBalance {
    func value(_ metric: WealthHistoryMetric) -> WealthReportAmount {
        switch metric {
        case .netWorth: netWorth
        case .assets: assets
        case .liabilities: liabilities
        }
    }
}

extension WealthHistoryMetric {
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

    struct Request: Equatable {
        let paths: LedgerPaths
        let period: WealthReportPeriod
        let version: Int
    }

    struct ComparisonRequest: Equatable {
        let paths: LedgerPaths
        let period: WealthReportPeriod
        let from, to: Int
    }

    @State var read = KeyedRead<Request, Int, WealthReportDetail>()
    @State var comparison = KeyedRead<ComparisonRequest, Int, WealthReportComparison>()
    @State var detailRetry = 0
    @State var comparisonRetry = 0
    @State var waterfallSelection: String?
    @State var attributionTableOpen = false
    @Environment(\.themePalette) var palette
    @Environment(\.colorScheme) var colorScheme

    var reading: WealthReportsNavigation.Reading { navigation.reading }
    var period: WealthReportPeriod { row.period }
    var request: Request {
        Request(paths: paths, period: period, version: reading.version(for: row))
    }
    var cachedGenerated: WealthReportDetail? {
        reading.pinnedVersion == nil ? navigation.generatedDetails[period.id] : nil
    }
    var displayedDetail: WealthReportDetail? {
        read.retainedValue(for: request) ?? cachedGenerated
    }
    var displayedPeriod: WealthReportPeriod { displayedDetail?.period ?? period }
    var displayedTimezone: String { displayedDetail?.timezone ?? list.timezone }
    var range: WealthHistoryRange { .init(from: displayedPeriod.from, to: displayedPeriod.to) }
    var query: AssetChangesQuery {
        var value = AssetChangesQuery(from: range.from, to: range.to)
        if let currency = reading.currency {
            value.currency = currency
            value.valuation = "native"
        }
        return value
    }


    init(paths: LedgerPaths, strings: AppLocalization, list: WealthReportList, row: WealthReportRow,
         weekStart: String, navigation: WealthReportsNavigation, series: [WealthReportRow],
         openHistory: @escaping (String, WealthHistoryRange) -> Void,
         openChanges: @escaping (AssetChangesQuery) -> Void,
         openReturns: @escaping (ReturnAnalysisNavigation.Handoff) -> Void,
         openActivity: @escaping (String?, String?, String?) -> Void,
         openAccount: @escaping (String) -> Void,
         openMaintenance: @escaping (MarketTarget?, WealthHistoryRange?) -> Void) {
        self.paths = paths
        self.strings = strings
        self.list = list
        self.row = row
        self.weekStart = weekStart
        _navigation = ObservedObject(wrappedValue: navigation)
        self.series = series
        self.openHistory = openHistory
        self.openChanges = openChanges
        self.openReturns = openReturns
        self.openActivity = openActivity
        self.openAccount = openAccount
        self.openMaintenance = openMaintenance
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
                    .mainPageColumn()
                    .padding(.vertical, 8)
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

    func header(_ detail: WealthReportDetail?, needsUpdate: Bool) -> some View {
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

    func verification(_ detail: WealthReportDetail?) -> WealthReportVerification? {
        guard request.version == row.version, row.version > 0 else { return nil }
        if let detail {
            guard detail.version == row.version, detail.staleReason != "history" else { return nil }
            if detail.stale {
                return WealthReportVerification(reason: detail.staleReason, from: detail.staleFrom)
            }
        }
        return row.stale ? row.verification : nil
    }

    func regenerate() {
        navigation.generate([period], paths: paths, single: true, comparingTo: row.version > 0 ? row.version : nil)
    }

    func periodControls(needsUpdate: Bool) -> some View {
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

    func step(_ index: Int, previous: Bool) -> some View {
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

    func versions(_ detail: WealthReportDetail) -> some View {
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

    func contents(_ result: WealthReportDetail) -> some View {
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

    func topics(_ result: WealthReportDetail, currency: String) -> some View {
        WealthReportTopics(strings: strings, detail: result, currency: currency, household: reading.currency == nil,
                           state: $navigation.reading.topics, activityLink: activityLink, openAccount: openAccount,
                           openDay: { openHistory($0, range) }, openChanges: { openChanges(query) },
                           checkFX: { code, day in
                               openMaintenance(.fx(code, result.balances.household.currency), .init(from: day, to: day))
                           })
    }

    func selectedSeries(in balances: WealthReportBalances) -> WealthReportSeries? {
        guard let code = reading.currency else { return balances.household }
        return balances.currencies.first { $0.currency == code }
    }

    func choose(_ code: String?) {
        navigation.reading.currency = code
        navigation.reading.sourcePage = 0
        navigation.detailOffset = 0
    }

    func currencyMenu(_ balances: WealthReportBalances) -> some View {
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

    func summary(_ item: WealthReportSeries, analysis: WealthReportAnalysis?) -> some View {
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

    func heroNetWorth(_ amount: WealthReportAmount) -> some View {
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

    func heroChange(_ amount: WealthReportAmount, growthRate: String?) -> some View {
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

    func balanceRow(_ title: String, item: WealthReportSeries, metric: WealthHistoryMetric,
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

    func balanceCell(_ title: String, amount: WealthReportAmount, change: Bool = false,
                             selectable: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            WealthReportValue(amount: amount, strings: strings, change: change, selectable: selectable)
        }
        .fixedSize().frame(minWidth: 112, maxWidth: .infinity, alignment: .leading)
    }

    func labeledAmount(_ title: String, amount: WealthReportAmount, change: Bool = false,
                               selectable: Bool = true) -> some View {
        LabeledContent(title) {
            WealthReportValue(amount: amount, strings: strings, change: change, selectable: selectable)
        }
    }

    func currencyList(_ balances: WealthReportBalances) -> some View {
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

    func heading(_ title: String) -> some View {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
    }

    func trend(_ item: WealthReportSeries) -> some View {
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
    func plottedPoints(_ daily: [DailyChartPoint]) -> [DailyChartPoint] {
        guard period.kind == "year" || period.kind == "quarter" else { return daily }
        var calendar = ChartCivilDay.calendar
        calendar.firstWeekday = weekStart == "sunday" ? 1 : 2
        let unit: Calendar.Component = period.kind == "year" ? .month : .weekOfYear
        return daily.enumerated().compactMap { index, point in
            if index + 1 == daily.count { return point }
            return calendar.isDate(point.date, equalTo: daily[index + 1].date, toGranularity: unit) ? nil : point
        }
    }

}
