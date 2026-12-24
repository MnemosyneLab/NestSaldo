import Charts
import SwiftUI

struct MaintenanceQuotes<Intro: View>: View {
    let catalog: MaintenanceCatalog?
    let loading, failed: Bool
    let paths: LedgerPaths
    let strings: AppLocalization
    let showsFX: Bool
    @Binding var query: String
    @Binding var scrollOffset: CGFloat
    @Binding var selection: MarketTarget?
    var manualPrefill: MaintenanceIssue? = nil
    let onRefresh: () -> Void
    let onReview: (MarketSyncRequest) -> Void
    let onSaved: () -> Void
    @ViewBuilder var intro: () -> Intro

    @State private var pendingReview: MarketSyncRequest?
    @State private var newRateTarget: MarketTarget?
    @State private var directSelection = false

    var body: some View {
        MaintenancePageScroll(offset: $scrollOffset, accessibilityID: "maintenance-market-list") {
            intro().padding(.bottom, 12).id("maintenance-intro")
            controls.padding(.bottom, 10).id("maintenance-market-controls")
            if let catalog {
                if failed { failedState.padding(.bottom, 10) }
                quoteRows(catalog)
            } else if failed {
                failedState.frame(maxWidth: .infinity)
            } else if loading {
                ProgressView(strings.maintenance("market.loading")).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("maintenance-market-loading")
            }
        }
        .sheet(item: $selection, onDismiss: completeReviewHandoff) { target in
            if let catalog {
                MarketQuoteInspector(paths: paths, catalog: catalog, target: target, strings: strings,
                                     focus: directSelection ? nil : matchingFocus(target), startsManual: target == newRateTarget,
                                     onSaved: onSaved) { request in
                    pendingReview = request
                    selection = nil
                }
            } else {
                VStack(spacing: 12) {
                    if failed { failedState }
                    else { ProgressView(strings.maintenance("market.loading")) }
                    Button(strings.catalog("catalog.cancel")) { selection = nil }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(20)
                .frame(minWidth: 300)
            }
        }
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                search.frame(minWidth: 220)
                addRate
            }
            VStack(alignment: .leading, spacing: 8) {
                search
                addRate
            }
        }
    }

    private var search: some View {
        InlineSearchField(placeholder: strings.maintenance(showsFX ? "market.searchFX" : "market.searchInstruments"),
                          text: $query, clearLabel: strings.catalog("catalog.clear"),
                          accessibilityID: "maintenance-market-search")
    }

    @ViewBuilder private var addRate: some View {
        if showsFX, let catalog, let other = catalog.currencies.first(where: { $0 != catalog.baseCurrency }) {
            Button {
                let target = MarketTarget.fx(catalog.baseCurrency, other)
                newRateTarget = target
                directSelection = true
                selection = target
            } label: {
                Label(strings.maintenance("market.addFX"), systemImage: "plus")
                    .fixedSize()
            }
            .accessibilityIdentifier("maintenance-add-fx")
        }
    }

    private var failedState: some View {
        InlineErrorBanner(message: strings.maintenance("market.failed"), retryTitle: strings.text(.retry),
                          retryID: "maintenance-market-retry", retry: onRefresh)
            .accessibilityIdentifier("maintenance-market-error")
    }

    @ViewBuilder private func quoteRows(_ catalog: MaintenanceCatalog) -> some View {
        let instruments = catalog.instruments.filter { instrument in
            matches([instrument.name, instrument.shortName, instrument.symbol, instrument.providerSymbol, instrument.quoteCurrency,
                     strings.investmentLabel("type", instrument.type)])
        }
        let groups = InstrumentTypeGroup.grouped(instruments, by: \.type, strings: strings)
        let pairs = catalog.fxPairs.filter { pair in
            matches([pair.currencyA, pair.currencyB, pair.currencyA + "/" + pair.currencyB])
        }
        let empty = showsFX ? pairs.isEmpty : instruments.isEmpty
        if empty {
            ContentUnavailableView(
                strings.maintenance(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? (showsFX ? "market.noPairs" : "market.noInstruments")
                                    : "market.noMatches"),
                systemImage: showsFX ? "arrow.left.arrow.right" : "chart.line.uptrend.xyaxis"
            )
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("maintenance-market-empty")
        } else if !showsFX {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(groups) { group in
                    GroupedSectionCard {
                        HStack(alignment: .center, spacing: 8) {
                            EntityIcon(artwork: DirectoryIcons.instrumentTypeArtwork(group.id), size: 18)
                            Text(group.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Text(strings.count(group.items.count))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("maintenance-market-group-" + group.id)
                    } content: {
                        ForEach(group.items.enumerated(), id: \.element.id) { index, instrument in
                            instrumentRow(instrument, timezone: catalog.timezone)
                                .interactiveRow(cornerRadius: 6)
                                .alternatingDataRow(index, showsDivider: index < group.items.count - 1)
                                .id(MarketTarget.instrument(instrument.id).id)
                        }
                    }
                }
            }
        } else {
            GroupedSectionCard {
                HStack(spacing: 8) {
                    Label(strings.maintenance("tab.fx"), systemImage: "arrow.left.arrow.right")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    Text(strings.count(pairs.count)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .accessibilityAddTraits(.isHeader)
            } content: {
                ForEach(pairs.enumerated(), id: \.element.id) { index, pair in
                    row(target: pair.target, title: MarketPresentation.pairName(pair.target),
                        detail: nil, quote: pair.currentQuote, source: pair.sourceKind,
                        timezone: catalog.timezone, state: nil)
                    .interactiveRow(cornerRadius: 6)
                    .alternatingDataRow(index, showsDivider: index < pairs.count - 1)
                    .id(pair.id)
                }
            }
        }
    }

    private func instrumentRow(_ instrument: MarketInstrument, timezone: String) -> some View {
        row(target: .instrument(instrument.id), title: instrument.displayName,
            detail: [instrument.symbol, instrument.quoteCurrency].compactMap { $0 }.joined(separator: " · "),
            quote: instrument.currentQuote, source: instrument.quoteSource, timezone: timezone,
            state: instrument.archivedAt != nil ? strings.account("archived") :
                instrument.managedProductId != nil ? strings.maintenance("market.managed") : nil,
            artwork: DirectoryIcons.instrumentArtwork(instrument.iconKey, type: instrument.type,
                id: instrument.id, usesTypeIcon: instrument.usesTypeIcon))
    }

    private func row(target: MarketTarget, title: String, detail: String?, quote: MarketQuote?, source: String?,
                     timezone: String, state: String?, artwork: EntityIcon.Artwork? = nil) -> some View {
        let latest = quote.map { MarketPresentation.quoteValue($0, target: target, strings: strings) }
            ?? strings.maintenance("market.noQuote")
        let rule = MarketPresentation.configuredSource(source, strings: strings)
        let quoteSource = quote.map { MarketPresentation.source($0.sourceKind, key: $0.sourceKey, strings: strings) }
        let date = quote.map { MarketPresentation.displayDate($0.effectiveDate, quotedAt: $0.quotedAt, timezone: timezone, strings: strings) }
        let spokenTitle: String
        if case let .fx(base, counter) = target {
            spokenTitle = [base, counter].map { CurrencyBadge.spokenLabel($0, locale: strings.locale) }.joined(separator: " / ")
        } else {
            spokenTitle = title
        }
        return Button {
            newRateTarget = nil
            directSelection = true
            selection = target
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    rowTitle(title, target: target, detail: detail, state: state, artwork: artwork)
                    Spacer(minLength: 12)
                    rowLatest(latest, quote: quote, source: quoteSource ?? rule, date: date)
                    Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 8) {
                    rowTitle(title, target: target, detail: detail, state: state, artwork: artwork)
                    rowLatest(latest, quote: quote, source: quoteSource ?? rule, date: date).frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel([spokenTitle, detail, latest, rule, quoteSource == rule ? nil : quoteSource, state].compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier("maintenance-market-row-" + target.id)
        .help(title)
    }

    private func rowTitle(_ title: String, target: MarketTarget, detail: String?, state: String?, artwork: EntityIcon.Artwork?) -> some View {
        HStack(spacing: 10) {
            if let artwork { EntityIcon(artwork: artwork) }
            VStack(alignment: .leading, spacing: 4) {
                if case let .fx(base, counter) = target {
                    HStack(spacing: 6) {
                        CurrencyCodeLabel(code: base, locale: strings.locale)
                        Text("/").foregroundStyle(.secondary)
                        CurrencyCodeLabel(code: counter, locale: strings.locale)
                    }
                    .font(.body.weight(.semibold))
                } else {
                    Text(title).font(.body.weight(.semibold)).lineLimit(2)
                }
                if let detail, !detail.isEmpty { Text(detail).font(.callout).foregroundStyle(.secondary) }
                if let state { Text(state).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func rowLatest(_ latest: String, quote: MarketQuote?, source: String, date: String?) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(latest).font(.financialAmount(.callout)).multilineTextAlignment(.trailing)
                .foregroundStyle(quote == nil ? .secondary : .primary)
            Text([source, date, quote?.delayed == true ? strings.investment("delayed") : nil]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
    }

    private func matches(_ labels: [String?]) -> Bool {
        SearchMatcher(query, locale: strings.locale).matches(labels.compactMap { $0 })
    }

    private func matchingFocus(_ target: MarketTarget) -> MaintenanceIssue? {
        guard let issue = manualPrefill, let issueTarget = issue.marketTarget else { return nil }
        if target == issueTarget { return issue }
        if case let .fx(a, b) = target, case let .fx(c, d) = issueTarget, a == d && b == c { return issue }
        return nil
    }

    private func completeReviewHandoff() {
        newRateTarget = nil
        directSelection = false
        if let request = pendingReview {
            pendingReview = nil
            onReview(request)
        }
    }
}

struct MarketQuoteInspector: View {
    let paths: LedgerPaths
    let catalog: MaintenanceCatalog
    let strings: AppLocalization
    let allowChoosingPair: Bool
    let onSaved: () -> Void
    let onReview: (MarketSyncRequest) -> Void
    private let onCloseHistory: (() -> Void)?
    private let onHistoryChange: ((MarketHistoryDestination) -> Void)?

    private enum Surface: Equatable { case history, manual, source }
    private struct Query: Equatable {
        let target: MarketTarget
        let range, source: String
        let revision: Int
    }
    private struct PlotPoint: Identifiable {
        let id: Int
        let date: Date
        let value: Double
        let observation: MarketPoint
    }
    @State private var chartHover: ChartHover?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette
    @FocusState private var amountFocused: Bool
    @FocusState private var symbolFocused: Bool
    @State private var target: MarketTarget
    @State private var surface: Surface
    @State private var detail: MarketDetail?
    @State private var detailFailed = false
    @State private var revision = 0
    @State private var preset = "30d"
    @State private var customRange: LedgerDayRange?
    @State private var sourceFilter = "all"
    @State private var stagedManualDate: Date?
    @State private var value = ""
    @State private var quoteDate: Date?
    @State private var delayed = false
    @State private var manualBase = ""
    @State private var manualQuote = ""
    @State private var sourceKind = "manual"
    @State private var providerKey = ""
    @State private var providerSymbol = ""
    @State private var sourceOverride: String?
    @State private var working = false
    @State private var draftError: String?
    @State private var receipt: String?
    @State private var partial = false
    @State private var fxFetchFailed = false

    init(paths: LedgerPaths, catalog: MaintenanceCatalog, target: MarketTarget, strings: AppLocalization,
         focus: MaintenanceIssue?, startsManual: Bool, initialHistory: MarketHistoryDestination? = nil,
         onCloseHistory: (() -> Void)? = nil, onHistoryChange: ((MarketHistoryDestination) -> Void)? = nil,
         onSaved: @escaping () -> Void,
         onReview: @escaping (MarketSyncRequest) -> Void) {
        self.paths = paths
        self.catalog = catalog
        self.strings = strings
        self.allowChoosingPair = startsManual
        self.onSaved = onSaved
        self.onReview = onReview
        self.onCloseHistory = onCloseHistory
        self.onHistoryChange = onHistoryChange
        _target = State(initialValue: target)

        if let initialHistory {
            _preset = State(initialValue: initialHistory.preset)
            _sourceFilter = State(initialValue: initialHistory.source)
        }
        let start = focus?.rangeStart ?? initialHistory?.range?.from
        let date = start.flatMap { catalog.calendar?.day($0) }
        let manualDate = date.flatMap { date in
            catalog.calendar?.day(catalog.today).flatMap { date <= $0 ? date : nil }
        }
        _stagedManualDate = State(initialValue: manualDate)
        if let calendar = catalog.calendar, let date,
           let end = (focus?.rangeEnd ?? initialHistory?.range?.to ?? start).flatMap(calendar.day) {
            _customRange = State(initialValue: calendar.range(start: date, end: end))
        }
        let instrument: MarketInstrument?
        if case .instrument(let id) = target { instrument = catalog.instruments.first { $0.id == id } }
        else { instrument = nil }
        let canEdit = instrument.map { $0.archivedAt == nil && $0.managedProductId == nil && $0.quoteSource != "agent" } ?? target.isFX
        let manual = (startsManual || focus?.action == "manual_entry") && canEdit
        _surface = State(initialValue: manual ? .manual : .history)
        if manual {
            _quoteDate = State(initialValue: manualDate)
            if case let .fx(base, quote) = target {
                _manualBase = State(initialValue: base)
                _manualQuote = State(initialValue: quote)
            }
        }
    }

    private var instrument: MarketInstrument? {
        guard case .instrument(let id) = target else { return nil }
        return catalog.instruments.first { $0.id == id }
    }

    private var pair: MarketFXPair? {
        guard case let .fx(base, quote) = target else { return nil }
        return catalog.fxPairs.first {
            ($0.currencyA == base && $0.currencyB == quote) || ($0.currencyA == quote && $0.currencyB == base)
        }
    }

    private var title: String {
        instrument?.displayName ??
            (target.isFX ? MarketPresentation.pairName(target) : strings.maintenance("market.unavailable"))
    }

    private var currentSource: String? { sourceOverride ?? instrument?.quoteSource ?? pair?.sourceKind }
    private var catalogQuote: MarketQuote? {
        if let instrument { return instrument.currentQuote }
        guard case let .fx(base, counter) = target, let quote = pair?.currentQuote,
              quote.baseCurrency == base, quote.quoteCurrency == counter else { return nil }
        return quote
    }
    private var canManage: Bool {
        if target.isFX { return true }
        return instrument.map { $0.archivedAt == nil && $0.managedProductId == nil } ?? false
    }
    private var canWriteManual: Bool { canManage && (target.isFX || currentSource != "agent") }
    private var canFetchFX: Bool { target.isFX && catalog.fxProvider == "frankfurter" }
    private var needsFXFetch: Bool {
        guard canFetchFX else { return false }
        if fxFetchFailed { return true }
        guard let status = detail?.fxAvailability else { return (detail?.fxQuote ?? catalogQuote) == nil }
        return !status.currentAvailable || status.openingWork?.isEmpty == false || status.missing?.isEmpty == false
    }
    private var fxDoneIsPrimary: Bool { surface == .history && canFetchFX && !needsFXFetch && !working }
    private var marketSources: [String] { catalog.quoteSources ?? ["manual", "provider", "agent"] }
    private var historyDestination: MarketHistoryDestination {
        let range = customRange.flatMap { selected in
            catalog.calendar.map { WealthHistoryRange(from: $0.label(selected.start), to: $0.label(selected.end)) }
        }
        return MarketHistoryDestination(target: target, range: range, preset: preset, source: sourceFilter)
    }

    private var query: Query {
        let range = historyDestination.range.map { $0.from + ":" + $0.to }
        return Query(target: target, range: range ?? preset, source: sourceFilter, revision: revision)
    }

    var body: some View {
        let inlinePage = onCloseHistory != nil
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if let instrument {
                    EntityIcon(artwork: DirectoryIcons.instrumentArtwork(instrument.iconKey, type: instrument.type,
                        id: instrument.id, usesTypeIcon: instrument.usesTypeIcon))
                }
                Text(title)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("maintenance-market-title")
            }
            .modifier(InlineMainPageColumn(active: inlinePage))
            Divider()
                .modifier(InlineMainPageColumn(active: inlinePage))
            VerticalScrollView(trailingPadding: inlinePage ? 0 : 8) {
                inspectorContent
                    .modifier(InlineMainPageColumn(active: inlinePage))
            }
            .scrollEdgeEffectStyle(.hard, for: .top)
            .frame(minHeight: 180, maxHeight: inlinePage ? CGFloat.infinity : 480)
            Divider()
                .modifier(InlineMainPageColumn(active: inlinePage))
            footer
                .padding(.bottom, inlinePage ? MainPageLayout.inset : 0)
                .modifier(InlineMainPageColumn(active: inlinePage))
        }
        .padding(inlinePage ? 0 : 20)
        .frame(minWidth: inlinePage ? nil : 390, idealWidth: 560,
               maxWidth: inlinePage ? .infinity : 660, alignment: .leading)
        .interactiveDismissDisabled(working)
        .onExitCommand(perform: fxDoneIsPrimary ? { closeInspector() } : nil)
        .onChange(of: historyDestination) { _, next in onHistoryChange?(next) }
        .onLedgerInvalidation(paths, scope: .maintenance) {
            sourceOverride = nil
            revision += 1
        }
        .task(id: query) { await load(query) }
        .task(id: surface) {
            if surface == .manual { amountFocused = true }
        }
    }

    private var inspectorContent: some View {
        VStack(alignment: .leading, spacing: 13) {
            if fxFetchFailed && surface == .history {
                InlineErrorBanner(message: strings.maintenance("market.fxFetchFailed"))
                    .accessibilityIdentifier("maintenance-market-fetch-error")
            }
            if let receipt {
                StatusBadge(label: receipt, symbol: partial ? "exclamationmark.circle" : "checkmark.circle",
                            tone: partial ? .warning : .success)
                    .font(.callout)
                    .accessibilityIdentifier("maintenance-market-receipt")
            }
            switch surface {
            case .history: history
            case .manual: manualEditor
            case .source: sourceEditor
            }
            if let draftError {
                InlineErrorBanner(message: draftError)
                    .accessibilityIdentifier("maintenance-market-form-error")
            }
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(working)
    }

    @ViewBuilder private var history: some View {
        SectionPanel(style: .inset) {
            VStack(alignment: .leading, spacing: 6) {
                Text(strings.maintenance("market.latest"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let quote = detail?.instrumentQuote ?? detail?.fxQuote ?? catalogQuote {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(latestValue(quote))
                            .font(.financialAmount(.title2))
                            .textSelection(.enabled)
                            .accessibilityIdentifier("maintenance-market-latest")
                        Spacer(minLength: 6)
                        if quote.delayed {
                            StatusBadge(label: strings.investment("delayed"), symbol: "clock", tone: .neutral)
                                .font(.caption)
                        }
                    }
                    let meta = [
                        MarketPresentation.source(quote.sourceKind, key: quote.sourceKey, strings: strings),
                        quote.effectiveDate.flatMap { $0.isEmpty ? nil : strings.civilDate($0) },
                        strings.historyTime(quote.quotedAt, timezone: catalog.timezone)
                    ].compactMap { $0 }.joined(separator: " · ")
                    Text(meta)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else {
                    Text(strings.maintenance("market.noQuote"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("maintenance-market-no-quote")
                }
            }
        }
        if !canManage {
            let key = instrument?.managedProductId != nil ? "market.managed" :
                instrument?.archivedAt != nil ? "market.readOnly" : "market.unavailable"
            Text(strings.maintenance(key)).font(.callout).foregroundStyle(.secondary)
        }
        if let availability = detail?.fxAvailability { fxStatus(availability) }
        Divider().opacity(0.6)
        historyControls
        historyResults
    }

    private func latestValue(_ quote: MarketQuote) -> String {
        if case let .fx(base, counter) = target, let rate = detail?.fxDisplayRate {
            return MoneyText.exchangeRate(rate, base: base, quote: counter, strings: strings)
        }
        return MarketPresentation.quoteValue(quote, target: target, strings: strings)
    }

    private func fxStatus(_ status: FXAvailability) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            widthAwareFact(strings.maintenance("market.fxCurrent"),
                           strings.maintenance(status.currentAvailable ? "market.fxCurrentAvailable" : "market.noQuote"))
            if let anchor = status.openingAnchor {
                widthAwareFact(strings.maintenance("market.fxOpening"), strings.civilDate(anchor))
            } else if status.needsManual {
                widthAwareFact(strings.maintenance("market.fxOpening"), strings.maintenance("market.fxManualNeeded"))
            } else if let work = status.openingWork, !work.isEmpty {
                widthAwareFact(strings.maintenance("market.fxOpening"), fxMissing(work))
            }
            if let missing = status.missing, !missing.isEmpty {
                widthAwareFact(strings.maintenance("market.fxHistory"), fxMissing(missing))
            }
            if let date = status.pendingDate, let next = status.nextCheckAt {
                widthAwareFact(strings.maintenance("market.fxHistory"),
                               strings.maintenance("market.fxPending", strings.civilDate(date),
                                                   strings.historyTime(next, timezone: catalog.timezone)))
            } else if !status.openingMissing && status.missing?.isEmpty != false && !status.unavailable {
                widthAwareFact(strings.maintenance("market.fxHistory"), strings.maintenance("market.fxHistoryReady"))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("maintenance-fx-status")
    }

    private func fxMissing(_ ranges: [FXAvailability.Range]) -> String {
        let dates = ranges.map { strings.maintenanceRange($0.start, $0.end) ?? strings.civilDate($0.start) }
        return strings.maintenance("market.fxMissing", dates.joined(separator: ", "))
    }

    private var historyControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            ChartHeader(title: strings.maintenance("market.quotes")) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        periodControl
                        customPeriodControl
                    }
                    VStack(alignment: .trailing, spacing: 6) {
                        periodControl
                        customPeriodControl
                    }
                }
            }
            HStack {
                Picker(strings.maintenance(target.isFX ? "market.historySourceFilter" : "market.source"), selection: $sourceFilter) {
                    Text(strings.maintenance("market.allSources")).tag("all")
                    ForEach(marketSources, id: \.self) { source in
                        Text(MarketPresentation.configuredSource(source, strings: strings)).tag(source)
                    }
                }
                .fixedSize()
                .accessibilityIdentifier("maintenance-market-history-source")
                if case let .fx(base, quote) = target {
                    Spacer()
                    Button(strings.maintenance("market.swap")) {
                        target = .fx(quote, base)
                        detail = nil
                    }
                    .accessibilityIdentifier("maintenance-market-swap")
                }
            }
        }
    }

    private var periodControl: some View {
        let presets = ["30d", "ytd", "1y", "all"]
        return GlassSegmentedPicker(title: strings.maintenance("market.range"), selection: Binding(
            get: { customRange == nil ? preset : "" },
            set: { next in if !next.isEmpty { preset = next; customRange = nil } }
        ), options: presets, accessibilityID: "maintenance-market-history-range") { item in
            item == "ytd" ? strings.maintenance("market.yearToDate") : strings.investment("range." + item)
        }
    }

    @ViewBuilder private var customPeriodControl: some View {
        if let calendar = catalog.calendar, let today = calendar.day(catalog.today) {
            LedgerDateRangePicker(title: strings.maintenance("market.custom"), selection: $customRange, dates: calendar,
                                  referenceDay: today, strings: strings, accessibilityID: "maintenance-market-custom-range",
                                  glass: true)
        }
    }

    @ViewBuilder private var historyResults: some View {
        if detailFailed {
            InlineErrorBanner(message: strings.maintenance("market.failed"), retryTitle: strings.text(.retry)) { revision += 1 }
                .accessibilityIdentifier("maintenance-market-history-error")
        } else if let detail {
            if detail.series.observations.isEmpty {
                Text(strings.maintenance(detail.series.outsideRange ? "market.emptyRange" : "market.noHistory"))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("maintenance-market-history-empty")
                if detail.series.outsideRange {
                    Button(strings.investment("range.all")) { preset = "all"; customRange = nil }
                        .accessibilityIdentifier("maintenance-market-show-all")
                }
            } else {
                plot(detail.series.points)
                if let instrument, detail.series.observations.contains(where: { ($0.currency ?? instrument.quoteCurrency) != instrument.quoteCurrency }) {
                    Text(strings.maintenance("market.otherCurrency")).font(.callout).foregroundStyle(.secondary)
                }
                observations(detail.series.observations)
            }
        } else {
            ProgressView(strings.maintenance("market.loading"))
                .accessibilityIdentifier("maintenance-market-history-loading")
        }
    }

    @ViewBuilder private func plot(_ series: [MarketPoint]) -> some View {
        let points = series.enumerated().compactMap { index, point -> PlotPoint? in
            if let instrument, let currency = point.currency, currency != instrument.quoteCurrency { return nil }
            guard let value = Double(point.value), value.isFinite,
                  let day = point.effectiveDate.flatMap({ catalog.calendar?.day($0) }) ?? MarketPresentation.instant(point.quotedAt)
            else { return nil }
            return PlotPoint(id: index, date: day, value: value, observation: point)
        }
        if points.count > 1, let baseline = points.map(\.value).min() {
            let calendar = catalog.calendar ?? LedgerCalendar(timeZone: .gmt)
            let days = Dictionary(grouping: points) { point in
                point.observation.effectiveDate ?? calendar.label(point.date)
            }
            let hoverPoint = points.first { String($0.id) == chartHover?.detail.id }
            ChartPanel(title: strings.maintenance("market.chart"), rows: [FinancialChartRow](), strings: strings) { _ in
                quotePlot(points, baseline: baseline, hoverPoint: hoverPoint)
                    .environment(\.timeZone, calendar.calendar.timeZone)
                    .chartPlotInteractions(hover: $chartHover, detail: { proxy, location in
                        guard let instant = proxy.value(atX: location.x, as: Date.self),
                              let nearest = days[calendar.label(instant)]?.min(by: {
                                  abs($0.date.timeIntervalSince(instant)) < abs($1.date.timeIntervalSince(instant))
                              }) else { return nil }
                        let point = nearest.observation
                        let date = MarketPresentation.displayDate(point.effectiveDate, quotedAt: point.quotedAt,
                                                                   timezone: catalog.timezone, strings: strings)
                        let unit = point.currency ?? instrument?.quoteCurrency ?? target.quoteCurrency
                        return .init(id: String(nearest.id), title: date,
                                     primary: .init(marketValue(point.value, currency: unit)),
                                     rows: [.init(strings.maintenance("market.source"),
                                                  MarketPresentation.source(point.sourceKind, key: point.sourceKey, strings: strings))],
                                     status: point.delayed ? .init(strings.investment("delayed")) : nil)
                    })
                    .onChange(of: points.map(\.date)) { chartHover = nil }
                    .accessibilityLabel(strings.maintenance("market.chart"))
                    .accessibilityIdentifier("maintenance-market-chart")
            }
        }
    }

    private func quotePlot(_ points: [PlotPoint], baseline: Double, hoverPoint: PlotPoint?) -> some View {
        Chart {
            ForEach(points) { point in
                AreaMark(x: .value(strings.text(.chartDate), point.date),
                         yStart: .value(strings.maintenance("market.value"), baseline),
                         yEnd: .value(strings.maintenance("market.value"), point.value))
                    .foregroundStyle(.linearGradient(colors: [palette.series.opacity(0.24), palette.series.opacity(0.03)],
                                                    startPoint: .top, endPoint: .bottom))
                    .accessibilityHidden(true)
            }
            ForEach(points) { point in
                LineMark(x: .value(strings.text(.chartDate), point.date),
                         y: .value(strings.maintenance("market.value"), point.value))
                    .foregroundStyle(palette.series)
            }
            if let hoverPoint {
                RuleMark(x: .value(strings.text(.chartDate), hoverPoint.date))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(palette.chartGrid)
                    .accessibilityHidden(true)
                PointMark(x: .value(strings.text(.chartDate), hoverPoint.date),
                          y: .value(strings.maintenance("market.value"), hoverPoint.value))
                    .symbolSize(70)
                    .foregroundStyle(palette.series)
                    .accessibilityHidden(true)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartYAxis {
            AxisMarks { mark in
                AxisGridLine().foregroundStyle(palette.chartGridSubtle)
                AxisValueLabel {
                    if let value = mark.as(Double.self) {
                        Text(MoneyText.axis(value, strings: strings)).monospacedDigit()
                    }
                }
            }
        }
        .frame(height: 135)
    }

    private func marketValue(_ value: String, currency: String?) -> String {
        if case let .fx(base, quote) = target {
            return MoneyText.exchangeRate(value, base: base, quote: quote, strings: strings)
        }
        return MoneyText.unitPrice(value, currency: currency, strings: strings)
    }

    private func observations(_ observations: [MarketPoint]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(strings.maintenance("market.observations"))
                .font(.headline).accessibilityAddTraits(.isHeader)
            SectionPanel(style: .inset) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(observations.reversed().enumerated()), id: \.offset) { index, point in
                        let date = MarketPresentation.displayDate(point.effectiveDate, quotedAt: point.quotedAt, timezone: catalog.timezone, strings: strings)
                        let label = MarketPresentation.source(point.sourceKind, key: point.sourceKey, strings: strings)
                        let units = point.currency ?? instrument?.quoteCurrency ?? target.quoteCurrency
                        let sourceLine = [label, point.delayed ? strings.investment("delayed") : nil]
                            .compactMap { $0 }
                            .joined(separator: " · ")
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(date)
                                    .font(.callout.weight(.medium))
                                    .monospacedDigit()
                                Spacer(minLength: 8)
                                Text(marketValue(point.value, currency: units))
                                    .font(.financialAmount(.callout))
                                    .textSelection(.enabled)
                                    .help(point.value)
                            }
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(sourceLine)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                if point.effectiveDate != nil {
                                    Text(strings.historyTime(point.quotedAt, timezone: catalog.timezone))
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                        .monospacedDigit()
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        .alternatingDataRow(index)
                        .accessibilityIdentifier("maintenance-market-observation-" + String(index))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("maintenance-market-observations")
        .chartDataCopy(strings) {
            observations.reversed().map { point in
                [MarketPresentation.displayDate(point.effectiveDate, quotedAt: point.quotedAt,
                                                timezone: catalog.timezone, strings: strings),
                 point.value,
                 point.currency ?? instrument?.quoteCurrency ?? target.quoteCurrency ?? "",
                 MarketPresentation.source(point.sourceKind, key: point.sourceKey, strings: strings),
                 point.delayed ? strings.investment("delayed") : ""]
            }
        }
    }

    private var manualEditor: some View {
        ResponsiveFormRows {
            VStack(alignment: .leading, spacing: 10) {
                Text(strings.maintenance(target.isFX ? "market.addFX" : "market.addPrice")).font(.headline)
                if target.isFX {
                    if allowChoosingPair {
                        currencyPicker("market.base", value: $manualBase, id: "maintenance-market-manual-base")
                        currencyPicker("market.counter", value: $manualQuote, id: "maintenance-market-manual-quote")
                    }
                    widthAwareFact(strings.maintenance("market.direction"), "1 " + manualBase + " = … " + manualQuote)
                    if manualBase == manualQuote {
                        InlineErrorBanner(message: strings.maintenance("market.distinctCurrencies"))
                    }
                }
                let currency = target.isFX ? manualQuote : instrument?.quoteCurrency ?? ""
                let rules = target.isFX
                    ? DecimalDraftRules(allowsNegative: false, integerDigits: 8, fractionDigits: 12)
                    : DecimalDraftRules(allowsNegative: false, integerDigits: 12, fractionDigits: 8)
                ExactAmountField(title: strings.maintenance(target.isFX ? "market.rate" : "market.unitPrice"),
                                 draft: $value, currency: currency, rules: rules, displayFractionDigits: rules.fractionDigits,
                                 showError: false, focus: $amountFocused, strings: strings, accessibilityID: "maintenance-market-manual-value")
                if let calendar = catalog.calendar, let today = calendar.day(catalog.today) {
                    Toggle(strings.maintenance("market.useDate"), isOn: Binding(
                        get: { quoteDate != nil },
                        set: { quoteDate = $0 ? today : nil }
                    ))
                    .accessibilityIdentifier("maintenance-market-manual-date-toggle")
                    if quoteDate != nil {
                        LedgerDateField(title: strings.maintenance("market.effectiveDate"), date: Binding(
                            get: { quoteDate ?? today }, set: { quoteDate = $0 }
                        ), bounds: .distantPast...today, dates: calendar, strings: strings, clock: { today },
                           accessibilityID: "maintenance-market-manual-date")
                    }
                }
                if !target.isFX {
                    Toggle(strings.investment("delayed"), isOn: $delayed)
                        .accessibilityIdentifier("maintenance-market-manual-delayed")
                }
            }
        }
    }

    private func currencyPicker(_ key: String, value: Binding<String>, id: String) -> some View {
        let title = strings.maintenance(key)
        return LabeledContent(title) {
            EntitySearchPicker.currency(title: title, codes: catalog.currencies, selection: value,
                                        strings: strings, accessibilityID: id, allowsClearing: false)
        }
    }

    private var sourceEditor: some View {
        ResponsiveFormRows {
            VStack(alignment: .leading, spacing: 10) {
                Text(strings.maintenance("market.changeSource")).font(.headline)
                FormPickerRow(title: strings.maintenance("market.source"), selection: $sourceKind,
                              options: marketSources, accessibilityID: "maintenance-market-source-kind") {
                    MarketPresentation.configuredSource($0, strings: strings)
                }
                if sourceKind == "provider" {
                    if target.isFX {
                        LabeledContent(strings.maintenance("market.provider"),
                                       value: MarketPresentation.provider(catalog.fxProvider) ?? catalog.fxProvider)
                    } else {
                        let choices = catalog.instrumentProviders ?? ["yahoo_finance", "coingecko"]
                        FormPickerRow(title: strings.maintenance("market.provider"), selection: $providerKey,
                                      options: [""] + choices, accessibilityID: "maintenance-market-source-provider") {
                            $0.isEmpty ? strings.maintenance("market.chooseProvider") : MarketPresentation.provider($0) ?? $0
                        }
                        let label = strings.maintenance("market.providerSymbol")
                        LabeledContent(label) {
                            TextField(label, text: $providerSymbol)
                                .labelsHidden().focused($symbolFocused)
                                .accessibilityIdentifier("maintenance-market-source-symbol")
                        }
                    }
                }
            }
        }
    }

    private func widthAwareFact(_ label: String, _ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            LabeledContent(label) { Text(value).monospacedDigit().textSelection(.enabled) }
            VStack(alignment: .leading, spacing: 3) {
                Text(label).foregroundStyle(.secondary)
                Text(value).monospacedDigit().textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var footer: some View {
        HStack {
            if working { ProgressView().controlSize(.small) }
            if surface != .history {
                Button(strings.catalog("catalog.cancel")) { closeDraft() }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("maintenance-market-editor-cancel")
                Spacer()
                Button(strings.directory("save")) {
                    if surface == .manual { saveManual() } else { saveSource() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("maintenance-market-save")
            } else {
                Menu(strings.maintenance("market.actions")) {
                    if canWriteManual {
                        Button(strings.maintenance(target.isFX ? "market.addFX" : "market.addPrice"), action: startManual)
                            .accessibilityIdentifier("maintenance-market-manual")
                    }
                    if canManage {
                        Button(strings.maintenance("market.changeSource"), action: startSource)
                            .accessibilityIdentifier("maintenance-market-source")
                    }
                    if canManage && !target.isFX && currentSource == "provider" {
                        Button(strings.maintenance("market.reviewTarget")) { onReview(target.request) }
                            .accessibilityIdentifier("maintenance-market-review-target")
                    }
                }
                .disabled(!canManage)
                .accessibilityIdentifier("maintenance-market-actions")
                Spacer()
                if fxDoneIsPrimary {
                    doneButton
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    doneButton.keyboardShortcut(.cancelAction)
                }
                if needsFXFetch {
                    let key = fxFetchFailed ? "market.retryFX" : (currentSource == "provider" ? "market.getFX" : "market.useFrankfurter")
                    Button(strings.maintenance(key), action: fetchFX)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("maintenance-market-fetch-fx")
                }
            }
        }
        .disabled(working)
    }

    private var doneButton: some View {
        Button(strings.maintenance("market.done"), action: closeInspector)
            .accessibilityIdentifier("maintenance-market-close")
    }

    private func closeInspector() {
        if let onCloseHistory { onCloseHistory() } else { dismiss() }
    }

    private func fetchFX() {
        guard !working else { return }
        let query = query
        let configure = currentSource != "provider"
        working = true
        draftError = nil
        receipt = nil
        fxFetchFailed = false
        Task {
            defer {
                working = false
                onSaved()
            }
            do {
                if configure {
                    try await MaintenanceClient.setSource(paths, query.target, sourceKind: "provider", providerKey: nil, providerSymbol: nil)
                    sourceOverride = "provider"
                }
                let job = try await MaintenanceClient.fetchFX(paths, query.target)
                fxFetchFailed = ["failed", "cancelled"].contains(job.outcome) ||
                    job.blockers?.contains { $0.targetKey != "snapshots" } == true
            } catch {
                fxFetchFailed = true
            }
            do {
                let result = try await MaintenanceClient.detail(paths, query.target, range: query.range, source: query.source)
                guard query == self.query else { return }
                detail = result
                detailFailed = false
            } catch {
                detailFailed = true
                fxFetchFailed = true
            }
        }
    }

    private func load(_ query: Query) async {
        detail = nil
        detailFailed = false
        do {
            let value = try await MaintenanceClient.detail(paths, query.target, range: query.range, source: query.source)
            guard !Task.isCancelled, query == self.query else { return }
            detail = value
        } catch {
            if !Task.isCancelled { detailFailed = true }
        }
    }

    private func startManual() {
        value = ""
        quoteDate = stagedManualDate
        if case let .fx(base, quote) = target { manualBase = base; manualQuote = quote }
        delayed = false
        draftError = nil
        surface = .manual
    }

    private func startSource() {
        sourceKind = currentSource ?? "manual"
        providerKey = instrument?.providerKey ?? ""
        providerSymbol = instrument?.providerSymbol ?? instrument?.symbol ?? ""
        draftError = nil
        surface = .source
    }

    private func closeDraft() {
        if allowChoosingPair { dismiss(); return }
        draftError = nil
        surface = .history
    }

    private func saveManual() {
        guard !working && canWriteManual else { return }
        let rules = target.isFX
            ? DecimalDraftRules(allowsNegative: false, integerDigits: 8, fractionDigits: 12)
            : DecimalDraftRules(allowsNegative: false, integerDigits: 12, fractionDigits: 8)
        guard case .success(let canonical) = rules.parse(value, locale: strings.locale),
              !target.isFX || MoneyText.direction(of: canonical) > 0 else {
            draftError = strings.maintenance("market.invalidValue")
            amountFocused = true
            return
        }
        if target.isFX && (manualBase.isEmpty || manualQuote.isEmpty || manualBase == manualQuote) {
            draftError = strings.maintenance("market.distinctCurrencies")
            return
        }
        let destination: MarketTarget = target.isFX ? .fx(manualBase, manualQuote) : target
        let timestamp = quoteDate.flatMap { catalog.calendar?.label($0) }
            ?? Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(Date())
        working = true
        draftError = nil
        Task { @MainActor in
            defer { working = false }
            do {
                let warning = try await MaintenanceClient.saveManual(paths, destination, value: canonical, quotedAt: timestamp, delayed: delayed)
                if destination != target { target = destination; sourceOverride = nil }
                finishWrite(warning)
            } catch {
                draftError = strings.maintenance("market.saveFailed")
            }
        }
    }

    private func saveSource() {
        guard !working && canManage else { return }
        let provider = sourceKind == "provider" && !target.isFX ? providerKey : nil
        let symbol = provider == nil ? nil : providerSymbol.trimmingCharacters(in: .whitespacesAndNewlines)
        if let provider, provider.isEmpty || symbol == "" {
            draftError = strings.maintenance("market.providerRequired")
            symbolFocused = true
            return
        }
        working = true
        draftError = nil
        Task { @MainActor in
            defer { working = false }
            do {
                let warning = try await MaintenanceClient.setSource(paths, target, sourceKind: sourceKind,
                                                                    providerKey: provider, providerSymbol: symbol)
                sourceOverride = sourceKind
                finishWrite(warning)
            } catch {
                draftError = strings.maintenance("market.saveFailed")
            }
        }
    }

    private func finishWrite(_ warning: String?) {
        partial = warning != nil && warning != ""
        receipt = strings.maintenance(partial ? "market.partialSaved" : "market.saved")
        surface = .history
        revision += 1
        onSaved()
    }
}

private extension MarketTarget {
    var isFX: Bool { if case .fx = self { return true }; return false }
    var quoteCurrency: String? { if case let .fx(_, quote) = self { return quote }; return nil }
}

enum MarketPresentation {
    static func pairName(_ target: MarketTarget) -> String {
        if case let .fx(base, quote) = target { return base + " / " + quote }
        return ""
    }

    static func provider(_ raw: String?) -> String? {
        switch raw {
        case "yahoo_finance": "Yahoo Finance"
        case "coingecko": "CoinGecko"
        case "frankfurter": "Frankfurter"
        case "ecb": "ECB"
        default: nil
        }
    }

    static func configuredSource(_ source: String?, strings: AppLocalization) -> String {
        switch source {
        case "manual", "provider", "agent":
            strings.investmentLabel("quote", source ?? "")
        default:
            strings.maintenance("market.sourceMissing")
        }
    }

    static func source(_ source: String, key: String?, strings: AppLocalization) -> String {
        let label = configuredSource(source, strings: strings)
        return provider(key).map { strings.text(.joinedDetails, label, $0) } ?? label
    }

    static func instant(_ value: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value)) ??
            (try? Date.ISO8601FormatStyle().parse(value))
    }

    static func displayDate(_ effectiveDate: String?, quotedAt: String, timezone: String, strings: AppLocalization) -> String {
        if let effectiveDate, !effectiveDate.isEmpty { return strings.civilDate(effectiveDate) }
        return strings.historyTime(quotedAt, timezone: timezone)
    }

    static func quoteValue(_ quote: MarketQuote, target: MarketTarget, strings: AppLocalization) -> String {
        guard let value = quote.unitPrice ?? quote.rate ?? quote.value else { return strings.maintenance("market.noQuote") }
        if case let .fx(base, counter) = target {
            return MoneyText.exchangeRate(value, base: quote.baseCurrency ?? base, quote: quote.quoteCurrency ?? counter, strings: strings)
        }
        return MoneyText.unitPrice(value, currency: quote.currency, strings: strings)
    }


}
