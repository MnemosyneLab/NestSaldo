import Foundation

private struct ReturnCheckFailure: Error, CustomStringConvertible {
    let description: String
}

private struct ReturnSeedIdentity: Decodable {
    struct Evidence: Decodable {
        let from, to, zeroDate, usdAccountId, brokerageId, instrumentId: String
    }
    let assetChanges: Evidence
}

@main
enum ReturnAnalysisBridgeChecks {
    static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard CommandLine.arguments.count == 2,
              environment["NESTSALDO_DATABASE_PATH"] != nil, environment["NESTSALDO_SETTINGS_PATH"] != nil,
              let paths = LedgerPaths(environment: environment) else {
            throw ReturnCheckFailure(description: "Use scripts/tests/test-native-return-analysis with isolated ledgers.")
        }
        defer { ManagementConnection.shared.close() }
        let context = try await ReturnAnalysisClient.context(paths)
        switch CommandLine.arguments[1] {
        case "asset-changes-balanced": try await complete(paths, context)
        case "partial": try await partial(paths, context)
        case "wealth-boundary": try await midnight(paths, context)
        case "accounts-empty":
            try require(context.catalog.originDate == context.catalog.today && context.catalog.defaultRange == nil &&
                        context.trendPresets.isEmpty, "first book day must have no selectable closed dates")
            print("First book day did not expose a closed-return period.")
        default: throw ReturnCheckFailure(description: "Unknown Return Analysis bridge check.")
        }
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw ReturnCheckFailure(description: message) }
    }

    private static func date(_ context: ReturnAnalysisContext, offset: Int) throws -> String {
        let catalog = context.catalog
        guard let calendar = catalog.calendar, let origin = calendar.day(catalog.originDate),
              let day = calendar.calendar.date(byAdding: .day, value: offset, to: origin) else {
            throw ReturnCheckFailure(description: "Go returned an invalid ledger calendar.")
        }
        return calendar.label(day)
    }

    private static func cny(_ amount: String) -> Money {
        Money(amount: amount, currency: "CNY")
    }

    private static func complete(_ paths: LedgerPaths, _ context: ReturnAnalysisContext) async throws {
        let directory = URL(fileURLWithPath: paths.database).deletingLastPathComponent()
        let seedURL = directory.deletingLastPathComponent().appendingPathComponent(directory.lastPathComponent + ".json")
        let identity = try JSONDecoder().decode(ReturnSeedIdentity.self, from: Data(contentsOf: seedURL)).assetChanges
        let catalog = context.catalog
        let query = AssetChangesQuery(from: identity.from, to: identity.to)
        let days = try (3...6).map { try date(context, offset: $0) }
        let linked = "0.2328767123287671161670583290346"
        try require(catalog.timezone == "UTC" && catalog.baseCurrency == "CNY" &&
                    context.defaultMonth == String((catalog.defaultTo ?? catalog.today).prefix(7)) &&
                    Set(context.trendPresets.map(\.key)) == ["30d", "ytd", "1y", "3y", "all"] &&
                    context.trendPresets.first { $0.key == "all" }?.range ==
                        WealthHistoryRange(from: catalog.originDate, to: catalog.lastClosedDate) &&
                    catalog.instruments.contains { $0.id == identity.instrumentId && $0.fullName == "Synthetic USD equity" } &&
                    catalog.displayName(forInstrument: identity.instrumentId) == "Synthetic equity",
                    "return context lost the book currency, civil presets or real instrument ID")

        let calendar = try await ReturnAnalysisClient.calendar(paths, query, cursor: "")
        let value = calendar.summary
        try require(calendar.status == "ok" && calendar.available &&
                    value.beginningInvestedValue == cny("200") && value.endingInvestedValue == cny("270") &&
                    value.returnAmount == cny("51") && value.returnRate == linked &&
                    value.ratedDays == 4 && value.totalDays == 4 && value.amountStatus == "complete",
                    "tracked CNY 70 value change and CNY 20 inflow must be distinct from CNY 51 investment return")
        try require(calendar.cells?.map(\.date) == days &&
                    calendar.cells?.map(\.returnAmount) == ["0", "0", "20", "31"].map { Optional(cny($0)) } &&
                    calendar.cells?.first?.returnRate == "0",
                    "inflow day must keep its classified zero return and the exact daily market values")
        let months = try await ReturnAnalysisClient.calendar(paths, query, cursor: "", granularity: "month")
        try require(months.cells?.isEmpty == true && months.partialDailyRates == nil &&
                    months.months?.map(\.month) == calendar.months?.map(\.month) &&
                    months.months?.map(\.returnAmount) == calendar.months?.map(\.returnAmount) &&
                    months.months?.map(\.returnRate) == calendar.months?.map(\.returnRate) &&
                    months.months?.map(\.ratedDays) == calendar.months?.map(\.ratedDays) &&
                    months.months?.map(\.amountStatus) == calendar.months?.map(\.amountStatus),
                    "monthly calendar should keep the same rollups without returning daily cells")
        let month = String(query.from.prefix(7))
        let visible = try await ReturnAnalysisClient.calendar(paths, query, cursor: month)
        try require(visible.summary.returnRate == linked && visible.summary.returnAmount == cny("51") &&
                    visible.cells?.map(\.date) == days.filter { $0.hasPrefix(month) } &&
                    visible.months?.map(\.month) == calendar.months?.map(\.month),
                    "visible calendar month changed full-query period aggregation")
        var scoped = query
        scoped.accountId = identity.usdAccountId
        let calendarScope = scoped.calendarScope
        scoped.from = identity.zeroDate
        scoped.to = identity.zeroDate
        try require(scoped.calendarScope == calendarScope && calendarScope.accountId == identity.usdAccountId,
                    "analysis dates changed the independent calendar scope or lost its account filter")
        scoped.accountId = identity.brokerageId
        try require(scoped.calendarScope != calendarScope, "calendar scope ignored a shared filter change")
        // The last two positive-return dates can straddle a month boundary.
        // Choose a same-month selected day and a different known positive day.
        let sameMonth = days[2].prefix(7) == days[3].prefix(7)
        let selected = sameMonth ? days[2] : days[1]
        let outside = sameMonth ? days[3] : days[2]
        let expected = sameMonth ? cny("31") : cny("20")
        let selectedQuery = AssetChangesQuery(from: selected, to: selected)
        let calendarMonth = String(selected.prefix(7))
        try require(outside.hasPrefix(calendarMonth) && outside != selected,
                    "fixture must contain a same-month positive return outside the selected analysis date")
        let fullBounds = try await ReturnAnalysisClient.calendarBounds(paths, selectedQuery.calendarScope,
                                                                       cursor: calendarMonth, weekStart: "monday")
        guard let grid = fullBounds.grid else {
            throw ReturnCheckFailure(description: "full calendar window must have a grid")
        }
        try require(outside >= grid.from && outside <= grid.to,
                    "full calendar window must include the outside analysis date")
        var fullQuery = selectedQuery.calendarScope
        fullQuery.from = grid.from
        fullQuery.to = grid.to
        let fullGrid = try await ReturnAnalysisClient.calendar(paths, fullQuery, cursor: "")
        guard let cells = fullGrid.cells, !cells.isEmpty else {
            throw ReturnCheckFailure(description: "full calendar window must return daily cells")
        }
        try require(cells.contains { $0.date == outside && $0.returnAmount == expected },
                    "full calendar window lost the known positive return outside the selected analysis date")
        let oneDay = AssetChangesQuery(from: identity.zeroDate, to: identity.zeroDate)
        let bounds = try await ReturnAnalysisClient.calendarBounds(paths, oneDay, cursor: String(identity.zeroDate.prefix(7)),
                                                                 weekStart: "monday")
        try require(bounds.month == oneDay.range && bounds.year == oneDay.range && bounds.grid == oneDay.range &&
                    bounds.previousMonth == nil && bounds.nextMonth == nil,
                    "calendar bounds did not honor the applied closed period")

        try await trend(paths, context, query, withoutInflow: days[1], linked: linked)
        try await contribution(paths, query, identity)
        try await zeroAndScope(paths, query, oneDay, identity)
        var invalid = query
        invalid.to = catalog.today
        try await expectDateError { try await ReturnAnalysisClient.trend(paths, invalid, display: "linked_rate") }
        print("CNY 200 → 270; return 51, linked 0.2328767123287671161670583290346. Removing the CNY 20 inflow day retains both. Calendar, trends, contribution drilldown, true zero, unrated day and filter fallback passed.")
    }

    private static func trend(_ paths: LedgerPaths, _ context: ReturnAnalysisContext, _ query: AssetChangesQuery,
                              withoutInflow: String, linked: String) async throws {
        var restricted = query
        restricted.from = withoutInflow
        let calendar = try await ReturnAnalysisClient.calendar(paths, restricted, cursor: "")
        try require(calendar.summary.beginningInvestedValue == cny("220") && calendar.summary.returnAmount == cny("51") &&
                    calendar.summary.returnRate == linked && calendar.summary.ratedDays == 3,
                    "removing the capital-only date changed investment return")
        let cumulative = try await ReturnAnalysisClient.trend(paths, query, display: "cumulative_amount")
        let rate = try await ReturnAnalysisClient.trend(paths, query, display: "linked_rate")
        let daily = try await ReturnAnalysisClient.trend(paths, query, display: "period_return_amount")
        try require(cumulative.points?.map(\.value) == ["0", "0", "20", "51"].map { Optional(cny($0)) } &&
                    rate.rate == linked && rate.points?.allSatisfy { $0.value == nil && $0.rate != nil } == true &&
                    daily.points?.last?.value == cny("31"),
                    "trend lost the distinction between cumulative, daily and rate series")
        let sources = ["price_change": cny("20"), "fx_impact": cny("34"), "fx_conversion_spread": cny("-3")]
        try require(cumulative.sources?.count == 3 && cumulative.sources?.allSatisfy { sources[$0.key] == $0.amount } == true,
                    "wrong source amounts, or the external cash flow or transfer fee counted as investment return")
        let valuationDay = try ReturnAnalysisBridgeChecks.date(context, offset: 6)
        let day = try await ReturnAnalysisClient.day(paths, query, date: valuationDay)
        try require(day.date == valuationDay && day.returnAmount == cny("31") &&
                    day.returnRate == "0.1297071129707113" && day.composition?.contains {
                        $0.component == "fx_conversion_spread" && $0.amount == cny("-3")
                    } == true, "day detail did not retain the day rate and spread")
    }

    private static func contribution(_ paths: LedgerPaths, _ query: AssetChangesQuery, _ identity: ReturnSeedIdentity.Evidence) async throws {
        let result = try await ReturnAnalysisClient.contribution(paths, query, returnType: "total_return", groupBy: "instrument",
                                                                 ordering: "amount_desc")
        try require(result.summary.total == cny("51") && result.summary.positive == cny("54") &&
                    result.summary.negative == cny("-3") && result.rows?.map(\.key) == [identity.instrumentId, "cash:USD", "cash:CNY"] &&
                    result.rows?.map(\.amount) == ["44", "10", "-3"].map { Optional(cny($0)) },
                    "instrument contribution failed to reconcile or lost sort order")
        let item = try await ReturnAnalysisClient.contributionItem(paths, query, returnType: "total_return", groupBy: "instrument",
                                                                   groupKey: identity.instrumentId)
        try require(item.amount == cny("44") && item.rate == "0.44" &&
                    item.components?.contains { $0.key == "price_change" && $0.amount == cny("20") } == true &&
                    item.components?.contains { $0.key == "fx_impact" && $0.amount == cny("24") } == true &&
                    item.byAccount?.contains { $0.accountId == identity.brokerageId && $0.amount == cny("44") } == true &&
                    item.historyHint.accountId == identity.brokerageId && item.historyHint.instrumentId == identity.instrumentId &&
                    item.historyHint.from == query.from && item.historyHint.to == query.to,
                    "contribution detail lost components or ledger navigation IDs and dates")
        let cashGroup = try await ReturnAnalysisClient.contribution(paths, query, returnType: "total_return", groupBy: "currency",
                                                                    ordering: "amount_asc")
        try require(cashGroup.rows?.map(\.key) == ["CNY", "USD"] && cashGroup.rows?.map(\.amount) == [cny("-3"), cny("54")],
                    "currency contribution sorting or values changed")
    }

    private static func zeroAndScope(_ paths: LedgerPaths, _ query: AssetChangesQuery, _ oneDay: AssetChangesQuery,
                                     _ identity: ReturnSeedIdentity.Evidence) async throws {
        let flat = try await ReturnAnalysisClient.day(paths, oneDay, date: identity.zeroDate)
        try require(flat.returnAmount == cny("0") && flat.returnRate == "0" && flat.ratedDays == 1,
                    "observed zero rate did not remain distinct from an unrated day")
        var usd = oneDay
        usd.scopeKind = "account"
        usd.scopeId = identity.usdAccountId
        usd.valuation = "native"
        let emptyCash = try await ReturnAnalysisClient.day(paths, usd, date: identity.zeroDate)
        try require(emptyCash.returnAmount == Money(amount: "0", currency: "USD") && emptyCash.returnRate == nil &&
                    emptyCash.rateMissingReason == "nonpositive_capital" && emptyCash.ratedDays == 0 &&
                    emptyCash.totalDays == 1 && emptyCash.issues?.isEmpty == true,
                    "zero invested capital should retain USD zero amount and an explicit unavailable rate")
        var native = query
        native.valuation = "native"
        let fallback = try await ReturnAnalysisClient.calendar(paths, native, cursor: "")
        try require(fallback.valuationForced != nil && fallback.currency == "CNY" && fallback.summary.returnAmount == cny("51"),
                    "mixed-currency native query did not carry Go's forced base result")
        var holdings = query
        holdings.includeCash = false
        let positions = try await ReturnAnalysisClient.calendar(paths, holdings, cursor: "")
        try require(positions.summary.beginningInvestedValue == cny("100") && positions.summary.endingInvestedValue == cny("144") &&
                    positions.summary.returnAmount == cny("44") && positions.summary.returnRate == "0.44",
                    "cash exclusion affected position market and FX results")
    }

    private static func partial(_ paths: LedgerPaths, _ context: ReturnAnalysisContext) async throws {
        let query = AssetChangesQuery(from: try date(context, offset: 10), to: try date(context, offset: 11))
        let calendar = try await ReturnAnalysisClient.calendar(paths, query, cursor: "")
        let value = calendar.summary
        try require(calendar.status == "partial" && value.amountStatus == "partial" &&
                    value.returnAmount == cny("3") && value.returnRate == nil && value.endingInvestedValue == nil &&
                    value.ratedDays == 0 && value.totalDays == 2 && value.missingValuationDays == 1,
                    "missing price and FX should retain the known amount with no linked rate or complete endpoint")
        let trend = try await ReturnAnalysisClient.trend(paths, query, display: "linked_rate")
        let final = trend.points?.last
        try require(trend.rate == nil && trend.amount == cny("3") && trend.rateMissingReason == "valuation_missing" &&
                    final?.valuationMissing == true && final?.date == query.to && final?.rate == nil,
                    "missing valuation incorrectly filled the gap or lost its reason")
        print("Missing price and FX: supported CNY 3, nil ending investment and linked rate, no rated days.")
    }

    private static func midnight(_ paths: LedgerPaths, _ context: ReturnAnalysisContext) async throws {
        let before = try date(context, offset: 1)
        let after = try date(context, offset: 2)
        let query = AssetChangesQuery(from: before, to: after)
        let calendar = try await ReturnAnalysisClient.calendar(paths, query, cursor: "")
        try require(context.catalog.timezone == "Pacific/Kiritimati" && calendar.cells?.map(\.date) == [before, after] &&
                    calendar.cells?.map(\.endingInvestedValue) == [cny("12.3456"), cny("12.3457")] &&
                    calendar.summary.returnAmount == cny("0"),
                    "contributions on one UTC date must keep distinct ledger local closes")
        var invalid = query
        invalid.to = context.catalog.today
        try await expectDateError {
            try await ReturnAnalysisClient.calendarBounds(paths, invalid, cursor: context.defaultMonth, weekStart: "sunday")
        }
        print("Pacific/Kiritimati closed-day cutoff preserved before/after-midnight CNY 12.3456 and 12.3457.")
    }

    private static func expectDateError<T>(_ call: () async throws -> T) async throws {
        do {
            _ = try await call()
        } catch let error as LedgerFieldFailure {
            try require(error.code == "invalid_change_time" && error.field == "to", "closed-day boundary returned \(error.code)")
            return
        } catch let LedgerFailure.backend(code) {
            try require(code == "invalid_change_time", "closed-day boundary returned \(code)")
            return
        }
        throw ReturnCheckFailure(description: "Go accepted the current day as a closed endpoint.")
    }
}
