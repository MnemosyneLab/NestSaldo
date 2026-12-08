import SwiftUI

struct AssetChangesInspector: View {
    enum Item {
        case driver(key: String, title: String, amount: Money?)
        case category(key: String, type: String, title: String, amount: Money?)

        var title: String {
            switch self {
            case let .driver(_, title, _), let .category(_, _, title, _): title
            }
        }

        var amount: Money? {
            switch self {
            case let .driver(_, _, amount), let .category(_, _, _, amount): amount
            }
        }
    }

    private enum Result {
        case driver(AssetChangesDriverDetail)
        case category(AssetChangesCategoryDetail)
    }

    let item: Item
    let paths: LedgerPaths
    let query: AssetChangesQuery
    let context: AssetChangesContext
    let strings: AppLocalization
    let openLedger: (AssetChangeDayLink) -> Void
    let openWealthHistory: (String) -> Void
    let dismiss: () -> Void
    var openReturns: (() -> Void)? = nil

    @State private var result: Result?
    @State private var failed = false
    @State private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: item.title, subtitle: strings.assetPeriod(query.range)) {
                Button(strings.history("done"), action: dismiss)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("asset-change-inspector-close")
            }
            .padding(16)
            Divider().opacity(0.6)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 13) {
                    LabeledContent(strings.asset("contribution")) {
                        Text(strings.assetAmount(item.amount, signed: true, style: .compact))
                            .font(.financialAmount(.title3))
                            .financialValueTone(MoneyText.changeTone(item.amount))
                            .exactAmountHelp(item.amount)
                    }
                    if let result {
                        details(result)
                    } else if failed {
                        HStack {
                            Text(strings.asset("detailError"))
                            Spacer(minLength: 5)
                            Button(strings.text(.retry)) { revision += 1 }
                        }
                    } else {
                        ProgressView(strings.asset("loading"))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            if let openReturns {
                Divider().opacity(0.6)
                Button(strings.performance("viewInvestmentReturns"), action: openReturns)
                    .padding(16)
                    .accessibilityIdentifier("asset-driver-to-returns")
            }
        }
        .frame(minWidth: 350, idealWidth: 535, maxWidth: 570,
               minHeight: 320, idealHeight: 530, maxHeight: 620, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("asset-change-inspector")
        .task(id: revision) { await load() }
    }

    @ViewBuilder
    private func details(_ result: Result) -> some View {
        switch result {
        case let .driver(detail):
            driverHelp(detail.driverKey)
            warning(status: detail.status, forced: detail.valuationForced != nil)
            dimensions("byAccount", rows: detail.byAccount)
            dimensions("byInstrument", rows: detail.byInstrument)
            links("records", detail.activityRefs, kind: .activity)
            links("componentDays", detail.componentDays, kind: .component)
            links("residualDays", detail.residualDetails, kind: .component)
            if [detail.byAccount?.count, detail.byInstrument?.count, detail.activityRefs?.count,
                detail.componentDays?.count, detail.residualDetails?.count].compactMap({ $0 }).allSatisfy({ $0 == 0 }) {
                empty
            }
        case let .category(detail):
            warning(status: detail.status, forced: detail.valuationForced != nil)
            dimensions("categoryBreakdown", rows: detail.children)
            links("records", detail.activityRefs, kind: .activity)
            if detail.children?.isEmpty != false && detail.activityRefs?.isEmpty != false {
                empty
            }
        }
    }

    @ViewBuilder
    private func driverHelp(_ key: String) -> some View {
        let help = strings.assetLabel("detail", key, fallback: "")
        if !help.isEmpty {
            Text(help).foregroundStyle(.secondary).font(.callout)
        }
    }

    @ViewBuilder
    private func warning(status: String, forced: Bool) -> some View {
        if status != "ok" {
            Label(strings.asset("coverageMissingHint"), systemImage: "exclamationmark.circle")
                .font(.callout).foregroundStyle(.secondary)
        }
        if forced {
            Text(strings.asset("forcedBase", context.baseCurrency)).font(.callout).foregroundStyle(.secondary)
        }
    }

    private var empty: some View {
        Text(strings.asset("detailEmpty")).font(.callout).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func dimensions(_ title: String, rows: [AssetChangeDimension]?) -> some View {
        if let rows, !rows.isEmpty {
            Text(strings.asset(title)).font(.headline).accessibilityAddTraits(.isHeader)
            VStack(spacing: 2) {
                AlternatingRows(rows, isInteractive: { $0.accountId != nil || $0.instrumentId != nil }) { row in
                    let name = Self.dimensionName(row, strings: strings, context: context)
                    if row.accountId != nil || row.instrumentId != nil {
                        Button {
                            openLedger(.init(date: "", componentKey: nil, activityId: nil, accountId: row.accountId,
                                             instrumentId: row.instrumentId, holdingId: nil, amount: row.amount))
                        } label: {
                            rowLabel(name, subtitle: nil, amount: row.amount, action: "arrow.up.right")
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(strings.asset("openLedger"))
                        .accessibilityIdentifier("asset-change-dimension-" + row.key)
                    } else {
                        rowLabel(name, subtitle: nil, amount: row.amount)
                    }
                }
            }
        }
    }

    private enum LinkKind { case activity, component }

    @ViewBuilder
    private func links(_ title: String, _ records: [AssetChangeDayLink]?, kind: LinkKind) -> some View {
        if let records, !records.isEmpty {
            Text(strings.asset(title)).font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(records.indices, id: \.self) { index in
                let record = records[index]
                let name = linkName(record, fallback: strings.asset(kind == .activity ? "activity" : "valuationDay"))
                HStack(spacing: 9) {
                    Button {
                        openLedger(record)
                    } label: {
                        rowLabel(name, subtitle: strings.civilDate(record.date), amount: record.amount, action: "arrow.up.right")
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(strings.asset("openLedger"))
                    .accessibilityIdentifier("asset-change-link-" + (record.activityId ?? record.id))
                    if kind == .component {
                        Button {
                            openWealthHistory(record.date)
                        } label: {
                            Image(systemName: "calendar")
                        }
                        .help(strings.asset("openWealthDay"))
                        .accessibilityLabel(strings.asset("openWealthDay"))
                        .accessibilityIdentifier("asset-change-day-" + record.date)
                    }
                }
            }
        }
    }

    private func rowLabel(_ title: String, subtitle: String?, amount: Money?, action: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            strings.signedChangeAmount(amount)
                .fixedSize(horizontal: true, vertical: false)
            if let action {
                Image(systemName: action).font(.caption).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func linkName(_ record: AssetChangeDayLink, fallback: String) -> String {
        let account = record.accountId.map { context.accountName($0) ?? strings.asset("unknownAccount") }
        let instrument = record.instrumentId.map { context.instrumentName($0) ?? strings.asset("unknownInstrument") }
        let names = [account, instrument].compactMap { $0 }
        return names.isEmpty ? fallback : names.joined(separator: " · ")
    }

    static func dimensionName(_ row: AssetChangeDimension, strings: AppLocalization, context: AssetChangesContext) -> String {
        if let id = row.instrumentId { return context.instrumentName(id) ?? strings.asset("unknownInstrument") }
        if let id = row.accountId { return context.accountName(id) ?? strings.asset("unknownAccount") }
        if let assetClass = row.assetClass { return strings.assetClass(assetClass) }
        if row.key == "cash" { return strings.asset("cash") }
        if row.key.hasPrefix("cash:") { return strings.asset("currencyCash", String(row.key.dropFirst(5))) }
        return strings.assetLabel("categoryItem", row.key, fallback: row.label)
    }

    private func load() async {
        failed = false
        do {
            let detail: Result
            switch item {
            case let .driver(key, _, _):
                detail = .driver(try await AssetChangesClient.driver(paths, query, key))
            case let .category(key, type, _, _):
                detail = .category(try await AssetChangesClient.category(paths, query, categoryType: type, rowKey: key))
            }
            try Task.checkCancellation()
            result = detail
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
