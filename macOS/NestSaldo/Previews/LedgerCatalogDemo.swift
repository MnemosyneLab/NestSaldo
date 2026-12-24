import SwiftUI

struct LedgerCatalogDemo: View {
    let strings: AppLocalization

    @State private var filters = LedgerCatalogFilters()
    @State private var sortOrder = [KeyPathComparator(\LedgerCatalogRow.day, order: .reverse)]
    @State private var rows: [LedgerCatalogRow] = []
    @State private var selection: Set<LedgerCatalogRow.ID> = []
    @State private var detail: LedgerCatalogRow?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(text("search"), text: $filters.query)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("catalog-ledger-search")

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    samplePicker.fixedSize()
                    currencyPicker.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    samplePicker
                    currencyPicker
                }
            }

            ZStack {
                table
                    .accessibilityHidden(rows.isEmpty)
                if rows.isEmpty { emptyState }
            }

            ViewThatFits(in: .horizontal) {
                HStack {
                    countLabel.fixedSize()
                    Spacer(minLength: 12)
                    detailsButton.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    countLabel
                    detailsButton
                }
            }
        }
        .onChange(of: filters, initial: true) { reload() }
        .onChange(of: sortOrder) { reload() }
        .onChange(of: strings.locale) { reload() }
        // Keep the Table mounted while details are presented so its scroll
        // position and native focus survive dismissal.
        .sheet(item: $detail) { row in detailSheet(row) }
    }

    private var samplePicker: some View {
        Picker(text("sample"), selection: $filters.sample) {
            ForEach(LedgerCatalogSample.allCases, id: \.self) { sample in
                Text(sample == .empty ? text("emptySample") :
                    strings.catalog("catalog.ledger.rows", strings.count(sample.count)))
                    .tag(sample)
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("catalog-ledger-sample")
    }

    private var currencyPicker: some View {
        Picker(text("currencyFilter"), selection: $filters.currency) {
            Text(text("allCurrencies")).tag(nil as String?)
            ForEach(LedgerCatalogFixtures.currencies, id: \.self) { currency in
                Text(currency).tag(Optional(currency))
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("catalog-ledger-currency")
    }

    private var table: some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn(text("entry"), sortUsing: KeyPathComparator(\LedgerCatalogRow.memo)) { row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.memo).lineLimit(1)
                    Text(row.institution).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("catalog-ledger-entry-\(row.id)")
            }
            .width(min: 110, ideal: 260)
            TableColumn(strings.text(.previewDate), sortUsing: KeyPathComparator(\LedgerCatalogRow.day)) { row in
                Text(row.day).monospacedDigit()
            }
            .width(min: 82, ideal: 94)
            TableColumn(text("reportingAmount"), sortUsing: KeyPathComparator(\LedgerCatalogRow.exactAmount)) { row in
                FinancialValueText(MoneyText.format(row.rawAmount, currency: "CNY", strings: strings), role: .body)
            }
            .width(min: 100, ideal: 135)
            .alignment(.trailing)
        }
        .contextMenu(forSelectionType: LedgerCatalogRow.ID.self) { ids in
            if ids.count == 1 {
                Button(text("openDetail")) { openDetail(ids) }
            }
        } primaryAction: { ids in
            openDetail(ids)
        }
        .accessibilityIdentifier("catalog-ledger-table")
    }

    private var countLabel: some View {
        Text(strings.catalog("catalog.ledger.count", strings.count(rows.count), strings.count(selection.count)))
            .font(.callout)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("catalog-ledger-count")
    }

    private var detailsButton: some View {
        Button(text("openDetail")) { openDetail(selection) }
            .disabled(selection.count != 1)
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityIdentifier("catalog-ledger-open-detail")
    }

    private var emptyState: some View {
        let empty = filters.sample == .empty
        return ProductStateView(
            title: text(empty ? "emptySampleTitle" : "noMatches"),
            symbol: empty ? "tray" : "magnifyingglass",
            detail: text(empty ? "emptyDetail" : "noMatchesDetail"),
            titleID: empty ? "catalog-ledger-empty" : "catalog-ledger-no-matches"
        ) {
            if !empty {
                Button(text("clearFilters")) {
                    filters.query = ""
                    filters.currency = nil
                }
                .accessibilityIdentifier("catalog-ledger-clear-filters")
            }
        }
    }

    private func detailSheet(_ row: LedgerCatalogRow) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(text("detailTitle"))
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("catalog-ledger-detail")

            Form {
                Section {
                    Text(row.memo)
                        .textSelection(.enabled)
                    LabeledContent(strings.text(.previewAccountName), value: row.account)
                    LabeledContent(text("institution"), value: row.institution)
                    LabeledContent(strings.text(.previewDate), value: row.day)
                    LabeledContent(text("sourceAmount")) {
                        FinancialValueText(MoneyText.format(row.originalAmount, currency: row.currency, strings: strings),
                                           role: .body)
                    }
                    LabeledContent(text("exactAmount"), value: row.rawAmount + " CNY")
                        .monospacedDigit()
                        .textSelection(.enabled)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button(text("done")) { detail = nil }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("catalog-ledger-close-detail")
            }
        }
        .padding(16)
        .frame(minWidth: 310, idealWidth: 420, minHeight: 330)
    }

    private func openDetail(_ ids: Set<LedgerCatalogRow.ID>) {
        guard ids.count == 1, let id = ids.first else { return }
        detail = rows.first { $0.id == id }
    }

    private func reload() {
        rows = LedgerCatalogFixtures.visible(filters, sortOrder: sortOrder, locale: strings.locale)
        let visibleIDs = Set(rows.map(\.id))
        selection.formIntersection(visibleIDs)
    }

    private func text(_ key: String) -> String {
        strings.catalog("catalog.ledger." + key)
    }
}
