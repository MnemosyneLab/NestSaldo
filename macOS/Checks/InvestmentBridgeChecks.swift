import Foundation

private struct InvestmentCheckFailure: Error, CustomStringConvertible {
    let description: String
}

@main
enum InvestmentBridgeChecks {
    private struct Fixture {
        let source, reserve, instrument, holding: String
        let start: Date

        func command(_ kind: String, at step: Int, note: String) -> LedgerChangeRequest {
            var request = LedgerChangeRequest(kind: kind)
            request.effectiveAt = start.addingTimeInterval(Double(step * 60)).ISO8601Format()
            request.note = note
            return request
        }
    }

    static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard CommandLine.arguments.count == 2,
              environment["NESTSALDO_DATABASE_PATH"] != nil, environment["NESTSALDO_SETTINGS_PATH"] != nil,
              let paths = LedgerPaths(environment: environment) else {
            throw InvestmentCheckFailure(description: "Use scripts/tests/test-native-investments with its isolated ledgers.")
        }
        defer { ManagementConnection.shared.close() }
        switch CommandLine.arguments[1] {
        case "complete": try await verifyRead(paths, incomplete: false)
        case "partial": try await verifyRead(paths, incomplete: true)
        case "mutate": try await mutate(paths)
        case "reopen": try await reopen(paths)
        case "accounts-empty":
            let snapshot = try await InvestmentClient.list(paths)
            try require(snapshot.holdings.isEmpty && snapshot.summary.instrumentCount == 0 &&
                        snapshot.summary.positionCount == 0, "empty ledger supplied holdings")
            print("Initialized empty ledger: no holdings and zero position counts.")
        default: throw InvestmentCheckFailure(description: "Unknown investment check.")
        }
    }

    private static func require(_ condition: Bool, _ description: String) throws {
        if !condition { throw InvestmentCheckFailure(description: description) }
    }

    private static func verifyRead(_ paths: LedgerPaths, incomplete: Bool) async throws {
        let snapshot = try await InvestmentClient.list(paths)
        let instruments = incomplete ? 3 : 2
        try require(snapshot.summary.currency == "CNY" && snapshot.summary.instrumentCount == instruments &&
                    snapshot.summary.positionCount == instruments && snapshot.holdings.count == instruments,
                    "investment scope or position count")
        guard let first = snapshot.holdings.first(where: { $0.name == "Synthetic Equity A" }),
              let account = first.holdings.first?.accountId else {
            throw InvestmentCheckFailure(description: "missing priced investment or account identity")
        }
        let prices = try await InvestmentClient.detail(paths, instrumentID: first.instrumentId, range: "30d")
        let scoped = try await InvestmentClient.list(paths, accountID: account)
        var expectedOrder = ["Synthetic Equity B", "Synthetic Equity A"]
        if incomplete { expectedOrder.append("Synthetic equity without a quote") }
        try require(InvestmentSort.value.ordered(scoped.holdings).map(\.name) == expectedOrder,
                    "account holdings must put larger positions first and unavailable values last")
        try require(first.amounts.quantity == "1" && first.amounts.totalCost == Money(amount: "1", currency: "CNY") &&
                    first.amounts.currentValue == Money(amount: "20", currency: "CNY") &&
                    first.amounts.unrealizedGain == Money(amount: "19", currency: "CNY"),
                    "cost, market value and gain were collapsed or changed")
        try require(prices.instrument.id == first.instrumentId && prices.position?.id == first.id &&
                    prices.latestQuote?.unitPrice == "20" && prices.latestQuote?.currency == "CNY" &&
                    prices.latestQuote?.sourceKind == "manual" && !(prices.latestQuote?.quotedAt.isEmpty ?? true) &&
                    prices.quoteSeries.points.count == 12 && prices.quoteSeries.points.last?.value == "20" &&
                    scoped.holdings.map(\.instrumentId) == snapshot.holdings.map(\.instrumentId),
                    "instrument links, quote provenance, price history or ID scope")
        let metadata = try await InvestmentClient.detail(paths, instrumentID: first.id, section: .instrument)
        let position = try await InvestmentClient.detail(paths, instrumentID: first.id, section: .position)
        let chart = try await InvestmentClient.detail(paths, instrumentID: first.id, range: "30d", section: .prices)
        try require(metadata.instrument.id == first.id && metadata.position == nil && metadata.latestQuote == nil &&
                    metadata.quoteSeries.points.isEmpty && position.position?.amounts.totalCost == first.amounts.totalCost &&
                    position.latestQuote == nil && chart.position == nil && chart.latestQuote?.unitPrice == prices.latestQuote?.unitPrice &&
                    chart.quoteSeries.points.map(\.quotedAt) == prices.quoteSeries.points.map(\.quotedAt),
                    "investment detail should load only the selected section")
        if incomplete {
            guard let missing = snapshot.holdings.first(where: { $0.name == "Synthetic equity without a quote" }) else {
                throw InvestmentCheckFailure(description: "missing the deliberately unpriced holding")
            }
            let unavailable = try await InvestmentClient.detail(paths, instrumentID: missing.instrumentId, range: "30d")
            try require(snapshot.summary.valuation.total == nil && snapshot.summary.valuation.knownSubtotal == Money(amount: "60", currency: "CNY") &&
                        snapshot.summary.valuation.quality.unpricedCount > 0 &&
                        missing.amounts.quantity == "1" && missing.amounts.currentValue == nil &&
                        missing.baseValue == nil && missing.weightBps == nil &&
                        unavailable.latestQuote == nil && unavailable.quoteSeries.points.isEmpty,
                        "missing position price became zero or hid the known subtotal")
            print("Partial portfolio: known CNY 60, unavailable quote history and unpriced position kept distinct from zero.")
        } else {
            try require(snapshot.summary.valuation.total == Money(amount: "60", currency: "CNY") &&
                        snapshot.summary.valuation.quality.unpricedCount == 0 && first.weightBps == 3333 &&
                        snapshot.holdings.compactMap(\.weightBps).reduce(0, +) == 10_000,
                        "complete invested value, weight or coverage")
            print("Complete portfolio: separate exact cost/value/gain, account and instrument links, dated manual quote history.")
        }
    }

    private static func fixture(_ paths: LedgerPaths) async throws -> Fixture {
        let snapshot = try await InvestmentClient.list(paths)
        let options = try await LedgerClient.options(paths)
        guard let first = snapshot.holdings.first(where: { $0.name == "Synthetic Equity A" }),
              let source = options.accounts.first(where: { $0.account.name == "Savings" && $0.institutionName == "Broker A" }),
              let holding = first.holdings.first(where: { $0.accountId == source.account.id }),
              let reserve = options.accounts.first(where: { $0.account.name == "Synthetic reserve brokerage" }),
              let dates = options.calendar, let today = dates.day(options.today),
              let yesterday = dates.calendar.date(byAdding: .day, value: -1, to: today),
              let start = dates.calendar.date(byAdding: .hour, value: 12, to: yesterday) else {
            throw InvestmentCheckFailure(description: "missing trade fixture identifiers or civil date")
        }
        return Fixture(source: source.account.id, reserve: reserve.account.id, instrument: first.instrumentId,
                       holding: holding.holdingId, start: start)
    }

    private static func cash(_ paths: LedgerPaths, account: String) async throws -> Money? {
        try await AccountClient.detail(paths, id: account).cashBalances.first { $0.amount.currency == "CNY" }?.amount
    }

    private static func record(_ paths: LedgerPaths, _ request: LedgerChangeRequest) async throws -> LedgerPreview {
        let plan = try await LedgerClient.preview(paths, operation: "record", command: request)
        return try await LedgerClient.confirm(paths, planID: plan.planId)
    }

    private static func rejectStale(_ paths: LedgerPaths, plan: LedgerPlan) async throws {
        do {
            _ = try await LedgerClient.confirm(paths, planID: plan.planId)
        } catch let LedgerFailure.backend(code) {
            try require(code == "stale_preview", "expected a stale preview, received \(code)")
            return
        } catch let failure as LedgerFieldFailure {
            try require(failure.code == "stale_preview", "expected a stale preview, received \(failure)")
            return
        }
        throw InvestmentCheckFailure(description: "stale or discarded trade posted")
    }

    private static func assertSource(_ paths: LedgerPaths, _ ids: Fixture, cash amount: String, quantity: String) async throws {
        let actualCash = try await cash(paths, account: ids.source)
        let actualPositions = try await InvestmentClient.list(paths, accountID: ids.source)
        let actualQuantity = actualPositions.holdings.first { $0.instrumentId == ids.instrument }?.amounts.quantity
        try require(actualCash == Money(amount: amount, currency: "CNY") && actualQuantity == quantity,
                    "source cash or quantity was \(String(describing: actualCash))/\(String(describing: actualQuantity)), expected \(amount)/\(quantity)")
    }

    private static func mutate(_ paths: LedgerPaths) async throws {
        let ids = try await fixture(paths)
        try await trade(paths, ids)
        try await positions(paths, ids)
    }

    private static func trade(_ paths: LedgerPaths, _ ids: Fixture) async throws {
        var buy = ids.command("trade", at: 1, note: "QA investment buy")
        buy.settlementAccountId = ids.source
        buy.instrumentId = ids.instrument
        buy.holdingId = ids.holding
        buy.side = "buy"
        buy.quantity = "0.5"
        buy.gross = "12.3456"
        buy.grossCurrency = "CNY"
        buy.fee = "0.6543"
        buy.feeCurrency = "CNY"
        let cancelled = try await LedgerClient.preview(paths, operation: "record", command: buy)
        try require(cancelled.preview.resulting.contains { $0.quantity == "1.5" } &&
                    cancelled.preview.resulting.contains { $0.amount == "27.0001" },
                    "preview needs both the exact cash and holding endpoints")
        try await assertSource(paths, ids, cash: "40", quantity: "1")
        try await LedgerClient.discard(paths, planID: cancelled.planId)
        try await rejectStale(paths, plan: cancelled)
        try await assertSource(paths, ids, cash: "40", quantity: "1")

        let stale = try await LedgerClient.preview(paths, operation: "record", command: buy)
        var topUp = ids.command("money_added", at: 0, note: "QA fund before investment")
        topUp.accountId = ids.source
        topUp.amount = "1"
        topUp.currency = "CNY"
        topUp.reason = "contribution"
        _ = try await record(paths, topUp)
        try await rejectStale(paths, plan: stale)
        try await assertSource(paths, ids, cash: "41", quantity: "1")

        let fresh = try await LedgerClient.preview(paths, operation: "record", command: buy)
        try require(fresh.preview.resulting.contains { $0.amount == "28.0001" }, "refreshed cash result")
        let bought = try await LedgerClient.confirm(paths, planID: fresh.planId)
        let replayed = try await LedgerClient.confirm(paths, planID: fresh.planId)
        try require(bought.activity.id == replayed.activity.id && bought.activity.kind == "buy", "buy retry duplicated the trade")

        var sell = ids.command("trade", at: 2, note: "QA investment sell")
        sell.settlementAccountId = ids.source
        sell.instrumentId = ids.instrument
        sell.holdingId = ids.holding
        sell.side = "sell"
        sell.quantity = "0.25"
        sell.gross = "6.4321"
        sell.grossCurrency = "CNY"
        sell.fee = "0.4321"
        sell.feeCurrency = "CNY"
        let sold = try await record(paths, sell)
        try require(sold.activity.kind == "sell" && sold.resulting.contains { $0.quantity == "1.25" } &&
                    sold.resulting.contains { $0.amount == "34.0001" }, "sell did not settle cash and quantity together")

        var dividend = ids.command("cash_dividend", at: 3, note: "QA investment dividend")
        dividend.holdingId = ids.holding
        dividend.amount = "1.2345"
        dividend.currency = "CNY"
        let paid = try await record(paths, dividend)
        try require(paid.activity.kind == "cash_dividend" && paid.effects.contains { $0.money == Money(amount: "1.2345", currency: "CNY") },
                    "dividend amount or activity")
        try await assertSource(paths, ids, cash: "35.2346", quantity: "1.25")
        print("Buy/sell/dividend: exact cash and quantity, no writes from live/discarded/stale plans, confirmed buy replayed once.")
    }

    private static func positions(_ paths: LedgerPaths, _ ids: Fixture) async throws {
        var imported = ids.command("position_import", at: 4, note: "QA import position")
        imported.accountId = ids.reserve
        imported.instrumentId = ids.instrument
        imported.quantity = "0.75"
        imported.unitCost = "7.5001"
        imported.currency = "CNY"
        let didImport = try await record(paths, imported)
        guard let reserveHolding = didImport.resulting.first(where: { $0.quantity == "0.75" })?.holdingId else {
            throw InvestmentCheckFailure(description: "import did not introduce the destination holding")
        }
        try require(didImport.effects.contains { $0.costUnitPrice == "7.5001" } &&
                    didImport.effects.allSatisfy { $0.money == nil },
                    "import invented a cash movement or lost original per-unit cost")

        var transfer = ids.command("position_transfer", at: 5, note: "QA transfer position")
        transfer.fromHoldingId = ids.holding
        transfer.toAccountId = ids.reserve
        transfer.quantity = "0.25"
        let moved = try await record(paths, transfer)
        try require(moved.resulting.contains { $0.holdingId == ids.holding && $0.quantity == "1" } &&
                    moved.resulting.contains { $0.holdingId == reserveHolding && $0.quantity == "1" } &&
                    moved.effects.allSatisfy { $0.money == nil },
                    "transfer did not preserve same instrument identities or invented cash")

        var adjustment = ids.command("position_adjustment", at: 6, note: "QA adjust position")
        adjustment.holdingId = reserveHolding
        adjustment.quantity = "0.125"
        adjustment.added = true
        adjustment.unitCost = "8.125"
        let adjusted = try await record(paths, adjustment)
        try require(adjusted.resulting.contains { $0.holdingId == reserveHolding && $0.quantity == "1.125" } &&
                    adjusted.effects.contains { $0.costUnitPrice == "8.125" && $0.money == nil },
                    "quantity adjustment lost original cost or changed cash")
        try await assertSource(paths, ids, cash: "35.2346", quantity: "1")
        let reserveCash = try await cash(paths, account: ids.reserve)
        try require(reserveCash == nil || reserveCash?.amount == "0", "position operations changed reserve cash")
        print("Position import, transfer and adjustment: exact cost/quantity with zero cash movements and shared instrument identity.")
    }

    private static func reopen(_ paths: LedgerPaths) async throws {
        let ids = try await fixture(paths)
        let positions = try await InvestmentClient.list(paths)
        let first = positions.holdings.first { $0.instrumentId == ids.instrument }
        let page = try await LedgerClient.page(paths, filter: LedgerFilter(instrumentId: ids.instrument))
        let ledgerNotes = Set(page.activities.compactMap(\.note))
        try require(first?.amounts.quantity == "2.125" &&
                    first?.holdings.contains { $0.accountId == ids.reserve && $0.amounts.quantity == "1.125" } == true &&
                    ledgerNotes == ["QA investment buy", "QA investment sell", "QA investment dividend",
                                    "QA import position", "QA transfer position", "QA adjust position"] &&
                    page.activities.count == 6,
                    "fresh process lost holdings, activity links or kept an extra buy")
        try await assertSource(paths, ids, cash: "35.2346", quantity: "1")
        let history = try await AccountClient.cashHistory(paths, id: ids.source, limit: 2)
        try require(history.count == 2 && history.map(\.activityKind) == ["cash_dividend", "sell"]
                    && history.first?.amount == Money(amount: "35.2346", currency: "CNY"),
                    "recent account cash observations lost their limit, order or event provenance")
        print("Fresh process: linked investment activity, exact cash, aggregated and account-scoped quantities persisted.")
    }
}
