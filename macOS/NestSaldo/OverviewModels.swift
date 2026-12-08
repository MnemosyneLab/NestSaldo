import Foundation

struct Money: Decodable, Equatable, Sendable {
    let amount: String
    let currency: String

    var exactDescription: String { amount + " " + currency }

    func display(_ strings: AppLocalization, style: MoneyText.Style = .full, signed: Bool = false) -> String {
        MoneyText.format(amount, currency: currency, strings: strings, style: style, signed: signed)
    }

    func signedAccountValue(liability: Bool) -> Money {
        Money(amount: MoneyText.signedAccountValue(amount, liability: liability), currency: currency)
    }
}

struct Valuation: Decodable, Sendable {
    struct Quality: Decodable, Sendable {
        let availability: String
        let coverage: String
        let unpricedCount: Int
        let provisionalCount: Int
        let carriedCount: Int?
    }

    let total: Money?
    let knownSubtotal: Money?
    let quality: Quality

    var amount: Money? { total ?? knownSubtotal }
    var qualifier: AppText? {
        if amount == nil { return .unavailable }
        if total == nil { return .knownAmount }
        if quality.coverage != "verified" { return .provisional }
        return nil
    }
}

struct HouseholdValuation: Decodable, Sendable {
    let netWorth: Valuation
    let assets: Valuation
    let liabilities: Valuation
}

struct ReferenceDates: Decodable, Sendable {
    let oldest: String
    let newest: String

    func label(_ strings: AppLocalization) -> String {
        guard !oldest.isEmpty else { return strings.text(.notAvailableMark) }
        return oldest == newest ? strings.civilDate(oldest) : strings.text(.dateRange, strings.civilDate(oldest), strings.civilDate(newest))
    }
}

struct AssetComposition: Decodable, Sendable {
    struct Node: Decodable, Sendable {
        let id, kind, key, amount: String
        let parentId, label: String?
    }

    struct Path: Decodable, Identifiable, Sendable {
        struct ID: Hashable, Sendable {
            let assetClass: String
            let institution: String
            let account: String
        }

        let assetClass: String
        let institutionId: String
        let institutionName: String
        let accountId: String
        let accountName: String
        let amount: String

        var id: ID { ID(assetClass: assetClass, institution: institutionId, account: accountId) }

        var classLabel: AppText { AssetComposition.classLabel(assetClass) }
    }

    static func classLabel(_ key: String) -> AppText {
            switch key {
            case "cash": .assetCash
            case "stock": .assetStock
            case "etf": .assetETF
            case "mutual_fund": .assetFund
            case "bond": .assetBond
            case "bank_investment_product": .assetBankProduct
            case "precious_metal": .assetMetal
            case "crypto": .assetCrypto
            case "property": .assetProperty
            case "vehicle": .assetVehicle
            case "receivable": .assetReceivable
            case "unclassified_investment": .assetUnclassified
            case "insurance": .assetInsurance
            case "collectible": .assetCollectible
            case "pension": .assetPension
            default: .assetOther
        }
    }

    let positive: String
    let negative: String
    let missingCount: Int
    let zeroCount: Int
    let paths: [Path]
    let nodes: [Node]?
}

struct MissingInput: Decodable, Sendable {
    let kind: String
    let accountId, instrumentId: String?
    let accountName: String?
    let instrumentName: String?
    let baseCurrency: String?
    let quoteCurrency: String?

    func description(_ strings: AppLocalization) -> String {
        let account = accountName ?? strings.text(.genericAccount)
        switch kind {
        case "instrument_price":
            return strings.text(.priceMissing, instrumentName ?? account)
        case "fx_rate":
            let pair = [baseCurrency, quoteCurrency].compactMap { $0 }.joined(separator: "/")
            return strings.text(.fxMissing, account, pair)
        case "account_value":
            return strings.text(.balanceMissing, account)
        default:
            return strings.text(.valuationMissing, account)
        }
    }
}

struct OverviewBreakdown: Decodable, Identifiable, Sendable {
    let key, label, amount: String
    let shareBps: Int
    let hasKnownValue: Bool?
    let missingCount: Int?
    let iconKey: String?
    let institutionIconType: String?

    var id: String { key }
}

enum OverviewCompositionSide: String, CaseIterable {
    case assets, liabilities

    var title: AppText { self == .assets ? .assets : .liabilities }
    var plotSide: CategoryDonutSide { self == .assets ? .assets : .debtMagnitudes }

    func categories(_ overview: Overview) -> [OverviewCategory] {
        (self == .assets ? overview.assetCategories : overview.debtCategories) ?? []
    }

    func value(_ overview: Overview) -> Valuation {
        self == .assets ? overview.displayValuation.assets : overview.displayValuation.liabilities
    }
}

