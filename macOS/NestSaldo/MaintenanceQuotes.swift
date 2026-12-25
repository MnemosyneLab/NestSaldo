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

