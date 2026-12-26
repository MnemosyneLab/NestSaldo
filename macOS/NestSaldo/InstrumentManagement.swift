import SwiftUI

enum InstrumentSheet: Identifiable {
    case new
    case edit(LedgerInstrument)
    case closure(LedgerInstrument)

    var instrument: LedgerInstrument? {
        switch self {
        case .new: nil
        case let .edit(item), let .closure(item): item
        }
    }

    var id: String {
        switch self {
        case .new: "new"
        case let .edit(item): "edit-" + item.id
        case let .closure(item): "closure-" + item.id
        }
    }
}

struct InstrumentTypeGroup<Item>: Identifiable {
    let id: String
    let title: String
    let items: [Item]

    static func grouped(_ items: [Item], by type: KeyPath<Item, String>, strings: AppLocalization) -> [Self] {
        Dictionary(grouping: items) { $0[keyPath: type] }
            .map { Self(id: $0.key, title: strings.investmentLabel("type", $0.key), items: $0.value) }
            .sorted {
                let order = $0.title.localizedStandardCompare($1.title)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }
}

struct InstrumentCatalogView<Actions: View>: View {
    let catalog: InstrumentCatalog?
    let failed: Bool
    let feedback: String?
    let writeFailed: Bool
    var dismissFeedback: (() -> Void)? = nil
    @Binding var query: String
    @Binding var showArchived: Bool
    let selectedID: String?
    let strings: AppLocalization
    let retry: () -> Void
    let open: (String) -> Void
    @ViewBuilder let actions: (LedgerInstrument) -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack { search.frame(width: 245); archived.fixedSize() }
                VStack(alignment: .leading) { search; archived }
            }
            .mainPageColumn()
            if let feedback {
                HStack(spacing: 6) {
                    StatusBadge(label: feedback, symbol: writeFailed ? "exclamationmark.circle" : "checkmark.circle",
                                tone: writeFailed ? .loss : .success)
                    if let dismissFeedback {
                        Button(action: dismissFeedback) {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(strings.catalog("catalog.clear"))
                    }
                }
                .mainPageColumn()
            }
            if let catalog {
                if failed {
                    HStack {
                        Text(strings.investment("failed")).foregroundStyle(.secondary)
                        Button(strings.text(.retry), action: retry)
                    }
                    .mainPageColumn()
                }
                results(catalog)
            } else if failed {
                ProductStateView(title: strings.investment("failed"), symbol: "exclamationmark.triangle",
                                 detail: strings.investment("failed.detail")) {
                    Button(strings.text(.retry), action: retry)
                }
            } else {
                ProgressView(strings.investment("loading")).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var search: some View {
        InlineSearchField(placeholder: strings.investment("instrument.search"), text: $query,
                          clearLabel: strings.catalog("catalog.clear"), accessibilityID: "instrument-search")
    }

    private var archived: some View {
        Toggle(strings.directory("showArchived"), isOn: $showArchived)
            .accessibilityIdentifier("instrument-show-archived")
    }

    private func results(_ catalog: InstrumentCatalog) -> some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matcher = SearchMatcher(search, locale: strings.locale, mode: .systemPhrase)
        let items = catalog.instruments.filter { item in
            item.managedProductId == nil && (showArchived || item.archivedAt == nil) && matcher.matches(
                [item.name, item.shortName, item.symbol, item.isin, item.marketCode, item.providerSymbol, item.quoteCurrency]
                    .compactMap { $0 })
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let groups = InstrumentTypeGroup.grouped(items, by: \.type, strings: strings)
        return Group {
            if items.isEmpty {
                ProductStateView(title: strings.investment(search.isEmpty ? "instrument.empty" : "instrument.noMatches"),
                                 symbol: "magnifyingglass", detail: strings.investment("instrument.emptyHint")) {}
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 13) {
                        ForEach(groups) { group in
                            GroupedSectionCard {
                                HStack(spacing: 6) {
                                    EntityIcon(artwork: DirectoryIcons.instrumentTypeArtwork(group.id), size: 18)
                                    Text(group.title).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                                }
                            } content: {
                                AlternatingRows(group.items, isSelected: { $0.id == selectedID }, interactive: true) { item in
                                    HStack(spacing: 8) {
                                        Button { open(item.id) } label: {
                                            HStack(spacing: 10) {
                                                EntityIcon(artwork: DirectoryIcons.instrumentArtwork(item.iconKey,
                                                    type: item.type, id: item.id, usesTypeIcon: item.usesTypeIcon))
                                                VStack(alignment: .leading, spacing: 3) {
                                                    Text(item.displayName).font(.body.weight(.medium))
                                                    Text([item.symbol, item.quoteCurrency,
                                                          strings.investmentLabel("quote", item.quoteSource)].compactMap { $0 }
                                                        .joined(separator: " · "))
                                                        .font(.caption).foregroundStyle(.secondary)
                                                    if item.archivedAt != nil {
                                                        Text(strings.directory("archived")).font(.caption).foregroundStyle(.secondary)
                                                    }
                                                }
                                                Spacer(minLength: 0)
                                                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                                            }
                                            .multilineTextAlignment(.leading)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu { actions(item) }
                                        .accessibilityAddTraits(selectedID == item.id ? .isSelected : [])
                                        .help(item.name)
                                        .accessibilityIdentifier("instrument-catalog-row")
                                        actions(item)
                                    }
                                    .padding(.horizontal, 2)
                                    .padding(.vertical, 6)
                                }
                            }
                        }
                    }
                    .mainPageColumn()
                }
                .scrollEdgeEffectStyle(.hard, for: .top)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("instrument-catalog")
            }
        }
    }
}

struct InstrumentEditor: View {
    let paths: LedgerPaths
    let options: LedgerFormContext
    let catalog: InstrumentCatalog
    let instrument: LedgerInstrument?
    let strings: AppLocalization
    let saved: (LedgerInstrument) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool
    @AccessibilityFocusState private var failureFocused: Bool
    @FocusState private var symbolFocused: Bool
    @State private var input: InstrumentSetup
    @State private var providerDraft: MarketProviderDraft
    @State private var saving = false
    @State private var failure: String?

