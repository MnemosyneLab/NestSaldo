import SwiftUI

extension AppLocalization {
    func history(_ key: String, _ arguments: String...) -> String {
        let template = catalog("catalog.history." + key)
        return arguments.isEmpty ? template : String(format: template, locale: locale, arguments: arguments)
    }

    func historyLabel(_ family: String, _ code: String, fallback: String = "unavailable") -> String {
        let key = "catalog.history." + family + "." + code
        let value = catalog(key)
        return value == key ? history(fallback) : value
    }
}

@MainActor
final class WealthHistoryNavigation: ObservableObject {
    func captureVisit() -> NavigationVisit {
        return NavigationVisit(.wealth(self.day, self.range),
            owner: self, snapshot: VisitSnapshot(self, \.day, \.comparison, \.range, \.dimension, \.category,
                                        \.role, \.expanded, \.changesOnly, \.scrollID))
    }

    enum Dimension: String, CaseIterable {
        case byClass, byCurrency
    }

    struct Category: Equatable {
        let dimension: Dimension
        let role, key: String

        func matches(_ row: WealthHistoryRow) -> Bool {
            [row.left, row.right].compactMap { $0 }.contains {
                ($0.valuationRole ?? row.role) == role &&
                    (dimension == .byClass ? $0.assetClass : $0.currency) == key
            }
        }
    }

    @Published var context: WealthHistoryContext?
    @Published var day: String?
    @Published var comparison: String?
    @Published var range: WealthHistoryRange?
    @Published var dimension = Dimension.byClass
    @Published var category: Category?
    @Published var role = "asset"
    @Published var expanded: Set<String> = []
    @Published var changesOnly = false
    @Published var scrollID: String?

    private var ledger: LedgerPaths?
    private var pendingChanges: (day: String, range: WealthHistoryRange)?
    private var pendingOverview: (day: String, range: WealthHistoryRange?)?

    var request: WealthHistoryRequest? {
        day.map { .init(date: $0, compareTo: $0 == "current" ? nil : comparison) }
    }

    func prepare(_ paths: LedgerPaths) {
        guard ledger != paths else { return }
        ledger = paths
        context = nil
        day = nil
        comparison = nil
        range = nil
        dimension = .byClass
        category = nil
        role = "asset"
        expanded = []
        changesOnly = false
        scrollID = nil
    }

    func setContext(_ updated: WealthHistoryContext) {
        context = updated
        let days = updated.closedDays
        if day != "current", day.map({ days?.contains($0) == true }) != true {
            day = updated.defaultDate ?? "current"
        }
        if let comparison, comparison != "current", days?.contains(comparison) != true {
            self.comparison = nil
        }
        if let pendingChanges {
            self.pendingChanges = nil
            applyChanges(pendingChanges.day, range: pendingChanges.range, context: updated)
        }
        if let pendingOverview {
            self.pendingOverview = nil
            applyOverview(pendingOverview.day, range: pendingOverview.range, context: updated)
        }
        if let range, days?.contains(range.from) == true, days?.contains(range.to) == true { return }
        range = updated.defaultRange
    }

    func openFromChanges(_ day: String, range: WealthHistoryRange) {
        pendingOverview = nil
        if let context, context.closedDays?.contains(day) == true {
            applyChanges(day, range: range, context: context)
        } else {
            pendingChanges = (day, range)
        }
    }

    func openFromOverview(_ day: String, range: WealthHistoryRange?) {
        pendingChanges = nil
        pendingOverview = nil
        if let context, day == "current" || context.closedDays?.contains(day) == true {
            applyOverview(day, range: range, context: context)
        } else {
            pendingOverview = (day, range)
        }
    }

    private func applyOverview(_ day: String, range: WealthHistoryRange?, context: WealthHistoryContext) {
        let bounds = context.closedDays
        if let bounds, let endpoint = day == "current" ? bounds.upperBound : (bounds.contains(day) ? day : nil) {
            let start = max(bounds.lowerBound, range?.from ?? endpoint)
            let end = min(bounds.upperBound, range?.to ?? endpoint)
            let clipped = start <= end ? WealthHistoryRange(from: start, to: end) : .init(from: endpoint, to: endpoint)
            applyChanges(endpoint, range: clipped, context: context)
        }
        if day == "current" {
            self.day = day
            comparison = nil
            category = nil
            scrollID = "history-date-controls"
        }
    }

    private func applyChanges(_ day: String, range: WealthHistoryRange, context: WealthHistoryContext) {
        guard let bounds = context.closedDays, bounds.contains(day) else { return }
        self.day = day
        comparison = nil
        category = nil
        scrollID = "history-date-controls"

        // The history plot is bounded to its own Go-supplied ceiling. A wider
        // report still opens its selected endpoint without altering that report.
        let calendar = LedgerCalendar(timeZone: .gmt)
        if bounds.contains(range.from), bounds.contains(range.to),
           let first = calendar.day(range.from), let last = calendar.day(range.to),
           let distance = calendar.calendar.dateComponents([.day], from: first, to: last).day,
           (0..<context.maxSeriesDays).contains(distance) {
            self.range = range
        } else if let dates = context.dates, let reference = dates.day(day),
                  let first = dates.day(bounds.lowerBound), let window = dates.ending(on: reference, days: context.maxSeriesDays) {
            self.range = .init(from: dates.label(max(first, window.start)), to: day)
        }
    }

    func selectDay(_ date: String) {
        day = date
    }

    func swapDays() {
        guard let comparison, comparison != "current", let day, day != "current" else { return }
        self.comparison = day
        self.day = comparison
    }
}

