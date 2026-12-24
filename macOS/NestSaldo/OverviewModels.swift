import Foundation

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

    var chartState: ChartValueState {
        if amount == nil { return .missing }
        if total == nil { return .knownSubtotal }
        return quality.coverage == "verified" ? .verified : .provisional
    }

    var qualifier: AppText? { chartState == .verified ? nil : chartState.label }

    func chartRow(id: String, exactTotal: Money? = nil, current: Bool = false) -> FinancialChartRow {
        let state: ChartValueState = current && chartState == .verified ? .provisional : chartState
        return FinancialChartRow(id: id, label: id, amount: total == nil ? knownSubtotal : exactTotal ?? total,
                                 state: state)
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
        let parentId, label, shareRatio: String?
        let provisional: Bool?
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
        let provisional: Bool?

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
            case "credit_card": .assetCreditCard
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
    let instrumentName, instrumentShortName, instrumentSymbol, instrumentProviderSymbol: String?
    let baseCurrency: String?
    let quoteCurrency: String?

    func description(_ strings: AppLocalization) -> String {
        let account = accountName ?? strings.text(.genericAccount)
        switch kind {
        case "instrument_price":
            let name = instrumentDisplayName(shortName: instrumentShortName, fullName: instrumentName,
                                             symbol: instrumentSymbol, providerSymbol: instrumentProviderSymbol)
            return strings.text(.priceMissing, name ?? account)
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

struct OverviewCompositionTableData {
    let rows: [FinancialChartRow]
    let strings: AppLocalization
    var showsProvisionalQuality = true

    var headings: [String] {
        ["category", "amount", "share"].map { strings.catalog("catalog.overview.composition." + $0) }
    }

    func share(_ row: FinancialChartRow) -> String {
        row.shareText(strings) ?? strings.text(.notAvailableMark)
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
        .valuation(hasAmount: amount != nil, missingCount: missingCount, provisionalCount: provisionalCount)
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
        let shortName, symbol, providerSymbol: String?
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

    func trendRange(for preset: String) -> ClosedRange<String>? {
        guard let dates = trendPresets?.first(where: { $0.key == preset }), dates.from <= dates.to else { return nil }
        return dates.from...dates.to
    }

    // Ledger dates are already civil labels. Keep the shortcut independent
    // of the Mac's current day and allow a partial first month of history.
    static func previousReportMonth(valuationDay: String?, origin: String?, lastClosed: String?) -> Date? {
        let civil = LedgerCalendar(timeZone: .gmt)
        guard let valuationDay, let today = civil.day(valuationDay),
              let origin, let first = civil.day(origin),
              let lastClosed, let last = civil.day(lastClosed), first <= last,
              let month = civil.calendar.dateInterval(of: .month, for: today),
              let previous = civil.calendar.date(byAdding: .month, value: -1, to: month.start),
              first < month.start, last >= previous else { return nil }
        return previous
    }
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

        var chartRow: FinancialChartRow {
            if status == "missing" { return FinancialChartRow(id: localDate, label: localDate, amount: nil, state: .missing) }
            return displayValuation.netWorth.chartRow(id: localDate, exactTotal: netWorth, current: current == true)
        }

        var verifiedAmount: Double? { chartRow.state == .verified ? chartRow.coordinate : nil }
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

    var samples: [Sample] {
        chartPoints.compactMap { point in
            guard point.row.state == .verified, let value = point.row.coordinate else { return nil }
            return Sample(date: point.date, amount: value, segment: point.segment)
        }
    }

    var dateDomain: ClosedRange<Date>? {
        guard let first = points.first.flatMap({ ChartCivilDay.date($0.localDate) }),
              let last = points.last.flatMap({ ChartCivilDay.date($0.localDate) }), first <= last else { return nil }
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

        var isClear: Bool {
            completeness == "complete" && attention == 0 && dataChecks == 0 && scheduled == 0
        }
    }

    let upcoming: Upcoming
}

extension NetWorthTrend {
    var chartPoints: [DailyChartPoint] {
        DailyChartPoint.make(points.map { point in
            let row = point.chartRow
            return .init(day: point.localDate, amount: row.amount, state: row.state)
        })
    }
}
