import Foundation

struct AssetChangesQuery: Encodable, Equatable, Sendable {
    var scopeKind = "household"
    var scopeId: String?
    var from, to: String
    var valuation = "base"
    let basis = "investment"
    var includeCash = true
    var accountId, currency, assetClass, instrumentId, memberId: String?

    var range: WealthHistoryRange { .init(from: from, to: to) }

    // A calendar read shares all filters but chooses its own civil-date window.
    var calendarScope: Self {
        var scope = self
        scope.from = ""
        scope.to = ""
        return scope
    }

    static func account(_ id: String, range: WealthHistoryRange?, context: AssetChangesContext?) -> Self {
        let dates = if let context {
            if let range, range.from >= context.originDate, range.to <= context.lastClosedDate, range.from <= range.to {
                range
            } else {
                context.defaultRange
            }
        } else {
            range
        }
        return Self(scopeKind: "account", scopeId: id, from: dates?.from ?? "", to: dates?.to ?? "")
    }
}

struct AssetChangesContext: Decodable, Sendable {
    struct Option: Decodable, Identifiable, Hashable, Sendable {
        let id: String
        let fullName, shortName: String?
        let archived: Bool?
        let currency, type, institutionId, institutionName, symbol, providerSymbol, marketCode: String?
        let displayIconKey: String?
        let usesTypeIcon: Bool?
        let institutionIconType: String?
        private let catalogName: String?

        private enum CodingKeys: String, CodingKey {
            case id, fullName, shortName, archived, currency, type, institutionId, institutionName
            case symbol, providerSymbol, marketCode, displayIconKey, usesTypeIcon, institutionIconType
            case catalogName = "name"
        }

        var name: String { fullName ?? catalogName ?? "" }

        var displayName: String? {
            instrumentDisplayName(shortName: shortName, fullName: name, symbol: symbol, providerSymbol: providerSymbol)
        }

        static func instrumentSearchOptions(_ instruments: [Self], fallback: String, archivedLabel: String) -> [EntitySearchOption] {
            let titles = instruments.map { $0.displayName ?? fallback }
            let counts = Dictionary(titles.map { ($0, 1) }, uniquingKeysWith: +)
            return zip(instruments, titles).map { instrument, title in
                let code = instrumentDisplayName(shortName: nil, fullName: nil,
                                                 symbol: instrument.symbol, providerSymbol: instrument.providerSymbol)
                let fullName = counts[title, default: 0] > 1 ? instrument.name : nil
                var seen = Set([title])
                let details = [code, instrument.marketCode, instrument.currency, fullName, instrument.archived == true ? archivedLabel : nil]
                    .compactMap { $0 }.filter { !$0.isEmpty && seen.insert($0).inserted }
                let searchTerms = [instrument.name, instrument.shortName, instrument.symbol, instrument.providerSymbol].compactMap { $0 }
                return EntitySearchOption(id: instrument.id, title: title, detail: details.joined(separator: " · "), searchTerms: searchTerms)
            }
        }
    }

    struct Preset: Decodable, Identifiable, Sendable {
        let key, from, to: String

        var id: String { key }
        var range: WealthHistoryRange { .init(from: from, to: to) }


        var width: LedgerPeriodWidth? {
            switch key {
            case "1d": .days(1)
            case "1w": .days(7)
            case "1m": .months(1)
            case "3m": .months(3)
            case "6m": .months(6)
            case "1y": .months(12)
            case "all": .entireHistory
            default: nil
            }
        }
    }

    let timezone, originDate, today, lastClosedDate, baseCurrency: String
    let defaultFrom, defaultTo: String?
    let maxDays: Int
    let scopeKinds: [String]
    let accounts, instruments, members: [Option]
    let currencies, assetClasses: [String]
    let presets: [Preset]?

    var calendar: LedgerCalendar? { TimeZone(identifier: timezone).map(LedgerCalendar.init(timeZone:)) }

    var defaultRange: WealthHistoryRange? {
        guard let defaultFrom, let defaultTo else { return nil }
        return .init(from: defaultFrom, to: defaultTo)
    }

    func localRange(_ range: WealthHistoryRange) -> LedgerDayRange? {
        guard let calendar, let from = calendar.day(range.from), let to = calendar.day(range.to) else { return nil }
        return calendar.range(start: from, end: to)
    }

    func accountName(_ id: String) -> String? {
        accounts.first(where: { $0.id == id })?.name
    }

    func displayName(forInstrument id: String) -> String? {
        instruments.first(where: { $0.id == id })?.displayName
    }
}

struct AssetChangeSnapshot: Decodable, Sendable {
    let changeRate, changeRateMissingReason: String?
    let beginningValue, endingValue, change: Money?
}

struct AssetChangeSummaryCoverage: Decodable, Sendable {
    let beginningValue, endingValue, change: String
}

struct AssetChangeDriver: Decodable, Identifiable, Sendable {
    let key, label, bucket: String
    let amount: Money?

    var id: String { key }
}

struct AssetChangeGroup: Decodable, Identifiable, Sendable {
    let key, label: String
    let amount: Money?
    let rows: [AssetChangeDriver]?

    var id: String { key }
}

