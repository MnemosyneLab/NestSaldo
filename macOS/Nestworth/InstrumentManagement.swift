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

struct InstrumentCatalogView<Actions: View>: View {
    let catalog: InstrumentCatalog?
    let failed: Bool
    let feedback: String?
    let writeFailed: Bool
    @Binding var query: String
    @Binding var showArchived: Bool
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
            if let feedback {
                StatusBadge(label: feedback, symbol: writeFailed ? "exclamationmark.circle" : "checkmark.circle",
                            tone: writeFailed ? .loss : .success)
            }
            if let catalog {
                if failed {
                    HStack {
                        Text(strings.investment("failed")).foregroundStyle(.secondary)
                        Button(strings.text(.retry), action: retry)
                    }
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
        TextField(strings.investment("instrument.search"), text: $query)
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("instrument-search")
    }

    private var archived: some View {
        Toggle(strings.directory("showArchived"), isOn: $showArchived)
            .accessibilityIdentifier("instrument-show-archived")
    }

    private func results(_ catalog: InstrumentCatalog) -> some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = catalog.instruments.filter { item in
            (showArchived || item.archivedAt == nil) && (search.isEmpty ||
                [item.name, item.shortName, item.symbol, item.isin, item.marketCode, item.providerSymbol, item.quoteCurrency]
                    .compactMap { $0 }.contains { $0.localizedStandardContains(search) })
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let groups = Dictionary(grouping: items, by: \.type)
        let types = groups.keys.sorted {
            strings.investmentLabel("type", $0).localizedStandardCompare(strings.investmentLabel("type", $1)) == .orderedAscending
        }
        return Group {
            if items.isEmpty {
                ProductStateView(title: strings.investment(search.isEmpty ? "instrument.empty" : "instrument.noMatches"),
                                 symbol: "magnifyingglass", detail: strings.investment("instrument.emptyHint")) {}
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 13) {
                        ForEach(types, id: \.self) { type in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(strings.investmentLabel("type", type)).font(.headline).accessibilityAddTraits(.isHeader)
                                AlternatingRows(groups[type] ?? []) { item in
                                    HStack(spacing: 8) {
                                        Button { open(item.id) } label: {
                                            HStack(spacing: 10) {
                                                EntityIcon(artwork: DirectoryIcons.artwork(item.iconKey, kind: .instrument))
                                                VStack(alignment: .leading, spacing: 3) {
                                                    Text(item.shortName ?? item.name).font(.body.weight(.medium))
                                                    Text([item.symbol, item.quoteCurrency,
                                                          strings.investmentLabel("quote", item.quoteSource)].compactMap { $0 }
                                                        .joined(separator: " · "))
                                                        .font(.caption).foregroundStyle(.secondary)
                                                    if item.archivedAt != nil {
                                                        Text(strings.directory("archived")).font(.caption).foregroundStyle(.secondary)
                                                    }
                                                }
                                                Spacer(minLength: 0)
                                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                            }
                                            .multilineTextAlignment(.leading)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .help(item.name)
                                        .accessibilityIdentifier("instrument-catalog-row")
                                        actions(item)
                                    }
                                    .padding(.vertical, 6)
                                    Divider()
                                }
                            }
                        }
                    }
                    .padding(.trailing, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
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
    @State private var input: InstrumentSetup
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
    }

    private var title: String { strings.investment(instrument == nil ? "newInstrument" : "instrument.edit") }
    private var metal: Bool { !input.metalTemplate.isEmpty }
    private var providers: [String] {
        catalog.providers.filter { $0 != "coingecko" || input.type == "crypto" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.title2.weight(.semibold)).padding([.top, .horizontal], 17)
            Form {
                Section {
                    TextField(strings.investment("instrumentName"), text: $input.name)
                        .focused($nameFocused).accessibilityIdentifier("investment-instrument-name")
                    TextField(strings.investment("instrument.shortName"), text: $input.shortName)
                        .accessibilityIdentifier("investment-instrument-short-name")
                    Picker(strings.investment("instrumentType"), selection: $input.type) {
                        ForEach(catalog.instrumentTypes, id: \.self) { key in
                            Text(strings.investmentLabel("type", key)).tag(key)
                        }
                    }
                    .disabled(instrument?.metalTemplate?.isEmpty == false)
                    if input.type == "precious_metal" {
                        Picker(strings.investment("instrument.metal"), selection: $input.metalTemplate) {
                            Text(strings.investment("instrument.custom")).tag("")
                            Text(strings.investment("instrument.gold")).tag("gold")
                            Text(strings.investment("instrument.silver")).tag("silver")
                        }.disabled(instrument != nil)
                        if metal {
                            Picker(strings.investment("quantity"), selection: $input.quantityUnit) {
                                Text(strings.investment("instrument.gram")).tag("g")
                                Text(strings.investment("instrument.ounce")).tag("troy_oz")
                            }.disabled(instrument != nil)
                        }
                    }
                    LabeledContent(strings.directory("icon")) {
                        DirectoryIconPicker(available: ["investment", "stock", "fund", "bond", "market", "coins",
                                                        "gem", "property", "collectible", "crypto-logo:btc", "crypto-logo:eth",
                                                        "crypto-logo:sol", "crypto-logo:usdc"],
                                            allowBanks: false, kind: .instrument, strings: strings, key: $input.iconKey)
                    }
                    TextField(strings.ledger("entry.note"), text: $input.note)
                }
                Section(strings.investment("instrument.identity")) {
                    TextField(strings.investment("symbol"), text: $input.symbol).disabled(metal)
                    choice(strings.investment("instrument.market"), items: catalog.markets, value: $input.marketCode) { $0 }
                        .disabled(metal)
                    choice(strings.investment("instrument.country"), items: catalog.countries, value: $input.countryCode) {
                        strings.locale.localizedString(forRegionCode: $0) ?? $0
                    }.disabled(metal)
                    TextField("ISIN", text: $input.isin).disabled(metal)
                }
                Section(strings.investment("instrument.quotes")) {
                    if instrument != nil {
                        LabeledContent(strings.ledger("entry.currency"), value: input.quoteCurrency)
                            .help(strings.investment("instrument.currencyFixed"))
                    } else {
                        EntitySearchPicker(title: strings.ledger("entry.currency"), options: options.currencies.map {
                            EntitySearchOption(id: $0, title: strings.locale.localizedString(forCurrencyCode: $0) ?? $0, detail: $0)
                        }, selection: Binding(get: { input.quoteCurrency }, set: { if let value = $0 { input.quoteCurrency = value } }),
                           strings: strings, accessibilityID: "investment-instrument-currency")
                    }
                    Picker(strings.investment("quoteSource"), selection: $input.quoteSource) {
                        ForEach(catalog.quoteSources, id: \.self) { key in
                            Text(strings.investmentLabel("quote", key)).tag(key)
                        }
                    }.accessibilityIdentifier("investment-instrument-quote-source")
                    if input.quoteSource == "provider" && !metal {
                        choice(strings.catalog("catalog.maintenance.market.provider"), items: providers, value: $input.providerKey) {
                            switch $0 {
                            case "yahoo_finance": "Yahoo Finance"
                            case "coingecko": "CoinGecko"
                            default: $0
                            }
                        }.accessibilityIdentifier("investment-instrument-provider")
                        TextField(strings.catalog("catalog.maintenance.market.providerSymbol"), text: $input.providerSymbol)
                            .accessibilityIdentifier("investment-instrument-provider-symbol")
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(saving)
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                if let failure { StatusBadge(label: failure, symbol: "exclamationmark.circle", tone: .loss) }
                HStack {
                    Button(strings.catalog("catalog.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if saving { ProgressView().controlSize(.small) }
                    Button(strings.directory("save"), action: save)
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("investment-instrument-save")
                }.disabled(saving)
            }.padding(15)
        }
        .frame(width: 440, height: 530)
        .interactiveDismissDisabled(saving)
        .onChange(of: input.type) { _, type in
            if instrument == nil && type != "precious_metal" { input.metalTemplate = "" }
        }
        .onChange(of: input.metalTemplate) { _, template in
            guard instrument == nil else { return }
            input.quantityUnit = template.isEmpty ? "" : "g"
            input.quoteSource = template.isEmpty ? "manual" : "provider"
            input.providerKey = ""
            input.providerSymbol = ""
            input.symbol = ""
            input.marketCode = ""
            input.countryCode = ""
            input.isin = ""
            if !template.isEmpty && input.name.isEmpty { input.name = strings.investment("instrument." + template) }
        }
        .task { nameFocused = true }
    }

    private func choice(_ title: String, items: [String], value: Binding<String>, label: @escaping (String) -> String) -> some View {
        Picker(title, selection: value) {
            Text(strings.investment("instrument.unspecified")).tag("")
            ForEach(items + (value.wrappedValue.isEmpty || items.contains(value.wrappedValue) ? [] : [value.wrappedValue]), id: \.self) { key in
                Text(label(key)).tag(key)
            }
        }
    }

    private func save() {
        guard !saving else { return }
        failure = nil
        saving = true
        Task {
            defer { saving = false }
            do { saved(try await InvestmentClient.saveInstrument(paths, instrumentID: instrument?.id, input: input)) }
            catch let error as LedgerFieldFailure {
                switch error.field {
                case "name":
                    failure = strings.investment("nameError")
                    nameFocused = true
                case "shortName":
                    failure = strings.investment("instrument.shortNameError")
                case "provider", "providerKey", "providerSymbol":
                    failure = strings.catalog("catalog.maintenance.market.providerRequired")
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
    @State private var day: Date?
    @State private var request: (date: String, id: UUID)?
    @State private var status: String?
    @State private var saving = false
    @State private var failed = false

    var body: some View {
        let zone = instrument.marketCode.flatMap { marketTimezones[$0] } ?? options.timezone
        VStack(alignment: .leading, spacing: 13) {
            Text(strings.investment("instrument.closure")).font(.title2.weight(.semibold))
            Text(instrument.name).font(.headline)
            Text(strings.investment("instrument.closureHint", zone)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let timezone = TimeZone(identifier: zone) {
                let dates = LedgerCalendar(timeZone: timezone)
                LedgerDateField(title: strings.investment("instrument.closedDate"), selection: $day, dates: dates,
                                strings: strings, accessibilityID: "instrument-closure-date",
                                upperBound: dates.calendar.startOfDay(for: Date()))
                    .disabled(saving || status != nil)
                if let status {
                    let pending = status == "pending"
                    StatusBadge(label: strings.investment(pending ? "instrument.closedPending" : "instrument.closedSaved"),
                                symbol: pending ? "clock" : "checkmark.circle", tone: pending ? .warning : .success)
                } else if failed {
                    StatusBadge(label: strings.investment("instrument.closureError"), symbol: "exclamationmark.circle", tone: .loss)
                }
                HStack {
                    Button(status == nil ? strings.catalog("catalog.cancel") : strings.ledger("done")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    if saving { ProgressView().controlSize(.small) }
                    if status == nil {
                        Button(strings.directory("save")) { declare(dates) }.buttonStyle(.borderedProminent)
                            .disabled(day == nil)
                            .accessibilityIdentifier("instrument-closure-save")
                    }
                }.disabled(saving)
            } else {
                Button(strings.catalog("catalog.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 410)
        .interactiveDismissDisabled(saving)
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
