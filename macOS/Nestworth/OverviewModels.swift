import Foundation

struct Money: Decodable, Equatable, Sendable {
    let amount: String
    let currency: String

    func display(_ strings: AppLocalization) -> String { MoneyText.format(amount, currency: currency, strings: strings) }
}

enum MoneyText {
    private static let prefixes = [
        "AUD": "A$", "CHF": "CHF ", "CNY": "CN¥", "EUR": "€", "GBP": "£",
        "HKD": "HK$", "JPY": "JP¥", "KRW": "₩", "SGD": "S$", "TWD": "NT$", "USD": "US$",
    ]

    static func format(_ amount: String, currency: String, strings: AppLocalization = AppLocalization(.english)) -> String {
        let negative = amount.hasPrefix("-")
        let parts = (negative ? amount.dropFirst() : amount[...]).split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else {
            return strings.text(.notAvailableMark)
        }
        let scale = currency == "JPY" || currency == "KRW" ? 0 : 2
        let prefix = prefixes[currency] ?? "\(currency) "
        let fraction = parts.count == 2 ? Array(parts[1].utf8) : []
        var digits = [UInt8(48)] + parts[0].utf8 + fraction.prefix(scale)
        digits += Array(repeating: 48, count: max(0, scale - fraction.count))

        // Round exact decimal digits to the currency's display scale, ties to even.
        if fraction.count > scale {
            let next = fraction[scale]
            let tail = fraction.dropFirst(scale + 1)
            if next > 53 || (next == 53 && (tail.contains { $0 != 48 } || digits[digits.count - 1] % 2 != 0)) {
                for index in digits.indices.reversed() {
                    if digits[index] != 57 {
                        digits[index] += 1
                        break
                    }
                    digits[index] = 48
                }
            }
        }
        let isZero = digits.allSatisfy { $0 == 48 }
        let integer = digits.dropLast(scale).drop(while: { $0 == 48 })
        let grouped = integer.enumerated().reduce(into: "") { result, item in
            if item.offset > 0 && (integer.count - item.offset) % 3 == 0 { result.append(",") }
            result.append(Character(UnicodeScalar(item.element)))
        }
        var cents = Array(digits.suffix(scale))
        while cents.last == 48 { cents.removeLast() }
        let number = (grouped.isEmpty ? "0" : grouped) + (cents.isEmpty ? "" : "." + String(decoding: cents, as: UTF8.self))
        let sign = negative && !isZero ? "−" : ""
        if isZero && fraction.contains(where: { $0 != 48 }) {
            let minorUnit = scale == 0 ? "1" : "0.01"
            return strings.text(.tinyAmount, prefix, negative ? "−" : "+", minorUnit)
        }
        return sign + prefix + number
    }
}

struct Valuation: Decodable, Sendable {
    struct Quality: Decodable, Sendable {
        let availability: String
        let coverage: String
        let unpricedCount: Int
        let provisionalCount: Int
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
        return oldest == newest ? oldest : strings.text(.dateRange, oldest, newest)
    }
}

struct AssetComposition: Decodable, Sendable {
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

        var classLabel: AppText {
            switch assetClass {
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
    }

    let positive: String
    let negative: String
    let missingCount: Int
    let zeroCount: Int
    let paths: [Path]
}

struct MissingInput: Decodable, Sendable {
    let kind: String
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

struct Overview: Decodable, Sendable {
    let accountCount: Int
    let currency: String
    let complete: Bool
    let displayValuation: HouseholdValuation
    let valuationReadDate: String?
    let priceReferenceDates: ReferenceDates?
    let fxReferenceDates: ReferenceDates?
    let assetComposition: AssetComposition
    let missingInputs: [MissingInput]
}

struct NetWorthTrend: Decodable, Sendable {
    struct Point: Decodable, Sendable {
        let localDate: String
        let status: String
        let complete: Bool
        let netWorth: Money?
        let displayValuation: HouseholdValuation

        var verifiedAmount: Double? {
            guard complete, status == "complete", displayValuation.netWorth.quality.coverage == "verified",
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

    static let civilTimeZone = TimeZone(secondsFromGMT: 0)!
    static let civilCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = civilTimeZone
        return calendar
    }()

    static func date(_ label: String) -> Date? {
        let components = label.split(separator: "-").compactMap { Int($0) }
        guard components.count == 3 else { return nil }
        return civilCalendar.date(from: DateComponents(year: components[0], month: components[1], day: components[2]))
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
        var segment = 0
        return points.compactMap { point in
            guard let date = Self.date(point.localDate), let amount = point.verifiedAmount else {
                segment += 1
                return nil
            }
            return Sample(date: date, amount: amount, segment: segment)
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
}