struct AssetChangesSummary: Decodable, Sendable {
    let from, to, openingDate, openingBasis: String?
    let available: Bool
    let status: String
    let missingReason, valuationForced: String?
    let summary: AssetChangeSnapshot
    let summaryCoverage: AssetChangeSummaryCoverage
    let waterfall: [AssetChangeDriver]?
    let groups: [AssetChangeGroup]?
    let residualIssueCount: Int
    let attributedTotal, attributionGap: Money?
    let waterfallReconciles: Bool

    var displayedBeginningValue: Money? { summaryCoverage.beginningValue == "ok" ? summary.beginningValue : nil }
    var displayedEndingValue: Money? { summaryCoverage.endingValue == "ok" ? summary.endingValue : nil }
    var displayedChange: Money? { summaryCoverage.change == "ok" ? summary.change : nil }
}

struct AssetChangeDimension: Decodable, Identifiable, Sendable {
    let key, label: String
    let accountId, instrumentId, assetClass: String?
    let amount: Money?

    var id: String { key }
}

struct AssetChangeDayLink: Decodable, Identifiable, Sendable {
    let date: String
    let componentKey, activityId, accountId, instrumentId, holdingId: String?
    let amount: Money?

    var id: String {
        [date, componentKey, activityId, accountId, instrumentId, holdingId].compactMap { $0 }.joined(separator: ":")
    }
}

struct AssetChangesDriverDetail: Decodable, Sendable {
    let driverKey, status: String
    let available: Bool
    let missingReason, valuationForced: String?
    let byInstrument, byAccount: [AssetChangeDimension]?
    let residualDetails, activityRefs, componentDays: [AssetChangeDayLink]?
}

struct AssetChangesTrendResult: Decodable, Sendable {
    struct Point: Decodable, Identifiable, Sendable {
        let period, status: String
        let missingReason, rate: String?
        let available: Bool
        let ratedDays, totalDays: Int
        let value: Money?
        let displayValuation: Valuation?

        var id: String { period }
    }

    let available: Bool
    let status: String
    let missingReason, valuationForced, rate: String?
    let points: [Point]?
    let valueChange: AssetChangeSnapshot?
    let summary: Money?
}

struct AssetChangesCategories: Decodable, Sendable {
    let available: Bool
    let status: String
    let missingReason, valuationForced: String?
    let total: Money?
    let rows: [AssetChangeDimension]?
}

struct AssetChangesCategoryDetail: Decodable, Sendable {
    let available: Bool
    let status: String
    let missingReason, valuationForced: String?
    let children: [AssetChangeDimension]?
    let activityRefs: [AssetChangeDayLink]?
}

struct AssetStructureRequest: Encodable {
    let query: AssetChangesQuery
    let granularity = "day"
}

enum AssetChangesClient {
    private struct DriverRequest: Encodable { let query: AssetChangesQuery; let driverKey: String }
    private struct TrendRequest: Encodable { let query: AssetChangesQuery; let granularity, metric: String }
    private struct CategoryRequest: Encodable { let query: AssetChangesQuery; let categoryType: String; var rowKey: String? }

    static func context(_ paths: LedgerPaths) async throws -> AssetChangesContext {
        try await BridgeClient.withManagementRead(paths: paths) { handle in
            try BridgeClient.read { nestsaldo_asset_changes_context(handle, $0) }
        }
    }

    static func summary(_ paths: LedgerPaths, _ query: AssetChangesQuery) async throws -> AssetChangesSummary {
        try await read(paths, query, nestsaldo_asset_changes_summary)
    }

    static func driver(_ paths: LedgerPaths, _ query: AssetChangesQuery, _ driverKey: String) async throws -> AssetChangesDriverDetail {
        try await read(paths, DriverRequest(query: query, driverKey: driverKey), nestsaldo_asset_changes_driver)
    }

    static func trend(_ paths: LedgerPaths, _ query: AssetChangesQuery, granularity: String, metric: String) async throws -> AssetChangesTrendResult {
        try await read(paths, TrendRequest(query: query, granularity: granularity, metric: metric), nestsaldo_asset_changes_trend)
    }

    static func structure(_ paths: LedgerPaths, _ query: AssetChangesQuery) async throws -> AssetStructureData {
        try await read(paths, AssetStructureRequest(query: query), nestsaldo_asset_changes_structure)
    }

    static func categories(_ paths: LedgerPaths, _ query: AssetChangesQuery, categoryType: String) async throws -> AssetChangesCategories {
        try await read(paths, CategoryRequest(query: query, categoryType: categoryType), nestsaldo_asset_changes_categories)
    }

    static func category(_ paths: LedgerPaths, _ query: AssetChangesQuery, categoryType: String, rowKey: String) async throws -> AssetChangesCategoryDetail {
        try await read(paths, CategoryRequest(query: query, categoryType: categoryType, rowKey: rowKey), nestsaldo_asset_changes_category_detail)
    }

    private static func read<Response: Decodable & Sendable>(_ paths: LedgerPaths, _ request: some Encodable,
        _ operation: @escaping @Sendable (UInt64, nestsaldo_text, UnsafeMutablePointer<nestsaldo_buffer>?) -> Int32,
        endpoint: StaticString = #function) async throws -> Response {
        let payload = try String(decoding: JSONEncoder().encode(request), as: UTF8.self)
        return try await BridgeClient.withManagementRead(paths: paths) { handle in
            try BridgeClient.withText(payload) { input in
                try BridgeClient.read(endpoint: endpoint) { operation(handle, input, $0) }
            }
        }
    }
}
