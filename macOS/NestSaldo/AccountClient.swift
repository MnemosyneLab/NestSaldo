import Foundation

struct LedgerAccount: Decodable, Identifiable, Sendable {
    let id, name, accountType, balanceSheetRole, trackingMode, defaultCurrency, iconKey: String
    let institutionId, groupId, note, openedOn, closedOn, archivedAt: String?
    let includeInNetWorth: Bool

    var archived: Bool { archivedAt != nil }
    var liability: Bool { balanceSheetRole == "liability" }
    var holdings: Bool { trackingMode == "holdings" }
}

struct AccountOwnership: Codable, Identifiable, Sendable {
    let memberId: String
    let shareBps: Int
    var id: String { memberId }
}

struct AccountOwnershipPreview: Decodable, Identifiable, Sendable {
    let memberId: String
    let shareBps: Int
    let openingAmount: Money?
    var id: String { memberId }
}

struct AccountRecordedValue: Decodable, Sendable {
    let amount: Money
    let effectiveAt: String
}

struct LedgerAccountRecord: Decodable, Identifiable, Sendable {
    let account: LedgerAccount
    let displayIconKey: String
    let usesTypeIcon: Bool?
    let institutionIconType: String?
    let ownership: [AccountOwnership]
    let latestValue: AccountRecordedValue?
    let institutionName, groupName: String?

    var id: String { account.id }
}

extension LedgerAccountRecord {
    func searchOption(strings: AppLocalization, includeCurrency: Bool = false) -> EntitySearchOption {
        let location = institutionName ?? strings.account("type." + account.accountType)
        let secondary = includeCurrency ? account.defaultCurrency : groupName
        let status = account.archived ? strings.account("archived") : nil
        let detail = [location, secondary, status].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return .init(id: id, title: account.name, detail: detail)
    }
}

struct AccountCurrencyValue: Decodable, Sendable {
    let currency: String
    let value: Money?
    let complete: Bool
    let valuedCount, missingCount: Int
}

struct LedgerAccountRow: Decodable, Identifiable, Sendable {
    let account: LedgerAccount
    let displayIconKey: String
    let usesTypeIcon: Bool?
    let institutionIconType: String?
    let ownership: [AccountOwnership]
    let institutionName, groupName: String?
    let displayValue: AccountCurrencyValue?
    let baseValue: Money?
    let memberBaseValue: Money?
    let complete: Bool

    var id: String { account.id }
}

struct LedgerAccountGroup: Decodable, Identifiable, Sendable {
    let institutionId, institutionName: String?
    let accountIds: [String]
    let activeCount, archivedCount, missingCount: Int
    let total, knownSubtotal: Money?

    var id: String { institutionId ?? "unassigned" }
}

struct LedgerAccountList: Decodable, Sendable {
    let rows: [LedgerAccountRow]
    let groups: [LedgerAccountGroup]
}

struct AccountCompositionItem: Decodable, Identifiable, Sendable {
    let key, typeKey, label: String
    let identityLabel, nativeAmount, nativeCurrency, baseAmountExact: String?
    let baseAmount: Money?
    let shareBps, missingCount: Int

    var id: String { key }
}

struct AccountCashObservation: Decodable, Identifiable, Sendable {
    let id, effectiveAt, createdAt, observationKind: String
    let activityId, activityKind, activityReason, activityNote: String?
    let productContext: LedgerActivity.Product?
    let amount: Money
    let change: Money?
}

struct LedgerAccountValuation: Decodable, Sendable {
    let displayValue: AccountCurrencyValue?
    let baseValue: Money?
    let complete: Bool
    let missingInputs: [MissingInput]
    let composition: Composition?

    struct Composition: Decodable, Sendable {
        let status, currency: String
        let totalExact: String?
        let complete: Bool
        let missingCount: Int
        let types, details: [AccountCompositionItem]

        var canPlot: Bool { status == "ready" || status == "partial" }
    }
}

struct AccountCompositionChart: Decodable, Sendable {
    struct Remainder: Decodable, Sendable {
        let keys: [String]
        let amountExact: String
        let shareBps, missingCount: Int
    }

    let byType, byDetail: Remainder?
}

struct LedgerAccountDetail: Decodable, Sendable {
    let record: LedgerAccountRecord
    let valuation: LedgerAccountValuation?
    let compositionChart: AccountCompositionChart?
    let cashBalances: [AccountRecordedValue]
    let valuationDate: String?
}

struct AccountCombination: Decodable, Hashable, Sendable {
    let accountType, balanceSheetRole, trackingMode: String
    let roleLocked, includeInNetWorth, includeInPortfolio, includeInLiquidAssets, wholeAccountWarning: Bool
}

struct AccountFormContext: Decodable, Sendable {
    let accountTypes, currencies, icons: [String]
    let defaultIconsByType: [String: String]
    let accountCombinations: [AccountCombination]
    let baseCurrency, timezone, historyStartDate, today: String
    var members, institutions, groups: [DirectoryEntry]
    let defaultInstitutionId, defaultGroupId: String?

    var calendar: LedgerCalendar? { TimeZone(identifier: timezone).map(LedgerCalendar.init(timeZone:)) }

