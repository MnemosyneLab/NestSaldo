import Foundation

// Civil labels are represented as UTC midnights for chart geometry only.
// Parsing and writing ledger instants continues to use the ledger time zone.
enum ChartCivilDay {
    static let timeZone = TimeZone.gmt
    static let calendar = LedgerCalendar(timeZone: timeZone).calendar

    static func date(_ label: String) -> Date? {
        LedgerCalendar(timeZone: timeZone).day(label)
    }

    static func axisDates(in domain: ClosedRange<Date>, maximumCount: Int) -> [Date] {
        let dayCount = calendar.dateComponents([.day], from: domain.lowerBound, to: domain.upperBound).day ?? 0
        let intervalCount = min(dayCount, maximumCount - 1)
        guard intervalCount > 0 else { return [domain.lowerBound] }
        return (0...intervalCount).compactMap { interval in
            calendar.date(byAdding: .day, value: dayCount * interval / intervalCount, to: domain.lowerBound)
        }
    }

    static func roundedDay(_ date: Date) -> Date {
        calendar.startOfDay(for: date.addingTimeInterval(43_200))
    }
}

struct ChartDateIndex<Value> {
    private let entries: [(date: Date, value: Value)]

    init(_ datedValues: [(date: Date, value: Value)]) {
        var firstByDate: Set<Date> = []
        entries = datedValues.filter { firstByDate.insert($0.date).inserted }.sorted { $0.date < $1.date }
    }

    func nearest(to date: Date) -> (date: Date, value: Value)? {
        guard let first = entries.first, let last = entries.last else { return nil }
        if date <= first.date { return first }
        if date >= last.date { return last }
        var low = 1
        var high = entries.count - 1
        while low < high {
            let middle = low + (high - low) / 2
            if entries[middle].date < date { low = middle + 1 }
            else { high = middle }
        }
        let before = entries[low - 1]
        let after = entries[low]
        // A midpoint belongs to the earlier date. Equal dates retain source order.
        return date.timeIntervalSince(before.date) <= after.date.timeIntervalSince(date) ? before : after
    }
}
