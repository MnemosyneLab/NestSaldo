import AppKit
import Combine
import SwiftUI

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
    @Published private(set) var hasAttachedSheet = false

    private var sheetObservation: AnyCancellable?
    private var sequence: UInt64 = 0

    // The sheet itself can be key. Observe the window that owns the workspace.
    func observeSheets(in window: NSWindow) {
        let center = NotificationCenter.default
        sheetObservation = center.publisher(for: NSWindow.willBeginSheetNotification, object: window)
            .map { _ in true }
            .merge(with: center.publisher(for: NSWindow.didEndSheetNotification, object: window).map { _ in false })
            .sink { [weak self] in self?.hasAttachedSheet = $0 }
        let attached = window.attachedSheet != nil
        if hasAttachedSheet != attached { hasAttachedSheet = attached }
    }

    func allows(_ command: WindowCommand) -> Bool {
        NSApp?.modalWindow == nil && (!hasAttachedSheet || command.allowsAttachedSheet)
    }

    func send(_ command: WindowCommand) {
        guard allows(command) else { return }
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
