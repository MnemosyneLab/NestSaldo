import Foundation

private struct OverviewCheckFailure: Error, CustomStringConvertible {
    let description: String
}

@main
enum OverviewBridgeChecks {
    static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard CommandLine.arguments.count == 2, environment["NESTSALDO_DATABASE_PATH"] != nil,
              environment["NESTSALDO_SETTINGS_PATH"] != nil,
              let paths = LedgerPaths(environment: environment) else {
            throw OverviewCheckFailure(description: "Use scripts/tests/test-native-overview-parity with isolated ledgers.")
        }
        defer { ManagementConnection.shared.close() }
        let page = try await BridgeClient.load(paths: paths)
        switch CommandLine.arguments[1] {
        case "complete": try await complete(paths, page)
        case "partial":
            try pending(page, subtotal: "115", gapCount: 2)
            let trend = try trendFrom(page)
            let closed = trend.points.filter { $0.current != true }
            try require(closed.last?.netWorth == nil && closed.last?.status == "incomplete" &&
                        closed.last?.displayValuation.netWorth.knownSubtotal == cny("115") &&
                        trend.points.last?.current == true && trend.points.last?.netWorth == nil &&
                        trend.historicalCoverage?.valuedDays == 11 && trend.historicalCoverage?.missingDays == 1 &&
                        trend.change == nil && trend.summaryReason != nil,
                        "historical gap, partial current or strict range summary became complete")
            print("Partial: known CNY 115, two named gaps, actual zero, strict change unavailable, historical coverage 11/12.")
        case "accounts-empty":
            try require(page.overview.accountCount == 0 && page.overview.displayValuation.netWorth.total == cny("0") &&
                        page.overview.missingInputs.isEmpty && page.trend == nil && !page.trendFailed,
                        "initialized empty ledger showed a failed request or missing market data")
            print("Initialized empty: zero accounts, exact CNY 0, no chart data or failure.")
        case "maintenance-manual": try await repair(paths, page)
        case "reopen":
            try repaired(page)
            print("Reopen: manual quote and directional FX persisted; latest closed point and live total both CNY 284.5936.")
        default: throw OverviewCheckFailure(description: "Unknown Overview check.")
        }
    }

    private static func require(_ condition: Bool, _ description: String) throws {
        if !condition { throw OverviewCheckFailure(description: description) }
    }

    private static func cny(_ amount: String) -> Money {
        Money(amount: amount, currency: "CNY")
    }

    private static func trendFrom(_ page: OverviewPage) throws -> NetWorthTrend {
        guard let trend = page.trend, !page.trendFailed else {
            throw OverviewCheckFailure(description: "Overview chart load did not succeed.")
        }
        return trend
    }

    private static func clock(_ overview: Overview) throws -> (read: String, origin: String, closed: String) {
        guard let read = overview.valuationReadDate, let origin = overview.historyOriginDate,
              let closed = overview.historyLastClosedDate, let timezone = overview.valuationTimezone,
              let zone = TimeZone(identifier: timezone), let stamp = overview.valuationReadAt else {
            throw OverviewCheckFailure(description: "Go omitted valuation instant or book calendar.")
        }
        let parser = ISO8601DateFormatter()
        parser.formatOptions.insert(.withFractionalSeconds)
        let instant = parser.date(from: stamp) ?? ISO8601DateFormatter().date(from: stamp)
        try require(instant.map { LedgerCalendar(timeZone: zone).label($0) } == read && origin <= closed && closed < read,
                    "valuation instant disagrees with book-local dates")
        return (read, origin, closed)
    }

    private static func complete(_ paths: LedgerPaths, _ page: OverviewPage) async throws {
        let overview = page.overview
        let dates = try clock(overview)
        let trend = try trendFrom(page)
        try require(overview.complete && overview.accountCount == 4 && overview.displayValuation.assets.total == cny("120") &&
                    overview.displayValuation.liabilities.total == cny("5") && overview.displayValuation.netWorth.total == cny("115") &&
                    overview.missingInputs.isEmpty, "complete CNY totals or accounts changed")
        try require(overview.assetsByType.map(\.amount).sorted() == ["60", "60"] &&
                    overview.liabilitiesByType.contains { $0.key == "credit_card" && $0.amount == "5" && $0.shareBps == 10_000 },
                    "asset classes and credit card detail not preserved")
        let pathsByAmount = overview.assetComposition.paths.sorted { $0.amount < $1.amount }
        let pathIDs = Set(pathsByAmount.map(\.accountId))
        let accountNodes = overview.assetComposition.nodes?.filter { $0.kind == "account" } ?? []
        try require(pathsByAmount.map(\.amount) == ["20", "40", "60"] && pathIDs.count == 2 &&
                    pathsByAmount.allSatisfy { $0.accountName == "Savings" } &&
                    Set(accountNodes.map(\.key)) == pathIDs && accountNodes.allSatisfy { $0.label == "Savings" } &&
                    excludesZeroFromComposition(overview),
                    "asset tree merged names or treated an observed zero balance as a composition entry")
        try require(overview.priceReferenceDates?.newest == dates.closed &&
                    (overview.fxReferenceDates?.newest ?? dates.closed) < dates.closed,
                    "price and FX reference dates were replaced by the read date")
        try require(overview.trendPresets?.first { $0.key == "all" }?.from == dates.origin &&
                    overview.trendPresets?.first { $0.key == "1d" }?.from == dates.read &&
                    trend.currentDate == dates.read && trend.points.last?.current == true &&
                    trend.points.last?.netWorth == cny("115") && trend.points.last?.cutoffAt != nil &&
                    trend.historicalCoverage?.totalDays == 12 && trend.historicalCoverage?.valuedDays == 12,
                    "live reading and historical series were combined")
        let recent = try await BridgeClient.load(paths: paths, range: dates.closed...dates.read)
        let custom = try trendFrom(recent)
        try require(custom.startDate == dates.closed && custom.endDate == dates.read &&
                    custom.points.map(\.localDate) == [dates.closed, dates.read] &&
                    custom.historicalCoverage?.totalDays == 1 && custom.historicalCoverage?.valuedDays == 1 &&
                    custom.points.first?.cutoffAt != nil && custom.points.last?.current == true,
                    "custom date range, daily points or closed-day coverage changed")
        let failed = try await BridgeClient.load(paths: paths, range: "invalid"..."invalid")
        try require(failed.overview.displayValuation.netWorth.total == cny("115") && failed.trend == nil && failed.trendFailed,
                    "invalid chart request hid the otherwise valid overview")
        print("Complete: exact assets 120, liabilities 5, net 115, distinct same-name IDs, three reference clocks, custom range and isolated trend failure.")
    }

    private static func excludesZeroFromComposition(_ overview: Overview) -> Bool {
        guard let zero = overview.accountLabels?.first(where: { $0.name == "Zero balance" }) else { return false }
        return overview.assetComposition.zeroCount == 0 &&
            !overview.assetComposition.paths.contains { $0.accountId == zero.id } &&
            !overview.missingInputs.contains { $0.accountId == zero.id }
    }

    private static func pending(_ page: OverviewPage, subtotal: String, gapCount: Int) throws {
        let overview = page.overview
        try require(!overview.complete && overview.accountCount == 5 &&
                    overview.displayValuation.netWorth.total == nil &&
                    overview.displayValuation.netWorth.knownSubtotal == cny(subtotal) &&
                    overview.displayValuation.liabilities.total == cny("5") &&
                    overview.assetComposition.missingCount == gapCount && excludesZeroFromComposition(overview) &&
                    overview.missingInputs.count == gapCount &&
                    overview.missingInputs.contains { $0.kind == "fx_rate" && $0.accountName == "Foreign cash" &&
                        $0.accountId != nil && $0.baseCurrency == "CNY" && $0.quoteCurrency == "EUR" },
                    "known subtotal, actual zero and directional FX target should stay distinct")
    }

    private static func repair(_ paths: LedgerPaths, _ before: OverviewPage) async throws {
        try pending(before, subtotal: "115", gapCount: 2)
        let health = try await MaintenanceClient.health(paths)
        guard let missingPrice = health.issues?.first(where: { $0.kind == "missing_manual_price" }),
              let priceDate = missingPrice.rangeStart, let instrument = missingPrice.instrumentId,
              let fxDate = health.issues?.first(where: { $0.kind == "missing_manual_fx" })?.rangeStart,
              before.overview.missingInputs.contains(where: { $0.kind == "instrument_price" && $0.instrumentId == instrument &&
                  $0.instrumentName == "Synthetic equity without a quote" && $0.accountId != nil }) else {
            throw OverviewCheckFailure(description: "Overview and maintenance targets disagree.")
        }
        _ = try await MaintenanceClient.saveManual(paths, .instrument(instrument), value: "7.1256", quotedAt: priceDate, delayed: false)
        try pending(try await BridgeClient.load(paths: paths), subtotal: "122.1256", gapCount: 1)
        _ = try await MaintenanceClient.saveManual(paths, .fx("EUR", "CNY"), value: "8.1234", quotedAt: fxDate, delayed: false)
        let liveOnly = try await BridgeClient.load(paths: paths)
        try require(liveOnly.overview.displayValuation.netWorth.total == cny("284.5936"),
                    "new observations were not used for current valuation")
        let review = try await MaintenanceClient.reviewSnapshot(paths, start: fxDate, end: priceDate)
        try require(review.chunks.count == 1 && review.dayCount == 12, "review did not cover the invalidated closed interval")
        let rebuilt = try await MaintenanceClient.confirmSnapshot(paths, planId: review.planId, chunk: 0)
        try require(rebuilt.done && rebuilt.completedDays == 12 && rebuilt.rebuiltCount == 1,
                    "local review did not complete the closed interval with exactly one changed snapshot")
        try repaired(try await BridgeClient.load(paths: paths))
        print("Manual repair: 115 → 122.1256 known → 284.5936 exact; 12 closed days reviewed, one changed snapshot.")
    }

    private static func repaired(_ page: OverviewPage) throws {
        let overview = page.overview
        let dates = try clock(overview)
        let trend = try trendFrom(page)
        let closed = trend.points.last { $0.current != true }
        try require(overview.complete && overview.missingInputs.isEmpty &&
                    overview.displayValuation.assets.total == cny("289.5936") &&
                    overview.displayValuation.netWorth.total == cny("284.5936") &&
                    closed?.localDate == dates.closed && closed?.netWorth == cny("284.5936") &&
                    trend.points.last?.current == true && trend.points.last?.netWorth == cny("284.5936") &&
                    trend.historicalCoverage?.missingDays == 0,
                    "current totals, corrected closed point or coverage did not reconcile")
    }
}
