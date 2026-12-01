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
    @StateObject private var model = OverviewModel()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
            switch model.state {
            case .unconfigured:
                ContentUnavailableView("No ledger selected", systemImage: "folder",
                    description: Text("Use the native overview QA launcher to open a synthetic ledger."))
            case .loading:
                ProgressView("Reading ledger…").accessibilityIdentifier("overview-loading")
            case .empty:
                ContentUnavailableView {
                    Label("Your ledger is empty", systemImage: "tray")
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Your ledger is empty")
                        .accessibilityIdentifier("overview-empty")
                } description: {
                    Text("There are no accounts to include in the overview.")
                }
            case .failed(let failure):
                ContentUnavailableView {
                    Label(failure.title, systemImage: "exclamationmark.circle")
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(failure.title))
                        .accessibilityIdentifier("overview-error-title")
                } description: {
                    Text(failure.detail)
                } actions: {
                    Button("Try Again") { model.load(paths) }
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
        colorScheme == .dark ? Color(red: 0.41, green: 0.78, blue: 0.73) : Color(red: 0.10, green: 0.42, blue: 0.40)
    }

    private func dashboard(_ page: OverviewPage) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Overview")
                    .font(.system(size: 34, weight: .semibold, design: .default))
                    .accessibilityAddTraits(.isHeader)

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
    }

    private func summary(_ overview: Overview) -> some View {
        VStack(alignment: .leading, spacing: 17) {
            metric("Net worth", overview.displayValuation.netWorth, id: "net-worth", prominent: true)
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 18) {
                    metric("Assets", overview.displayValuation.assets, id: "assets").frame(minWidth: 120)
                    metric("Liabilities", overview.displayValuation.liabilities, id: "liabilities").frame(minWidth: 120)
                    completeness(overview).frame(minWidth: 180)
                }
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 16) {
                        metric("Assets", overview.displayValuation.assets, id: "assets")
                        metric("Liabilities", overview.displayValuation.liabilities, id: "liabilities")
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
        .modifier(OverviewPanel())
    }

    private func metric(_ title: String, _ value: Valuation, id: String, prominent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: prominent ? 5 : 4) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            Text(value.amount?.display ?? "—")
                .font(.system(size: prominent ? 46 : 24, weight: prominent ? .semibold : .medium))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("\(title), \(value.amount?.display ?? "unavailable")"))
                .accessibilityIdentifier(id)
            if let qualifier = value.qualifier {
                Text(qualifier)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(qualifier))
                    .accessibilityIdentifier(id + "-qualifier")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func completeness(_ overview: Overview) -> some View {
        let quality = overview.displayValuation.netWorth.quality
        let missing = quality.unpricedCount
        let verified = overview.complete && quality.coverage == "verified"
        let status = verified ? "Complete" : (missing > 0 || !overview.complete ? "Partial" : "Provisional")
        return VStack(alignment: .leading, spacing: 5) {
            Text("Data completeness").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            Label(status, systemImage: verified ? "checkmark.circle.fill" : "exclamationmark.circle")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(verified ? accent : .primary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(status))
                .accessibilityIdentifier("data-completeness")
            if missing > 0 {
                Text(missing == 1 ? "1 value missing" : "\(missing) values missing")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(missing == 1 ? "1 value missing" : "\(missing) values missing"))
                    .accessibilityIdentifier("missing-values")
            } else if !verified {
                Text("Some inputs need verification").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func dates(_ overview: Overview) -> some View {
        date("Valuation read date", overview.valuationReadDate ?? "—", id: "valuation-date")
        date("Price reference", overview.priceReferenceDates?.label ?? "—", id: "price-date")
        date("FX reference", overview.fxReferenceDates?.label ?? "—", id: "fx-date")
    }

    private func date(_ label: String, _ value: String, id: String) -> some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("\(label), \(value)"))
                .accessibilityIdentifier(id)
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func trend(_ page: OverviewPage) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .firstTextBaseline) {
                Text("Net worth trend").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("Last 30 days").font(.caption).foregroundStyle(.secondary)
            }
            if let trend = page.trend, let dates = trend.dateDomain, !trend.samples.isEmpty {
                let samples = trend.samples
                Chart {
                    ForEach(samples) { sample in
                        LineMark(x: .value("Date", sample.date), y: .value("Net worth", sample.amount),
                                 series: .value("Verified segment", sample.segment))
                            .lineStyle(StrokeStyle(lineWidth: 2.25, lineCap: .round))
                            .foregroundStyle(accent)
                        PointMark(x: .value("Date", sample.date), y: .value("Net worth", sample.amount))
                            .symbolSize(20)
                            .foregroundStyle(accent)
                    }
                }
                .environment(\.timeZone, NetWorthTrend.civilTimeZone)
                .chartXScale(domain: dates)
                .chartYScale(domain: .automatic(includesZero: false))
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) {
                        AxisGridLine()
                        AxisValueLabel()
                    }
                }
                .frame(height: 190)
                .accessibilityLabel("Net worth trend in \(page.overview.currency)")
                .accessibilityIdentifier("net-worth-chart")
                let caption = samples.count < trend.points.count
                    ? "Gaps mark days without a verified net worth."
                    : "Daily values in \(page.overview.currency)"
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(caption))
                    .accessibilityIdentifier("trend-caption")
            } else {
                Label("No verified daily values", systemImage: "chart.xyaxis.line")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 185)
                    .accessibilityIdentifier("trend-unavailable")
            }
        }
        .modifier(OverviewPanel())
    }

    private func composition(_ overview: Overview) -> some View {
        let composition = overview.assetComposition
        let paths = composition.paths
        let largest = paths.compactMap { Double($0.amount) }.filter { $0.isFinite }.map(abs).max() ?? 0
        return VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .firstTextBaseline) {
                Text("Asset composition").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(overview.currency).font(.caption).foregroundStyle(.secondary)
            }
            if paths.isEmpty {
                Text("No valued assets to show.").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(paths) { path in
                let amount = MoneyText.format(path.amount, currency: overview.currency)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(path.classLabel).font(.subheadline.weight(.medium))
                        Spacer(minLength: 8)
                        Text(amount).font(.subheadline.weight(.medium)).monospacedDigit()
                    }
                    Text("\(path.institutionName) · \(path.accountName)")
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
                        Text(input.description).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("missing-inputs")
            }
        }
        .modifier(OverviewPanel())
    }

    private func compositionFooter(_ composition: AssetComposition) -> String {
        var parts: [String] = []
        if composition.zeroCount > 0 {
            parts.append(composition.zeroCount == 1 ? "1 zero value" : "\(composition.zeroCount) zero values")
        }
        if composition.missingCount > 0 {
            parts.append(composition.missingCount == 1 ? "1 missing asset value" : "\(composition.missingCount) missing asset values")
        }
        return parts.joined(separator: " · ")
    }
}

private struct OverviewPanel: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .padding(19)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: colorScheme == .dark ? .controlBackgroundColor : .textBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 15))
            .accessibilityElement(children: .contain)
            .overlay {
                RoundedRectangle(cornerRadius: 15).strokeBorder(.primary.opacity(0.075))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}
