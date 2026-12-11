import SwiftUI

struct AccountHistoryRow: Identifiable, Equatable {
    let id: String
    let title: String
    let artwork: String
    let note: String
    let effectiveAt: String
    let createdAt: String
    let activityId: String?
    let change: Money?
    let balance: Money?

    init(observation: AccountCashObservation, strings: AppLocalization) {
        self.id = observation.id
        self.title = observation.title(strings)
        self.artwork = LedgerActivityArtwork.assetName(forKind: observation.activityKind ?? "cash_balance")
        self.note = observation.activityNote ?? ""
        self.effectiveAt = observation.effectiveAt
        self.createdAt = observation.createdAt
        self.activityId = observation.activityId
        self.change = observation.change
        self.balance = observation.amount
    }

    init(activity: LedgerActivity, account: LedgerAccount, names: LedgerActivityNames, strings: AppLocalization) {
        var resolvedNames = names
        resolvedNames.accounts[account.id] = resolvedNames.accounts[account.id] ?? account.name
        resolvedNames.accountDetails[account.id] = resolvedNames.accountDetails[account.id] ?? account
        if account.liability { resolvedNames.liabilities.insert(account.id) }
        if account.accountType == "credit_card" { resolvedNames.creditCards.insert(account.id) }
        let presentation = LedgerActivityPresentation(activity: activity, names: resolvedNames, strings: strings)
        self.id = activity.id
        self.title = presentation.title
        self.artwork = presentation.artwork
        self.note = activity.note ?? ""
        self.effectiveAt = activity.effectiveAt
        self.createdAt = activity.createdAt
        self.activityId = activity.id
        self.change = Self.accountChange(for: activity, account: account)
        self.balance = (activity.resulting ?? []).first {
            $0.accountId == account.id && ($0.target == "account_value" || $0.target == "account_cash")
        }.flatMap { presentation.resultingBalance($0) }
    }

    private static func accountChange(for activity: LedgerActivity, account: LedgerAccount) -> Money? {
        let matching = activity.effects.filter { $0.accountId == account.id && $0.money != nil }
        guard !matching.isEmpty else { return nil }
        let signedValues = matching.compactMap { effect -> Money? in
            guard let money = effect.money else { return nil }
            let isPositive = account.liability ? effect.direction == "removed" : effect.direction == "added"
            let raw = money.amount.hasPrefix("-") || money.amount.hasPrefix("+") ? String(money.amount.dropFirst()) : money.amount
            return Money(amount: isPositive ? raw : "-" + raw, currency: money.currency)
        }
        if signedValues.count == 1 { return signedValues.first }
        let currency = account.defaultCurrency
        let sameCurrency = signedValues.filter { $0.currency == currency }
        if !sameCurrency.isEmpty {
            let locale = Locale(identifier: "en_US_POSIX")
            let total = sameCurrency.reduce(Decimal.zero) { sum, item in
                sum + (Decimal(string: item.amount, locale: locale) ?? .zero)
            }
            return Money(amount: NSDecimalNumber(decimal: total).stringValue, currency: currency)
        }
        return signedValues.first
    }
}

struct AccountCashHistoryList: View {
    let rows: [AccountHistoryRow]
    let strings: AppLocalization
    let openActivity: (String) -> Void

    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var scheme
    @State private var compact = true

    private var changeLabel: String { strings.account("cashChange") }
    private var dateLabel: String { strings.catalog("catalog.inputDateTime") }
    private var balanceLabel: String { strings.account("cashBalanceAfter") }

