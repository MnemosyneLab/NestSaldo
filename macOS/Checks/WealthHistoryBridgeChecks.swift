import Foundation

private struct WealthCheckFailure: Error, CustomStringConvertible {
    let description: String
}

@main
enum WealthHistoryBridgeChecks {
    static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard CommandLine.arguments.count == 2,
              environment["NESTSALDO_DATABASE_PATH"] != nil, environment["NESTSALDO_SETTINGS_PATH"] != nil,
              let paths = LedgerPaths(environment: environment) else {
            throw WealthCheckFailure(description: "Use scripts/tests/test-native-wealth-history with isolated ledgers.")
        }
        defer { ManagementConnection.shared.close() }
        let context = try await WealthHistoryClient.context(paths)
        try require(context.maxSeriesDays == 31 && context.dates != nil, "Go returned inconsistent date context")
        switch CommandLine.arguments[1] {
        case "complete": try await complete(paths, context)
        case "partial": try await partial(paths, context)
        case "accounts-empty": try await empty(paths, context)
        case "wealth-boundary": try await boundary(paths, context)
        case "maintenance-snapshot": try await dirty(paths, context)
        default: throw WealthCheckFailure(description: "Unknown wealth history check.")
        }
    }

    private static func require(_ condition: Bool, _ description: String) throws {
        if !condition { throw WealthCheckFailure(description: description) }
    }

    private static func label(_ context: WealthHistoryContext, offset: Int) throws -> String {
        guard let dates = context.dates, let origin = dates.day(context.originDate),
              let day = dates.calendar.date(byAdding: .day, value: offset, to: origin) else {
            throw WealthCheckFailure(description: "Invalid origin in wealth history context.")
        }
        return dates.label(day)
    }

    private static func expectClosedDateError<T>(_ call: () async throws -> T) async throws {
        do {
            _ = try await call()
        } catch let error as LedgerFieldFailure {
            try require(error.code == "invalid_change_time", "expected closed-date validation, got \(error)")
            return
        } catch let LedgerFailure.backend(code) {
            try require(code == "invalid_change_time", "expected closed-date validation, got \(code)")
            return
        }
        throw WealthCheckFailure(description: "accepted today's date as a closed day")
    }

    private static func complete(_ paths: LedgerPaths, _ context: WealthHistoryContext) async throws {
        let from = try label(context, offset: 10)
        let to = try label(context, offset: 11)
        let comparison = try await WealthHistoryClient.overview(paths, .init(date: from, compareTo: to))
        let reversed = try await WealthHistoryClient.overview(paths, .init(date: to, compareTo: from))
        let single = try await WealthHistoryClient.overview(paths, .init(date: from))
        let withToday = try await WealthHistoryClient.overview(paths, .init(date: from, compareTo: "current"))
        let graph = try await WealthHistoryClient.series(paths, .init(from: from, to: to))
        let current = try await WealthHistoryClient.overview(paths, .init(date: "current"))
        let changes = WealthHistoryRange(from: to, to: to)
        try require(comparison.assetChangesRange == changes && reversed.assetChangesRange == changes &&
                    single.assetChangesRange == WealthHistoryRange(from: from, to: from) &&
                    withToday.assetChangesRange == WealthHistoryRange(from: to, to: context.lastClosedDate) &&
                    current.assetChangesRange == nil,
                    "Asset Changes must use the displayed cutoffs and exclude today's unclosed movement")
        guard let dates = context.dates else { throw WealthCheckFailure(description: "Missing ledger calendar") }
        let closingDay = dates.day(to).map(dates.singleDay)
        for (left, right) in [(from, to), (to, from)] {
            try require(WealthHistoryRange.activityDays(on: left, comparedTo: right, in: dates) == closingDay,
                        "Activity drill-down included the opening snapshot's civil day")
        }
        let today = dates.day(context.today).map(dates.singleDay)
        try require(WealthHistoryRange.activityDays(on: context.lastClosedDate, comparedTo: context.today, in: dates) == today,
                    "Activity drill-down omitted today's transactions")
        try require(WealthHistoryRange.activityDays(on: context.lastClosedDate, comparedTo: context.today,
                                                   through: context.lastClosedDate, in: dates) == nil,
                    "Closed analysis exposed a day outside the movement interval")
        try require(WealthHistoryRange.activityDays(on: to, comparedTo: nil, in: dates) == closingDay &&
                    WealthHistoryRange.activityDays(on: to, comparedTo: to, in: dates) == nil,
                    "Single-day browsing and equal cutoff comparisons must have distinct intervals")
        try require(comparison.left.date == from && !comparison.left.current && comparison.left.netWorth == "114" &&
                    comparison.right?.date == to && comparison.right?.netWorth == "115" &&
                    comparison.right?.assets == "120" && comparison.right?.liabilities == "5" &&
                    comparison.change?.netWorth == "1" && comparison.rightSnapshot?.status == "ready" &&
                    comparison.rightSnapshot?.netWorth == "115",
                    "closed-day summary, comparison amount or associated stored result")
        try require(graph.from == from && graph.to == to && graph.points.map(\.date) == [from, to] &&
                    graph.points.map(\.netWorth) == ["114", "115"] && graph.points.last?.connectNetWorth == true,
                    "series did not match date comparison or omitted stable continuity")
        let equity = comparison.rows?.first { $0.name == "Synthetic Equity A" }
        try require(equity?.right?.price?.value == "20" && equity?.right?.price?.source == "manual" &&
                    !(equity?.instrumentId.isEmpty ?? true) && comparison.categories?.contains {
                        $0.role == "asset" && $0.dimension == "byCurrency" && $0.key == "CNY"
                    } == true, "exact price evidence, instrument identity or comparable currency allocation")
        try require(current.left.current && current.left.date == context.today && current.left.netWorth == "115" &&
                    current.leftSnapshot == nil && current.right == nil,
                    "live value was represented as a stored closed date")
        print("Complete days: CNY 114 → 115, +1 exact, stable line, manual Equity A provenance and separate live CNY 115.")
    }

    private static func partial(_ paths: LedgerPaths, _ context: WealthHistoryContext) async throws {
        let from = try label(context, offset: 10)
        let to = try label(context, offset: 11)
        let day = try await WealthHistoryClient.overview(paths, .init(date: to))
        let graph = try await WealthHistoryClient.series(paths, .init(from: from, to: to))
        let price = day.rows?.first { $0.name == "Synthetic equity without a quote" }
        let fx = day.rows?.first { $0.name == "Foreign cash" && $0.left?.nativeAmount == "20" }
        try require(!day.left.complete && day.left.netWorth == nil &&
                    day.left.displayValuation.netWorth.knownSubtotal == Money(amount: "115", currency: "CNY") &&
                    day.leftSnapshot?.complete == false && day.leftSnapshot?.missingCount == 2,
                    "incomplete closed day must retain CNY 115 known subtotal")
        try require(price?.left?.quantity == "1" && price?.left?.price == nil &&
                    price?.left?.baseAmount == nil && price?.left?.missingDetails?.contains { $0.kind == "instrument_price" } == true &&
                    fx?.left?.currency == "EUR" && fx?.left?.baseAmount == nil &&
                    fx?.left?.missingDetails?.contains { $0.kind == "fx_rate" } == true,
                    "missing price/FX confused with exact zero or missing provenance targets")
        let accounts = try await AccountClient.list(paths, filter: .init())
        guard let zero = accounts.first(where: { $0.account.name == "Zero balance" }) else {
            throw WealthCheckFailure(description: "Fixture is missing its recorded zero-balance account.")
        }
        let accountValue = try await AccountClient.detail(paths, id: zero.id).record.latestValue
        let comparison = try await WealthHistoryClient.overview(paths, .init(date: to, compareTo: from))
        let foreign = comparison.rows?.first { $0.name == "Foreign cash" && $0.left?.nativeAmount == "20" }
        try require(accountValue?.amount == Money(amount: "0", currency: "CNY") &&
                    day.rows?.contains { $0.accountId == zero.id } == false &&
                    foreign?.left != nil && foreign?.right == nil,
                    "unchanged zero should be hidden, with its actual record retained and no earlier value for a new account")
        let final = graph.points.last
        try require(final?.date == to && final?.available == true && final?.netWorth == nil &&
                    final?.connectNetWorth == false && final?.liabilities == "5" && final?.connectLiabilities == true,
                    "metric-specific gap incorrectly connected net worth or disconnected known liabilities")
        print("Partial day: nil net worth and line gap, known CNY 115, distinct price/FX missing targets, recorded zero hidden, uninterrupted liabilities.")
    }

    private static func empty(_ paths: LedgerPaths, _ context: WealthHistoryContext) async throws {
        let value = try await WealthHistoryClient.overview(paths, .init(date: "current"))
        if context.originDate == context.today {
            try require(context.closedDays == nil && context.defaultDate == nil && context.defaultRange == nil,
                        "origin today produced an invented closed period")
        }
        try require(value.left.current && value.left.date == context.today && value.left.complete &&
                    value.left.netWorth == "0" && value.leftSnapshot == nil && value.right == nil,
                    "current path did not preserve zero for initialized empty ledger")
        print("Initialized empty ledger: live actual zero, no stored snapshot.")
    }

    private static func boundary(_ paths: LedgerPaths, _ context: WealthHistoryContext) async throws {
        let dates = try (0...3).map { try label(context, offset: $0) }
        let graph = try await WealthHistoryClient.series(paths, .init(from: dates[0], to: dates[3]))
        let zeroComparison = try await WealthHistoryClient.overview(paths, .init(date: dates[0], compareTo: dates[1]))
        let funded = zeroComparison.rows?.first { $0.name == "Synthetic boundary cash" && $0.kind == "balance" }
        try require(funded?.left?.nativeAmount == "0" && funded?.left?.baseAmount == "0" && funded?.left?.complete == true &&
                    funded?.right?.baseAmount == "12.3456",
                    "a funded comparison must show the recorded opening zero")
        let comparison = try await WealthHistoryClient.overview(paths, .init(date: dates[1], compareTo: dates[2]))
        let live = try await WealthHistoryClient.overview(paths, .init(date: dates[3], compareTo: "current"))
        try require(context.timezone == "Pacific/Kiritimati" && graph.points.map(\.date) == dates &&
                    graph.points.map(\.netWorth) == ["0", "12.3456", "12.3457", "12.3457"] &&
                    graph.points.allSatisfy(\.available), "zero or either side of household midnight was misplaced")
        try require(comparison.left.cutoffAt.contains("T09:59:59.") &&
                    comparison.right?.cutoffAt.contains("T09:59:59.") == true &&
                    comparison.change?.netWorth == "0.0001",
                    "Pacific/Kiritimati daily cutoff or exact cross-day change")
        try require(live.left.netWorth == "12.3457" && live.leftSnapshot?.netWorth == "12.3457" &&
                    live.right?.current == true && live.right?.netWorth == "17.3458" &&
                    live.change?.netWorth == "5.0001" && live.rightSnapshot == nil,
                    "today's change leaked into the last closed day")
        try await expectClosedDateError { try await WealthHistoryClient.overview(paths, .init(date: context.today)) }
        try await expectClosedDateError { try await WealthHistoryClient.series(paths, .init(from: dates[3], to: context.today)) }
        print("UTC+14: zero, before/after-midnight decimals, separate current cash, live date rejected in closed range.")
    }

    private static func dirty(_ paths: LedgerPaths, _ context: WealthHistoryContext) async throws {
        let to = try label(context, offset: 11)
        let day = try await WealthHistoryClient.overview(paths, .init(date: to))
        let graph = try await WealthHistoryClient.series(paths, .init(from: to, to: to))
        let again = try await WealthHistoryClient.overview(paths, .init(date: to))
        try require(day.left.netWorth == "115.25" && graph.points.count == 1 && graph.points[0].netWorth == "115.25" &&
                    day.leftSnapshot?.status == "needs_rebuild" && day.leftSnapshot?.netWorth == "115" &&
                    day.leftSnapshot?.revision == 1 && again.leftSnapshot?.revision == 1 &&
                    again.leftSnapshot?.netWorth == "115" && again.leftSnapshot?.status == "needs_rebuild",
                    "inspection replaced, hid or conflated outdated derived data and exact replay")
        print("Dirty history: replay CNY 115.25, original stored CNY 115 revision 1 still flagged for rebuild.")
    }
}
