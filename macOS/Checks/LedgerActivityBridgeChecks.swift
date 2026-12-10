import Foundation

private struct ActivityCheckFailure: Error, CustomStringConvertible {
    let description: String
}

@main
enum LedgerActivityBridgeChecks {
    private struct Fixture {
        let bank, usd, zero, card: String
        let day: String
        let start: Date

        func command(_ kind: String, at step: Int, note: String) -> LedgerChangeRequest {
            var request = LedgerChangeRequest(kind: kind)
            request.effectiveAt = start.addingTimeInterval(Double(step * 60)).ISO8601Format()
            request.note = note
            return request
        }

        func cash(_ amount: String, at step: Int, note: String) -> LedgerChangeRequest {
            var request = command("money_added", at: step, note: note)
            request.accountId = bank
            request.amount = amount
            request.currency = "CNY"
            request.reason = "contribution"
            return request
        }
    }

    static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard CommandLine.arguments.count == 2,
              environment["NESTSALDO_DATABASE_PATH"] != nil, environment["NESTSALDO_SETTINGS_PATH"] != nil,
              let paths = LedgerPaths(environment: environment) else {
            throw ActivityCheckFailure(description: "Run with scripts/tests/test-native-ledger-activity and its isolated ledgers.")
        }
        defer { ManagementConnection.shared.close() }
        switch CommandLine.arguments[1] {
        case "mutate":
            try checkArtwork()
            try checkInstrumentNames()
            try await mutate(paths)
        case "reopen": try await reopen(paths)
        case "overpayment-errors": try await overpaymentErrors(paths)
        case "accounts-empty":
            let page = try await LedgerClient.page(paths, filter: LedgerFilter())
            let options = try await LedgerClient.options(paths)
            try require(page.activities.isEmpty && !page.hasMore && page.next == nil && options.accounts.isEmpty,
                        "empty initialized ledger returned activity or accounts")
            print("Initialized ledger with no accounts: empty activity and form options.")
        default: throw ActivityCheckFailure(description: "Unknown Activity check.")
        }
    }

    private static func checkInstrumentNames() throws {
        let json = """
            [
              {"id":"1","searchLabel":"Alias · ETF · Example Fund · USD","shortName":" Alias ","fullName":"Example Fund","symbol":"ETF"},
              {"id":"2","name":"ETF · Example Fund · USD","shortName":" ","fullName":"Example Fund","symbol":"ETF"},
              {"id":"3","name":"ETF · USD","fullName":"","symbol":"ETF","providerSymbol":"ETF.EX"},
              {"id":"4","name":"ETF.EX · USD","fullName":"","providerSymbol":"ETF.EX"},
              {"id":"5","name":"Legacy Fund"}
            ]
            """
        let instruments = try JSONDecoder().decode([LedgerFormContext.Instrument].self, from: Data(json.utf8))
        try require(instruments.map(\.displayName) == ["Alias", "Example Fund", "ETF", "ETF.EX", "Legacy Fund"],
                    "instrument display name did not follow the fallback order")
        try require(instruments.first?.searchLabel == "Alias · ETF · Example Fund · USD", "instrument picker identity changed")
        let options = LedgerFormContext.Instrument.searchOptions(instruments, fallback: "Unavailable")
        try require(options.map(\.title) == ["Alias", "Example Fund", "ETF", "ETF.EX", "Legacy Fund"],
                    "instrument picker titles did not use display names")
        try require(options.first?.detail == "ETF" && options[2].detail.isEmpty && options[3].detail.isEmpty,
                    "instrument picker did not separate or deduplicate its codes")
        try require(EntitySearchOption.matches("Example Fund", in: options, locale: .current).map(\.id) == ["1", "2"],
                    "full names were not retained for search")
        print("Ledger instrument names: short name, full name, symbol, provider symbol and legacy fallback.")
    }

    private static func checkArtwork() throws {
        func asset(_ kind: String, extra: String = "") throws -> String {
            let json = """
                {"id":"test","kind":"\(kind)","reason":"","effectiveAt":"","effectiveLocalDate":"","createdAt":"",
                "repeatEligible":false,"repeatIneligibleReason":"","effects":[]\(extra)}
                """
            let activity = try JSONDecoder().decode(LedgerActivity.self, from: Data(json.utf8))
            return LedgerActivityArtwork.assetName(for: activity)
        }
        try require(try asset("cash_transfer") == "LedgerAction-cash_transfer", "transfer artwork")
        try require(try asset("fx_conversion") == "LedgerAction-fx_conversion", "FX artwork")
        try require(try asset("position_transfer") == "LedgerAction-position_transfer", "position transfer artwork")
        try require(try asset("money_added") == "LedgerAction-cash_in", "legacy deposit artwork")
        try require(try asset("money_removed") == "LedgerAction-cash_out", "legacy withdrawal artwork")
        try require(try asset("cash_balance") == "LedgerAction-cash_balance", "reconciliation cash artwork")
        try require(try asset("future_kind") == "LedgerAction-unknown", "fallback artwork")
        try require(try asset("reversal") == "LedgerAction-reversal", "reversal kind artwork")
        try require(try asset("sell", extra: #","reversesActivityId":"old""#) == "LedgerAction-reversal", "linked reversal artwork")
        try require(try asset("buy", extra: #","productContext":{"purpose":"reversal","instrumentId":"test","productKind":"test"}"#)
                    == "LedgerAction-reversal", "product reversal artwork")
        print("Ledger artwork: distinct transfers, aliases, reconciliation, fallback, and both reversal overrides.")
    }

    private static func require(_ condition: Bool, _ description: String) throws {
        if !condition { throw ActivityCheckFailure(description: description) }
    }

    private static func rejected<T>(_ failure: String? = nil, _ action: () async throws -> T) async throws {
        do {
            _ = try await action()
        } catch let error as LedgerFieldFailure {
            try require(failure == nil || error.code == failure, "expected \(failure ?? "an error"), got \(error)")
            return
        } catch let LedgerFailure.backend(code) {
            try require(failure == nil || code == failure, "expected \(failure ?? "an error"), got \(code)")
            return
        }
        throw ActivityCheckFailure(description: "invalid action succeeded")
    }

    private static func overpaymentErrors(_ paths: LedgerPaths) async throws {
        let options = try await AccountClient.options(paths)
        guard let owner = options.members.first?.id else {
            throw ActivityCheckFailure(description: "missing synthetic household member")
        }

        func create(_ name: String, _ kind: String, _ role: String, _ amount: String) async throws -> LedgerAccountRecord {
            try await AccountClient.create(paths, input: AccountCreateRequest(
                name: name, accountType: kind, balanceSheetRole: role, trackingMode: "balance", defaultCurrency: "USD",
                institutionId: nil, groupId: nil, note: nil, openedOn: options.historyStartDate, initialAmount: amount,
                includeInNetWorth: true, includeInPortfolio: false, includeInLiquidAssets: false,
                ownerIds: [owner], ownershipPercentages: nil))
        }

        let bank = try await create("QA return bank", "bank_account", "asset", "1038")
        let card = try await create("QA overpaid card", "credit_card", "liability", "-100")
        var transfer = LedgerChangeRequest(kind: "card_overpayment_return")
        transfer.debtAccountId = card.id
        transfer.cashAccountId = bank.id
        transfer.principalCurrency = "USD"
        transfer.effectiveAt = Date().ISO8601Format()

        func reject(_ command: LedgerChangeRequest, code: String, field: String, issue: LedgerFundingIssue) async throws {
            do {
                _ = try await LedgerClient.preview(paths, operation: "record", command: command)
            } catch let error as LedgerFieldFailure {
                try require(error.code == code && error.field == field,
                            "expected bridge error \(code) at \(field), got \(error)")
                try require(LedgerFundingIssue(error) == issue,
                            "decoded bridge error routed to the wrong funding issue")
                return
            }
            throw ActivityCheckFailure(description: "expected rejected preview for \(code) at \(field)")
        }

        transfer.principal = "20"
        transfer.fee = "1059"
        transfer.feeCurrency = "USD"
        try await reject(transfer, code: "insufficient_balance", field: "fee", issue: .fee)
        transfer.principal = "101"
        transfer.fee = nil
        transfer.feeCurrency = nil
        try await reject(transfer, code: "card_overpayment_exceeded", field: "principal", issue: .overpaymentLimit)

        var payment = transfer
        payment.kind = "debt_payment"
        payment.principal = "1039"
        try await reject(payment, code: "insufficient_balance", field: "amount", issue: .amount)
        payment.principal = "1038"
        payment.interestOrFee = "1"
        payment.interestOrFeeCurrency = "USD"
        try await reject(payment, code: "insufficient_balance", field: "interestOrFee", issue: .fee)

        payment.principalCurrency = "CNY"
        do {
            _ = try await LedgerClient.preview(paths, operation: "record", command: payment)
            throw ActivityCheckFailure(description: "mismatched currency unexpectedly previewed")
        } catch LedgerFailure.backend("transfer_mismatch") {
            // The focused allowlist retains the existing representation for this failure.
        }
        print("Ledger preview: overpayment limit, payment cash and both fee fields survived C ABI decoding and routed to distinct funding issues.")
    }

    private static func fixture(_ paths: LedgerPaths, prepareCash: Bool = false) async throws -> Fixture {
        let options = try await LedgerClient.options(paths)
        guard let bank = options.accounts.first(where: { $0.account.name == "Savings" && $0.institutionName == "Bank B" }),
              let broker = options.accounts.first(where: { $0.account.name == "Savings" && $0.institutionName == "Broker A" }),
              let owner = bank.ownership.first?.memberId,
              let zero = options.accounts.first(where: { $0.account.name == "Zero balance" }),
              let card = options.accounts.first(where: { $0.account.name == "Credit card" }),
              let dates = options.calendar, let today = dates.day(options.today),
              let yesterday = dates.calendar.date(byAdding: .day, value: -1, to: today),
              let start = dates.calendar.date(byAdding: .hour, value: 12, to: yesterday) else {
            throw ActivityCheckFailure(description: "incomplete synthetic ledger or date options")
        }
        try require(bank.account.id != broker.account.id &&
                    !options.moneyInReasons.contains("card_purchase") && !options.moneyOutReasons.contains("card_refund"),
                    "options conflated accounts or exposed retired card writes")
        let usd: LedgerAccountRecord
        if let existing = options.accounts.first(where: { $0.account.name == "QA USD Cash" }) {
            usd = existing
        } else if prepareCash {
            let input = AccountCreateRequest(name: "QA USD Cash", accountType: "bank_account", balanceSheetRole: "asset",
                                             trackingMode: "balance", defaultCurrency: "USD", institutionId: nil,
                                             groupId: nil, note: nil, openedOn: options.historyStartDate, initialAmount: "0",
                                             includeInNetWorth: true, includeInPortfolio: false, includeInLiquidAssets: true,
                                             ownerIds: [owner], ownershipPercentages: nil)
            usd = try await AccountClient.create(paths, input: input)
        } else {
            throw ActivityCheckFailure(description: "missing persisted USD cash account")
        }
        return Fixture(bank: bank.account.id, usd: usd.account.id, zero: zero.account.id, card: card.account.id,
                       day: dates.label(yesterday), start: start)
    }

    private static func record(_ paths: LedgerPaths, _ request: LedgerChangeRequest) async throws -> LedgerPreview {
        let plan = try await LedgerClient.preview(paths, operation: "record", command: request)
        return try await LedgerClient.confirm(paths, planID: plan.planId)
    }

    private static func mutate(_ paths: LedgerPaths) async throws {
        let ids = try await fixture(paths, prepareCash: true)
        let deposit = try await cash(paths, ids)
        let transfer = try await transfers(paths, ids)
        try await repay(paths, ids)
        try await corrections(paths, ids, original: deposit, transfer: transfer)
        try await pageThroughTransfers(paths, ids)
    }

    private static func cash(_ paths: LedgerPaths, _ ids: Fixture) async throws -> LedgerActivity {
        let before = try await LedgerClient.page(paths, filter: LedgerFilter())
        try await rejected("validation") {
            try await LedgerClient.preview(paths, operation: "record", command: ids.cash("-1", at: 0, note: "Invalid QA amount"))
        }
        var cardPurchase = ids.cash("3", at: 0, note: "Retired card purchase")
        cardPurchase.accountId = ids.card
        cardPurchase.reason = "card_purchase"
        try await rejected {
            try await LedgerClient.preview(paths, operation: "record", command: cardPurchase)
        }

        let deposit = ids.cash("12.3456", at: 0, note: "QA exact cash-in")
        let pending = try await LedgerClient.preview(paths, operation: "record", command: deposit)
        let endpoint = pending.preview.review?.first
        try require(endpoint?.before == "20" && endpoint?.delta == "12.3456" && endpoint?.after == "32.3456" &&
                    endpoint?.currency == "CNY" && pending.preview.activity.effectiveLocalDate == ids.day,
                    "cash preview lost accuracy or civil date")
        let during = try await LedgerClient.page(paths, filter: LedgerFilter())
        let unposted = try await AccountClient.detail(paths, id: ids.bank)
        try require(during.activities.map(\.id) == before.activities.map(\.id) &&
                    unposted.record.latestValue?.amount == Money(amount: "20", currency: "CNY"),
                    "creating a live preview wrote activity or changed the balance")
        try await LedgerClient.discard(paths, planID: pending.planId)
        try await rejected("stale_preview") {
            try await LedgerClient.confirm(paths, planID: pending.planId)
        }
        let unchanged = try await LedgerClient.page(paths, filter: LedgerFilter())
        let account = try await AccountClient.detail(paths, id: ids.bank)
        try require(unchanged.activities.map(\.id) == before.activities.map(\.id) &&
                    account.record.latestValue?.amount == Money(amount: "20", currency: "CNY"),
                    "invalid or discarded preview wrote ledger activity or moved money")

        let plan = try await LedgerClient.preview(paths, operation: "record", command: deposit)
        let saved = try await LedgerClient.confirm(paths, planID: plan.planId)
        let replay = try await LedgerClient.confirm(paths, planID: plan.planId)
        let after = try await LedgerClient.page(paths, filter: LedgerFilter())
        try require(saved.activity.id == replay.activity.id && after.activities.count == before.activities.count + 1 &&
                    saved.effects.first?.money == Money(amount: "12.3456", currency: "CNY"),
                    "duplicate confirm or exact cash ledger effect")
        print("Cash-in: invalid input and retired card write rejected; discarded preview left cash and activity unchanged; exact confirm replayed once.")
        return saved.activity
    }

    private static func transfers(_ paths: LedgerPaths, _ ids: Fixture) async throws -> LedgerActivity {
        var same = ids.command("cash_transfer", at: 1, note: "QA same-currency transfer")
        same.fromAccountId = ids.bank
        same.toAccountId = ids.zero
        same.sent = "2"
        same.sentCurrency = "CNY"
        same.received = "2.1"
        same.receivedCurrency = "CNY"
        try await rejected("transfer_mismatch") {
            try await LedgerClient.preview(paths, operation: "record", command: same)
        }
        same.received = "2"
        let transfer = try await record(paths, same)

        var cross = ids.command("cash_transfer", at: 3, note: "QA cross-currency transfer")
        cross.fromAccountId = ids.bank
        cross.toAccountId = ids.usd
        cross.sent = "5"
        cross.sentCurrency = "CNY"
        cross.received = "1"
        cross.receivedCurrency = "USD"
        cross.fee = "0.2501"
        cross.feeCurrency = "CNY"

        let stale = try await LedgerClient.preview(paths, operation: "record", command: cross)
        let update = ids.cash("1", at: 2, note: "QA change before confirm")
        _ = try await record(paths, update)
        try await rejected("stale_preview") {
            try await LedgerClient.confirm(paths, planID: stale.planId)
        }
        let retried = try await LedgerClient.preview(paths, operation: "record", command: cross)
        let rows = retried.preview.review ?? []
        try require(retried.preview.derivedRate == "0.2" && rows.count == 2 &&
                    rows.contains { $0.currency == "CNY" && $0.before == "31.3456" && $0.delta == "-5.2501" && $0.after == "26.0955" } &&
                    rows.contains { $0.currency == "USD" && $0.before == "0" && $0.delta == "1" && $0.after == "1" },
                    "stale retry failed to update both transfer endpoints or source fee")
        let saved = try await LedgerClient.confirm(paths, planID: retried.planId)
        let detail = try await LedgerClient.detail(paths, id: saved.activity.id)
        try require(detail.activity.transactionFxRate == "0.2" &&
                    detail.activity.effects.contains { $0.role == "fee" && $0.accountId == ids.bank &&
                        $0.money == Money(amount: "0.2501", currency: "CNY") },
                    "cross-currency source fee or rate did not persist")
        print("Transfers: same-currency mismatch rejected; stale cross-currency preview blocked, refreshed, and settled both endpoints with exact source fee.")
        return transfer.activity
    }

    private static func repay(_ paths: LedgerPaths, _ ids: Fixture) async throws {
        var payment = ids.command("debt_payment", at: 4, note: "QA USD credit repayment")
        payment.debtAccountId = ids.card
        payment.cashAccountId = ids.usd
        payment.principal = "0.5001"
        payment.principalCurrency = "USD"
        payment.interestOrFee = "0.0101"
        payment.interestOrFeeCurrency = "USD"
        var wrongCurrency = payment
        wrongCurrency.cashAccountId = ids.bank
        try await rejected("transfer_mismatch") {
            try await LedgerClient.preview(paths, operation: "record", command: wrongCurrency)
        }
        let debt = try await record(paths, payment)
        let card = debt.resulting.first { $0.accountId == ids.card }
        let cash = debt.resulting.first { $0.accountId == ids.usd }
        try require(debt.activity.kind == "debt_payment" && debt.effects.count == 3 &&
                    card?.amount == "0.4999" && cash?.amount == "0.4898",
                    "debt and source USD principal/fee settlement")
        print("Repayment: USD 0.5001 reduced credit-card debt, USD 0.0101 fee charged to source cash.")
    }

    private static func corrections(_ paths: LedgerPaths, _ ids: Fixture, original: LedgerActivity, transfer: LedgerActivity) async throws {
        let reverse = try await LedgerClient.preview(paths, operation: "undo", activityID: transfer.id)
        let reversal = try await LedgerClient.confirm(paths, planID: reverse.planId)
        let reversed = try await LedgerClient.detail(paths, id: transfer.id)
        try require(reversal.activity.kind == "reversal" && reversal.activity.reversesActivityId == transfer.id &&
                    reversed.reversedById == reversal.activity.id && !reversed.undoEligible,
                    "confirmed reversal or its link to original is missing")
        try await rejected {
            try await LedgerClient.preview(paths, operation: "undo", activityID: transfer.id)
        }

        let before = try await LedgerClient.detail(paths, id: original.id)
        guard before.fixEligible, var correction = before.fixDraft else {
            throw ActivityCheckFailure(description: "eligible cash-in lacked a correction draft")
        }
        correction.amount = "22.3456"
        correction.note = "QA corrected cash-in"
        let planned = try await LedgerClient.preview(paths, operation: "fix", activityID: original.id, command: correction)
        let stillOriginal = try await LedgerClient.detail(paths, id: original.id)
        try require(stillOriginal.reversedById == nil && planned.preview.effects.first?.money?.amount == "22.3456",
                    "fix preview changed the original or transformed its replacement amount")
        let corrected = try await LedgerClient.confirm(paths, planID: planned.planId)
        let old = try await LedgerClient.detail(paths, id: original.id)
        try require(corrected.activity.correctionGroupId != nil && old.reversedById != nil &&
                    corrected.activity.effectiveLocalDate == ids.day && corrected.activity.id != original.id,
                    "correction must add a separate replacement and link back to the original")
        print("Corrections: same-currency transfer reversal linked to original; corrected cash-in preserved the day and added a distinct replacement and reversal.")
    }

    private static func pageThroughTransfers(_ paths: LedgerPaths, _ ids: Fixture) async throws {
        let filter = LedgerFilter(accountId: ids.bank, kinds: ["cash_transfer"], fromLocalDate: ids.day, toLocalDate: ids.day, limit: 1)
        let first = try await LedgerClient.page(paths, filter: filter)
        guard let next = first.next else { throw ActivityCheckFailure(description: "missing transfer filter cursor") }
        let second = try await LedgerClient.page(paths, filter: filter.continuing(from: next))
        try require(first.hasMore && first.activities.map(\.note) == ["QA cross-currency transfer"] &&
                    !second.hasMore && second.activities.map(\.note) == ["QA same-currency transfer"],
                    "type/account/date filter or stable continuation failed")
        print("Activity list: retained account/date/type filters through the Go keyset cursor without a duplicate.")
    }

    private static func reopen(_ paths: LedgerPaths) async throws {
        let ids = try await fixture(paths)
        let page = try await LedgerClient.page(paths, filter: LedgerFilter())
        let bank = try await AccountClient.detail(paths, id: ids.bank)
        let zero = try await AccountClient.detail(paths, id: ids.zero)
        let card = try await AccountClient.detail(paths, id: ids.card)
        try require(page.activities.filter { $0.note == "QA cross-currency transfer" }.count == 1 &&
                    page.activities.filter { $0.kind == "reversal" }.count == 2 &&
                    page.activities.contains { $0.note == "QA corrected cash-in" && $0.correctionGroupId != nil } &&
                    bank.record.latestValue?.amount == Money(amount: "38.0955", currency: "CNY") &&
                    zero.record.latestValue?.amount == Money(amount: "0", currency: "CNY") &&
                    card.record.latestValue?.amount == Money(amount: "0.4999", currency: "USD"),
                    "fresh process lost history links or wrong cash/debt balances")
        print("Fresh process: posted cash/debt balances, two reversals and correction persisted.")
    }
}
