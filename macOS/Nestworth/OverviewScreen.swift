import Charts
import SwiftUI

@MainActor
private final class OverviewModel: ObservableObject {
    enum State {
        case unconfigured, loading, empty, loaded(OverviewPage), failed(LedgerFailure)
    }

    @Published private(set) var state: State = .loading
    private var read: Task<Void, Never>?

    func load(_ paths: LedgerPaths?) {
        read?.cancel()
        guard let paths else {
            state = .unconfigured
            return
        }
        state = .loading
        read = Task {
            do {
                let page = try await BridgeClient.load(paths: paths)
                guard !Task.isCancelled else { return }
                state = page.overview.accountCount == 0 ? .empty : .loaded(page)
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed(error as? LedgerFailure ?? .invalidResponse)
            }
        }
    }

    func cancel() { read?.cancel() }
}

struct OverviewScreen: View {
    let paths: LedgerPaths?
    let strings: AppLocalization
    @StateObject private var model = OverviewModel()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .mix(with: .black, by: 0.035)
                .ignoresSafeArea()
            switch model.state {
            case .unconfigured:
                ProductStateView(title: strings.text(.ledgerUnconfigured), symbol: "folder",
                                 detail: strings.text(.ledgerUnconfiguredDetail), titleID: "overview-unconfigured") {}
            case .loading:
                ProgressView(strings.text(.ledgerLoading)).accessibilityIdentifier("overview-loading")
            case .empty:
                ProductStateView(title: strings.text(.ledgerEmpty), symbol: "tray",
                                 detail: strings.text(.ledgerEmptyDetail), titleID: "overview-empty") {}
            case .failed(let failure):
                ProductStateView(title: strings.text(failure.title), symbol: "exclamationmark.triangle",
                                 detail: strings.text(failure.detail), titleID: "overview-error-title") {
                    Button(strings.text(.retry)) { model.load(paths) }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("overview-retry")
                }
            case .loaded(let page):
                dashboard(page)
#if DEBUG
                    .task { await QAWindowCapture.captureIfRequested() }
#endif
            }
        }
        .task { model.load(paths) }
        .onDisappear { model.cancel() }
    }

    private var accent: Color {
        ProductTone.success.color(in: colorScheme)
    }

    private func dashboard(_ page: OverviewPage) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                summary(page.overview)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 18) {
                        trend(page).frame(minWidth: 435)
                        composition(page.overview).frame(minWidth: 340)
                    }
                    VStack(alignment: .leading, spacing: 18) {
                        trend(page)
                        composition(page.overview)
                    }
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 24)
            .frame(maxWidth: 1300)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.hard, for: .top)
    }

    private func summary(_ overview: Overview) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 17) {
                metric(strings.text(.netWorth), overview.displayValuation.netWorth, id: "net-worth", prominent: true)
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 18) {
                        metric(strings.text(.assets), overview.displayValuation.assets, id: "assets").frame(minWidth: 120)
                        metric(strings.text(.liabilities), overview.displayValuation.liabilities, id: "liabilities").frame(minWidth: 120)
                        completeness(overview).frame(minWidth: 180)
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .top, spacing: 16) {
                            metric(strings.text(.assets), overview.displayValuation.assets, id: "assets")
                            metric(strings.text(.liabilities), overview.displayValuation.liabilities, id: "liabilities")
                        }
                        completeness(overview)
                    }
                }
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 18) { dates(overview) }
                    VStack(alignment: .leading, spacing: 7) { dates(overview) }
                }
            }
        }
    }

    private func metric(_ title: String, _ value: Valuation, id: String, prominent: Bool = false) -> some View {
        MetricCard(title: title, value: value, id: id, prominent: prominent, strings: strings)
    }

    private func completeness(_ overview: Overview) -> some View {
        ValuationQualityView(quality: overview.displayValuation.netWorth.quality, complete: overview.complete, strings: strings)
    }

    @ViewBuilder
    private func dates(_ overview: Overview) -> some View {
        date(strings.text(.valuationDate), overview.valuationReadDate ?? strings.text(.notAvailableMark), id: "valuation-date")
        date(strings.text(.priceDate), overview.priceReferenceDates?.label(strings) ?? strings.text(.notAvailableMark), id: "price-date")
        date(strings.text(.fxDate), overview.fxReferenceDates?.label(strings) ?? strings.text(.notAvailableMark), id: "fx-date")
    }

    private func date(_ label: String, _ value: String, id: String) -> some View {
        ReferenceDateLabel(label: label, value: value, id: id, strings: strings)
    }

    private func trend(_ page: OverviewPage) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .firstTextBaseline) {
                    Text(strings.text(.trend)).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text(strings.text(.trendWindow)).font(.caption).foregroundStyle(.secondary)
                }
                let samples = page.trend?.samples ?? []
                if let trend = page.trend, let dates = trend.dateDomain, !samples.isEmpty {
                    trendChart(samples, dates: dates, currency: page.overview.currency)
                    let caption = samples.count < trend.points.count
                        ? strings.text(.trendGaps)
                        : strings.text(.trendDaily, page.overview.currency)
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(caption))
                        .accessibilityIdentifier("trend-caption")
                } else {
                    Label(strings.text(.trendEmpty), systemImage: "chart.xyaxis.line")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 185)
                        .accessibilityIdentifier("trend-unavailable")
                }
            }
        }
    }

    private func trendChart(_ samples: [NetWorthTrend.Sample], dates: ClosedRange<Date>, currency: String) -> some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 380
            let dateFormat = Date.FormatStyle(locale: strings.locale, calendar: NetWorthTrend.civilCalendar,
                                              timeZone: NetWorthTrend.civilTimeZone)
                .month(compact ? .twoDigits : .abbreviated).day()
            let ticks = NetWorthTrend.axisDates(in: dates, maximumCount: compact ? 3 : 5)
            Chart(samples) { sample in
                LineMark(x: .value(strings.text(.chartDate), sample.date), y: .value(strings.text(.netWorth), sample.amount),
                         series: .value(strings.text(.chartSegment), sample.segment))
                    .lineStyle(StrokeStyle(lineWidth: 2.25, lineCap: .round))
                    .foregroundStyle(accent)
                    .symbol(.circle)
                    .symbolSize(20)
            }
            .environment(\.timeZone, NetWorthTrend.civilTimeZone)
            .chartXScale(domain: dates)
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxis {
                AxisMarks(values: ticks) { tick in
                    let anchor: UnitPoint = switch tick.index {
                    case 0: .topLeading
                    case ticks.count - 1: .topTrailing
                    default: .top
                    }
                    AxisGridLine()
                    AxisValueLabel(format: dateFormat, centered: false, anchor: anchor,
                                   collisionResolution: .greedy(minimumSpacing: 8))
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) {
                    AxisGridLine()
                    AxisValueLabel()
                }
            }
            .accessibilityLabel(strings.text(.trendCurrency, currency))
            .accessibilityIdentifier("net-worth-chart")
        }
        .frame(height: 190)
    }

    private func composition(_ overview: Overview) -> some View {
        let composition = overview.assetComposition
        let paths = composition.paths
        let largest = paths.compactMap { Double($0.amount) }.filter { $0.isFinite }.map(abs).max() ?? 0
        return SectionPanel {
            VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .firstTextBaseline) {
                    Text(strings.text(.composition)).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text(overview.currency).font(.caption).foregroundStyle(.secondary)
                }
                if paths.isEmpty {
                    Text(strings.text(.compositionEmpty)).font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(paths) { path in
                    let amount = MoneyText.format(path.amount, currency: overview.currency, strings: strings)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(strings.text(path.classLabel)).font(.subheadline.weight(.medium))
                            Spacer(minLength: 8)
                            Text(amount).font(.subheadline.weight(.medium)).monospacedDigit()
                        }
                        let institution = path.institutionName.isEmpty ? strings.text(.unassignedInstitution) : path.institutionName
                        Text(strings.text(.joinedDetails, institution, path.accountName))
                            .font(.caption).foregroundStyle(.secondary)
                        if largest > 0, let value = Double(path.amount), value.isFinite {
                            GeometryReader { geometry in
                                Capsule().fill(accent.opacity(0.14))
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(accent.opacity(value < 0 ? 0.5 : 1))
                                            .frame(width: geometry.size.width * abs(value) / largest)
                                    }
                            }
                            .frame(height: 4)
                            .accessibilityHidden(true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("composition-\(path.accountId)-\(path.assetClass)")
                }
                if composition.zeroCount > 0 || composition.missingCount > 0 {
                    Divider()
                    let footer = compositionFooter(composition)
                    Text(footer)
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(footer))
                        .accessibilityIdentifier("composition-coverage")
                }
                if !overview.missingInputs.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(overview.missingInputs.enumerated()), id: \.offset) { _, input in
                            Text(input.description(strings)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("missing-inputs")
                }
            }
        }
    }

    private func compositionFooter(_ composition: AssetComposition) -> String {
        var parts: [String] = []
        if composition.zeroCount > 0 {
            parts.append(composition.zeroCount == 1 ? strings.text(.zeroValue) : strings.text(.zeroValues, strings.count(composition.zeroCount)))
        }
        if composition.missingCount > 0 {
            parts.append(composition.missingCount == 1 ? strings.text(.missingAssetValue) : strings.text(.missingAssetValues, strings.count(composition.missingCount)))
        }
        return parts.dropFirst().reduce(parts.first ?? "") { strings.text(.joinedDetails, $0, $1) }
    }
}
