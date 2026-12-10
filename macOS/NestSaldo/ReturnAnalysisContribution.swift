import SwiftUI

struct ReturnContributionSelection: Equatable {
    var returnType = "total_return"
    var groupBy = "instrument"
    var ordering = "amount_desc"
    var direction = "all"
    var limit = 10
    var search = ""
    var row: String?
}

struct ReturnAnalysisContribution: View {
    let paths: LedgerPaths
    let query: AssetChangesQuery
    let strings: AppLocalization
    let catalog: AssetChangesContext
    let revision: Int
    @Binding var selection: ReturnContributionSelection
    let openLedger: (ReturnAnalysisContributionItem.HistoryHint) -> Void

    private struct Request: Equatable {
        let query: AssetChangesQuery
        let type, group, sort: String
        let revision, retry: Int
    }

    private struct Detail: Identifiable {
        let row: ReturnAnalysisContributionRow
        let type, group: String
        var id: String { row.key }
    }

    @State private var loaded: Request?
    @State private var result: ReturnAnalysisContributionResult?
    @State private var showsData = false
    @State private var failed: Request?
    @State private var retry = 0
    @State private var detail: Detail?
    @State private var pendingLedger: ReturnAnalysisContributionItem.HistoryHint?

    private let types = ["total_return", "realized", "dividend_interest"]
    private var groups: [String] {
        selection.returnType == "realized" ? ["instrument", "account"] : ["instrument", "account", "currency", "asset_class"]
    }
    private var ordering: [String] {
        selection.returnType == "total_return"
            ? ["amount_desc", "amount_asc", "rate_desc", "rate_asc", "name_asc"]
            : ["amount_desc", "amount_asc", "name_asc"]
    }
    private var request: Request {
        Request(query: query, type: selection.returnType, group: selection.groupBy, sort: selection.ordering,
                revision: revision, retry: retry)
    }

