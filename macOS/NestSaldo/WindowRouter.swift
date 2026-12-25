import Combine
import SwiftUI

@MainActor
final class WindowRouter: ObservableObject {
    @Published private(set) var selection: SidebarPage = .overview {
        didSet {
            if oldValue == .wealthReports && selection != .wealthReports { reportsNavigation.cancelMonthRequest() }
            if selection.sidebarItem == .assetChanges { lastAnalysis = selection }
        }
    }
    private var lastAnalysis: SidebarPage = .assetChanges

    // Only the sidebar resumes the last tab. Deep links and history have an exact destination.
    func sidebarDestination(_ item: SidebarPage) -> SidebarPage {
        item == .assetChanges ? lastAnalysis : item
    }
    @Published var settingsSection = PreferenceSection.general
    @Published private(set) var navigationRevision = 0
    let invalidation = LedgerInvalidationCenter()
    private var history = NavigationHistory<NavigationVisit>()

    let overviewNavigation = OverviewNavigation()
    let accountsNavigation = AccountsNavigation()
    let ledgerNavigation = LedgerNavigation()
    let investmentNavigation = InvestmentNavigation()
    let reportsNavigation = WealthReportsNavigation()
    let historyNavigation = WealthHistoryNavigation()
    let assetChangesNavigation = AssetChangesNavigation()
    let returnNavigation = ReturnAnalysisNavigation()
    let maintenanceNavigation = MaintenanceNavigation()
    let maintenanceOperations = MaintenanceOperations()
    let directoryNavigation = DirectoryNavigation()
    let checksNavigation = ChecksNavigation()

    private var checksChanges: AnyCancellable?

    init() {
        // The sidebar only reads the aggregate checks badge. Avoid broadcasting
        // unrelated scroll, filter or selection mutations across AppSidebar.
        checksChanges = Publishers.CombineLatest(checksNavigation.$reviews, checksNavigation.$upcoming)
            .map { reviews, upcoming -> Int? in
                guard let review = reviews.value?.summary.actionableRules,
                      let attention = upcoming.value?.counts.attention else { return nil }
                return review + attention
            }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
    }

    func navigate(_ page: SidebarPage, configure: () -> Void) {
        let before = capture(selection)
        configure()
        let after = capture(page)
        history.update(before, then: after, same: { $0.target == $1.target })
        selection = page
        navigationRevision &+= 1
    }

    func destination(backward: Bool) -> NavigationTarget? {
        (backward ? history.previous : history.next)?.target
    }

    func move(backward: Bool) {
        let current = capture(selection)
        guard let destination = history.move(backward ? -1 : 1, saving: current) else { return }
        ledgerNavigation.createRequest = nil
        maintenanceNavigation.marketTarget = nil
        maintenanceNavigation.marketFocus = nil
        destination.restore()
        selection = destination.target.page
        navigationRevision &+= 1
    }

    private func capture(_ page: SidebarPage) -> NavigationVisit {
        switch page {
        case .overview: return overviewNavigation.captureVisit()
        case .accounts: return accountsNavigation.captureVisit()
        case .transactions: return ledgerNavigation.captureVisit()
        case .investments: return investmentNavigation.captureVisit()
        case .wealthReports: return reportsNavigation.captureVisit()
        case .assetHistory: return historyNavigation.captureVisit()
        case .assetChanges: return assetChangesNavigation.captureVisit()
        case .returns: return returnNavigation.captureVisit()
        case .maintenance: return maintenanceNavigation.captureVisit()
        case .directory: return directoryNavigation.captureVisit()
        case .reviews: return checksNavigation.captureVisit()
        case .settings:
            let section = settingsSection
            return NavigationVisit(.settings(section)) { [weak self] in self?.settingsSection = section }
        }
    }
}

enum NavigationTarget: Equatable {
    case page(SidebarPage)
    case accounts(String?, LedgerAccountFilter)
    case ledger(String?, String?, String?, LedgerDayRange?, Set<String>)
    case investment(String?, String?, InvestmentNavigation.ViewTab)
    case wealth(String?, WealthHistoryRange?)
    case analysis(SidebarPage, AssetChangesQuery)
    case maintenance(MaintenanceNavigation.Tab, WealthHistoryRange?, MarketHistoryDestination?)
    case directory(DirectoryKind, String?)
    case settings(PreferenceSection)
    case checks(ChecksRoute)

    var page: SidebarPage {
        switch self {
        case let .page(page), let .analysis(page, _): page
        case .accounts: .accounts
        case .ledger: .transactions
        case .investment: .investments
        case .wealth: .assetHistory
        case .maintenance: .maintenance
        case .directory: .directory
        case .settings: .settings
        case .checks: .reviews
        }
    }

    var object: String? {
        switch self {
        case let .accounts(id, _): id
        case let .ledger(_, account, instrument, _, _): account ?? instrument
        case let .investment(id, account, _): id ?? account
        case let .analysis(_, query): query.scopeId
        case let .directory(_, id): id
        default: nil
        }
    }
}

struct NavigationVisit {
    let target: NavigationTarget
    let restore: @MainActor () -> Void

    @MainActor
    init<Owner: AnyObject>(_ target: NavigationTarget, owner: Owner, snapshot: VisitSnapshot<Owner>) {
        self.init(target) { [weak owner] in
            if let owner { snapshot.apply(owner) }
        }
    }

    init(_ target: NavigationTarget, restore: @escaping @MainActor () -> Void) {
        self.target = target
        self.restore = restore
    }
}

// The snapshot stores visit values and applies them to a supplied owner. It
// never captures a feature's loaded data, in-flight work or editor draft.
struct VisitSnapshot<Owner: AnyObject> {
    let apply: @MainActor (Owner) -> Void

    @MainActor
    init<each Value>(_ owner: Owner, _ paths: repeat ReferenceWritableKeyPath<Owner, each Value>) {
        var fields: [@MainActor (Owner) -> Void] = []
        func capture<Field>(_ path: ReferenceWritableKeyPath<Owner, Field>) -> @MainActor (Owner) -> Void {
            let value = owner[keyPath: path]
            return { $0[keyPath: path] = value }
        }
        repeat fields.append(capture(each paths))
        let snapshot = fields
        apply = { owner in
            for field in snapshot { field(owner) }
        }
    }
}
