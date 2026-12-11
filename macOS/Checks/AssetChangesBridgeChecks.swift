import Foundation

private struct AssetChangesCheckFailure: Error, CustomStringConvertible {
    let description: String
}

private struct AssetChangesSeedIdentity: Decodable {
    struct Evidence: Decodable {
        let cashAccountId, usdAccountId, instrumentId, transferId: String
    }

    let assetChanges: Evidence
}

@main
enum AssetChangesBridgeChecks {
    static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard CommandLine.arguments.count == 2,
              environment["NESTSALDO_DATABASE_PATH"] != nil, environment["NESTSALDO_SETTINGS_PATH"] != nil,
              let paths = LedgerPaths(environment: environment) else {
            throw AssetChangesCheckFailure(description: "Use scripts/tests/test-native-asset-changes with isolated ledgers.")
        }
        defer { ManagementConnection.shared.close() }
        let context = try await AssetChangesClient.context(paths)
        switch CommandLine.arguments[1] {
        case "asset-changes": try await attributed(paths, context, balanced: false)
        case "asset-changes-balanced":
            try presetNavigation()
            try await attributed(paths, context, balanced: true)
        case "partial": try await partial(paths, context)
        case "accounts-empty":
            try require(context.originDate == context.today && context.defaultRange == nil &&
                        context.originDate > context.lastClosedDate, "first day exposed a closed range")
            print("First book day has no selectable closed dates.")
        default: throw AssetChangesCheckFailure(description: "Unknown Asset Changes bridge check.")
        }
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw AssetChangesCheckFailure(description: message) }
    }

    private static func presetNavigation() throws {
        let calendar = LedgerCalendar(timeZone: .gmt)
        guard let first = calendar.day("2028-02-01"), let end = calendar.day("2028-02-29"),
              let month = calendar.range(start: first, end: end),
              let previous = calendar.adjacent(to: month, forward: false, width: .months(1)),
              let next = calendar.adjacent(to: month, forward: true, width: .months(1)) else {
            throw AssetChangesCheckFailure(description: "Could not shift a leap-year calendar month.")
        }
        try require(calendar.label(previous.start) == "2028-01-01" &&
                    calendar.label(previous.end) == "2028-01-31" &&
                    calendar.label(next.start) == "2028-03-01" &&
                    calendar.label(next.end) == "2028-03-31",
                    "named month preset did not preserve calendar-month width")
        try require(calendar.adjacent(to: month, forward: true, width: .entireHistory) == nil,
                    "All History should not advance to another period.")
        print("Range navigation: adjacent calendar months stay whole across leap February.")
    }

    private static func date(_ context: AssetChangesContext, offset: Int) throws -> String {
        guard let calendar = context.calendar, let end = calendar.day(context.originDate),
              let result = calendar.calendar.date(byAdding: .day, value: offset, to: end) else {
            throw AssetChangesCheckFailure(description: "Go returned an invalid book calendar.")
        }
        return calendar.label(result)
    }

    private static func cny(_ amount: String) -> Money {
        Money(amount: amount, currency: "CNY")
    }

    private static func attributed(_ paths: LedgerPaths, _ context: AssetChangesContext, balanced: Bool) async throws {
        let from = try date(context, offset: 3)
        let to = try date(context, offset: 6)
        let zeroDate = try date(context, offset: 2)
        let feeDate = try date(context, offset: 4)
        let directory = URL(fileURLWithPath: paths.database).deletingLastPathComponent()
        let seedURL = directory.deletingLastPathComponent().appendingPathComponent(directory.lastPathComponent + ".json")
        let identity = try JSONDecoder().decode(AssetChangesSeedIdentity.self, from: Data(contentsOf: seedURL)).assetChanges
        guard let cash = context.accounts.first(where: { $0.name == "Synthetic CNY cash" }),
              let equity = context.instruments.first(where: { $0.id == identity.instrumentId }) else {
            throw AssetChangesCheckFailure(description: "Go omitted the synthetic account or instrument.")
        }
        try require(cash.id == identity.cashAccountId && equity.fullName == "Synthetic USD equity" &&
                    equity.shortName == "Synthetic equity" && equity.symbol == "SYNUSD" &&
                    context.displayName(forInstrument: equity.id) == "Synthetic equity",
                    "asset changes catalog lost instrument display or identity fields")
        try require(context.timezone == "UTC" && context.baseCurrency == "CNY" &&
                    context.lastClosedDate == to && context.presets?.contains { $0.key == "all" && $0.to == to } == true,
                    "book calendar, base currency or All preset changed")

        let query = AssetChangesQuery(from: from, to: to)
        let result = try await AssetChangesClient.summary(paths, query)
        try require(result.available && result.status == "ok" && result.from == from && result.to == to &&
                    result.openingBasis == "closed_day" && result.openingDate == zeroDate &&
                    result.summaryCoverage.beginningValue == "ok" && result.summaryCoverage.endingValue == "ok" &&
                    result.summaryCoverage.change == "ok" &&
                    result.summary.beginningValue == cny("200") && result.summary.endingValue == cny("270") &&
                    result.summary.change == cny("70") && result.summary.changeRate == "0.35",
                    "Go did not return the expected closed boundaries and exact CNY 70 change")
        guard let waterfall = result.waterfall else {
            throw AssetChangesCheckFailure(description: "Go omitted the attribution waterfall.")
        }
        var drivers = ["external_flow": cny("20"), "price_change": cny("20"), "fx_impact": cny("34"), "fee": cny("-1")]
        if balanced { drivers["fx_conversion_spread"] = cny("-3") }
        try require(waterfall.count == drivers.count && waterfall.allSatisfy { drivers[$0.key] == $0.amount } &&
                    result.residualIssueCount == 0 && result.attributedTotal == cny(balanced ? "70" : "73") &&
                    result.attributionGap == cny(balanced ? "0" : "-3") && result.waterfallReconciles == balanced,
                    "Go changed a driver, hid the cross-account gap, or confused that gap with a component residual")

        let firstClose = AssetChangesQuery(from: context.originDate, to: context.originDate)
        let opening = try await AssetChangesClient.summary(paths, firstClose)
        try require(opening.openingBasis == "starting_point" && opening.openingDate == nil,
                    "origin day used an artificial prior close")
        let flat = try await AssetChangesClient.summary(paths, .init(from: zeroDate, to: zeroDate))
        try require(flat.available && flat.summary.beginningValue == cny("200") && flat.summary.endingValue == cny("200") &&
                    flat.summaryCoverage.change == "ok" && flat.displayedChange == cny("0") && flat.summary.changeRate == "0" &&
                    flat.waterfall?.isEmpty != false && flat.attributedTotal == cny("0") &&
                    flat.attributionGap == cny("0") && flat.waterfallReconciles,
                    "observed no-change period was treated as missing or displayed nonzero drivers")

        let daily = try await AssetChangesClient.trend(paths, query, granularity: "day", metric: "net_worth")
        let amounts = ["220", balanced ? "219" : "216", balanced ? "239" : "236", "270"]
        try require(daily.points?.map(\.value) == amounts.map { Optional(cny($0)) } &&
                    daily.points?.first?.period == from && daily.points?.last?.period == to,
                    "daily chart values diverged from the independent deposit, transfer and market dates")
        let weekly = try await AssetChangesClient.trend(paths, query, granularity: "week", metric: "net_worth")
        let monthly = try await AssetChangesClient.trend(paths, query, granularity: "month", metric: "net_worth")
        try require(weekly.points?.last?.value == cny("270") && monthly.points?.last?.value == cny("270"),
                    "weekly or monthly level did not select the last observed close")

        let prices = try await AssetChangesClient.driver(paths, query, "price_change")
        try require(prices.byInstrument?.contains { $0.instrumentId == equity.id && $0.amount == cny("20") } == true,
                    "price driver omitted the real instrument ID and signed amount")
        let fees = try await AssetChangesClient.categories(paths, query, categoryType: "fees")
        guard let fee = fees.rows?.first(where: { $0.accountId == cash.id }) else {
            throw AssetChangesCheckFailure(description: "Fees category did not preserve the source account.")
        }
        try require(fees.total == cny("-1") && fee.amount == cny("-1"), "fee category did not preserve its signed amount")
        let detail = try await AssetChangesClient.category(paths, query, categoryType: "fees", rowKey: fee.key)
        try require(detail.children?.contains { $0.accountId == cash.id && $0.amount == cny("-1") } == true &&
                    detail.activityRefs?.contains {
                        $0.date == feeDate && $0.accountId == cash.id && $0.amount == cny("-1") && $0.activityId == identity.transferId
                    } == true, "fee drilldown did not preserve the source, signed amount, closed date and activity ID")

        var accountQuery = query
        accountQuery.scopeKind = "account"
        accountQuery.scopeId = cash.id
        let scoped = try await AssetChangesClient.summary(paths, accountQuery)
        try require(scoped.summary.beginningValue == cny("100") && scoped.summary.endingValue == cny(balanced ? "69" : "66"),
                    "real account scope did not isolate the sending account")
        if !balanced {
            accountQuery.scopeId = identity.usdAccountId
            accountQuery.valuation = "native"
            let usd = try await AssetChangesClient.summary(paths, accountQuery)
            try require(usd.valuationForced == nil && usd.summary.beginningValue == Money(amount: "0", currency: "USD") &&
                        usd.summary.endingValue == Money(amount: "10", currency: "USD") &&
                        usd.summary.changeRate == nil && usd.summary.changeRateMissingReason == "nonpositive_beginning",
                        "native USD account lost its exact zero opening or tried to calculate a rate from zero")
        }
        var native = query
        native.valuation = "native"
        let fallback = try await AssetChangesClient.summary(paths, native)
        try require(fallback.valuationForced != nil && fallback.summary.change == cny("70"),
                    "mixed-currency native request lost Go's forced base currency result")
        var future = query
        future.to = context.today
        try await expectDateError { try await AssetChangesClient.summary(paths, future) }
        print("CNY 200 → 270; attributed \(balanced ? "70, reconciled, with explicit FX spread −3" : "73 with signed −3 gap"), no component residual. Real zero, source IDs, trend, category and future date checked.")
    }

    private static func expectDateError<T>(_ call: () async throws -> T) async throws {
        do {
            _ = try await call()
        } catch let error as LedgerFieldFailure {
            try require(error.code == "invalid_change_time", "future date returned \(error.code)")
            return
        } catch let LedgerFailure.backend(code) {
            try require(code == "invalid_change_time", "future date returned \(code)")
            return
        }
        throw AssetChangesCheckFailure(description: "Go accepted the current day as a closed endpoint.")
    }

    private static func partial(_ paths: LedgerPaths, _ context: AssetChangesContext) async throws {
        let query = AssetChangesQuery(from: try date(context, offset: 10), to: try date(context, offset: 11))
        let summary = try await AssetChangesClient.summary(paths, query)
        let trend = try await AssetChangesClient.trend(paths, query, granularity: "day", metric: "net_worth")
        let final = trend.points?.last
        let pointValues = trend.points?.map {
            "\($0.period) \($0.status) exact \($0.value?.amount ?? "nil") known \($0.displayValuation?.knownSubtotal?.amount ?? "nil")"
        } ?? []
        try require(summary.status == "partial" && summary.summaryCoverage.beginningValue == "ok" &&
                    summary.summary.beginningValue == cny("112") && summary.summaryCoverage.endingValue == "partial" &&
                    summary.summary.endingValue == cny("115") && summary.summaryCoverage.change == "partial" &&
                    summary.summary.change == cny("3") && summary.summary.changeRate == nil &&
                    summary.displayedBeginningValue == cny("112") && summary.displayedEndingValue == nil &&
                    summary.displayedChange == nil &&
                    summary.attributedTotal == cny("3") && summary.attributionGap == nil && !summary.waterfallReconciles,
                    "missing instrument price and FX lost the known amounts or treated them as a reconciled exact change")
        let first = trend.points?.first
        try require((first?.value ?? first?.displayValuation?.amount) == cny("114") &&
                    final?.period == query.to && final?.value == nil &&
                    final?.displayValuation?.knownSubtotal == cny("115"),
                    "unexpected partial chart points: \(pointValues)")
        print("Missing instrument price and FX: verified CNY 112 opening, CNY 115 closing subtotal and CNY 3 known change, no reconciliation.")
    }
}
