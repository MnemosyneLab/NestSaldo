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

    struct SnapshotRun {
        let plan: SnapshotReview
        var nextChunk = 0
        var checkedDays = 0
        var rebuilt = 0
        var outcome = "running"
        var stopRequested = false
        var error: String?
        var running: Bool { outcome == "running" }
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

    @Published private(set) var health: MaintenanceHealth?
    @Published private(set) var catalog: MaintenanceCatalog?
    @Published private(set) var checkedAt: Date?
    @Published private(set) var checking = false
    @Published private(set) var readingCatalog = false
    @Published private(set) var scanFailed = false
    @Published private(set) var catalogFailed = false
    @Published private(set) var stale = true
    @Published private(set) var job: MarketJob?
    @Published private(set) var progressUnavailable = false
    @Published private(set) var readingProgress = false
    @Published private(set) var cancelFailed = false
    @Published private(set) var snapshot: SnapshotRun?
    @Published private(set) var cancelling = false
    @Published private(set) var showSnapshotProgress = false

    private var paths: LedgerPaths?
    private var scanRequested = false
    private var refreshTask: Task<Void, Never>?
    private var marketTask: Task<Void, Never>?
    private var marketWatchID = UUID()
    private var snapshotTask: Task<Void, Never>?

    var active: Bool { job?.running == true || snapshot?.running == true }

    func enter(_ paths: LedgerPaths) {
        if self.paths != paths {
            self.paths = paths
            marketTask?.cancel()
            marketTask = nil
            progressUnavailable = false
            cancelFailed = false
            health = nil
            catalog = nil
            checkedAt = nil
            job = nil
            snapshot = nil
        }
        refresh(paths)
        watch(paths)
    }

    func refresh(_ paths: LedgerPaths) {
        scanRequested = true
        stale = true
        guard refreshTask == nil else { return }
        refreshTask = Task {
            while scanRequested {
                scanRequested = false
                checking = true
                readingCatalog = true
                scanFailed = false
                catalogFailed = false
                do {
                    let result = try await MaintenanceClient.health(paths)
                    if !scanRequested {
                        health = result
                        checkedAt = Date()
                        stale = false
                    }
                } catch { scanFailed = true }
                checking = false
                do { catalog = try await MaintenanceClient.catalog(paths) }
                catch { catalogFailed = true }
                readingCatalog = false
            }
            refreshTask = nil
        }
    }

    func watch(_ paths: LedgerPaths) {
        guard marketTask == nil else { return }
        let watchID = UUID()
        marketWatchID = watchID
        readingProgress = true
        marketTask = Task { [weak self] in
            defer {
                if let self, self.marketWatchID == watchID {
                    self.marketTask = nil
                    self.readingProgress = false
                }
            }
            var previousJobID: String?
            await MarketProgressPolling.run(read: {
                previousJobID = self?.job?.jobId
                return try await MaintenanceClient.job(paths)
            }) { result in
                guard let self, self.marketWatchID == watchID else { return false }
                switch result {
                case let .success(latest):
                    // A start or stop receipt can arrive while a status read is in flight.
                    guard self.job?.jobId == previousJobID else { return self.job?.running == true }
                    if let latest {
                        self.updateJob(latest, paths: paths)
                    } else {
                        if self.job?.running == true { self.refresh(paths) }
                        self.job = nil
                        self.cancelFailed = false
                    }
                    self.progressUnavailable = false
                    return self.job?.running == true
                case .failure:
                    self.progressUnavailable = true
                    return true
                }
            }
        }
    }

    func accept(_ result: MarketStart, paths: LedgerPaths) {
        if !result.conflict {
            stale = true
            showSnapshotProgress = false
        }
        updateJob(result.job, paths: paths)
        if result.job.running { watch(paths) }
        else { refresh(paths) }
    }

    private func updateJob(_ latest: MarketJob, paths: LedgerPaths) {
        if job?.jobId == latest.jobId, (job?.sequence ?? 0) > latest.sequence { return }
        let finished = job?.running == true && !latest.running
        if job?.jobId != latest.jobId || !latest.running { cancelFailed = false }
        job = latest
        if latest.running { stale = true }
        if finished { refresh(paths) }
    }

    func cancelMarket(_ paths: LedgerPaths) {
        guard let job, job.running, !cancelling else { return }
        cancelling = true
        cancelFailed = false
        Task {
            defer { cancelling = false }
            do {
                if let latest = try await MaintenanceClient.cancel(paths, id: job.jobId) {
                    updateJob(latest, paths: paths)
                }
                watch(paths)
            } catch {
                cancelFailed = true
                watch(paths)
            }
        }
    }

    func startSnapshot(_ paths: LedgerPaths, plan: SnapshotReview) {
        guard !active, !plan.chunks.isEmpty else { return }
        snapshot = SnapshotRun(plan: plan)
        showSnapshotProgress = true
        runSnapshot(paths)
    }

    func retrySnapshot(_ paths: LedgerPaths) {
        guard !active, let snapshot, snapshot.nextChunk < snapshot.plan.chunks.count else { return }
        runSnapshot(paths)
    }

    func stopSnapshot() { snapshot?.stopRequested = true }

    private func runSnapshot(_ paths: LedgerPaths) {
        guard snapshotTask == nil else { return }
        snapshot?.outcome = "running"
        snapshot?.stopRequested = false
        snapshot?.error = nil
        stale = true
        snapshotTask = Task {
            defer {
                snapshotTask = nil
                refresh(paths)
            }
            while let current = snapshot, current.nextChunk < current.plan.chunks.count {
                if current.stopRequested {
                    snapshot?.outcome = "cancelled"
                    return
                }
                do {
                    let receipt = try await MaintenanceClient.confirmSnapshot(paths, planId: current.plan.planId, chunk: current.nextChunk)
                    snapshot?.nextChunk += 1
                    snapshot?.checkedDays = receipt.completedDays
                    snapshot?.rebuilt += receipt.rebuiltCount
                    if receipt.done {
                        snapshot?.outcome = "succeeded"
                        return
                    }
                } catch {
                    snapshot?.outcome = current.checkedDays == 0 ? "failed" : "partial"
                    snapshot?.error = maintenanceErrorCode(error)
                    return
                }
            }
        }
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
