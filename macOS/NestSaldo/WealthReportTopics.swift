import SwiftUI

// Keep expanded topics and their controls in the visit snapshot so opening
// evidence and navigating back restores the reader's place.
struct WealthReportTopicState {
    enum Grouping { case classes, institutions, currencies }
    var grouping = Grouping.classes
    var allocation = true
    var debt = false
    var events = false
    var milestones = false
    var debtDetails: Set<String> = []
}

private struct ReportColumns<Value: View>: View {
    let labels: [String]
    @ViewBuilder let value: (Int) -> Value

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                ForEach(labels.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(labels[index]).font(.caption).foregroundStyle(.secondary)
                        value(index)
                    }
                    .fixedSize()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(labels.indices, id: \.self) { index in
                    LabeledContent(labels[index]) {
                        VStack(alignment: .trailing, spacing: 2) { value(index) }
                    }
                }
            }
        }
    }
}

struct WealthReportTopics<ActivityLink: View>: View {
    let strings: AppLocalization
    let detail: WealthReportDetail
    let currency: String
    let household: Bool
    @Binding var state: WealthReportTopicState
    let activityLink: (String, String) -> ActivityLink
    let openAccount: (String) -> Void
    let openDay: (String) -> Void
    let openChanges: () -> Void
    let checkFX: (String, String) -> Void

    @Environment(\.themePalette) private var palette
    @State private var selectedAllocation: String?

    var body: some View {
        // Household and native scopes can have the very same currency code.
        if let value = detail.allocations?.first(where: { $0.household == household && $0.currency == currency }) {
            let note = state.grouping == .institutions
                ? strings.wealthReport("allocation.hint") + "\n" + strings.wealthReport("allocation.directory")
                : strings.wealthReport("allocation.hint")
            topic("allocation", expanded: $state.allocation, info: note) { allocation(value) }
        }
        if let value = detail.debt?.first(where: { $0.household == household && $0.currency == currency }),
           !value.accounts.isEmpty {
            topic("debt", expanded: $state.debt, info: strings.wealthReport("debt.hint")) { debt(value) }
        }
        if let events = detail.events {
            let ranked = household ? events.household : events.currencies.first { $0.currency == currency }?.top ?? []
            let unpriced = household ? events.unpriced : []
            if !ranked.isEmpty || !unpriced.isEmpty {
                topic("events", expanded: $state.events,
                      info: strings.wealthReport(household ? "events.household" : "events.native")) {
                    importantEvents(ranked, unpriced: unpriced)
                }
            }
            if household && detail.period.kind == "year" && !events.milestones.isEmpty {
                topic("milestones", expanded: $state.milestones, info: strings.wealthReport("milestones.hint")) {
                    milestones(events.milestones)
                }
            }
        }
    }

    private func topic(_ key: String, expanded: Binding<Bool>, info: String? = nil,
                       @ViewBuilder content: @escaping () -> some View) -> some View {
        SectionPanel {
            DisclosureGroup(isExpanded: expanded) {
                VStack(alignment: .leading, spacing: 12) { content() }.padding(.top, 10)
            } label: {
                HStack(spacing: 6) {
                    Text(strings.wealthReport(key + ".title")).font(.headline).accessibilityAddTraits(.isHeader)
                    if let info {
                        ReportInfoHint(text: info, label: strings.wealthReport("about"))
                    }
                }
            }
            .disclosureIdentifier("wealth-report-" + key)
        }
    }

    private func accountLink(_ id: String, name: String) -> some View {
        Button(name.isEmpty ? strings.text(.unavailable) : name) { openAccount(id) }
            .buttonStyle(.link)
            .disabled(id.isEmpty)
            .help(strings.wealthReport("viewAccount"))
    }

    private func amounts(_ labels: [String], _ values: [WealthReportAmount], showChange: Bool = false) -> some View {
        ReportColumns(labels: labels) { index in
            WealthReportValue(amount: values[index], strings: strings, change: showChange && index == labels.count - 1,
                              colorBySign: false)
        }
    }
}

// MARK: - Asset allocation

private extension WealthReportTopics {
    typealias Grouping = WealthReportTopicState.Grouping