    init(paths: LedgerPaths, options: LedgerFormContext, catalog: InstrumentCatalog, instrument: LedgerInstrument?,
         strings: AppLocalization, saved: @escaping (LedgerInstrument) -> Void) {
        self.paths = paths
        self.options = options
        self.catalog = catalog
        self.instrument = instrument
        self.strings = strings
        self.saved = saved
        _input = State(initialValue: InstrumentSetup(instrument, defaultCurrency: options.baseCurrency))
        _providerDraft = State(initialValue: MarketProviderDraft(key: instrument?.providerKey, symbol: instrument?.providerSymbol))
    }

    private var title: String { strings.investment(instrument == nil ? "newInstrument" : "instrument.edit") }
    private var metal: Bool { !input.metalTemplate.isEmpty }
    private var providers: [String] {
        catalog.providers.filter { $0 != "coingecko" || input.type == "crypto" }
    }

    var body: some View {
        EditorSheet(title: title, issueField: failure != nil ? "failure" : nil,
                    busy: saving, dismissLocked: saving, preferredWidth: 500, scrollHeight: 470) {
            ResponsiveFormRows {
                VStack(alignment: .leading, spacing: 12) {
                    identityFields
                    if !metal {
                        Divider()
                        instrumentIdentity
                    }
                    Divider()
                    quoteFields
                }
            }
            .padding(.vertical, 3)
            .padding(.trailing, 8)
        } banner: {
            if let failure {
                FormIssueBanner(message: failure, id: "investment-instrument-error", focus: $failureFocused)
            }
        } footer: {
            HStack {
                Button(strings.catalog("catalog.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button(strings.directory("save"), action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("investment-instrument-save")
            }
            .disabled(saving)
        }
        .onChange(of: input.type) { _, type in
            if instrument == nil && type != "precious_metal" { input.metalTemplate = "" }
        }
        .onChange(of: input.metalTemplate) { _, template in
            guard instrument == nil else { return }
            input.quantityUnit = template.isEmpty ? "" : "g"
            input.quoteSource = template.isEmpty ? "manual" : "provider"
            providerDraft = MarketProviderDraft()
            input.symbol = ""
            input.marketCode = ""
            input.countryCode = ""
            input.isin = ""
            if !template.isEmpty && input.name.isEmpty { input.name = strings.investment("instrument." + template) }
        }
        .task { nameFocused = true }
    }

    private var identityFields: some View {
        VStack(alignment: .leading, spacing: 9) {
            LabeledContent(strings.investment("instrumentName")) {
                TextField(strings.investment("instrumentName"), text: $input.name)
                    .labelsHidden().focused($nameFocused).accessibilityIdentifier("investment-instrument-name")
            }
            LabeledContent(strings.investment("instrument.shortName")) {
                TextField(strings.investment("instrument.shortName"), text: $input.shortName)
                    .labelsHidden().accessibilityIdentifier("investment-instrument-short-name")
            }
            FormPickerRow(title: strings.investment("instrumentType"), selection: $input.type,
                          options: catalog.instrumentTypes, accessibilityID: "investment-instrument-type",
                          optionImage: DirectoryIcons.instrumentTypeMenuImage) { strings.investmentLabel("type", $0) }
                .disabled(instrument?.metalTemplate?.isEmpty == false)
            if input.type == "precious_metal" {
                FormPickerRow(title: strings.investment("instrument.metal"), selection: $input.metalTemplate,
                              options: ["", "gold", "silver"]) {
                    strings.investment("instrument." + ($0.isEmpty ? "custom" : $0))
                }
                .disabled(instrument != nil)
                if metal {
                    FormPickerRow(title: strings.investment("quantity"), selection: $input.quantityUnit,
                                  options: ["g", "troy_oz"]) {
                        strings.investment($0 == "g" ? "instrument.gram" : "instrument.ounce")
                    }
                    .disabled(instrument != nil)
                }
            }
            LabeledContent(strings.directory("icon")) {
                DirectoryIconPicker(available: ["investment", "stock", "fund", "bond", "market", "coins",
                                                "gem", "property", "collectible", "crypto-logo:btc", "crypto-logo:eth",
                                                "crypto-logo:sol", "crypto-logo:usdc"],
                                    allowBanks: false, kind: .instrument(id: instrument?.id),
                                    inheritedArtwork: DirectoryIcons.instrumentTypeArtwork(input.type),
                                    strings: strings, key: $input.iconKey)
            }
            LabeledContent(strings.ledger("entry.note")) {
                TextField(strings.ledger("entry.note"), text: $input.note).labelsHidden()
            }
        }
    }

    private var instrumentIdentity: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(strings.investment("instrument.identity")).font(.headline).accessibilityAddTraits(.isHeader)
            LabeledContent(strings.investment("symbol")) {
                TextField(strings.investment("symbol"), text: $input.symbol).labelsHidden()
            }
            choice(strings.investment("instrument.market"), items: catalog.markets, value: $input.marketCode) { $0 }
            choice(strings.investment("instrument.country"), items: catalog.countries, value: $input.countryCode) {
                strings.locale.localizedString(forRegionCode: $0) ?? $0
            }
            LabeledContent("ISIN") { TextField("ISIN", text: $input.isin).labelsHidden() }
        }
        .disabled(metal)
    }

