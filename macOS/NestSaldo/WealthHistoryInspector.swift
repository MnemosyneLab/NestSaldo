import SwiftUI

extension WealthHistoryScreen {
    func inspector(_ inspection: Inspection) -> some View {
        let row = inspection.row
        let result = inspection.result
        return VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: rowLabel(row), subtitle: strings.history("evidence")) {
                Button(strings.history("done")) { self.inspection = nil }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("history-inspector-close")
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    cellDetails(row.left, row: row, day: result.left, result: result)
                    if let right = result.right {
                        Divider()
                        cellDetails(row.right, row: row, day: right, result: result)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack { inspectorActions(row, result: result) }
                VStack(alignment: .leading, spacing: 7) { inspectorActions(row, result: result) }
            }
            .padding(16)
        }
        .frame(minWidth: 340, idealWidth: 520, maxWidth: 580,
               minHeight: 310, idealHeight: 505, maxHeight: 580, alignment: .topLeading)
        .accessibilityIdentifier("history-inspector")
    }

    func cellDetails(_ cell: WealthHistoryCell?, row: WealthHistoryRow, day: WealthHistoryDay,
                             result: WealthHistoryOverview) -> some View {
        let liability = row.role == "liability"
        return VStack(alignment: .leading, spacing: 7) {
            dayHeading(day, result: result)
            if let cell {
                LabeledContent(strings.history("rowStatus"), value: cellStatus(cell))
                LabeledContent(strings.history("baseAmount"), value: cellValue(cell, currency: day.currency, liability: liability))
                if let native = cell.nativeAmount, !cell.currency.isEmpty {
                    LabeledContent(strings.history("nativeAmount"), value: formatted(native, currency: cell.currency, liability: liability))
                }
                if let quantity = cell.quantity { LabeledContent(strings.history("quantity"), value: MoneyText.quantity(quantity, strings: strings)).help(quantity) }
                if !cell.valueSourceAt.isEmpty {
                    LabeledContent(strings.history(cell.manual ? "manualValueDate" : "valueDate"),
                                   value: strings.historyTime(cell.valueSourceAt, timezone: result.timezone))
                }
                if let price = cell.price { evidence(price, kind: "priceEvidence", timezone: result.timezone) }
                if let fx = cell.fx { evidence(fx, kind: "fxEvidence", timezone: result.timezone) }
                let gaps = uniqueGaps(cell.missingDetails ?? [])
                if !gaps.isEmpty {
                    Divider()
                    ForEach(gaps.indices, id: \.self) { index in
                        let gap = gaps[index]
                        let label = gapLabel(gap, row: row)
                        HStack(alignment: .firstTextBaseline) {
                            StatusBadge(label: label, symbol: "exclamationmark.circle", tone: .warning)
                            Spacer(minLength: 5)
                            Button(strings.history("openMaintenance")) {
                                let date = day.date
                                handoff { openMaintenance(gap.target, row.name, .init(from: date, to: date)) }
                            }
                            .accessibilityIdentifier("history-open-maintenance-" + gap.kind)
                        }
                    }
                }
            } else {
                Text(strings.history("status.absent")).foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
    }

    func evidence(_ item: WealthHistoryEvidence, kind: String, timezone: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(strings.history(kind)).font(.subheadline.weight(.semibold))
            if let value = item.value {
                let display = if !item.currency.isEmpty {
                    MoneyText.unitPrice(value, currency: item.currency, strings: strings)
                } else if !item.baseCurrency.isEmpty && !item.quoteCurrency.isEmpty {
                    MoneyText.exchangeRate(value, base: item.baseCurrency, quote: item.quoteCurrency, strings: strings)
                } else {
                    MoneyText.rate(value, strings: strings)
                }
                LabeledContent(strings.history("observedValue"), value: display).help(value)
            }
            if !item.marketDate.isEmpty {
                LabeledContent(strings.history("marketDate"), value: strings.civilDate(item.marketDate))
            }
            if !item.effectiveAt.isEmpty {
                LabeledContent(strings.history("effectiveAt"), value: strings.historyTime(item.effectiveAt, timezone: timezone))
            }
            if let fetched = item.fetchedAt {
                LabeledContent(strings.history("retrievedAt"), value: strings.historyTime(fetched, timezone: timezone))
            }
            if !item.source.isEmpty {
                LabeledContent(strings.history("source"), value: strings.historyLabel("source", item.source, fallback: "sourceOther"))
            }
            if item.closedCarry == true || item.freshness != "fresh" && !item.freshness.isEmpty {
                LabeledContent(strings.history("basis"), value: strings.historyLabel("basis", item.closedCarry == true ? "carried" : item.freshness,
                                                                                    fallback: "estimate"))
            }
        }
        .font(.callout)
        .padding(.top, 4)
    }

    @ViewBuilder
    func inspectorActions(_ row: WealthHistoryRow, result: WealthHistoryOverview) -> some View {
        if let dates = navigation.context?.dates,
           let range = WealthHistoryRange.activityDays(on: result.left.date, comparedTo: result.right?.date, in: dates) {
            Button(strings.history("openLedger")) {
                handoff { openLedger(row.accountId, row.instrumentId.isEmpty ? nil : row.instrumentId, range) }
            }
            .accessibilityIdentifier("history-open-ledger")
        }
        Button(strings.history("openAccount")) { handoff { openAccount(row.accountId) } }
            .accessibilityIdentifier("history-open-account")
        if !row.instrumentId.isEmpty {
            Button(strings.history("openInstrument")) { handoff { openInstrument(row.instrumentId) } }
                .accessibilityIdentifier("history-open-instrument")
        }
        if let period = result.assetChangesRange {
            Button(strings.asset("openAccountChanges", strings.assetPeriod(period))) {
                handoff { openAssetChanges(period, row.accountId) }
            }
            .accessibilityIdentifier("wealth-history-account-changes")
        }
    }

    func historyAmount(_ strict: String?, valuation: Valuation, currency: String, liability: Bool = false, style: MoneyText.Style = .full) -> String {
        historyMoney(strict, valuation: valuation, currency: currency)?
            .signedAccountValue(liability: liability).display(strings, style: style) ?? strings.text(.notAvailableMark)
    }

    func historyMoney(_ strict: String?, valuation: Valuation, currency: String) -> Money? {
        let amount = valuation.total.map { strict ?? $0.amount } ?? valuation.knownSubtotal?.amount
        return amount.map { Money(amount: $0, currency: currency) }
    }

    func qualifier(_ value: Valuation, metric: WealthHistoryMetric) -> String? {
        if value.amount == nil { return strings.text(.unavailable) }
        if value.total == nil { return metric == .netWorth ? strings.history("trendKnownContribution") : nil }
        if isEstimated(value) { return strings.history("estimate") }
        return nil
    }

    func isEstimated(_ value: Valuation) -> Bool {
        value.chartState == .provisional
    }

    @ViewBuilder
    func coverageBadge(_ value: Valuation, current: Bool) -> some View {
        let missing = value.quality.unpricedCount
        if missing > 0 {
            StatusBadge(label: strings.history("coverageMissing", strings.count(missing)),
                        symbol: "exclamationmark.circle", tone: .warning)
                .font(.caption)
                .accessibilityIdentifier("history-coverage")
        } else if value.total == nil {
            StatusBadge(label: strings.history("coverageUnavailable"),
                        symbol: "exclamationmark.circle", tone: .warning)
                .font(.caption)
                .accessibilityIdentifier("history-coverage")
        } else if current || isEstimated(value) {
            StatusBadge(label: strings.history("estimate"),
                        symbol: "clock", tone: .neutral)
                .font(.caption)
                .accessibilityIdentifier("history-coverage")
        }
    }

    func cellValue(_ cell: WealthHistoryCell?, currency: String, liability: Bool) -> String {
        guard let cell else { return strings.history("status.absent") }
        guard let valuation = cell.displayValuation else { return formatted(cell.baseAmount, currency: currency, liability: liability, style: .compact) }
        let amount = historyAmount(cell.baseAmount, valuation: valuation, currency: currency, liability: liability, style: .compact)
        if valuation.chartState != .provisional, let marker = qualifier(valuation, metric: .assets) {
            return strings.history("qualifiedAmount", amount, marker)
        }
        return amount
    }

    func cellStatus(_ cell: WealthHistoryCell) -> String {
        let status = strings.historyLabel("status", cell.status)
        return cell.included ? status : strings.history("qualifiedAmount", status, strings.history("status.excluded"))
    }

    func categoryName(_ key: String) -> String {
        if navigation.dimension == .byCurrency { return key }
        switch key {
        case "credit_card", "loan", "other_liability":
            return strings.historyLabel("category", key)
        default:
            return strings.text(AssetComposition.classLabel(key))
        }
    }

    func categoryValue(_ value: WealthHistoryCategory.Cell, currency: String) -> String {
        if let amount = value.amount {
            let valueText = formatted(amount, currency: currency, style: .compact)
            return value.share.map { strings.history("qualifiedAmount", valueText, MoneyText.percentage($0, strings: strings)) } ?? valueText
        }
        if let known = value.knownAmount {
            return formatted(known, currency: currency, style: .compact)
        }
        return strings.historyLabel("status", value.status)
    }

    func formatted(_ amount: String?, currency: String, liability: Bool = false, style: MoneyText.Style = .full, signed: Bool = false) -> String {
        guard let amount else { return strings.text(.notAvailableMark) }
        return Money(amount: amount, currency: currency).signedAccountValue(liability: liability).display(strings, style: style, signed: signed)
    }

    func gapLabel(_ gap: WealthHistoryMissing, row: WealthHistoryRow) -> String {
        let pair = [gap.baseCurrency, gap.quoteCurrency].filter { !$0.isEmpty }.joined(separator: "/")
        switch gap.kind {
        case "instrument_price": return strings.text(.priceMissing, row.name)
        case "fx_rate": return strings.text(.fxMissing, row.name, pair)
        case "account_value": return strings.text(.balanceMissing, row.name)
        default: return strings.text(.valuationMissing, row.name)
        }
    }

    func uniqueGaps(_ entries: [WealthHistoryMissing]) -> [WealthHistoryMissing] {
        var keys: Set<[String]> = []
        return entries.filter { keys.insert([$0.kind, $0.instrumentId, $0.baseCurrency, $0.quoteCurrency]).inserted }
    }

    func handoff(_ action: @escaping () -> Void) {
        afterInspection = action
        inspection = nil
    }

    func dateLabel(_ date: String?, context: WealthHistoryContext) -> String {
        if date == "current" { return strings.history("todayDate", strings.civilDate(context.today)) }
        return date.map(strings.civilDate) ?? strings.history("valuationDay")
    }

    func chooseDate(_ label: String, comparing: Bool) {
        if comparing { navigation.comparison = label }
        else { navigation.selectDay(label) }
    }

    func stepDay(_ direction: Int, context: WealthHistoryContext, dates: LedgerCalendar) {
        guard let day = navigation.day else { return }
        let label = day == "current" ? context.today : day
        guard let selected = dates.day(label),
              let date = dates.calendar.date(byAdding: .day, value: direction, to: selected) else { return }
        let adjacent = dates.label(date)
        if adjacent == context.today {
            navigation.selectDay("current")
        } else if context.closedDays?.contains(adjacent) == true {
            navigation.selectDay(adjacent)
        }
    }

    func calendarBounds(_ context: WealthHistoryContext, dates: LedgerCalendar) -> ClosedRange<Date>? {
        guard let closed = context.closedDays, let start = dates.day(closed.lowerBound), let end = dates.day(closed.upperBound),
              start <= end else { return nil }
        return start...end
    }

    func failure(_ error: Error, title: String, retry: @escaping () -> Void) -> some View {
        let code: String?
        if case let LedgerFailure.backend(problem) = error { code = problem }
        else { code = (error as? LedgerFieldFailure)?.code }
        let detail = if code == "invalid_change_time" { strings.history("rangeRule") }
            else if code == "historical_series_budget" { strings.history("rangeBudget") }
            else { nil as String? }
        return InlineErrorBanner(message: strings.history(title), detail: detail,
                                 retryTitle: strings.text(.retry), retry: retry)
            .accessibilityIdentifier("history-" + title)
    }

    func loadContext(_ paths: LedgerPaths) async {
        navigation.prepare(paths)
        contextError = nil
        refreshing = true
        defer { if !Task.isCancelled { refreshing = false } }
        do {
            let context = try await WealthHistoryClient.context(paths)
            try Task.checkCancellation()
            navigation.setContext(context)
            detailRevision += 1
        } catch {
            if !Task.isCancelled { contextError = error }
        }
    }

    func loadOverview(_ paths: LedgerPaths, _ query: OverviewQuery) async {
        guard let request = query.request, navigation.context != nil, query == overviewQuery, !Task.isCancelled else { return }
        let ticket = overviewRead.begin(request, revision: query.revision, retainingValue: true)
        do {
            let result = try await WealthHistoryClient.overview(paths, request)
            guard !Task.isCancelled, query == overviewQuery else { return }
            overviewRead.finish(ticket, value: result)
        } catch {
            guard !Task.isCancelled, query == overviewQuery else { return }
            overviewRead.fail(ticket, error: error)
        }
    }
}