    @ViewBuilder func allocation(_ value: WealthReportAllocation) -> some View {
        let options: [Grouping] = household ? [.classes, .institutions, .currencies] : [.classes, .institutions]
        let active = options.contains(state.grouping) ? state.grouping : .classes
        let selection = Binding(get: { active }, set: { state.grouping = $0 })
        let rows = switch active {
        case .classes: value.classes
        case .institutions: value.institutions
        case .currencies: value.currencies
        }
        SectionPanel(style: .inset) {
            amounts([strings.wealthReport("allocation.opening"), strings.wealthReport("allocation.closing")],
                    [value.opening, value.closing])
        }
        HStack {
            GlassSegmentedPicker(title: strings.wealthReport("allocation.group"), selection: selection,
                                 options: options, accessibilityID: "wealth-report-allocation-group") { option in
                switch option {
                case .classes: strings.asset("assetClass")
                case .institutions: strings.account("institution")
                case .currencies: strings.asset("currency")
                }
            }
            Spacer(minLength: 8)
            Button(strings.wealthReport("viewChanges"), action: openChanges).buttonStyle(.link)
        }
        if rows.isEmpty {
            PanelEmptyState(title: strings.wealthReport("allocation.empty"), symbol: "chart.pie", minHeight: 68)
        } else {
            let chartRows = rows.map { row -> FinancialChartRow in
                let state: ChartValueState = switch row.closing.status {
                case "ok": row.closing.estimated ? .provisional : .verified
                case "partial": .knownSubtotal
                default: .missing
                }
                return FinancialChartRow(id: row.key, label: groupName(row, by: active),
                                         amount: row.closing.money, state: state, shareRatio: row.closingShare)
            }
            if chartRows.filter({ $0.coordinate != nil }).count >= 2 {
                CategoryBarChart(rows: chartRows, orientation: .horizontal, strings: strings, selection: $selectedAllocation)
            }
            VStack(spacing: 0) {
                ForEach(rows.indices, id: \.self) { index in
                    let row = rows[index]
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            if active == .currencies, !row.key.isEmpty {
                                CurrencyCodeLabel(code: row.key, locale: strings.locale)
                                    .font(.subheadline.weight(.semibold))
                            } else {
                                Text(groupName(row, by: active))
                                    .font(.subheadline.weight(.semibold))
                                    .accessibilityAddTraits(.isHeader)
                            }
                            Spacer(minLength: 8)
                            if let share = row.closingShare {
                                shareBar(ratio: Double(share) ?? 0, color: palette.categorySeries(index))
                                    .frame(width: 96, height: 6)
                                    .accessibilityHidden(true)
                            }
                        }
                        ReportColumns(labels: [strings.wealthReport("allocation.openShare"),
                                               strings.wealthReport("allocation.closeShare"),
                                               strings.wealthReport("allocation.deltaShare")]) { column in
                            if column == 2 {
                                FinancialValueText(reportAmount: row.change, strings: strings, signed: true, role: .rowMedium,
                                                   colorBySign: true)
                                FinancialValueText(reportRatio: row.shareChange, strings: strings, signed: true,
                                                   points: true, role: .caption)
                            } else {
                                WealthReportValue(amount: column == 0 ? row.opening : row.closing, strings: strings)
                                FinancialValueText(reportRatio: column == 0 ? row.openingShare : row.closingShare,
                                                   strings: strings, role: .caption)
                            }
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 6)
                    .alternatingDataRow(index, showsDivider: index < rows.count - 1)
                }
            }
        }
    }

    private func shareBar(ratio: Double, color: Color) -> some View {
        let clamped = max(0, min(1, ratio))
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(palette.insetSurface)
                if clamped > 0 {
                    Capsule().fill(color).frame(width: max(4, proxy.size.width * clamped))
                }
            }
        }
    }

    func groupName(_ row: WealthReportAllocationRow, by group: Grouping) -> String {
        switch group {
        case .classes:
            return row.key.isEmpty || row.key == "unknown" ? strings.account("composition.unknown") : strings.assetClass(row.key)
        case .institutions:
            if row.key.isEmpty { return strings.account("noInstitution") }
            return row.name.isEmpty ? strings.wealthReport("allocation.unknownInstitution") : row.name
        case .currencies:
            return row.key.isEmpty ? strings.wealthReport("unknownCurrency") : row.key
        }
    }
}

// MARK: - Debt

private extension WealthReportTopics {
    var debtLabels: [String] {
        ["borrow", "payment", "interestOrFee"].map { strings.wealthReport("debt." + $0) }
    }

