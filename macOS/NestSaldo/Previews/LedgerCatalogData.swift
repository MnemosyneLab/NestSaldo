import Foundation

enum LedgerCatalogSample: CaseIterable {
    case standard, large, empty

    var count: Int {
        switch self {
        case .standard: 500
        case .large: 5_000
        case .empty: 0
        }
    }
}

struct LedgerCatalogFilters: Equatable {
    var sample: LedgerCatalogSample = .standard
    var query = ""
    var currency: String?
}

struct LedgerCatalogRow: Identifiable {
    let id: Int
    let day: String
    let memo: String
    let account: String
    let institution: String
    let currency: String
    let originalAmount: String
    let rawAmount: String
    let exactAmount: Decimal
    let searchableText: String

    fileprivate init(id: Int, day: String, memo: String, account: String, institution: String,
         currency: String, originalAmount: String, rawAmount: String) {
        self.id = id
        self.day = day
        self.memo = memo
        self.account = account
        self.institution = institution
        self.currency = currency
        self.originalAmount = originalAmount
        self.rawAmount = rawAmount
        guard let amount = Decimal(string: rawAmount, locale: Locale(identifier: "en_US_POSIX")) else {
            preconditionFailure("Invalid synthetic CNY amount: \(rawAmount)")
        }
        self.exactAmount = amount
        self.searchableText = [day, memo, account, institution, currency].joined(separator: "\n")
    }
}

enum LedgerCatalogFixtures {
    static let currencies = ["CNY", "USD", "JPY"]

    private static let standard = makeRows(0..<LedgerCatalogSample.standard.count)
    private static let large = standard + makeRows(LedgerCatalogSample.standard.count..<LedgerCatalogSample.large.count)

    static func rows(for sample: LedgerCatalogSample) -> [LedgerCatalogRow] {
        switch sample {
        case .standard: standard
        case .large: large
        case .empty: []
        }
    }

    static func visible(_ filters: LedgerCatalogFilters, sortOrder: [KeyPathComparator<LedgerCatalogRow>],
                        locale: Locale) -> [LedgerCatalogRow] {
        let query = filters.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows(for: filters.sample).filter { row in
            if let currency = filters.currency, row.currency != currency { return false }
            return query.isEmpty || row.searchableText.range(of: query,
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale) != nil
        }
        .sorted(using: sortOrder + [KeyPathComparator(\LedgerCatalogRow.id)])
    }

    private static func makeRows(_ indices: Range<Int>) -> [LedgerCatalogRow] {
        let institutions = ["Harbour Sample Bank", "Cedar Sample Credit Union", "Maple Sample Brokerage"]
        let memos = ["Interest payment", "Subscription renewal", "Coffee and lunch", "Monthly transfer",
            "跨月合成账务记录：用于检验长名称和筛选",
            "長い日本語の取引名と絵文字を含むサンプル 🧾",
            "A long synthetic description that may be truncated in the table"]
        let amounts = ["-11", "-2.00000004", "0", "0.00000001", "0.00000002", "2.00000001", "10.01", "3131.65"]
        let usdAmounts = ["-1.51", "-0.27", "0", "0.000000001", "0.000000003", "0.27", "1.37", "428.99"]
        let jpyAmounts = ["-229", "-42", "0", "0.00000020", "0.00000041", "42", "209", "65369"]
        let days = ["2025-01-30", "2025-01-31", "2025-02-01", "2025-02-02", "2025-02-28", "2025-03-01"]
        return indices.map { index in
            let amountIndex = index % amounts.count
            let currency = currencies[index % currencies.count]
            let institution = institutions[(index / 3) % institutions.count]
            let original: String
            switch currency {
            case "USD": original = usdAmounts[amountIndex]
            case "JPY": original = jpyAmounts[amountIndex]
            default: original = amounts[amountIndex]
            }
            return LedgerCatalogRow(id: index, day: days[(index / 7) % days.count],
                memo: memos[index % memos.count], account: "Savings", institution: institution,
                currency: currency, originalAmount: original, rawAmount: amounts[amountIndex])
        }
    }
}
