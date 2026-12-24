import SwiftUI

enum ChecksRead<Value> {
    case idle, loading(Value?), ready(Value), failed(Value?)

    var value: Value? {
        switch self {
        case .idle: nil
        case .loading(let value), .failed(let value): value
        case .ready(let value): value
        }
    }

    var isReady: Bool { if case .ready = self { true } else { false } }

    var isInitialLoad: Bool {
        switch self {
        case .idle: true
        case .loading(let value): value == nil
        case .ready, .failed: false
        }
    }
}

@MainActor
final class ChecksNavigation: ObservableObject {
    func captureVisit() -> NavigationVisit {
        return NavigationVisit(.checks(self.route),
            owner: self, snapshot: VisitSnapshot(self, \.route, \.sessionFilter, \.sessionPage, \.sessionScrollID,
                                        \.reviewFilter, \.reviewSelection, \.reviewCursors, \.upcomingLimit,
                                        \.upcomingScrollID))
    }

    @Published var route = ChecksRoute()
    @Published var sessionFilter = SessionFilter.completed
    @Published var sessionPage = 0
    @Published var sessionScrollID: String?
    @Published var reconciliationSelection: [String: String] = [:]
    @Published var upcomingScrollID: String?
    @Published var reviewFilter = ChecksClient.AlertRequest.Filter()
    @Published var reviewSelection: String?
    @Published var reviewCursors: [String] = [""]
    @Published var reviewRevision = 0
    @Published private(set) var reviewing = false
    @Published private(set) var reviewIssue: String?
    @Published var upcomingLimit = 12
    @Published var sessions = ChecksRead<[ReconciliationSession]>.idle
    @Published var reviews = ChecksRead<ReviewAlertPage>.idle
    @Published var upcoming = ChecksRead<UpcomingItems>.idle

    private var paths: LedgerPaths?
    private var reads: [ChecksSection: Task<Void, Never>] = [:]
    private var reviewGeneration = 0
    private(set) var reviewTask: Task<Void, Never>?
    private var upcomingReadAt: Date?
    private var hasVisited = false

    func prepareSidebarVisit() {
        guard !hasVisited, let sidebarCount else { return }
        hasVisited = true
        guard sidebarCount > 0 else { return }
        route = (count(.review) ?? 0) > 0
            ? ChecksRoute(section: .review)
            : ChecksRoute(section: .upcoming, upcomingFilter: .attention)
    }

    func open(_ destination: ChecksRoute) {
        hasVisited = true
        if destination.section != route.section { reviewSelection = nil }
        route = destination
    }

    var openCount: Int? {
        sessions.value?.filter { $0.status == "in_progress" || $0.status == "paused" }.count
    }

    var sidebarCount: Int? {
        guard let review = reviews.value?.summary.actionableRules, let attention = upcoming.value?.counts.attention
        else { return nil }
        return review + attention
    }

    var isInitiallyLoading: Bool {
        sessions.isInitialLoad || reviews.isInitialLoad || upcoming.isInitialLoad
    }

    var allClear: Bool {
        sessions.isReady && reviews.isReady && upcoming.isReady && openCount == 0 &&
            reviews.value?.summary.actionableRules == 0 && reviews.value?.projectionStatus == "complete" &&
            upcoming.value?.counts.attention == 0 && upcoming.value?.completeness == "complete"
    }

    func count(_ section: ChecksSection) -> Int? {
        switch section {
        case .reconciliation: openCount
        case .review: reviews.value?.summary.actionableRules
        case .upcoming: upcoming.value?.counts.attention
        }
    }

    func activate(_ paths: LedgerPaths?) {
        guard self.paths != paths else { return }
        reads.values.forEach { $0.cancel() }
        reads = [:]
        reviewGeneration += 1
        reviewTask?.cancel()
        reviewTask = nil
        reviewing = false
        self.paths = paths
        upcomingReadAt = nil
        route = .init()
        hasVisited = false
        sessionFilter = .completed
        sessionPage = 0
        sessionScrollID = nil
        reconciliationSelection = [:]
        upcomingScrollID = nil
        reviewFilter = .init()
        reviewSelection = nil
        reviewCursors = [""]
        reviewIssue = nil
        upcomingLimit = 12
        sessions = .idle
        reviews = .idle
        upcoming = .idle
        refreshAll()
    }

    func refreshAll() {
        for section in ChecksSection.allCases { refresh(section) }
    }

    func refresh(_ section: ChecksSection) {
        guard let paths else { return }
        reads[section]?.cancel()
        switch section {
        case .reconciliation: read(section, \.sessions) { try await ChecksClient.sessions(paths) }
        case .review:
            read(section, \.reviews) { try await ChecksClient.reviewAlerts(paths) }
            reviewRevision += 1
        case .upcoming:
            upcomingReadAt = .now
            read(section, \.upcoming) { try await ChecksClient.upcoming(paths) }
        }
    }

    func monitorUpcomingDay(in calendar: Calendar) async {
        while paths != nil && !Task.isCancelled {
            let now = Date.now
            guard let deadline = Self.nextUpcomingRead(after: upcomingReadAt, now: now, calendar: calendar) else { return }
            if deadline == now {
                refresh(.upcoming)
                continue
            }
            do { try await Task.sleep(for: .seconds(deadline.timeIntervalSince(now))) }
            catch { return }
        }
    }

    static func nextUpcomingRead(after lastRead: Date?, now: Date, calendar: Calendar) -> Date? {
        guard let lastRead, calendar.isDate(lastRead, inSameDayAs: now) else { return now }
        return calendar.dateInterval(of: .day, for: now)?.end
    }

    func evaluateReviews(
        strings: AppLocalization,
        reconcile: @escaping (LedgerPaths) async throws -> Void = { paths in
            let _: ReviewClient.Result = try await ReviewClient.send(paths, "reconcile", ChecksClient.Empty())
        }
    ) {
        guard let paths, !reviewing else { return }
        reviewing = true
        reviewIssue = nil
        // A cancelled review can finish after the same ledger is activated again.
        let generation = reviewGeneration
        reviewTask = Task { [weak self] in
            defer {
                if self?.reviewGeneration == generation {
                    self?.reviewing = false
                    self?.reviewTask = nil
                }
            }
            do {
                try await reconcile(paths)
                guard let self, self.reviewGeneration == generation, !Task.isCancelled else { return }
                self.refresh(.review)
            } catch {
                guard let self, self.reviewGeneration == generation, !Task.isCancelled else { return }
                self.reviewIssue = AccountService.error(error, strings: strings)
            }
        }
    }

    private func read<T>(
        _ section: ChecksSection, _ field: ReferenceWritableKeyPath<ChecksNavigation, ChecksRead<T>>,
        load: @escaping () async throws -> T
    ) {
        let old = self[keyPath: field].value
        self[keyPath: field] = .loading(old)
        reads[section] = Task { [weak self] in
            do {
                let value = try await load()
                guard !Task.isCancelled else { return }
                self?[keyPath: field] = .ready(value)
            } catch {
                guard !Task.isCancelled else { return }
                self?[keyPath: field] = .failed(old)
            }
        }
    }
}