    var body: some View {
        DataTableCard {
            LazyVStack(spacing: 0) {
                if !compact {
                    columns(linked: false) {
                        Text(strings.ledger("kind"))
                    } change: {
                        Text(changeLabel)
                    } date: {
                        Text(dateLabel)
                    } balance: {
                        Text(balanceLabel)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(DataTableStyle.headerBackground(scheme: scheme))
                    .accessibilityHidden(true)
                    Rectangle()
                        .fill(DataTableStyle.headerDivider(scheme: scheme, increasedContrast: palette.increasedContrast))
                        .frame(height: 0.5)
                        .accessibilityHidden(true)
                }
                ForEach(rows.enumerated(), id: \.element.id) { index, row in
                    record(row)
                        .background(index.isMultiple(of: 2) ? .clear :
                            DataTableStyle.zebraFill(scheme: scheme, increasedContrast: palette.increasedContrast))
                        .overlay(alignment: .bottom) {
                            if index < rows.count - 1 {
                                Rectangle()
                                    .fill(DataTableStyle.rowDivider(scheme: scheme, increasedContrast: palette.increasedContrast))
                                    .frame(height: 0.5)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 540 } action: { compact = $0 }
        .accessibilityIdentifier("account-cash-history-list")
    }

    @ViewBuilder private func record(_ row: AccountHistoryRow) -> some View {
        let title = row.title
        let note = row.note
        let date = strings.accountDate(row.effectiveAt)
        let change = row.change.map { MoneyText.audit($0, strings: strings, signed: true) }
        let balance = row.balance.map { MoneyText.audit($0, strings: strings) }
        let label = [title, note, dateLabel + " " + date, changeLabel + " " + (change ?? strings.text(.unavailable)),
                     balanceLabel + " " + (balance ?? strings.text(.unavailable))].filter { !$0.isEmpty }.joined(separator: ", ")
        let content = recordContent(row, title: title, note: note, date: date, change: change, balance: balance)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .interactiveRow(cornerRadius: 6, enabled: row.activityId != nil)
            .contentShape(.rect)

        if let id = row.activityId {
            Button { openActivity(id) } label: { content }
                .buttonStyle(.plain)
                .accessibilityLabel(label)
                .accessibilityIdentifier("account-cash-activity-" + id)
        } else {
            content.accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityIdentifier("account-cash-observation-" + row.id)
        }
    }

    private func recordContent(_ row: AccountHistoryRow, title: String, note: String, date: String,
                               change: String?, balance: String?) -> some View {
        let linked = row.activityId != nil
        let dateText = Text(date)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .help(strings.account("lastRecordedAt", strings.accountDate(row.createdAt)))
        let changeText = amount(change ?? strings.text(.notAvailableMark), value: row.change,
                                tone: MoneyText.changeTone(row.change))
        let balanceText = amount(balance ?? strings.text(.notAvailableMark), value: row.balance)
        return Group {
            if compact {
                HStack(spacing: 10) {
                    LedgerActivityIcon(artwork: row.artwork)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.callout.weight(.semibold))
                        dateText
                        noteText(note)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 3) {
                        changeText
                        balanceText
                    }
                    rowAccessory(linked)
                }
            } else {
                columns(linked: linked) {
                    HStack(spacing: 8) {
                        LedgerActivityIcon(artwork: row.artwork)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title).font(.callout.weight(.semibold))
                            noteText(note)
                        }
                    }
                } change: {
                    changeText
                } date: {
                    dateText
                } balance: {
                    balanceText
                }
            }
        }
    }

    private func columns<TypeCell: View, Change: View, DateCell: View, Balance: View>(
        linked: Bool, @ViewBuilder type: () -> TypeCell, @ViewBuilder change: () -> Change,
        @ViewBuilder date: () -> DateCell, @ViewBuilder balance: () -> Balance
    ) -> some View {
        HStack(spacing: 10) {
            type().frame(maxWidth: .infinity, alignment: .leading)
            change().frame(width: 116, alignment: .trailing)
            date().frame(width: 112, alignment: .trailing)
            balance().frame(width: 116, alignment: .trailing)
            rowAccessory(linked)
        }
    }

    private func rowAccessory(_ linked: Bool) -> some View {
        Image(systemName: "chevron.forward")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(width: 8)
            .opacity(linked ? 1 : 0)
            .accessibilityHidden(true)
    }

    @ViewBuilder private func noteText(_ note: String) -> some View {
        if !note.isEmpty {
            Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(note)
        }
    }

    private func amount(_ text: String, value: Money?, tone: ProductTone? = nil) -> some View {
        FinancialValueText(text, role: .row, tone: tone, help: value?.exactDescription)
            .lineLimit(1)
            .minimumScaleFactor(0.65)
    }
}

struct AccountCompositionPanel: View {
    enum Grouping: String, CaseIterable { case type, detail }

    let composition: LedgerAccountValuation.Composition
    let chart: AccountCompositionChart?
    let valuationDate: String?
    let strings: AppLocalization
    @State private var grouping = Grouping.type
    @State private var selection: String?