    mutating func include(_ entry: DirectoryEntry, kind: DirectoryKind) {
        let key: WritableKeyPath<Self, [DirectoryEntry]>
        switch kind {
        case .member: key = \.members
        case .institution: key = \.institutions
        case .group: key = \.groups
        }
        if !self[keyPath: key].contains(where: { $0.id == entry.id }) { self[keyPath: key].append(entry) }
    }
}

struct LedgerAccountFilter: Encodable, Equatable, Sendable {
    var includeArchived = false
    var memberId: String?
    var institutionId: String?
    var groupId: String?
    var accountType: String?
    var ownershipScope: String?
}

struct AccountCreateRequest: Encodable, Sendable {
    let name, accountType, balanceSheetRole, trackingMode, defaultCurrency: String
    let institutionId, groupId, note, openedOn, initialAmount: String?
    let includeInNetWorth, includeInPortfolio, includeInLiquidAssets: Bool
    let ownerIds: [String]
    let ownershipPercentages: [String]?
    var iconKey: String? = nil
}

struct AccountUpdateRequest: Encodable, Sendable {
    let name, accountType: String?
    let institutionId, groupId, note: String?
    let institutionIdSet, groupIdSet, noteSet: Bool
    let includeInNetWorth: Bool?
    let ownerIds: [String]?
    let ownershipPercentages: [String]?
    let iconKey: String?
    let iconKeySet: Bool

    init(changesFrom original: LedgerAccount, name: String, accountType: String, institutionId: String?,
         groupId: String?, note: String?, includeInNetWorth: Bool, ownerIds: [String]? = nil,
         ownershipPercentages: [String]? = nil, iconKey: String) {
        self.name = name != original.name ? name : nil
        self.accountType = accountType != original.accountType ? accountType : nil
        self.includeInNetWorth = includeInNetWorth != original.includeInNetWorth ? includeInNetWorth : nil
        institutionIdSet = institutionId != original.institutionId
        self.institutionId = institutionIdSet ? institutionId : nil
        groupIdSet = groupId != original.groupId
        self.groupId = groupIdSet ? groupId : nil
        noteSet = note != original.note
        self.note = noteSet ? note : nil
        iconKeySet = iconKey != original.iconKey
        self.iconKey = iconKeySet && !iconKey.isEmpty ? iconKey : nil
        self.ownerIds = ownerIds
        self.ownershipPercentages = ownershipPercentages
    }
}

enum AccountClient {
    static func list(_ paths: LedgerPaths, filter: LedgerAccountFilter) async throws -> [LedgerAccountRow] {
        let payload = try json(filter)
        return try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.withText(payload) { input in
                try BridgeClient.read { nestsaldo_accounts_list(session, input, $0) }
            }
        }
    }

    private struct GroupedRequest: Encodable {
        let filter: LedgerAccountFilter
        let visibleIds: [String]?
    }

    static func grouped(_ paths: LedgerPaths, filter: LedgerAccountFilter, visibleIDs: [String]? = nil) async throws -> LedgerAccountList {
        let payload = try json(GroupedRequest(filter: filter, visibleIds: visibleIDs))
        return try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.withText(payload) { input in
                try BridgeClient.read { nestsaldo_accounts_grouped(session, input, $0) }
            }
        }
    }

    static func detail(_ paths: LedgerPaths, id: String) async throws -> LedgerAccountDetail {
        try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.withText(id) { key in try BridgeClient.read { nestsaldo_account_detail(session, key, $0) } }
        }
    }

    static func cashHistory(_ paths: LedgerPaths, id: String, limit: Int) async throws -> [AccountCashObservation] {
        try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.withText(id) { key in
                try BridgeClient.read { nestsaldo_account_recent_cash_history(session, key, Int32(limit), $0) }
            }
        }
    }

    static func options(_ paths: LedgerPaths) async throws -> AccountFormContext {
        try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.read { nestsaldo_account_options(session, $0) }
        }
    }

    static func previewOwnership(_ paths: LedgerPaths, input: AccountCreateRequest) async throws -> [AccountOwnershipPreview] {
        let payload = try json(input)
        return try await BridgeClient.withManagementRead(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nestsaldo_account_preview_ownership(session, request, $0) }
            }
        }
    }

    static func create(_ paths: LedgerPaths, input: AccountCreateRequest) async throws -> LedgerAccountRecord {
        let payload = try json(input)
        return try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.withText(payload) { request in
                try BridgeClient.read { nestsaldo_account_create(session, request, $0) }
            }
        }
    }

    static func update(_ paths: LedgerPaths, id: String, input: AccountUpdateRequest) async throws -> LedgerAccountRecord {
        let payload = try json(input)
        return try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.withText(id) { key in
                try BridgeClient.withText(payload) { request in
                    try BridgeClient.read { nestsaldo_account_update(session, key, request, $0) }
                }
            }
        }
    }

    static func archive(_ paths: LedgerPaths, id: String, archived: Bool) async throws {
        try await BridgeClient.withManagement(paths: paths) { session in
            var response = nestsaldo_buffer()
            defer { nestsaldo_release(&response) }
            let status = BridgeClient.withText(id) { nestsaldo_account_set_archived(session, $0, archived ? 1 : 0, &response) }
            try BridgeClient.check(status, response)
        }
    }

    private static func json(_ value: some Encodable) throws -> String {
        try String(decoding: JSONEncoder().encode(value), as: UTF8.self)
    }
}
