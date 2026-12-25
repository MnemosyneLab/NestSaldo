import AppKit
import Combine
import SwiftUI

extension Notification.Name {
    static let nestsaldoFocusSearch = Notification.Name("com.mnemosynelab.nestsaldo.focusSearch")
}

enum WindowCommand: Equatable {
    case navigate(SidebarPage)
    case navigateBack
    case navigateForward
    case toggleSidebar
    case newTransaction
    case openReconciliation
    case openLocalBackup
    case openSettings
    case focusSearch
    case refreshCurrentView

    var allowsAttachedSheet: Bool {
        switch self {
        case .focusSearch: true
        default: false
        }
    }
}

@MainActor
final class WindowCommandController: ObservableObject {
    struct Request: Equatable {
        let id: UInt64
        let command: WindowCommand
    }

    @Published private(set) var request: Request?
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var activePage: SidebarPage = .overview
    @Published private(set) var sidebarCollapsed = false

    private var sequence: UInt64 = 0

    func send(_ command: WindowCommand) {
        sequence &+= 1
        request = Request(id: sequence, command: command)
    }

    func sync(router: WindowRouter, sidebarCollapsed: Bool) {
        let back = router.destination(backward: true) != nil
        let forward = router.destination(backward: false) != nil
        if canGoBack != back { canGoBack = back }
        if canGoForward != forward { canGoForward = forward }
        if activePage != router.selection { activePage = router.selection }
        if self.sidebarCollapsed != sidebarCollapsed { self.sidebarCollapsed = sidebarCollapsed }
    }
}
