import Foundation

private struct ReportCheckFailure: Error, CustomStringConvertible {
    let description: String
}

@main
enum WealthReportsBridgeChecks {
    private static let household = "Synthetic leap year reports"
    private static let bank = "Synthetic report cash"

    static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard CommandLine.arguments.count == 2,
              environment["NESTSALDO_DATABASE_PATH"] != nil, environment["NESTSALDO_SETTINGS_PATH"] != nil,
              let paths = LedgerPaths(environment: environment) else {
            throw ReportCheckFailure(description: "Use scripts/tests/test-native-wealth-reports with isolated ledgers.")
        }
        defer { ManagementConnection.shared.close() }
        switch CommandLine.arguments[1] {
        case "report-setup", "report-auto-setup": try await setup(paths)
        case "report-auto-create": try await automaticCreation(paths)
        case "report-auto-post": try await automaticBackfill(paths)
        case "report-auto-update": try await automaticUpdate(paths)
        case "report-first": try await generate(paths, updating: false)
        case "report-backfill": try await deposit(paths, day: "2024-02-29", amount: "12.3456")
        case "report-update": try await generate(paths, updating: true)
        case "reopen": try await reopen(paths)
        case "report-topics-setup": try await setupTopics(paths)
        case "report-topics": try await checkTopics(paths)
        case "asset-changes-balanced": try await balanced(paths)
        case "asset-changes": try await checkAttribution(paths)
        case "partial": try await partial(paths)
        case "wealth-boundary": try await boundary(paths)
        case "accounts-empty":
            let list = try await WealthReportsClient.list(paths, weekStart: "monday")
            try require(list.originDate == list.today && list.rows.count == 4 &&
                        list.rows.allSatisfy { $0.period.preview && !$0.period.available && $0.version == 0 },
                        "the first ledger day exposed a closed report")
            print("First ledger day has no closed reporting period.")
        default: throw ReportCheckFailure(description: "Unknown wealth report bridge check.")
        }
    }

    private static func require(_ condition: Bool, _ reason: String) throws {
        if !condition { throw ReportCheckFailure(description: reason) }
    }

    private static func setup(_ paths: LedgerPaths) async throws {
        try require(!FileManager.default.fileExists(atPath: paths.database) &&
                    !FileManager.default.fileExists(atPath: paths.settings), "report setup requires a fresh directory")
        let startup = try await ManagementConnection.shared.startup(paths: paths, timezone: "UTC", reopening: false)
        try require(startup.state == .empty, "unexpected initialized fixture")
        let request = """
        {"householdName":"\(household)","baseCurrency":"CNY","memberNames":["Synthetic owner"],
         "timezone":"UTC","historyStartDate":"2024-01-01"}
        """
        try await BridgeClient.withManagement(paths: paths) { handle in
            var response = nestsaldo_buffer()
            defer { nestsaldo_release(&response) }
            let status = BridgeClient.withText(request) { nestsaldo_complete_onboarding(handle, $0, &response) }
            try BridgeClient.check(status, response)
        }
        let ready = try await ManagementConnection.shared.startup(paths: paths, timezone: "UTC", reopening: true)
        let options = try await AccountClient.options(paths)
        guard ready.state == .ready, options.historyStartDate == "2024-01-01", let owner = options.members.first else {
            throw ReportCheckFailure(description: "missing historical household")
        }
        _ = try await AccountClient.create(paths, input: AccountCreateRequest(
            name: bank, accountType: "bank_account", balanceSheetRole: "asset", trackingMode: "balance",
            defaultCurrency: "CNY", institutionId: nil, groupId: nil, note: nil, openedOn: options.historyStartDate,
            initialAmount: "0", includeInNetWorth: true, includeInPortfolio: false, includeInLiquidAssets: false,
            ownerIds: [owner.id], ownershipPercentages: nil))
        try await deposit(paths, day: "2024-02-28", amount: "100")
    }

    private static func waitForReports(_ paths: LedgerPaths, until ready: (WealthReportList) -> Bool) async throws -> WealthReportList {
        for _ in 0..<100 {
            let list = try await WealthReportsClient.list(paths, weekStart: "monday")
            if ready(list) { return list }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw ReportCheckFailure(description: "Timed out waiting for automatic publication")
    }

    private static func automaticCreation(_ paths: LedgerPaths) async throws {
        let initial = try await PreferencesClient.load(paths: paths).preferences
        try require(!initial.autoGenerateReports && !initial.autoUpdateReports, "new ledger opted in")
        let list = try await WealthReportsClient.list(paths, weekStart: "monday")
        let previous = try targets(list)[0].period
        try require(list.rows.allSatisfy { $0.version == 0 }, "unexpected initial archive")
        do {
            _ = try await PreferencesClient.save(paths: paths, changes: ["autoGenerateReports": "yes"])
            throw ReportCheckFailure(description: "invalid report switch accepted")
        } catch is LedgerFieldFailure {}
        let saved = try await PreferencesClient.save(paths: paths, changes: ["autoGenerateReports": "true"]).preferences
        try require(saved.autoGenerateReports && !saved.autoUpdateReports, "creation changed update policy")
        _ = try await ManagementConnection.shared.startup(paths: paths, timezone: "UTC", reopening: true)
        do {
            _ = try await WealthReportsClient.generate(paths, previous)
            throw ReportCheckFailure(description: "old report selection reused in a reopened ledger")
        } catch is CancellationError {}
        let caughtUp = try await waitForReports(paths) { $0.rows.contains { $0.version > 0 && $0.period.kind == "week" } }
        let revision = try await WealthReportsClient.revision(paths)
        try require(revision > 0, "missing automatic report notification")
        try require(caughtUp.rows.allSatisfy { $0.version == 0 || ($0.version == 1 && !$0.period.preview && $0.period.available) },
                    "duplicate or ineligible automatic publication")
        print("Creation is opt-in. Reopening cancelled the old selection and caught up closed periods.")
    }

    private static func automaticBackfill(_ paths: LedgerPaths) async throws {
        let saved = try await PreferencesClient.load(paths: paths).preferences
        try require(saved.autoGenerateReports && !saved.autoUpdateReports, "creation switch lost on restart")
        let list = try await WealthReportsClient.list(paths, weekStart: "monday")
        guard let week = list.rows.first(where: { $0.version == 1 && $0.period.kind == "week" }) else {
            throw ReportCheckFailure(description: "missing automatic week")
        }
        try await deposit(paths, day: week.period.to, amount: "7.89")
        let during = try await waitForReports(paths) { current in
            current.rows.filter { $0.version > 0 }.count > list.rows.filter { $0.version > 0 }.count
        }
        try require(during.rows.contains { $0.id == week.id && $0.version == 1 && $0.stale },
                    "creation-only sweep updated a saved report")
        _ = try await PreferencesClient.save(paths: paths, changes: ["autoGenerateReports": "false"])
    }

    private static func automaticUpdate(_ paths: LedgerPaths) async throws {
        let list = try await WealthReportsClient.list(paths, weekStart: "monday")
        guard let week = list.rows.first(where: { $0.stale && $0.period.kind == "week" }) else {
            throw ReportCheckFailure(description: "backfill was not pending after restart")
        }
        let changed = try await PreferencesClient.save(paths: paths, changes: ["autoUpdateReports": "true"]).preferences
        try require(changed.autoUpdateReports && !changed.autoGenerateReports, "update changed creation policy")
        let updated = try await waitForReports(paths) { !$0.rows.contains(where: { $0.stale }) }
        try require(updated.rows.filter { $0.version > 0 }.count == list.rows.filter { $0.version > 0 }.count,
                    "update-only switch created missing reports")
        let old = try await WealthReportsClient.read(paths, week.period, version: 1)
        let latest = try await WealthReportsClient.read(paths, week.period)
        let duplicate = try await WealthReportsClient.generate(paths, week.period)
        try require(old.balances.household.closing.netWorth.amount == "100" && latest.versions == [2, 1] &&
                    latest.balances.household.closing.netWorth.amount == "107.89" &&
                    duplicate.version == 2 && !duplicate.changed, "incorrect automatic history or no-op behavior")
        let reset = try await PreferencesClient.reset(paths: paths).preferences
        try require(!reset.autoGenerateReports && !reset.autoUpdateReports, "reset left automation on")
        print("Update-only rechecked the backfill, preserved V1 and deduplicated manual regeneration.")
    }

    // A separate ledger leaves the leap-day version and freshness checks intact.
    private static func setupTopics(_ paths: LedgerPaths) async throws {
        try await setup(paths)
        try await deposit(paths, day: "2024-03-01", amount: "10000")
        let options = try await AccountClient.options(paths)
        let ledger = try await LedgerClient.options(paths)
        guard let owner = options.members.first, let cash = ledger.accounts.first?.account,
              cash.name == bank else { throw ReportCheckFailure(description: "missing synthetic cash") }
        func account(_ name: String, loan: Bool) async throws -> String {
            let saved = try await AccountClient.create(paths, input: AccountCreateRequest(
                name: name, accountType: loan ? "loan" : "bank_account", balanceSheetRole: loan ? "liability" : "asset",
                trackingMode: "balance", defaultCurrency: "CNY", institutionId: nil, groupId: nil,
                note: nil, openedOn: options.historyStartDate, initialAmount: "0",
                includeInNetWorth: true, includeInPortfolio: false, includeInLiquidAssets: false,
                ownerIds: [owner.id], ownershipPercentages: nil))
            return saved.id
        }
        let debt = try await account("Synthetic loan", loan: true)
        let savings = try await account("Synthetic savings", loan: false)
        var draw = LedgerChangeRequest(kind: "debt_draw")
        draw.debtAccountId = debt
        draw.cashAccountId = cash.id
        draw.principal = "1250"
        draw.principalCurrency = "CNY"
        draw.effectiveAt = "2024-03-02T09:00:00Z"
        var transfer = LedgerChangeRequest(kind: "cash_transfer")
        transfer.fromAccountId = cash.id
        transfer.toAccountId = savings
        transfer.sent = "350.0156"
        transfer.received = transfer.sent
        transfer.sentCurrency = "CNY"
        transfer.receivedCurrency = "CNY"
        transfer.effectiveAt = "2024-03-03T09:00:00Z"
        var pay = draw
        pay.kind = "debt_payment"
        pay.interestOrFee = "2.5"
        pay.interestOrFeeCurrency = "CNY"
        pay.effectiveAt = "2024-03-04T09:00:00Z"
        for command in [draw, transfer, pay] {
            let plan = try await LedgerClient.preview(paths, operation: "record", command: command)
            _ = try await LedgerClient.confirm(paths, planID: plan.planId)
        }
    }

    private static func checkTopics(_ paths: LedgerPaths) async throws {
        let list = try await WealthReportsClient.list(paths, weekStart: "monday")
        guard list.householdName == household, let year = try targets(list).first, year.period.kind == "year" else {
            throw ReportCheckFailure(description: "missing synthetic year")
        }
        let result = try await WealthReportsClient.generate(paths, year.period)
        let saved = try await WealthReportsClient.read(paths, year.period, version: result.version)
        for detail in [result, saved] {
            let total = Money(amount: "10097.5", currency: "CNY")
            let allocation = detail.allocations?.first { $0.household }
            try require(allocation?.closing.money == total && allocation?.classes.first?.closingShare == "1" &&
                        allocation?.classes.first?.openingShare == nil && detail.balances.household.closing.netWorth.money == total,
                        "loan principal or a transfer inflated household assets")
            try require(detail.debt?.count == 2, "missing household or original CNY debt")
            for debt in detail.debt ?? [] {
                try require(debt.accounts.count == 1 && debt.borrowed.amount == "1250" && debt.principalPaid.amount == "1250" &&
                            debt.interestAndFees.amount == "2.5" && debt.accounts.first?.closing.amount == "0" &&
                            debt.accounts.first?.events.count == 3, "repayment and fees were lost or doubled")
            }
            let move = detail.events?.household.first
            try require(detail.events?.household.count == 1 && move?.kind == "cash_transfer" &&
                        move?.money == Money(amount: "350.0156", currency: "CNY") && move?.otherMoney == move?.money &&
                        move?.otherName == "Synthetic savings", "expected a single paired transfer")
            try require(detail.events?.milestones.map(\.kind) == ["net_positive", "net_threshold", "debt_zero"] &&
                        detail.events?.milestones.map(\.after.date) == ["2024-02-28", "2024-03-01", "2024-03-04"],
                        "annual milestone dates disagree with the ledger")
        }
        print("Annual report: principal, fees, paired transfer, positive assets and three dated milestones checked after archival.")
    }

    private static func deposit(_ paths: LedgerPaths, day: String, amount: String) async throws {
        let list = try await WealthReportsClient.list(paths, weekStart: "monday")
        let options = try await LedgerClient.options(paths)
        guard list.householdName == household, list.originDate == "2024-01-01", list.timezone == "UTC",
              options.accounts.count == 1, let cash = options.accounts.first, cash.account.name == bank else {
            throw ReportCheckFailure(description: "expected isolated synthetic report ledger")
        }
        var command = LedgerChangeRequest(kind: "money_added")
        command.effectiveAt = day + "T12:00:00Z"
        command.accountId = cash.account.id
        command.amount = amount
        command.currency = "CNY"
        command.reason = "income"
        let plan = try await LedgerClient.preview(paths, operation: "record", command: command)
        let saved = try await LedgerClient.confirm(paths, planID: plan.planId)
        try require(saved.activity.effectiveLocalDate == day && saved.effects.first?.money == Money(amount: amount, currency: "CNY"),
                    "synthetic income date or exact amount changed")
        print("Posted synthetic CNY \(amount) on \(day) through ledger preview and confirmation.")
    }

    // Generate the year before its quarters and months. March has a changed
    // opening after the backfill but no movement in March itself.
    private static func targets(_ list: WealthReportList) throws -> [WealthReportRow] {
        let keys = [("year", "2024-01-01"), ("quarter", "2024-01-01"), ("month", "2024-02-01"),
                    ("week", "2024-02-26"), ("month", "2024-03-01")]
        return try keys.map { kind, start in
            guard let row = list.rows.first(where: { $0.period.kind == kind && $0.period.start == start }),
                  row.period.available && !row.period.preview else {
                throw ReportCheckFailure(description: "missing closed \(kind) starting \(start)")
            }
            return row
        }
    }

    private static func verify(_ detail: WealthReportDetail, period: WealthReportPeriod, version: Int) throws {
        let march = period.start == "2024-03-01"
        let value = Money(amount: version == 1 ? "100" : "112.3456", currency: "CNY")
        let zero = Money(amount: "0", currency: "CNY")
        let series = detail.balances.household
        try require(detail.period == period && detail.version == version && !detail.generatedAt.isEmpty &&
                    series.closing.netWorth.money == value && series.closing.netWorth.status == "ok" &&
                    series.opening.netWorth.money == (march ? value : zero) &&
                    series.change.netWorth.money == (march ? zero : value) &&
                    detail.analysis.income == (march ? zero : value),
                    "incorrect opening, closing, change or income in \(period.id) V\(version)")
        let native = detail.analysis(for: "CNY")
        try require(detail.highlights?.totalDays == series.trend.count && detail.analysis.summary?.first?.key == "change" &&
                    native?.income == detail.analysis.income && detail.analysis(for: "SGD") == nil,
                    "missing coverage, summary or independent currency analysis")
        if march {
            let previous = detail.periodComparisons?.first
            let income = previous?.household.first { $0.key == "income" }
            try require(previous?.kind == "previous" && previous?.from == "2024-02-01" && previous?.to == "2024-02-29" &&
                        income?.reference == value.amount && income?.current == "0" &&
                        detail.monthlyHistory?.months.last?.savings == value && detail.monthlyHistory?.averageChange == nil,
                        "March lost its archived February reference or claimed a six-month average")
        } else {
            try require(detail.analysis.savingsRate == "1" && native?.savingsRate == "1" &&
                        detail.analysis.activity?.top.count == version &&
                        detail.analysis.activity?.accounts.first?.income == value &&
                        native?.activity?.top.first?.date == "2024-02-28",
                        "missing recorded savings or source activity")
        }
        if period.kind == "quarter" {
            try require(detail.highlights?.months.count == 3 && detail.highlights?.months[1].change == value,
                        "quarter lost monthly contributions")
        }
        if period.kind == "week" {
            try require(detail.highlights?.topDays.first?.date == "2024-02-28" &&
                        detail.highlights?.topDays.count == version, "weekly ranking changed")
        }
        if period.kind == "year" {
            try require(detail.highlights?.quarters.count == 4 && detail.highlights?.months.count == 12 &&
                        detail.highlights?.highestMonth?.from == "2024-02-01" && detail.highlights?.highestMonth?.change == value,
                        "yearly contribution table or month ranking changed")
            try require(series.trend.count == 366 && series.trend[59].date == "2024-02-29" &&
                        series.trend[59].netWorth.money == value && series.trend.last?.date == "2024-12-31",
                        "annual report dropped the leap day or last close")
        }
    }

    private static func checkJanuary(_ paths: LedgerPaths, list: WealthReportList, create: Bool = false) async throws {
        guard let row = list.rows.first(where: { $0.period.kind == "month" && $0.period.start == "2024-01-01" }) else {
            throw ReportCheckFailure(description: "missing January control period")
        }
        let detail: WealthReportDetail
        if create {
            detail = try await WealthReportsClient.generate(paths, row.period)
        } else {
            try require(!row.stale && row.staleFrom == nil && row.staleReason == nil && row.version == 1,
                        "backfill flagged the preceding month")
            detail = try await WealthReportsClient.read(paths, row.period)
        }
        try require(detail.version == 1 && !detail.stale && detail.staleFrom == nil && detail.staleReason == nil &&
                    detail.balances.household.closing.netWorth.money == Money(amount: "0", currency: "CNY"),
                    "January should stay current without regeneration")
    }

    private static func generate(_ paths: LedgerPaths, updating: Bool) async throws {
        let before = try await WealthReportsClient.list(paths, weekStart: "monday")
        let rows = try targets(before)
        let version = updating ? 2 : 1
        try require(rows.allSatisfy { $0.version == version - 1 && $0.stale == updating },
                    "wrong version or invalidation after historical posting")
        if updating {
            try await checkJanuary(paths, list: before)
            try require(rows.allSatisfy { $0.staleFrom == "2024-02-29" && $0.staleReason == "activity" },
                        "missing leap-day impact or reason")
        }
        for (index, row) in rows.enumerated() {
            if updating {
                let prior = try await WealthReportsClient.read(paths, row.period)
                try require(prior.stale && prior.staleFrom == row.staleFrom && prior.staleReason == row.staleReason,
                            "pending detail disagrees with the report index")
            }
            let result = try await WealthReportsClient.generate(paths, row.period)
            try verify(result, period: row.period, version: version)
            try require(result.changed && !result.stale && result.staleFrom == nil && result.staleReason == nil,
                        "new version not published cleanly")
            if updating && index == 0 {
                let during = try await WealthReportsClient.list(paths, weekStart: "monday")
                try await checkJanuary(paths, list: during)
                let current = try targets(during)
                try require(!current[0].stale && current.dropFirst().allSatisfy(\.stale),
                            "updating one report acknowledged its siblings")
            }
        }
        if !updating { try await checkJanuary(paths, list: before, create: true) }
        let repeated = try await WealthReportsClient.generate(paths, rows[0].period)
        try require(!repeated.changed && repeated.version == version, "unchanged recheck created a duplicate version")
        let after = try await WealthReportsClient.list(paths, weekStart: "monday")
        try await checkJanuary(paths, list: after)
        try require(try targets(after).allSatisfy { !$0.stale && $0.version == version && $0.closing == repeated.balances.household.closing.netWorth },
                    "list disagrees with generated balances or reports invalidated each other")
        print("V\(version): independent annual, quarterly, monthly and weekly reports, leap day, carry-forward and deduplication passed.")
    }

    private static func reopen(_ paths: LedgerPaths) async throws {
        let list = try await WealthReportsClient.list(paths, weekStart: "sunday")
        try require(list.rows.contains { $0.period.weekStart == "sunday" && $0.period.start == "2024-02-25" && $0.version == 0 },
                    "Sunday calendar missing after preference switch")
        try await checkJanuary(paths, list: list)
        for row in try targets(list) {
            let latest = try await WealthReportsClient.read(paths, row.period)
            let first = try await WealthReportsClient.read(paths, row.period, version: 1)
            try require(latest.versions == [2, 1] && !latest.stale && first.stale && row.version == 2 &&
                        first.staleReason == "history" && first.staleFrom == nil && latest.staleReason == nil &&
                        latest.generatedAt == row.generatedAt && latest.balances.household.change.netWorth == row.change,
                        "history or summary changed after restart")
            try verify(latest, period: row.period, version: 2)
            try verify(first, period: row.period, version: 1)
            let diff = try await WealthReportsClient.compare(paths, row.period, fromVersion: 1, toVersion: 0)
            let carried = row.period.start == "2024-03-01"
            try require(diff.fromVersion == 1 && diff.toVersion == 2 &&
                        diff.household.closing.delta == "12.3456" &&
                        diff.household.change.delta == (carried ? "0" : "12.3456") &&
                        diff.household.opening.delta == (carried ? "12.3456" : "0") &&
                        diff.currencies.first(where: { $0.currency == "CNY" })?.closing.delta == "12.3456",
                        "version comparison disagrees with the historical correction")
        }
        print("Reopened V1 and V2 with exact values across all periods, including the retained Monday rule.")
    }

    // The relative fixtures end yesterday. On Monday use a Sunday week so
    // that a preview always has at least one closed day, even on January 1.
    private static func preview(_ paths: LedgerPaths) async throws -> WealthReportDetail {
        var list = try await WealthReportsClient.list(paths, weekStart: "monday")
        if !list.rows.contains(where: { $0.period.kind == "week" && $0.period.preview && $0.period.available }) {
            list = try await WealthReportsClient.list(paths, weekStart: "sunday")
        }
        guard let row = list.rows.first(where: { $0.period.kind == "week" && $0.period.preview && $0.period.available }) else {
            throw ReportCheckFailure(description: "no preview with closed days")
        }
        let result = try await WealthReportsClient.generate(paths, row.period)
        let after = try await WealthReportsClient.list(paths, weekStart: row.period.weekStart)
        try require(result.period == row.period && result.period.to < list.today && result.versions.isEmpty &&
                    result.version == 0 && !result.changed && after.rows.allSatisfy { $0.version == 0 },
                    "preview used today's valuation or persisted an official version")
        return result
    }

    private static func checkAttribution(_ paths: LedgerPaths) async throws {
        let result = try await preview(paths)
        let days = result.balances.household.trend.count
        // The unpaired cross-account transfer is three days before today.
        // The first two days of a week can exclude that transfer.
        let expected = days >= 3 ? "-3" : "0"
        try require(result.analysis.residualIssueCount == 0 &&
                    result.analysis.attributionGap == Money(amount: expected, currency: "CNY"),
                    "household-level gap was confused with component residuals")
        print("Cross-account attribution gap checked over \(days) closed days.")
    }

    private static func balanced(_ paths: LedgerPaths) async throws {
        let result = try await preview(paths)
        let balances = result.balances
        let cny = balances.currencies.first { $0.currency == "CNY" }
        let usd = balances.currencies.first { $0.currency == "USD" }
        try require(balances.currencies.count == 2 && balances.household.closing.netWorth.money == Money(amount: "270", currency: "CNY") &&
                    cny?.closing.assets.money == Money(amount: "84", currency: "CNY") &&
                    usd?.closing.assets.money == Money(amount: "31", currency: "USD") &&
                    usd?.trend.last?.netWorth == usd?.closing.netWorth, "native currencies were lost or converted twice")
        let inbound = result.analysis(for: "CNY")?.drivers.first { $0.key == "fx_in" }
        let outbound = result.analysis(for: "USD")?.drivers.first { $0.key == "fx_out" }
        try require(inbound?.money == Money(amount: "15", currency: "CNY") &&
                    outbound?.money == Money(amount: "-3", currency: "USD"),
                    "native conversions were not split into independently denominated amounts")
        let pair = result.analysis.exchanges.first
        let householdAllocation = result.allocations?.first { $0.household }
        let nativeUSD = result.allocations?.first { !$0.household && $0.currency == "USD" }
        try require(householdAllocation?.currencies.first { $0.key == "USD" }?.closing.money == Money(amount: "186", currency: "CNY") &&
                    nativeUSD?.closing.money == Money(amount: "31", currency: "USD") && nativeUSD?.currencies.isEmpty == true,
                    "USD assets mixed converted values with original currency")
        for currency in ["CNY", "USD"] {
            let entries = result.events?.currencies.first { $0.currency == currency }?.top
            try require(entries?.filter { $0.activityId == pair?.activityId }.count == 1,
                        "exchange must appear once in each original currency")
        }
        try require(result.analysis.exchanges.count == 1 && pair?.date == result.period.to &&
                    pair?.sold == Money(amount: "3", currency: "USD") && pair?.bought == Money(amount: "15", currency: "CNY") &&
                    balances.sources.contains { !$0.opening && $0.currency == "USD" && $0.nativeAmount == "24" &&
                        $0.baseAmount == "144" && !$0.priceId.isEmpty && !$0.fxId.isEmpty },
                    "missing explicit FX pair, price or exchange rate evidence")
        print("Preview: CNY 84 plus USD 31 translated to CNY 270, with both conversion legs and quote evidence.")
    }

    private static func partial(_ paths: LedgerPaths) async throws {
        let result = try await preview(paths)
        let balances = result.balances
        let householdAllocation = result.allocations?.first { $0.household }
        let euro = result.allocations?.first { !$0.household && $0.currency == "EUR" }
        try require(householdAllocation?.closing.status == "partial" &&
                    householdAllocation?.classes.allSatisfy { $0.closingShare == nil } == true &&
                    euro?.closing.amount == "20" && euro?.classes.first?.closingShare == "1",
                    "partial household values or missing FX generated misleading weights")
        let total = balances.household.closing
        let eur = balances.currencies.first { $0.currency == "EUR" }
        let usd = balances.currencies.first { $0.currency == "USD" }
        try require(total.netWorth.status == "partial" && total.netWorth.money == Money(amount: "115", currency: "CNY") &&
                    total.liabilities.money == Money(amount: "5", currency: "CNY") &&
                    eur?.closing.netWorth.status == "ok" && eur?.closing.netWorth.money == Money(amount: "20", currency: "EUR") &&
                    usd?.closing.netWorth.money == Money(amount: "-1", currency: "USD"),
                    "partial household valuation lost native cash, debt, or known subtotal")
        try require(balances.sources.contains { $0.reason == "fx_rate" && $0.currency == "EUR" && $0.baseAmount.isEmpty } &&
                    balances.sources.contains { $0.reason == "instrument_price" && $0.nativeAmount.isEmpty } &&
                    balances.sources.contains { $0.accountName == "Zero balance" && $0.nativeAmount == "0" },
                    "missing inputs were confused with true zero")
        print("Partial valuation: known CNY 115, EUR 20 without a rate, USD −1 debt, missing price and genuine zero checked.")
    }

    private static func boundary(_ paths: LedgerPaths) async throws {
        let list = try await WealthReportsClient.list(paths, weekStart: "monday")
        var days: [WealthReportBalance] = []
        for row in list.rows.reversed() where row.period.kind == "year" && row.period.available {
            let result = try await WealthReportsClient.generate(paths, row.period)
            days += result.balances.household.trend
        }
        try require(list.timezone == "Pacific/Kiritimati" && days.map(\.netWorth.amount) == ["0", "12.3456", "12.3457", "12.3457"] &&
                    days.allSatisfy { $0.date < list.today }, "ledger midnight or current-day exclusion changed")
        print("Kiritimati: adjacent local dates split at midnight, with today's CNY 5.0001 excluded.")
    }
}