    var body: some View {
        let request = request
        SectionPanel {
            VStack(alignment: .leading, spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 12) {
                        Text(strings.performance("contributionTitle")).font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 8)
                        choices
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(strings.performance("contributionTitle")).font(.headline).accessibilityAddTraits(.isHeader)
                        choices
                    }
                }
                if loaded == request, let result {
                    content(result)
                } else if failed == request {
                    ReturnAnalysisRetry(title: strings.performance("contributionError"), strings: strings) { retry += 1 }
                } else {
                    ProgressView(strings.performance("loading")).frame(maxWidth: .infinity, minHeight: 120)
                }
            }
        }
        .id("return-contribution")
        .accessibilityIdentifier("return-contribution-view")
        .task(id: request) { await load(request) }
        .sheet(item: $detail, onDismiss: {
            if let pendingLedger {
                self.pendingLedger = nil
                openLedger(pendingLedger)
            }
        }) { detail in
            ReturnContributionInspector(paths: paths, query: query, type: detail.type, group: detail.group, row: detail.row,
                                        strings: strings, catalog: catalog, dismiss: { self.detail = nil },
                                        openLedger: { hint in
                                            pendingLedger = hint
                                            self.detail = nil
                                        })
        }
    }

    private var choices: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                typePicker.fixedSize()
                groupPicker.fixedSize()
                orderPicker.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                typePicker
                groupPicker
                orderPicker
            }
        }
    }

    private var typePicker: some View {
        choiceMenu(title: strings.performance("returnType"), symbol: "chart.line.uptrend.xyaxis", selection: Binding {
            selection.returnType
        } set: { type in
            var updated = selection
            updated.returnType = type
            if type == "realized", !["instrument", "account"].contains(updated.groupBy) { updated.groupBy = "instrument" }
            if type != "total_return", updated.ordering.hasPrefix("rate_") { updated.ordering = "amount_desc" }
            updated.row = nil
            selection = updated
        }, options: types, accessibilityID: "return-contribution-type") { strings.performance("type." + $0) }
    }

    private var groupPicker: some View {
        choiceMenu(title: strings.performance("groupBy"), symbol: "square.grid.2x2", selection: $selection.groupBy,
                   options: groups, accessibilityID: "return-contribution-group") { strings.performance("group." + $0) }
            .onChange(of: selection.groupBy) { selection.row = nil }
    }

    private var orderPicker: some View {
        choiceMenu(title: strings.performance("sort"), symbol: "arrow.up.arrow.down", selection: $selection.ordering,
                   options: ordering, accessibilityID: "return-contribution-sort") { strings.performance("sort." + $0) }
    }

    private func choiceMenu<Value: Hashable>(title: String, symbol: String, selection: Binding<Value>,
                                             options: [Value], accessibilityID: String,
                                             name: @escaping (Value) -> String) -> some View {
        let selected = name(selection.wrappedValue)
        return Menu {
            Picker(title, selection: selection) {
                ForEach(options, id: \.self) { option in Text(name(option)).tag(option) }
            }
            .pickerStyle(.inline)
        } label: {
            Label(selected, systemImage: symbol).lineLimit(1)
        }
        .menuIndicator(.visible)
        .menuStyle(.borderlessButton)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(selected)
        .accessibilityIdentifier(accessibilityID)
    }

    @ViewBuilder
    private func content(_ result: ReturnAnalysisContributionResult) -> some View {
        let rows = result.rows ?? []
        let orderedRanks = rankedRows(rows.filter(directionMatches))
        let ranked = orderedRanks.prefix(selection.limit == 0 ? orderedRanks.count : selection.limit)
        let table = rows.filter(searchMatches)
        let amounts = ranked.compactMap { $0.amount.flatMap { Double($0.amount) } }.filter(\.isFinite)
        let scale = amounts.map(abs).max() ?? 0
        let barAnchoring: ContributionBar.Anchor = if amounts.allSatisfy({ $0 >= 0 }) {
            .leading
        } else if amounts.allSatisfy({ $0 <= 0 }) {
            .trailing
        } else {
            .center
        }

        if selection.returnType == "realized" && query.memberId != nil {
            Label(strings.performance("realizedMemberUnavailable"), systemImage: "exclamationmark.circle")
                .font(.callout).foregroundStyle(.secondary)
        }
        contributionControls(result)
        if !ranked.isEmpty {
            VStack(spacing: 5) {
                ForEach(ranked) { row in
                    rankingRow(row, scale: scale, anchor: barAnchoring)
                }
            }
            .accessibilityIdentifier("return-contribution-ranking")
        } else {
            Text(strings.performance("contributionEmpty"))
                .font(.callout).foregroundStyle(.secondary)
        }
        if !(result.rows ?? []).isEmpty {
            Divider().opacity(0.6)
            ChartDataDisclosure(isExpanded: $showsData, accessibilityID: "return-contribution-table") {
                Text(strings.catalog("catalog.charts.data"))
            } accessory: {
                if !table.isEmpty {
                    ChartCopyButton(strings: strings) {
                        contributionExportRows(table)
                    }
                }
            } content: {
                InlineSearchField(placeholder: strings.performance("search"), text: $selection.search,
                                  clearLabel: strings.catalog("catalog.clear"), accessibilityID: "return-contribution-search")
                if table.isEmpty {
                    Text(strings.performance("noMatches")).font(.callout).foregroundStyle(.secondary)
                } else {
                    contributionTable(table)
                }
            }
        }
    }

    private func contributionControls(_ result: ReturnAnalysisContributionResult) -> some View {
        let hasRows = !(result.rows ?? []).isEmpty
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 10) {
                if hasRows {
                    directionPicker(result, showsAmounts: true).fixedSize()
                } else {
                    totalSummaryLabel(result)
                }
                if selection.returnType == "total_return", result.ratedDays < result.totalDays {
                    Text(strings.performanceCoverage(result.ratedDays, result.totalDays))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                if hasRows {
                    limitPicker.fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                totalSummaryLabel(result)
                HStack(spacing: 8) {
                    if hasRows {
                        directionPicker(result, showsAmounts: false).fixedSize()
                    }
                    Spacer(minLength: 4)
                    if hasRows {
                        limitPicker.fixedSize()
                    }
                }
                if selection.returnType == "total_return", result.ratedDays < result.totalDays {
                    Text(strings.performanceCoverage(result.ratedDays, result.totalDays))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityIdentifier("return-contribution-total")
    }

    private func totalSummaryLabel(_ result: ReturnAnalysisContributionResult) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(strings.performance("contributionTotal")).foregroundStyle(.secondary)
            strings.signedChangeAmount(result.summary.total).fontWeight(.semibold)
        }
        .font(.callout)
    }

    private func directionPicker(_ result: ReturnAnalysisContributionResult, showsAmounts: Bool) -> some View {
        GlassSegmentedPicker(title: strings.performance("direction"), selection: $selection.direction,
                             options: ["all", "positive", "negative"], accessibilityID: "return-contribution-direction") { option in
            let base = strings.performance("direction." + option)
            guard showsAmounts else { return base }
            let money: Money? = switch option {
            case "all": result.summary.total
            case "positive": result.summary.positive
            case "negative": result.summary.negative
            default: nil
            }
            guard let money else { return base }
            return base + " " + strings.assetAmount(money, signed: true, style: .compact)
        }
    }

    private var limitPicker: some View {
        choiceMenu(title: strings.performance("rankLimit"), symbol: "list.number", selection: $selection.limit,
                   options: [10, 20, 0], accessibilityID: "return-contribution-limit") { count in
            count == 0 ? strings.performance("direction.all") : strings.performance("topCount", strings.count(count))
        }
    }

    private func rankingRow(_ row: ReturnAnalysisContributionRow, scale: Double, anchor: ContributionBar.Anchor) -> some View {
        Button { open(row) } label: {
            VStack(alignment: .leading, spacing: 5) {
                rankingValues(row)
                if let amount = row.amount, let number = Double(amount.amount), number.isFinite && scale > 0 {
                    ContributionBar(value: number, scale: scale, anchor: anchor)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 5).padding(.vertical, 2)
            .interactiveRow(cornerRadius: 7)
            .themedSelection(selection.row == row.id)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection.row == row.id ? .isSelected : [])
        .accessibilityIdentifier("return-contribution-row-" + row.id)
    }

    private func rankingValues(_ row: ReturnAnalysisContributionRow) -> some View {
        let label = contributionName(row.key, label: row.label, group: selection.groupBy, catalog: catalog, strings: strings)
        let artwork = rowArtwork(row)
        return HStack(alignment: .center, spacing: 8) {
            if let artwork {
                EntityIcon(artwork: artwork, size: selection.groupBy == "currency" ? 20 : 24)
            }
            Text(label).lineLimit(2).help(label)
            Spacer(minLength: 7)
            VStack(alignment: .trailing, spacing: 3) {
                strings.signedChangeAmount(row.amount)
                if selection.returnType == "total_return" {
                    Text(strings.performanceRate(row.rate))
                        .font(.caption).monospacedDigit()
                        .financialValueTone(MoneyText.changeTone(for: row.rate) ?? .neutral)
                        .help(row.rate ?? strings.performanceRateReason(row.rateMissingReason, rated: row.ratedDays, total: row.totalDays))
                }
            }
            Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func rowArtwork(_ row: ReturnAnalysisContributionRow) -> EntityIcon.Artwork? {
        switch selection.groupBy {
        case "asset_class":
            return DirectoryIcons.assetClassArtwork(row.key)
        case "currency":
            return DirectoryIcons.currencyArtwork(row.key)
        case "account":
            if let type = catalog.accounts.first(where: { $0.id == row.key })?.type {
                return DirectoryIcons.accountArtwork("", type: type, usesTypeIcon: true)
            }
            return .symbol("building.columns")
        case "instrument":
            if let type = catalog.instruments.first(where: { $0.id == row.key })?.type {
                return DirectoryIcons.instrumentTypeArtwork(type)
            }
            return .symbol("chart.line.uptrend.xyaxis")
        default:
            return nil
        }
    }

    private func contributionColumns() -> [LedgerDataColumn<ReturnAnalysisContributionRow>] {
        var columns: [LedgerDataColumn<ReturnAnalysisContributionRow>] = [
            .init(strings.performance("group." + selection.groupBy), text: { row in
                contributionName(row.key, label: row.label, group: selection.groupBy, catalog: catalog, strings: strings)
            }),
            .init(strings.performance("returnAmount"), numeric: true, financial: true, cell: { row in
                .init(strings.assetAmount(row.amount, signed: true, style: .compact), help: row.amount?.exactDescription,
                      tone: MoneyText.changeTone(row.amount),
                      rawSortValue: .decimal(row.amount?.amount))
            })
        ]
        if selection.returnType == "total_return" {
            columns.append(.init(strings.catalog("catalog.calendar.rate"), numeric: true, cell: { row in
                .init(strings.performanceRate(row.rate),
                      help: row.rate ?? strings.performanceRateReason(row.rateMissingReason, rated: row.ratedDays, total: row.totalDays),
                      tone: MoneyText.changeTone(for: row.rate) ?? .neutral,
                      rawSortValue: .decimal(row.rate))
            }))
        }
        return columns
    }

    private func contributionExportRows(_ rows: [ReturnAnalysisContributionRow]) -> [[String]] {
        let header = contributionColumns().map(\.title)
        let body = rows.map { row in
            let label = contributionName(row.key, label: row.label, group: selection.groupBy, catalog: catalog, strings: strings)
            let amount = row.amount?.exactDescription ?? strings.text(.unavailable)
            if selection.returnType == "total_return" {
                return [label, amount, ReturnCalendarValue.exportedRate(row.rate) ?? strings.text(.notAvailableMark)]
            }
            return [label, amount]
        }
        return [header] + body
    }

    private func contributionTable(_ rows: [ReturnAnalysisContributionRow]) -> some View {
        let columns = contributionColumns()
        let selected = Binding<String?>(get: { selection.row }, set: { selection.row = $0 })
        return LedgerDataTable(rows: rows, columns: columns, selection: selected,
                               accessibilityID: "return-contribution-data",
                               rowIdentifier: { "return-contribution-table-" + $0.id }, openRow: open)
    }

    private func rankedRows(_ rows: [ReturnAnalysisContributionRow]) -> [ReturnAnalysisContributionRow] {
        let locale = Locale(identifier: "en_US_POSIX")
        // Ranking orders the existing signed amounts by magnitude. Swift does
        // not produce totals, ratios, or derived contributions from these rows.
        return rows.enumerated().map { index, row in
            let amount = row.amount.flatMap { Decimal(string: $0.amount, locale: locale) }
            return (row: row, index: index, magnitude: amount.map { $0.magnitude })
        }.sorted {
            switch ($0.magnitude, $1.magnitude) {
            case let (left?, right?) where left != right: left > right
            case (_?, nil): true
            case (nil, _?): false
            default: $0.index < $1.index
            }
        }.map(\.row)
    }

    private func directionMatches(_ row: ReturnAnalysisContributionRow) -> Bool {
        if selection.direction == "all" { return true }
        guard let amount = row.amount else { return false }
        let sign = MoneyText.direction(of: amount.amount)
        return selection.direction == "positive" ? sign > 0 : sign < 0
    }

    private func searchMatches(_ row: ReturnAnalysisContributionRow) -> Bool {
        let label = contributionName(row.key, label: row.label, group: selection.groupBy, catalog: catalog, strings: strings)
        return SearchMatcher(selection.search, locale: strings.locale).matches([label])
    }

    private func open(_ row: ReturnAnalysisContributionRow) {
        selection.row = row.id
        detail = Detail(row: row, type: selection.returnType, group: selection.groupBy)
    }

    private func load(_ request: Request) async {
        failed = nil
        do {
            let response = try await ReturnAnalysisClient.contribution(paths, request.query, returnType: request.type,
                                                                      groupBy: request.group, ordering: request.sort)
            try Task.checkCancellation()
            guard self.request == request else { return }
            result = response
            loaded = request
        } catch {
            if !Task.isCancelled, self.request == request { failed = request }
        }
    }
}

private struct ContributionBar: View {
    enum Anchor { case leading, center, trailing }

    let value, scale: Double
    var anchor: Anchor = .center
    @Environment(\.themePalette) private var palette

    var body: some View {
        GeometryReader { geometry in
            let totalWidth = geometry.size.width
            let tone: ProductTone = value < 0 ? .loss : value == 0 ? .neutral : .success
            let zeroX: CGFloat = switch anchor {
            case .leading: 0
            case .center: totalWidth / 2
            case .trailing: totalWidth
            }
            let maxExtent = anchor == .center ? totalWidth / 2 : totalWidth
            let width = max(2, CGFloat(abs(value) / scale) * maxExtent)
            let barX = value < 0 ? max(0, zeroX - width) : min(totalWidth - width, zeroX)
            ZStack(alignment: .leading) {
                if anchor == .center {
                    Rectangle().fill(.secondary.opacity(0.35)).frame(width: 1, height: 10).offset(x: zeroX)
                } else {
                    Capsule().fill(.quaternary.opacity(0.6)).frame(width: totalWidth, height: 5)
                }
                Capsule().fill(palette.textTone(tone)).frame(width: width, height: 5)
                    .offset(x: barX)
            }
        }
        .frame(height: 10)
    }
}

private struct ReturnContributionInspector: View {
    let paths: LedgerPaths
    let query: AssetChangesQuery
    let type, group: String
    let row: ReturnAnalysisContributionRow
    let strings: AppLocalization
    let catalog: AssetChangesContext
    let dismiss: () -> Void
    let openLedger: (ReturnAnalysisContributionItem.HistoryHint) -> Void

    @State private var detail: ReturnAnalysisContributionItem?
    @State private var failure = false
    @State private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: contributionName(row.key, label: row.label, group: group, catalog: catalog, strings: strings),
                       subtitle: strings.assetPeriod(query.range)) {
                Button(strings.history("done"), action: dismiss).keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("return-contribution-close")
            }
            .padding(16)
            Divider().opacity(0.6)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    if let detail {
                        display(detail)
                    } else if failure {
                        ReturnAnalysisRetry(title: strings.performance("contributionError"), strings: strings) { revision += 1 }
                    } else {
                        ProgressView(strings.performance("loading"))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            if let detail, !detail.historyHint.from.isEmpty, !detail.historyHint.to.isEmpty {
                Divider().opacity(0.6)
                let warning = (query.assetClass != nil || query.currency != nil || query.memberId != nil || group == "currency" || group == "asset_class")
                    ? strings.performance("relatedLedgerWarning") : ""
                Button(strings.performance("relatedLedger")) { openLedger(detail.historyHint) }
                    .help(warning)
                    .accessibilityIdentifier("return-contribution-open-ledger")
                    .padding(16)
            }
        }
        .frame(minWidth: 345, idealWidth: 515, maxWidth: 565,
               minHeight: 325, idealHeight: 500, maxHeight: 595, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("return-contribution-inspector")
        .task(id: revision) { await load() }
    }

    private func display(_ item: ReturnAnalysisContributionItem) -> some View {
        Group {
            HStack(alignment: .top, spacing: 10) {
                SectionPanel(style: .inset, fillHeight: true) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(strings.performance("returnAmount"))
                            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        strings.signedChangeAmount(item.amount, font: .financialAmount(.title3))
                    }
                }
                if type == "total_return" {
                    SectionPanel(style: .inset, fillHeight: true) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(strings.performance("returnRate"))
                                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            Text(strings.performanceRate(item.rate))
                                .font(.financialAmount(.title3))
                                .financialValueTone(MoneyText.changeTone(for: item.rate))
                                .help(item.rate ?? strings.text(.unavailable))
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            if type == "total_return" {
                if item.ratedDays < item.totalDays {
                    Text(strings.performanceCoverage(item.ratedDays, item.totalDays))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if item.rate == nil {
                    Text(strings.performanceRateReason(item.rateMissingReason, rated: item.ratedDays, total: item.totalDays))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if item.status != "ok" {
                Text(strings.text(item.available ? .partial : .unavailable)).font(.caption).foregroundStyle(.secondary)
            }
            amounts(item.components, title: "components")
            amounts(item.byAccount, title: "byAccount")
        }
        .monospacedDigit()
    }

    @ViewBuilder
    private func amounts(_ values: [ReturnAnalysisContributionItem.Component]?, title: String) -> some View {
        if let values, !values.isEmpty {
            Text(strings.performance(title)).font(.headline).accessibilityAddTraits(.isHeader)
            VStack(spacing: 2) {
                AlternatingRows(values) { value in
                    let name = value.accountId.flatMap(catalog.accountName)
                        ?? value.instrumentId.flatMap(catalog.displayName(forInstrument:))
                        ?? strings.performanceLabel("component", value.key, fallback: value.currency ?? strings.performance("otherComponent"))
                    LabeledContent(name) { strings.signedChangeAmount(value.amount) }
                }
            }
        }
    }

    private func load() async {
        failure = false
        do {
            let result = try await ReturnAnalysisClient.contributionItem(paths, query, returnType: type,
                                                                       groupBy: group, groupKey: row.key)
            try Task.checkCancellation()
            detail = result
        } catch {
            if !Task.isCancelled { failure = true }
        }
    }
}

private func contributionName(_ key: String, label: String, group: String, catalog: AssetChangesContext,
                              strings: AppLocalization) -> String {
    if key == "cash" { return strings.asset("cash") }
    if key.hasPrefix("cash:") { return strings.asset("currencyCash", String(key.dropFirst(5))) }
    switch group {
    case "instrument": return catalog.displayName(forInstrument: key) ?? strings.asset("unknownInstrument")
    case "account": return catalog.accountName(key) ?? strings.asset("unknownAccount")
    case "asset_class": return strings.assetClass(key)
    default: return label
    }
}
