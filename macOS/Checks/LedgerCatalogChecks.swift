// A standalone check for the deterministic fixture and Table's client-side state.
import Foundation

@main
enum LedgerCatalogChecks {
    static func main() {
        let locale = Locale(identifier: "en_US_POSIX")
        let small = LedgerCatalogFixtures.rows(for: .standard)
        let large = LedgerCatalogFixtures.rows(for: .large)
        precondition(small.count == 500 && large.count == 5_000)
        precondition(Set(large.map(\.id)).count == large.count)
        precondition(small.map(\.id) == large.prefix(small.count).map(\.id))
        precondition(small[0].account == small[3].account && small[0].institution != small[3].institution)
        precondition(LedgerCatalogFixtures.rows(for: .empty).isEmpty)

        let query = LedgerCatalogFilters(sample: .large, query: "  ｓａｖｉｎｇｓ  ", currency: "USD")
        let matches = LedgerCatalogFixtures.visible(query, sortOrder: [], locale: locale)
        precondition(matches.count == 1_667 && matches.allSatisfy { $0.currency == "USD" })
        let noMatches = LedgerCatalogFilters(query: "value absent from the synthetic sample")
        precondition(LedgerCatalogFixtures.visible(noMatches, sortOrder: [], locale: locale).isEmpty)
        let japanese = LedgerCatalogFilters(query: "絵文字を含むサンプル 🧾")
        let japaneseMatches = LedgerCatalogFixtures.visible(japanese, sortOrder: [], locale: locale)
        precondition(!japaneseMatches.isEmpty && japaneseMatches.allSatisfy { $0.memo.contains("🧾") })

        let ascending = LedgerCatalogFixtures.visible(.init(),
            sortOrder: [KeyPathComparator(\LedgerCatalogRow.exactAmount)], locale: locale)
        let descending = LedgerCatalogFixtures.visible(.init(),
            sortOrder: [KeyPathComparator(\LedgerCatalogRow.exactAmount, order: .reverse)], locale: locale)
        let exactOrder = ["-11", "-2.00000004", "0", "0.00000001", "0.00000002", "2.00000001", "10.01", "3131.65"]
        let groups = ascending.map(\.rawAmount).reduce(into: [String]()) { result, value in
            if result.last != value { result.append(value) }
        }
        precondition(groups == exactOrder)
        precondition(descending.first?.rawAmount == exactOrder.last)
        for amount in exactOrder {
            let tied = ascending.filter { $0.rawAmount == amount }.map(\.id)
            precondition(tied == tied.sorted())
            precondition(tied == descending.filter { $0.rawAmount == amount }.map(\.id))
        }

        let dates = LedgerCatalogFixtures.visible(.init(),
            sortOrder: [KeyPathComparator(\LedgerCatalogRow.day, order: .reverse)], locale: locale)
        precondition(dates.first?.day == "2025-03-01" && dates.last?.day == "2025-01-30")
        precondition(dates.contains { $0.day == "2025-01-31" } && dates.contains { $0.day == "2025-02-01" })
        print("Ledger catalog checks passed for two scales, filters, exact amount order and stable row IDs.")
    }
}
