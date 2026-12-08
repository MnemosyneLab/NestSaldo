import SwiftUI

@MainActor
final class LedgerNavigation: ObservableObject {
    func captureVisit() -> NavigationVisit {
        let scrollID = self.scrollID
        let scrollFilter = self.scrollFilter
        let loadedPage = self.loadedActivityPage
        let restore = VisitSnapshot(self, \.selection, \.showDetail, \.accountID, \.instrumentID,
                                         \.activityKinds, \.range)
        return NavigationVisit(.ledger(self.showDetail ? self.selection : nil, self.accountID, self.instrumentID, self.range, self.activityKinds)) { [weak self] in
            guard let self else { return }
            restore.apply(self)
            self.loadedActivityPage = loadedPage
            self.requestScroll(to: scrollID, filter: scrollFilter)
        }
    }

    @Published var selection: String?
    @Published var showDetail = false
    @Published var accountID: String?
    @Published var instrumentID: String?
    @Published var createRequest: CreateRequest?
    @Published private(set) var scrollRequest = ScrollRequest(activityID: nil)
    var scrollID: String?
    var scrollFilter: LedgerFilter?
    var visibleActivityIDs: [String] = []
    var loadedActivityPage: (filter: LedgerFilter, count: Int)?
    @Published var activityKinds: Set<String> = []
    @Published var range: LedgerDayRange?

    struct CreateRequest: Identifiable {
        let id = UUID()
        let accountID: String?
        let kind: String?
    }

    struct ScrollRequest: Equatable {
        let activityID: String?
        private let token = UUID()
    }

    func open(account id: String, posting kind: String? = nil) {
        accountID = id
        instrumentID = nil
        selection = nil
        showDetail = false
        activityKinds = []
        range = nil
        requestScroll(to: nil)
        createRequest = kind.map { CreateRequest(accountID: id, kind: $0) }
    }

    func open(instrument id: String, activityID: String?) {
        accountID = nil
        instrumentID = id
        activityKinds = []
        range = nil
        selection = activityID
        showDetail = activityID != nil
        createRequest = nil
        requestScroll(to: activityID)
    }

    func openHistory(account: String?, instrument: String?, range: LedgerDayRange, activityID: String? = nil, kinds: [String] = []) {
        accountID = account
        instrumentID = instrument
        self.range = range
        activityKinds = Set(kinds)
        selection = activityID
        showDetail = activityID != nil
        createRequest = nil
        requestScroll(to: activityID)
    }

    func filter(in ledgerTimeZone: TimeZone) -> LedgerFilter {
        let calendar = LedgerCalendar(timeZone: ledgerTimeZone)
        return LedgerFilter(accountId: accountID, instrumentId: instrumentID, kinds: activityKinds.sorted(),
                            fromLocalDate: range.map { calendar.label($0.start) },
                            toLocalDate: range.map { calendar.label($0.end) })
    }

    func select(_ id: String) {
        selection = id
        showDetail = true
    }

    func requestScroll(to id: String?, filter: LedgerFilter? = nil) {
        scrollID = id
        scrollFilter = filter
        visibleActivityIDs = []
        scrollRequest = ScrollRequest(activityID: id)
    }

    func anchor(for filter: LedgerFilter) -> String? {
        guard scrollFilter == nil || scrollFilter == filter else { return nil }
        return scrollID
    }

    func showAll() {
        accountID = nil
        instrumentID = nil
        range = nil
        activityKinds = []
        selection = nil
        showDetail = false
        createRequest = nil
        requestScroll(to: nil)
    }
}
