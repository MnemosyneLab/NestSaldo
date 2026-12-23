import Combine
import SwiftUI

struct LedgerInvalidation {
    struct Scope: OptionSet, Sendable {
        let rawValue: Int
        static let accounts = Self(rawValue: 1 << 0)
        static let activity = Self(rawValue: 1 << 1)
        static let investments = Self(rawValue: 1 << 2)
        static let directory = Self(rawValue: 1 << 3)
        static let reports = Self(rawValue: 1 << 4)
        static let checks = Self(rawValue: 1 << 5)
        static let maintenance = Self(rawValue: 1 << 6)
        static let reportArchive = Self(rawValue: 1 << 7)
        static let all: Self = [.accounts, .activity, .investments, .directory, .reports, .checks, .maintenance, .reportArchive]
    }

    let paths: LedgerPaths
    let revision: UInt64
    let scope: Scope

    func affects(_ paths: LedgerPaths?, scope: Scope) -> Bool {
        self.paths == paths && !self.scope.intersection(scope).isEmpty
    }
}

@MainActor
final class LedgerInvalidationCenter {
    private let changes = PassthroughSubject<LedgerInvalidation, Never>()
    var events: AnyPublisher<LedgerInvalidation, Never> { changes.eraseToAnyPublisher() }

    func send(_ event: LedgerInvalidation) {
        changes.send(event)
    }
}

private struct LedgerInvalidationKey: EnvironmentKey {
    static let defaultValue: LedgerInvalidationCenter? = nil
}

extension EnvironmentValues {
    var ledgerInvalidation: LedgerInvalidationCenter? {
        get { self[LedgerInvalidationKey.self] }
        set { self[LedgerInvalidationKey.self] = newValue }
    }
}

private struct LedgerInvalidationObserver: ViewModifier {
    @Environment(\.ledgerInvalidation) private var center
    let paths: LedgerPaths?
    let scope: LedgerInvalidation.Scope
    let refresh: () -> Void

    func body(content: Content) -> some View {
        content.onReceive(center?.events ?? Empty<LedgerInvalidation, Never>().eraseToAnyPublisher()) { event in
            if event.affects(paths, scope: scope) { refresh() }
        }
    }
}

extension View {
    func onLedgerInvalidation(_ paths: LedgerPaths?, scope: LedgerInvalidation.Scope, refresh: @escaping () -> Void) -> some View {
        modifier(LedgerInvalidationObserver(paths: paths, scope: scope, refresh: refresh))
    }
}