enum ChartDataExport {
    static func tabSeparated(_ records: [[String]]) -> String {
        records.map { record in
            record.map { field in
                guard field.utf8.contains(where: { $0 == 9 || $0 == 10 || $0 == 13 || $0 == 34 }) else { return field }
                return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    static func selectedOrAll<Row: Identifiable>(_ rows: [Row], selectedID: Row.ID?) -> [Row] {
        guard let selectedID, let row = rows.first(where: { $0.id == selectedID }) else { return rows }
        return [row]
    }
}

struct OverviewCompositionTableData {
    let rows: [FinancialChartRow]
    let strings: AppLocalization
    var showsProvisionalQuality = true

    var headings: [String] {
        ["category", "amount", "share"].map { strings.catalog("catalog.overview.composition." + $0) }
    }

    func share(_ row: FinancialChartRow) -> String {
        if let ratio = row.shareRatio { return MoneyText.ratio(ratio, strings: strings) }
        if let basisPoints = row.shareBps { return MoneyText.basisPoints(basisPoints, strings: strings) }
        return strings.text(.notAvailableMark)
    }

    func quality(_ row: FinancialChartRow) -> String? {
        row.qualityText(strings, showsProvisional: showsProvisionalQuality)
    }

    var tsv: String {
        let header = headings + [strings.catalog("catalog.charts.quality")]
        let records = rows.map { row in
            [row.label, row.amount?.exactDescription ?? strings.text(.unavailable), share(row), quality(row) ?? ""]
        }
        return ChartDataExport.tabSeparated([header] + records)
    }
}

struct OverviewCategory: Decodable, Sendable {
    let key: String
    let amount, shareRatio: String?
    let missingCount, provisionalCount: Int

    var state: ChartValueState {
        if amount == nil { return .missing }
        if missingCount > 0 { return .partial }
        return provisionalCount > 0 ? .provisional : .verified
    }

    func row(side: OverviewCompositionSide, currency: String, strings: AppLocalization) -> FinancialChartRow {
        let label = if side == .assets {
            strings.text(AssetComposition.classLabel(key))
        } else if ["credit_card", "loan", "other_liability"].contains(key) {
            strings.catalog("catalog.history.category." + key)
        } else {
            strings.text(.liabilities)
        }
        return FinancialChartRow(id: key, label: label, amount: amount.map { Money(amount: $0, currency: currency) },
                                 state: state, shareRatio: shareRatio, hasProvisionalValue: provisionalCount > 0 && amount != nil)
    }
}

struct OverviewTrendPreset: Decodable, Sendable {
    let key, from, to: String
}

struct Overview: Decodable, Sendable {
    struct Name: Decodable, Sendable {
        let id, name: String
        let balanceSheetRole, accountType: String?
    }

    struct InstrumentName: Decodable, Sendable {
        let id, name: String
        let shortName, symbol: String?
    }

    struct Holding: Decodable, Sendable {
        let id, instrumentId: String?
        let accountId: String
    }

    let accountCount: Int
    let currency: String
    let complete: Bool
    let displayValuation: HouseholdValuation
    let valuationReadDate: String?
    let valuationReadAt, valuationTimezone, historyOriginDate, historyLastClosedDate: String?
    let oldestCarriedMarketDate: String?
    let priceReferenceDates: ReferenceDates?
    let fxReferenceDates: ReferenceDates?
    let assetComposition: AssetComposition
    let missingInputs: [MissingInput]
    let trendPresets: [OverviewTrendPreset]?
    let assetCategories, debtCategories: [OverviewCategory]?
    let assetsByType, liabilitiesByType, byInstitution, byAccountType, byMember, byGroup: [OverviewBreakdown]
    let recentActivities: [LedgerActivity]?
    let accountLabels: [Name]?
    let instrumentLabels: [InstrumentName]?
    let holdingLabels: [Holding]?
}

struct NetWorthTrend: Decodable, Sendable {
    struct HistoricalCoverage: Decodable, Sendable {
        let totalDays, valuedDays, missingDays: Int
    }

    struct Point: Decodable, Sendable {
        let localDate: String
        let status: String
        let complete: Bool
        let netWorth: Money?
        let displayValuation: HouseholdValuation
        let current: Bool?
        let cutoffAt: String?

        var verifiedAmount: Double? {
            guard current != true, complete, status == "complete", displayValuation.netWorth.quality.coverage == "verified",
                  let amount = netWorth?.amount, let value = Double(amount), value.isFinite else { return nil }
            return value
        }
    }

    struct Sample: Identifiable {
        let date: Date
        let amount: Double
        let segment: Int
        var id: Date { date }
    }

    let points: [Point]
    let startDate, endDate, summaryReason, currentDate, valuationTimezone: String?
    let start, end, change, estimatedChange: Money?
    let historicalCoverage: HistoricalCoverage?

    static let civilTimeZone = TimeZone(secondsFromGMT: 0)!
    static let civilCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = civilTimeZone
        return calendar
    }()

    static func date(_ label: String) -> Date? {
        LedgerCalendar(timeZone: civilTimeZone).day(label)
    }

    static func axisDates(in domain: ClosedRange<Date>, maximumCount: Int) -> [Date] {
        let dayCount = civilCalendar.dateComponents([.day], from: domain.lowerBound, to: domain.upperBound).day ?? 0
        let intervalCount = min(dayCount, maximumCount - 1)
        guard intervalCount > 0 else { return [domain.lowerBound] }
        return (0...intervalCount).compactMap { interval in
            let offset = dayCount * interval / intervalCount
            return civilCalendar.date(byAdding: .day, value: offset, to: domain.lowerBound)
        }
    }

    var samples: [Sample] {
        chartPoints.compactMap { point in
            guard point.row.state == .verified, let value = point.row.coordinate else { return nil }
            return Sample(date: point.date, amount: value, segment: point.segment)
        }
    }

    var dateDomain: ClosedRange<Date>? {
        guard let first = points.first.flatMap({ Self.date($0.localDate) }),
              let last = points.last.flatMap({ Self.date($0.localDate) }), first <= last else { return nil }
        return first...(first < last ? last : last.addingTimeInterval(86400))
    }
}

struct OverviewPage: Sendable {
    let overview: Overview
    let trend: NetWorthTrend?
    let trendFailed: Bool
}

struct OverviewOperatingSummary: Decodable, Sendable {
    struct Upcoming: Decodable, Sendable {
        let attention, dataChecks, scheduled: Int
        let completeness, windowStartOn, windowEndOn: String
    }

    let upcoming: Upcoming
}