    var body: some View {
        let items = grouping == .type ? composition.types : composition.details
        let rows = items.map(row)
        let remainder = grouping == .type ? chart?.byType : chart?.byDetail
        let folded = Set(remainder?.keys ?? [])
        let other = remainder.map { item in
            FinancialChartRow(id: "account-composition:chart-other", label: strings.account("composition.other"),
                              amount: Money(amount: item.amountExact, currency: composition.currency),
                              state: item.missingCount > 0 ? .partial : .verified,
                              shareRatio: shareRatio(item.shareBps), shareBps: item.shareBps)
        }
        let plottedRows = rows.filter { !folded.contains($0.id) } + [other].compactMap { $0 }
        ChartPanel(title: strings.account("composition"), subtitle: valuationDate.map(strings.civilDate),
                   rows: rows, strings: strings,
                   suppliedSelection: $selection, dataColumns: columns(items), headerControls: AnyView(picker)) { selection in
            VStack(alignment: .leading, spacing: 10) {
                if composition.missingCount > 0 {
                    StatusBadge(label: strings.account("composition.missing", strings.count(composition.missingCount)),
                                symbol: "exclamationmark.circle", tone: .warning)
                        .font(.caption)
                }
                if composition.canPlot {
                    CategoryDonutChart(rows: plottedRows, side: .assets, strings: strings, selection: Binding {
                        if let id = selection.wrappedValue, folded.contains(id) { return other?.id }
                        return selection.wrappedValue
                    } set: { selection.wrappedValue = $0 }, sideBySideAtWidth: 500)
                } else {
                    Text(strings.account("composition.state." + composition.status))
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let id = selection.wrappedValue, let row = rows.first(where: { $0.id == id }) ?? (other?.id == id ? other : nil) {
                    let values = [row.hoverValue(strings), row.shareBps.map { MoneyText.basisPoints($0, strings: strings) },
                                  row.qualityText(strings)].compactMap { $0 }
                    LabeledContent(row.label, value: values.joined(separator: " · "))
                        .font(.caption).monospacedDigit()
                }
            }
        }
        .onChange(of: grouping) { selection = nil }
        .onChange(of: other?.id) { previous, current in
            if current == nil, selection == previous { selection = nil }
        }
        .accessibilityIdentifier("account-composition")
    }

    private var picker: some View {
        GlassSegmentedPicker(title: strings.account("composition"), selection: $grouping,
                             options: Grouping.allCases, accessibilityID: "account-composition-grouping") {
            strings.account("composition." + $0.rawValue)
        }
    }

    private func row(_ item: AccountCompositionItem) -> FinancialChartRow {
        let label: String
        if grouping == .detail {
            label = item.typeKey == "cash" ? strings.history("currencyCash", item.label) : item.label
        } else {
            label = switch item.typeKey {
            case "cash": strings.account("cashBalances")
            case "cash_like": strings.account("cashLike")
            case "unknown": strings.account("composition.unknown")
            default: strings.investment("type." + item.typeKey)
            }
        }
        let amount = item.baseAmountExact.map { Money(amount: $0, currency: composition.currency) } ?? item.baseAmount
        let state: ChartValueState = amount == nil ? .missing : item.missingCount > 0 ? .partial : .verified
        let share = composition.canPlot && amount != nil ? item.shareBps : nil
        return .init(id: item.id, label: label, amount: amount, state: state,
                     shareRatio: share.map(shareRatio), shareBps: share)
    }

    private func shareRatio(_ basisPoints: Int) -> String {
        NSDecimalNumber(decimal: Decimal(basisPoints) / 10_000).stringValue
    }

    private func columns(_ items: [AccountCompositionItem]) -> [ChartDataColumn] {
        let shares = items.compactMap { item -> (String, String)? in
            guard let bps = row(item).shareBps else { return nil }
            return (item.id, MoneyText.basisPoints(bps, strings: strings))
        }
        let shareSorts = items.compactMap { item -> (String, LedgerDataSortValue)? in
            guard let value = LedgerDataSortValue.integer(row(item).shareBps) else { return nil }
            return (item.id, value)
        }
        let original = items.compactMap { item -> (String, String)? in
            guard let amount = item.nativeAmount, let currency = item.nativeCurrency else { return nil }
            return (item.id, MoneyText.format(amount, currency: currency, strings: strings))
        }
        let originalSorts = items.compactMap { item -> (String, LedgerDataSortValue)? in
            guard let value = LedgerDataSortValue.decimal(item.nativeAmount) else { return nil }
            return (item.id, value)
        }
        var columns = [ChartDataColumn(title: strings.catalog("catalog.overview.composition.share"),
                                       values: Dictionary(uniqueKeysWithValues: shares),
                                       sortValues: Dictionary(uniqueKeysWithValues: shareSorts))]
        if grouping == .detail {
            columns.append(.init(title: strings.catalog("catalog.assetChanges.nativeCurrency"),
                                 values: Dictionary(uniqueKeysWithValues: original),
                                 financial: true,
                                 sortValues: Dictionary(uniqueKeysWithValues: originalSorts)))
        }
        return columns
    }
}