    private var quoteFields: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(strings.investment("instrument.quotes")).font(.headline).accessibilityAddTraits(.isHeader)
            LabeledContent(strings.ledger("entry.currency")) {
                if instrument != nil {
                    CurrencyCodeLabel(code: input.quoteCurrency, locale: strings.locale)
                        .help(strings.investment("instrument.currencyFixed"))
                } else {
                    EntitySearchPicker.currency(title: strings.ledger("entry.currency"), codes: options.currencies,
                                                selection: $input.quoteCurrency, strings: strings,
                                                accessibilityID: "investment-instrument-currency", allowsClearing: true)
                }
            }
            FormPickerRow(title: strings.investment("quoteSource"), selection: $input.quoteSource,
                          options: catalog.quoteSources, accessibilityID: "investment-instrument-quote-source") {
                strings.investmentLabel("quote", $0)
            }
            if input.quoteSource == "provider" && !metal {
                choice(strings.catalog("catalog.maintenance.market.provider"), items: providers, value: $providerDraft.key,
                       accessibilityID: "investment-instrument-provider") {
                    switch $0 {
                    case "yahoo_finance": "Yahoo Finance"
                    case "coingecko": "CoinGecko"
                    default: $0
                    }
                }
                MarketProviderSymbolField(draft: $providerDraft, strings: strings, focused: $symbolFocused,
                                          accessibilityID: "investment-instrument-provider-symbol")
            }
        }
    }

    private func choice(_ title: String, items: [String], value: Binding<String>, accessibilityID: String? = nil,
                        label: @escaping (String) -> String) -> some View {
        let current = value.wrappedValue
        let choices = [""] + items + (current.isEmpty || items.contains(current) ? [] : [current])
        return FormPickerRow(title: title, selection: value, options: choices, accessibilityID: accessibilityID) {
            $0.isEmpty ? strings.investment("instrument.unspecified") : label($0)
        }
    }

    private func save() {
        guard !saving else { return }
        failure = nil
        saving = true
        var payload = input
        payload.providerKey = providerDraft.key
        payload.providerSymbol = providerDraft.symbol
        Task {
            defer { saving = false }
            do { saved(try await InvestmentClient.saveInstrument(paths, instrumentID: instrument?.id, input: payload)) }
            catch let error as LedgerFieldFailure {
                switch error.field {
                case "name":
                    failure = strings.investment("nameError")
                    nameFocused = true
                case "shortName":
                    failure = strings.investment("instrument.shortNameError")
                case "provider", "providerKey", "providerSymbol":
                    failure = strings.maintenance(providerDraft.requiredMessageKey)
                    symbolFocused = true
                default:
                    failure = strings.investment("saveError")
                }
            } catch { failure = strings.investment("saveError") }
        }
    }
}

