import SwiftUI

struct InstrumentPerformancePanel: View {
    let paths: LedgerPaths
    let instrument: LedgerInstrument
    let revision: Int
    @Binding var period: InstrumentPerformancePeriod
    let strings: AppLocalization

    @Environment(\.themePalette) private var palette
    @State private var result: InstrumentPerformanceSeries?
    @State private var reports: InstrumentPerformanceReturns?
    @State private var showReports = false
    @State private var reportsFailed = false
    @State private var failedPeriod: InstrumentPerformancePeriod?
    @State private var selectedDay: String?
    @State private var retry = 0
    @State private var retryReports = 0

    private var title: String { strings.investment("performance.title") }
    private var series: InstrumentPerformanceSeries? {
        result?.windowDays == period.days ? result : nil
    }

    var body: some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 11) {
                ChartHeader(title: title) {
                    GlassSegmentedPicker(title: strings.investment("quoteRange"), selection: $period,
                                         options: InstrumentPerformancePeriod.allCases, accessibilityID: "investment-performance-period") {
                        strings.investment("performance.period." + $0.rawValue)
                    }
                }
                .help(strings.investment("performance.method"))
                if let series {
                    seriesContents(series)
                } else if failedPeriod == period {
                    InlineErrorBanner(message: strings.investment("performance.failed"), retryTitle: strings.text(.retry)) {
                        retry += 1
                    }
                } else {
                    PanelLoadingState(title: strings.investment("loading"), minHeight: 68)
                }
                comparisonsStrip
            }
        }
        .task(id: [instrument.id, period.rawValue, String(revision), String(retry)]) { await load() }
        .task(id: [instrument.id, String(revision), String(retryReports)]) {
            await loadComparisons()
        }
    }

    @ViewBuilder private func seriesContents(_ series: InstrumentPerformanceSeries) -> some View {
        if let item = series.item {
            let value = MoneyText.percentage(item.periodPercent, strings: strings, signed: true)
            let latest = series.points.last
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    if let latest {
                        Text(observationValue(Money(amount: latest.value, currency: latest.currency)))
                            .font(.financialAmount(size: 28, weight: .semibold))
                            .help(latest.value)
                    }
                    Text(value).font(.financialAmount(size: latest == nil ? 28 : 20, weight: .semibold))
                        .financialValueTone(MoneyText.changeTone(for: item.periodPercent))
                        .help(item.periodPercent + "%")
                        .accessibilityIdentifier("investment-performance-return")
                }
                VStack(alignment: .leading, spacing: 4) {
                    if let latest {
                        Text(observationValue(Money(amount: latest.value, currency: latest.currency)))
                            .font(.financialAmount(size: 28, weight: .semibold))
                            .help(latest.value)
                    }
                    Text(value).font(.financialAmount(size: latest == nil ? 28 : 20, weight: .semibold))
                        .financialValueTone(MoneyText.changeTone(for: item.periodPercent))
                        .help(item.periodPercent + "%")
                        .accessibilityIdentifier("investment-performance-return")
                }
            }
            Text(dates(item.baselineOn, item.latestOn)).foregroundStyle(.secondary).monospacedDigit()
        } else {
            Text(strings.investment("performance.reason." + (series.unavailableReason ?? "insufficient_daily_history")))
                .foregroundStyle(.secondary).accessibilityIdentifier("investment-performance-unavailable")
            if let from = series.from, let to = series.to { Text(dates(from, to)).foregroundStyle(.secondary) }
        }

        if let start = series.from.flatMap(ChartCivilDay.date), let end = series.to.flatMap(ChartCivilDay.date) {
            let points = chartPoints(series.points)
            if !points.isEmpty {
                Text(strings.investment("performance.coverage", strings.count(points.count)))
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("investment-performance-coverage")
                let domain = start == end ? start.addingTimeInterval(-43_200)...end.addingTimeInterval(43_200) : start...end
                DailyTrendChart(points: points, dates: domain, valueTitle: strings.investment("performance.value"),
                                accessibilityTitle: title, strings: strings, selection: $selectedDay,
                                accessibilityID: "investment-performance-chart", groupedDates: true,
                                observationValue: observationValue)
                if series.points.contains(where: \.breakBefore) {
                    Label(strings.investment("performance.break"), systemImage: "line.diagonal")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let source = series.points.first(where: { $0.effectiveDate == selectedDay }) {
                    let provenance = MarketPresentation.source(source.sourceKind, key: source.sourceKey, strings: strings)
                    Text([strings.civilDate(source.effectiveDate),
                          observationValue(Money(amount: source.value, currency: source.currency)),
                          provenance, source.delayed ? strings.investment("delayed") : nil]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary)
                        .accessibilityIdentifier("investment-performance-selected")
                }
            }
        }
    }

    @ViewBuilder private var comparisonsStrip: some View {
        if let reports, !reports.items.isEmpty {
            Divider().opacity(0.6)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84, maximum: 140), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(reports.items, id: \.windowDays) { item in
                    if let interval = InstrumentPerformancePeriod.allCases.first(where: { $0.days == item.windowDays }) {
                        Button {
                            period = interval
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(strings.investment("performance.period." + interval.rawValue))
                                    .font(.caption).foregroundStyle(.secondary)
                                FinancialValueText(MoneyText.percentage(item.periodPercent, strings: strings, signed: true),
                                                   tone: MoneyText.changeTone(for: item.periodPercent),
                                                   help: item.periodPercent + "%")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .interactiveRow(cornerRadius: 7)
                            .themedSelection(period == interval, cornerRadius: 7)
                            .background(palette.insetSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help(dates(item.baselineOn, item.latestOn))
                    }
                }
            }
        } else if reportsFailed {
            InlineErrorBanner(message: strings.investment("performance.failed"), retryTitle: strings.text(.retry)) {
                retryReports += 1
            }
        }
    }

    private func chartPoints(_ observations: [InvestmentPerformancePoint]) -> [DailyChartPoint] {
        var segment = 0
        return observations.compactMap { point in
            guard let date = ChartCivilDay.date(point.effectiveDate) else { return nil }
            if point.breakBefore { segment += 1 }
            let row = FinancialChartRow(id: point.effectiveDate, label: point.effectiveDate,
                                        amount: Money(amount: point.value, currency: point.currency))
            return DailyChartPoint(date: date, row: row, segment: segment)
        }
    }

    private func observationValue(_ value: Money) -> String {
        MoneyText.unitPrice(value.amount, currency: value.currency, strings: strings)
    }

    private func dates(_ from: String, _ to: String) -> String {
        from == to ? strings.civilDate(from) : strings.civilDate(from) + " – " + strings.civilDate(to)
    }

    private func load() async {
        let request = period
        result = nil
        failedPeriod = nil
        selectedDay = nil
        do {
            let response = try await InvestmentClient.performance(paths, instrumentID: instrument.id, days: request.days)
            guard !Task.isCancelled, period == request else { return }
            result = response
            selectedDay = response.points.last?.effectiveDate
        } catch {
            if !Task.isCancelled { failedPeriod = request }
        }
    }

    private func loadComparisons() async {
        reports = nil
        reportsFailed = false
        do {
            let response = try await InvestmentClient.performanceReturns(paths, instrumentID: instrument.id)
            if !Task.isCancelled { reports = response }
        } catch {
            if !Task.isCancelled { reportsFailed = true }
        }
    }
}
