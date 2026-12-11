import SwiftUI

struct KeyedRead<Scope: Equatable, Revision: Equatable, Value> {
    struct Request: Equatable {
        let scope: Scope
        let revision: Revision
        private let identity = UUID()
    }

    private var request: Request?
    private var value: Value?
    private var valueRevision: Revision?
    private var failure: (any Error)?

    private struct ReadFailure: Error {}

    mutating func begin(_ scope: Scope, revision: Revision, retainingValue: Bool) -> Request {
        if !retainingValue || request?.scope != scope {
            value = nil
            valueRevision = nil
        }
        let next = Request(scope: scope, revision: revision)
        request = next
        failure = nil
        return next
    }

    mutating func finish(_ request: Request, value: Value?) {
        guard request == self.request else { return }
        if let value {
            self.value = value
            valueRevision = request.revision
        }
        failure = value == nil ? ReadFailure() : nil
    }

    mutating func fail(_ request: Request, error: any Error) {
        guard request == self.request else { return }
        failure = error
    }

    func value(for scope: Scope, revision: Revision) -> Value? {
        matches(scope, revision: revision) ? value : nil
    }

    func retainedValue(for scope: Scope) -> Value? {
        request?.scope == scope ? value : nil
    }

    func hasValue(for scope: Scope, revision: Revision) -> Bool {
        valueRevision == revision && retainedValue(for: scope) != nil
    }

    func error(for scope: Scope, revision: Revision) -> (any Error)? {
        matches(scope, revision: revision) ? failure : nil
    }

    func failed(for scope: Scope, revision: Revision) -> Bool {
        error(for: scope, revision: revision) != nil
    }

    private func matches(_ scope: Scope, revision: Revision) -> Bool {
        request?.scope == scope && request?.revision == revision
    }
}

struct ReportReadTask<Scope: Equatable>: Equatable {
    let scope: Scope
    let revision: Int
    let retry: Int

    @MainActor
    func load<Value>(_ read: Binding<KeyedRead<Scope, Int, Value>>, operation: () async throws -> Value) async {
        guard !Task.isCancelled, !read.wrappedValue.hasValue(for: scope, revision: revision) else { return }
        let request = read.wrappedValue.begin(scope, revision: revision, retainingValue: true)
        do {
            let value = try await operation()
            try Task.checkCancellation()
            read.wrappedValue.finish(request, value: value)
        } catch {
            if !Task.isCancelled { read.wrappedValue.fail(request, error: error) }
        }
    }
}

struct LedgerPlanLifecycle<Plan> {
    enum Work { case preview, confirm }

    private(set) var plan: Plan?
    private(set) var work: Work?
    private(set) var confirmationUncertain = false

    mutating func beginPreview() -> Bool {
        guard work == nil, plan == nil else { return false }
        work = .preview
        return true
    }

    mutating func finishPreview(_ plan: Plan?) {
        guard work == .preview else { return }
        self.plan = plan
        work = nil
    }

    mutating func beginConfirmation() -> Plan? {
        guard work == nil, let plan else { return nil }
        work = .confirm
        return plan
    }

    mutating func finishConfirmation() {
        guard work == .confirm else { return }
        plan = nil
        work = nil
        confirmationUncertain = false
    }

    // Once a receipt is uncertain, a later error cannot prove that the first
    // attempt failed. Keep the original ticket for an idempotent retry.
    mutating func rejectConfirmation(definitively: Bool) -> Bool {
        guard work == .confirm else { return false }
        work = nil
        if definitively && !confirmationUncertain {
            plan = nil
            return true
        }
        confirmationUncertain = true
        return false
    }

    mutating func abandon() -> Plan? {
        guard work == nil, !confirmationUncertain, let plan else { return nil }
        self.plan = nil
        return plan
    }
}

struct NavigationHistory<Visit> {
    private(set) var entries: [Visit] = []
    private(set) var index = 0

    var previous: Visit? { entries.indices.contains(index - 1) ? entries[index - 1] : nil }
    var next: Visit? { entries.indices.contains(index + 1) ? entries[index + 1] : nil }

    mutating func update(_ before: Visit, then after: Visit, same: (Visit, Visit) -> Bool) {
        if entries.isEmpty { entries.append(before) }
        else { entries[index] = before }
        if same(before, after) {
            entries[index] = after
            return
        }
        entries.removeSubrange((index + 1)..<entries.count)
        entries.append(after)
        if entries.count > 64 { entries.removeFirst() }
        index = entries.count - 1
    }

    mutating func move(_ direction: Int, saving current: Visit) -> Visit? {
        let destination = index + direction
        guard entries.indices.contains(destination), entries.indices.contains(index) else { return nil }
        entries[index] = current
        index = destination
        return entries[index]
    }
}


enum ListDetailPresentation: Equatable {
    case list, split, overlay

    init(hasDetail: Bool, width: CGFloat, splitWidth: CGFloat?) {
        if !hasDetail { self = .list }
        else if let splitWidth, width >= splitWidth { self = .split }
        else { self = .overlay }
    }
}

struct ScrollBookmark<Anchor: Equatable, Scope: Equatable> {
    var anchor: Anchor?
    var scope: Scope?

    func anchor(for scope: Scope) -> Anchor? {
        self.scope == nil || self.scope == scope ? anchor : nil
    }
}

struct ScrollCommand<Anchor: Equatable>: Equatable {
    let anchor: Anchor?
    private let identity = UUID()
}
