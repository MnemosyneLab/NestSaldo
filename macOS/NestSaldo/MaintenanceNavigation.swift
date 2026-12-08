import SwiftUI

struct MarketHistoryDestination: Equatable {
    let target: MarketTarget
    var range: WealthHistoryRange?
    var preset = "30d"
    var source = "all"
}

@MainActor
final class MaintenanceNavigation: ObservableObject {
    func captureVisit() -> NavigationVisit {
        let history = self.marketHistory
        let restore = VisitSnapshot(self, \.tab, \.severity, \.healthQuery, \.healthScrollOffset, \.healthDateRange,
                                         \.includeRelated, \.instrumentList, \.fxList)
        return NavigationVisit(.maintenance(self.tab, self.healthDateRange, self.visibleMarketHistory)) { [weak self] in
            guard let self else { return }
            restore.apply(self)
            self.openMarketHistory(history)
        }
    }

    enum Tab: String, CaseIterable {
        case health, instruments, fx

        init(target: MarketTarget) {
            switch target {
            case .instrument: self = .instruments
            case .fx: self = .fx
            }
        }
    }

    enum Severity: String, CaseIterable { case all, blocking, warning, info }

    struct MarketList {
        var query = ""
        var scrollOffset: CGFloat = 0
    }

    @Published var tab = Tab.health
    @Published var severity = Severity.all
    @Published var healthQuery = ""
    @Published var healthScrollOffset: CGFloat = 0
    @Published var healthDateRange: WealthHistoryRange?
    @Published var includeRelated = false
    @Published var instrumentList = MarketList()
    @Published var fxList = MarketList()
    @Published var marketTarget: MarketTarget?
    @Published var marketFocus: MaintenanceIssue?
    @Published private(set) var marketHistory: MarketHistoryDestination?
    private(set) var marketHistoryVisit = UUID()

    var visibleMarketHistory: MarketHistoryDestination? {
        guard let marketHistory, tab == Tab(target: marketHistory.target) else { return nil }
        return marketHistory
    }

    func openMarketHistory(_ destination: MarketHistoryDestination?) {
        marketTarget = nil
        marketFocus = nil
        marketHistoryVisit = UUID()
        marketHistory = destination
    }

    func updateMarketHistory(_ destination: MarketHistoryDestination, visit: UUID) {
        guard marketHistoryVisit == visit, marketHistory != destination else { return }
        marketHistory = destination
    }

}

func maintenanceErrorCode(_ error: Error) -> String {
    if let field = error as? LedgerFieldFailure { return field.code }
    if let failure = error as? LedgerFailure, case let .backend(code) = failure { return code }
    return "unknown"
}

func maintenanceIssueReason(_ issue: MaintenanceIssue) -> String? {
    if ["missing_agent_price", "missing_agent_fx"].contains(issue.kind) { return "agent_data_required" }
    return issue.reason ?? issue.code
}