struct InstrumentClosureSheet: View {
    let paths: LedgerPaths
    let instrument: LedgerInstrument
    let options: LedgerFormContext
    let marketTimezones: [String: String]
    let strings: AppLocalization

    @Environment(\.dismiss) private var dismiss
    @AccessibilityFocusState private var errorFocused: Bool
    @State private var day: Date?
    @State private var request: (date: String, id: UUID)?
    @State private var status: String?
    @State private var saving = false
    @State private var failed = false

    var body: some View {
        let zone = instrument.marketCode.flatMap { marketTimezones[$0] } ?? options.timezone
        let timezone = TimeZone(identifier: zone)
        EditorSheet(title: strings.investment("instrument.closure"),
                    issueField: failed ? "error" : nil, busy: saving, dismissLocked: saving,
                    preferredWidth: 420, scrollHeight: 280) {
            VStack(alignment: .leading, spacing: 12) {
                Text(instrument.displayName).font(.headline)
                Text(strings.investment("instrument.closureHint", zone))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let timezone {
                    let dates = LedgerCalendar(timeZone: timezone)
                    ResponsiveFormRows {
                        LedgerDateField(title: strings.investment("instrument.closedDate"), selection: $day, dates: dates,
                                        strings: strings, accessibilityID: "instrument-closure-date",
                                        upperBound: dates.calendar.startOfDay(for: Date()))
                            .disabled(saving || status != nil)
                    }
                    if let status {
                        let pending = status == "pending"
                        StatusBadge(label: strings.investment(pending ? "instrument.closedPending" : "instrument.closedSaved"),
                                    symbol: pending ? "clock" : "checkmark.circle", tone: pending ? .warning : .success)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } banner: {
            if failed {
                FormIssueBanner(message: strings.investment("instrument.closureError"),
                                id: "instrument-closure-error", focus: $errorFocused)
            }
        } footer: {
            if let timezone {
                let dates = LedgerCalendar(timeZone: timezone)
                HStack {
                    Button(status == nil ? strings.catalog("catalog.cancel") : strings.ledger("done")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    if saving { ProgressView().controlSize(.small) }
                    if status == nil {
                        Button(strings.directory("save")) { declare(dates) }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                            .disabled(day == nil)
                            .accessibilityIdentifier("instrument-closure-save")
                    }
                }
                .disabled(saving)
            } else {
                HStack {
                    Spacer()
                    Button(strings.catalog("catalog.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
    }

    private func declare(_ dates: LedgerCalendar) {
        guard !saving, let day else { return }
        let date = dates.label(day)
        let id = request?.date == date ? request?.id ?? UUID() : UUID()
        request = (date, id)
        saving = true
        failed = false
        Task {
            defer { saving = false }
            do {
                status = try await InvestmentClient.closeQuoteDate(paths, instrumentID: instrument.id, operationID: id, date: date).snapshotStatus
            } catch { failed = true }
        }
    }
}