    @ViewBuilder func debt(_ value: WealthReportDebt) -> some View {
        SectionPanel(style: .inset) {
            amounts(debtLabels, [value.borrowed, value.principalPaid, value.interestAndFees])
        }
        ForEach(value.accounts, id: \.accountId) { account in
            SectionPanel(style: .inset) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 8) {
                        accountLink(account.accountId, name: account.accountName)
                            .font(.subheadline.weight(.semibold))
                        StatusBadge(label: strings.account("type." + account.accountType),
                                    symbol: "creditcard", tone: .neutral)
                            .font(.caption2)
                    }
                    amounts([strings.wealthReport("debt.opening"), strings.wealthReport("debt.closing"),
                             strings.wealthReport("debt.change")], [account.opening, account.closing, account.change],
                            showChange: true)
                    if [account.openingOverpayment, account.closingOverpayment].contains(where: {
                        $0.status != "ok" || $0.estimated || MoneyText.direction(of: $0.amount) != 0
                    }) {
                        amounts([strings.wealthReport("debt.openingCredit"), strings.wealthReport("debt.closingCredit")],
                                [account.openingOverpayment, account.closingOverpayment])
                    }
                    if !account.events.isEmpty { debtActivity(account) }
                }
            }
        }
    }

    func debtActivity(_ account: WealthReportDebtAccount) -> some View {
        let key = account.accountId
        let expanded = Binding(get: { state.debtDetails.contains(key) }, set: { isOpen in
            if isOpen { state.debtDetails.insert(key) } else { state.debtDetails.remove(key) }
        })
        return DisclosureGroup(isExpanded: expanded) {
            amounts(debtLabels, [account.borrowed, account.principalPaid, account.interestAndFees])
            // An activity can have multiple components, e.g. principal and fees.
            ForEach(account.events.indices, id: \.self) { index in
                let event = account.events[index]
                let kind = strings.wealthReport("debt." + event.kind)
                let title = event.reversal ? strings.ledger("kind.reversal") + " · " + kind : kind
                Divider()
                LabeledContent {
                    VStack(alignment: .trailing, spacing: 3) {
                        WealthReportValue(amount: event.amount, strings: strings)
                        if let native = event.nativeAmount, native.currency != event.amount.currency || event.amount.money == nil {
                            Text(strings.history("nativeAmount")).font(.caption).foregroundStyle(.secondary)
                            FinancialValueText(reportAmount: native, strings: strings, signed: false, role: .caption)
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                        activityLink(event.activityId, event.date)
                    }
                }
            }
        } label: {
            Text(strings.wealthReport("debt.details"))
        }
        .disclosureIdentifier("wealth-report-debt-events-" + key)
    }
}

// MARK: - Events and annual milestones

private extension WealthReportTopics {
    @ViewBuilder func importantEvents(_ ranked: [WealthReportEvent], unpriced: [WealthReportEvent]) -> some View {
        if !ranked.isEmpty {
            ForEach(ranked, id: \.activityId) { event($0, unpriced: false) }
        }
        if !unpriced.isEmpty {
            HStack(spacing: 6) {
                Text(strings.wealthReport("events.unpriced")).font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                ReportInfoHint(text: strings.wealthReport("events.unpricedHint"), label: strings.wealthReport("about"))
            }
            .padding(.top, ranked.isEmpty ? 0 : 4)
            ForEach(unpriced, id: \.activityId) { event($0, unpriced: true) }
        }
    }

    @ViewBuilder func event(_ item: WealthReportEvent, unpriced: Bool) -> some View {
        SectionPanel(style: .inset) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    Text(strings.ledger("kind." + item.kind)).font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    activityLink(item.activityId, item.date)
                }
                LabeledContent {
                    FinancialValueText(reportAmount: item.money, strings: strings, signed: false)
                } label: {
                    HStack(spacing: 6) {
                        if item.otherMoney != nil {
                            Text(strings.wealthReport("events.out")).foregroundStyle(.secondary)
                        }
                        accountLink(item.accountId, name: item.name)
                    }
                }
                if let other = item.otherMoney {
                    LabeledContent {
                        FinancialValueText(reportAmount: other, strings: strings, signed: false)
                    } label: {
                        HStack(spacing: 6) {
                            Text(strings.wealthReport("events.in")).foregroundStyle(.secondary)
                            if let id = item.otherAccountId { accountLink(id, name: item.otherName ?? "") }
                        }
                    }
                }
                if household, let base = item.base, base.currency != item.money.currency {
                    LabeledContent(strings.wealthReport("translated", base.currency)) {
                        FinancialValueText(reportAmount: base, strings: strings, signed: false)
                    }
                } else if unpriced {
                    Button(strings.wealthReport("checkDate", strings.civilDate(item.date))) {
                        checkFX(item.money.currency, item.date)
                    }
                    .buttonStyle(.link)
                }
            }
        }
    }

    @ViewBuilder func milestones(_ values: [WealthReportMilestone]) -> some View {
        ForEach(values, id: \.milestoneID) { item in
            SectionPanel(style: .inset) {
                VStack(alignment: .leading, spacing: 8) {
                    if let threshold = item.threshold {
                        Text(strings.wealthReport("milestones.net_threshold", MoneyText.audit(threshold, strings: strings)))
                            .font(.subheadline.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        Text(strings.wealthReport("milestones." + item.kind))
                            .font(.subheadline.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                    }
                    milestonePoint(item.before)
                    milestonePoint(item.after)
                }
            }
        }
    }

    func milestonePoint(_ point: WealthReportPoint) -> some View {
        let day = strings.civilDate(point.date)
        return LabeledContent {
            FinancialValueText(reportAmount: point.money, strings: strings, signed: false)
        } label: {
            Button(day) { openDay(point.date) }
                .buttonStyle(.link)
                .help(strings.wealthReport("currentDay", day))
        }
    }
}
