import Foundation

private struct AccountCheckFailure: Error, CustomStringConvertible {
    let description: String
}

@main
enum AccountBridgeChecks {
    static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard CommandLine.arguments.count == 2,
              environment["NESTSALDO_DATABASE_PATH"] != nil,
              environment["NESTSALDO_SETTINGS_PATH"] != nil,
              let paths = LedgerPaths(environment: environment) else {
            throw AccountCheckFailure(description: "Run with scripts/tests/test-native-accounts to generate isolated ledgers.")
        }
        defer { ManagementConnection.shared.close() }
        switch CommandLine.arguments[1] {
        case "mutate": try await mutate(paths)
        case "reopen": try await reopen(paths)
        case "partial": try await partial(paths)
        case "accounts-empty":
            let options = try await AccountClient.options(paths)
            let list = try await AccountClient.list(paths, filter: LedgerAccountFilter())
            try require(options.baseCurrency == "CNY" && options.members.map(\.name) == ["Synthetic owner"] &&
                        options.historyStartDate <= options.today && list.isEmpty, "initialized empty ledger and valid form options")
            print("Initialized ledger: empty Accounts with usable form options.")
        default: throw AccountCheckFailure(description: "Unknown Accounts check.")
        }
    }

    private static func require(_ condition: Bool, _ description: String) throws {
        if !condition { throw AccountCheckFailure(description: description) }
    }

    private static func fieldFailure(_ expected: String, _ operation: () async throws -> LedgerAccountRecord) async throws {
        do {
            _ = try await operation()
        } catch let error as LedgerFieldFailure {
            try require(error.field == expected, "expected field \(expected), got \(error)")
            return
        }
        throw AccountCheckFailure(description: "unexpectedly accepted \(expected)")
    }

    private static func mutate(_ paths: LedgerPaths) async throws {
        let options = try await AccountClient.options(paths)
        let bank = options.institutions.first { $0.name == "Bank B" }
        guard let bank, let owner = options.members.first(where: { $0.name == "Synthetic owner" }) else {
            throw AccountCheckFailure(description: "missing synthetic institution or owner")
        }
        try require(options.accountCombinations.contains {
            $0.accountType == "cash_on_hand" && $0.balanceSheetRole == "asset" && $0.trackingMode == "holdings"
        }, "missing composite cash option")
        let owner2 = try await DirectoryClient.create(paths: paths, kind: .member, name: "Synthetic second owner", iconKey: "")
        guard let calendar = options.calendar, let origin = calendar.day(options.historyStartDate),
              let previous = calendar.calendar.date(byAdding: .day, value: -1, to: origin) else {
            throw AccountCheckFailure(description: "invalid ledger calendar")
        }
        func debt(_ date: String, percentages: [String], iconKey: String? = nil) -> AccountCreateRequest {
            AccountCreateRequest(name: "QA Exact Debt", accountType: "loan", balanceSheetRole: "liability",
                                 trackingMode: "balance", defaultCurrency: "USD", institutionId: bank.id,
                                 groupId: nil, note: "Exact native opening", openedOn: date, initialAmount: "12.3456",
                                 includeInNetWorth: true, includeInPortfolio: false, includeInLiquidAssets: false,
                                 ownerIds: [owner.id, owner2.id], ownershipPercentages: percentages, iconKey: iconKey)
        }
        let equal = try await AccountClient.previewOwnership(paths, input: debt(options.historyStartDate, percentages: []))
        try require(equal.map(\.memberId) == [owner.id, owner2.id] && equal.map(\.shareBps) == [5000, 5000] &&
                    equal.allSatisfy { $0.openingAmount == Money(amount: "6.1728", currency: "USD") },
                    "preview shows both owners and equal shares")
        let custom = try await AccountClient.previewOwnership(paths, input: debt(options.historyStartDate, percentages: ["70", "30"]))
        try require(custom.map(\.shareBps) == [7000, 3000] && custom.compactMap(\.openingAmount) == [
            Money(amount: "8.64192", currency: "USD"), Money(amount: "3.70368", currency: "USD")
        ], "preview preserves fractional shares before display rounding")
        try await fieldFailure("openedOn") {
            try await AccountClient.create(paths, input: debt(calendar.label(previous), percentages: ["70", "30"]))
        }
        try await fieldFailure("ownership") {
            try await AccountClient.create(paths, input: debt(options.historyStartDate, percentages: ["70", "20"]))
        }
        let before = try await AccountClient.list(paths, filter: LedgerAccountFilter())
        try require(before.count == 4, "preview or invalid create added an account")
        let created = try await AccountClient.create(paths, input: debt(options.historyStartDate, percentages: ["70", "30"], iconKey: "wallet"))
        try require(created.account.liability && created.account.openedOn == options.historyStartDate &&
                    created.latestValue?.amount == Money(amount: "12.3456", currency: "USD") &&
                    Set(created.ownership.map(\.shareBps)) == [7000, 3000] && created.account.iconKey == "wallet" &&
                    created.displayIconKey == "wallet", "exact debt opening, shares and explicit icon")

        let original = created.account
        let concurrent = AccountUpdateRequest(changesFrom: original, name: "QA Edited Debt", accountType: original.accountType,
                                              institutionId: bank.id, groupId: nil, note: original.note,
                                              includeInNetWorth: false, iconKey: original.iconKey)
        _ = try await AccountClient.update(paths, id: original.id, input: concurrent)
        let requested = AccountUpdateRequest(changesFrom: original, name: original.name, accountType: original.accountType,
                                             institutionId: nil, groupId: nil, note: nil,
                                             includeInNetWorth: original.includeInNetWorth, iconKey: "")
        let updated = try await AccountClient.update(paths, id: created.account.id, input: requested)
        try require(updated.account.id == created.account.id && updated.account.name == "QA Edited Debt" &&
                    !updated.account.includeInNetWorth && updated.account.institutionId == nil && updated.account.note == nil &&
                    updated.account.iconKey.isEmpty && updated.displayIconKey == options.defaultIconsByType["loan"] &&
                    updated.latestValue?.amount == created.latestValue?.amount, "metadata edit restored the automatic icon and preserved opening")
        try await AccountClient.archive(paths, id: created.account.id, archived: true)
        let active = try await AccountClient.list(paths, filter: LedgerAccountFilter())
        let archived = try await AccountClient.detail(paths, id: created.account.id)
        try require(!active.contains { $0.id == created.account.id } && archived.record.account.archived &&
                    archived.record.latestValue?.amount == created.latestValue?.amount, "archive was addressable and preserved exact balance")
        try await AccountClient.archive(paths, id: created.account.id, archived: false)
        print("Account ABI: invalid opening rejected, exact shared debt created and edited, archived and restored.")
    }

    private static func reopen(_ paths: LedgerPaths) async throws {
        let accounts = try await AccountClient.list(paths, filter: LedgerAccountFilter())
        guard let edited = accounts.first(where: { $0.account.name == "QA Edited Debt" }) else {
            throw AccountCheckFailure(description: "edited and restored account was missing after reopen")
        }
        let detail = try await AccountClient.detail(paths, id: edited.id)
        try require(detail.record.latestValue?.amount == Money(amount: "12.3456", currency: "USD") &&
                    Set(detail.record.ownership.map(\.shareBps)) == [7000, 3000], "exact balance and shares persisted")
        print("Fresh process: exact amount, shared ownership, edit and restore persisted.")
    }

    private static func partial(_ paths: LedgerPaths) async throws {
        let accounts = try await AccountClient.list(paths, filter: LedgerAccountFilter())
        let duplicate = accounts.filter { $0.account.name == "Savings" }
        guard duplicate.count == 2, duplicate[0].id != duplicate[1].id,
              let broker = duplicate.first(where: { $0.institutionName == "Broker A" }),
              let bank = duplicate.first(where: { $0.institutionName == "Bank B" }),
              let foreign = accounts.first(where: { $0.account.name == "Foreign cash" }),
              let zero = accounts.first(where: { $0.account.name == "Zero balance" }) else {
            throw AccountCheckFailure(description: "missing duplicate, foreign or zero synthetic account")
        }
        let detail = try await AccountClient.detail(paths, id: broker.id)
        let foreignDetail = try await AccountClient.detail(paths, id: foreign.id)
        guard let member = bank.ownership.first?.memberId else {
            throw AccountCheckFailure(description: "missing owner for member filter")
        }
        let filtered = try await AccountClient.grouped(paths, filter: LedgerAccountFilter(memberId: member))
        let rows = Dictionary(uniqueKeysWithValues: filtered.rows.map { ($0.id, $0) })
        try require(accounts.allSatisfy { $0.memberBaseValue == nil } &&
                    rows[broker.id]?.memberBaseValue == Money(amount: "100", currency: "CNY") &&
                    rows[broker.id]?.complete == false && rows[foreign.id]?.complete == false &&
                    rows[foreign.id]?.memberBaseValue == nil &&
                    rows[zero.id]?.memberBaseValue == Money(amount: "0", currency: "CNY"),
                    "member shares distinguish a partial valuation, missing FX and true zero")
        try require(detail.record.account.id == broker.id && detail.record.account.id != bank.id &&
                    detail.cashBalances.map(\.amount) == [Money(amount: "40", currency: "CNY")] &&
                    detail.valuation?.displayValue?.value == Money(amount: "100", currency: "CNY") &&
                    detail.valuation?.displayValue?.missingCount == 1, "broker keeps known cash and stock value with a quote gap")
        try require(foreignDetail.record.latestValue?.amount == Money(amount: "20", currency: "EUR") &&
                    foreign.displayValue?.value == Money(amount: "20", currency: "EUR") &&
                    !foreign.complete && zero.displayValue?.value == Money(amount: "0", currency: "CNY") &&
                    zero.complete, "foreign native value and true zero are distinct from missing reporting values")
        print("Partial ledger: duplicate IDs, stock and FX gaps and genuine zero checked against Swift-decoded Go responses.")
    }
}
