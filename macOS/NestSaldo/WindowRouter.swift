import Combine
import SwiftUI

@MainActor
final class WindowRouter: ObservableObject {
    @Published private(set) var selection: SidebarPage = .overview
    @Published var settingsSection = PreferenceSection.general
    let invalidation = LedgerInvalidationCenter()
    private var history = NavigationHistory<NavigationVisit>()

    let overviewNavigation = OverviewNavigation()
    let accountsNavigation = AccountsNavigation()
    let ledgerNavigation = LedgerNavigation()
    let investmentNavigation = InvestmentNavigation()
    let historyNavigation = WealthHistoryNavigation()
    let assetChangesNavigation = AssetChangesNavigation()
    let returnNavigation = ReturnAnalysisNavigation()
    let maintenanceNavigation = MaintenanceNavigation()
    let directoryNavigation = DirectoryNavigation()
    let checksNavigation = ChecksNavigation()

    private var checksChanges: AnyCancellable?

    init() {
        // The sidebar renders the checks badge. The page views observe their
        // own feature state directly.
        checksChanges = checksNavigation.objectWillChange.sink { [weak self] in
            self?.objectWillChange.send()
        }
    }

    func navigate(_ page: SidebarPage, configure: () -> Void) {
        let before = capture(selection)
        configure()
        let after = capture(page)
        history.update(before, then: after, same: { $0.target == $1.target })
        selection = page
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
    }

    private func capture(_ page: SidebarPage) -> NavigationVisit {
        switch page {
        case .overview: overviewNavigation.captureVisit()
        case .accounts: accountsNavigation.captureVisit()
        case .transactions: ledgerNavigation.captureVisit()
        case .investments: investmentNavigation.captureVisit()
        case .assetHistory: historyNavigation.captureVisit()
        case .assetChanges: assetChangesNavigation.captureVisit()
        case .returns: returnNavigation.captureVisit()
        case .maintenance: maintenanceNavigation.captureVisit()
        case .directory: directoryNavigation.captureVisit()
        case .reviews: checksNavigation.captureVisit()
        case .settings:
            let section = settingsSection
            NavigationVisit(.settings(section)) { [weak self] in self?.settingsSection = section }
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
