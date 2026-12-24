import Combine
import Foundation

@MainActor
final class MaintenanceOperations: ObservableObject {
    @Published private(set) var health = DataHealthFeature()
    @Published private(set) var market = MarketJobMonitor()
    @Published private(set) var snapshots = SnapshotRunController()
    @Published private(set) var showSnapshotProgress = false

    private var paths: LedgerPaths?
    private var changes: AnyCancellable?

    init() { observeChildren() }

    var active: Bool { market.job?.running == true || snapshots.run?.running == true }

    func enter(_ paths: LedgerPaths) {
        if let previous = self.paths, previous != paths {
            health.stop()
            health = DataHealthFeature()
            market.stopWatching()
            market = MarketJobMonitor()
            snapshots.stop()
            snapshots = SnapshotRunController()
            showSnapshotProgress = false
            observeChildren()
        }
        self.paths = paths
        health.refresh(paths)
        watch(paths)
    }

    func watch(_ paths: LedgerPaths) {
        let health = health
        market.watch(paths) { health.refresh(paths) }
    }

    func accept(_ result: MarketStart, paths: LedgerPaths) {
        if !result.conflict {
            health.markStale()
            showSnapshotProgress = false
        }
        let health = health
        market.accept(result.job, paths: paths) { health.refresh(paths) }
    }

    func cancelMarket(_ paths: LedgerPaths) {
        let health = health
        market.cancel(paths) { health.refresh(paths) }
    }

    func startSnapshot(_ paths: LedgerPaths, plan: SnapshotReview) {
        guard !active, !plan.chunks.isEmpty else { return }
        showSnapshotProgress = true
        health.markStale()
        let health = health
        snapshots.start(paths, plan: plan) { health.refresh(paths) }
    }

    func retrySnapshot(_ paths: LedgerPaths) {
        guard !active, snapshots.canRetry else { return }
        health.markStale()
        let health = health
        snapshots.retry(paths) { health.refresh(paths) }
    }

    private func observeChildren() {
        changes = Publishers.Merge3(health.objectWillChange, market.objectWillChange, snapshots.objectWillChange)
            .sink { [weak self] in self?.objectWillChange.send() }
    }
}

@MainActor
final class DataHealthFeature: ObservableObject {
    @Published private(set) var report: MaintenanceHealth?
    @Published private(set) var catalog: MaintenanceCatalog?
    @Published private(set) var checkedAt: Date?
    @Published private(set) var checking = false
    @Published private(set) var readingCatalog = false
    @Published private(set) var scanFailed = false
    @Published private(set) var catalogFailed = false
    @Published private(set) var stale = true

    private var scanRequested = false
    private var refreshTask: Task<Void, Never>?
    private let readHealth: (LedgerPaths) async throws -> MaintenanceHealth
    private let readCatalog: (LedgerPaths) async throws -> MaintenanceCatalog

    init(readHealth: @escaping (LedgerPaths) async throws -> MaintenanceHealth = MaintenanceClient.health,
         readCatalog: @escaping (LedgerPaths) async throws -> MaintenanceCatalog = MaintenanceClient.catalog) {
        self.readHealth = readHealth
        self.readCatalog = readCatalog
    }

    func markStale() { stale = true }

    func stop() {
        scanRequested = false
        refreshTask?.cancel()
        refreshTask = nil
        checking = false
        readingCatalog = false
    }

    func refresh(_ paths: LedgerPaths) {
        scanRequested = true
        markStale()
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            defer { self?.refreshTask = nil }
            while let self, self.scanRequested, !Task.isCancelled {
                self.scanRequested = false
                self.checking = true
                self.readingCatalog = true
                self.scanFailed = false
                self.catalogFailed = false
                do {
                    let result = try await self.readHealth(paths)
                    if !self.scanRequested && !Task.isCancelled {
                        self.report = result
                        self.checkedAt = Date()
                        self.stale = false
                    }
                } catch {
                    if !self.scanRequested && !Task.isCancelled { self.scanFailed = true }
                }
                self.checking = false
                do {
                    let result = try await self.readCatalog(paths)
                    if !self.scanRequested && !Task.isCancelled { self.catalog = result }
                } catch {
                    if !self.scanRequested && !Task.isCancelled { self.catalogFailed = true }
                }
                self.readingCatalog = false
            }
        }
    }
}

@MainActor
final class MarketJobMonitor: ObservableObject {
    @Published private(set) var job: MarketJob?
    @Published private(set) var progressUnavailable = false
    @Published private(set) var readingProgress = false
    @Published private(set) var cancelFailed = false
    @Published private(set) var cancelling = false

    private var watchTask: Task<Void, Never>?
    private var watchID = UUID()
    private var retired = false
    private var receiptVersion = 0
    private let read: (LedgerPaths) async throws -> MarketJob?
    private let requestCancellation: (LedgerPaths, String) async throws -> MarketJob?

    init(read: @escaping (LedgerPaths) async throws -> MarketJob? = { try await MaintenanceClient.polledJob($0) },
         requestCancellation: @escaping (LedgerPaths, String) async throws -> MarketJob? = MaintenanceClient.cancel) {
        self.read = read
        self.requestCancellation = requestCancellation
    }

    func stopWatching() {
        retired = true
        watchTask?.cancel()
        watchTask = nil
        watchID = UUID()
        readingProgress = false
    }

    func watch(_ paths: LedgerPaths, refreshHealth: @escaping () -> Void) {
        guard !retired, watchTask == nil else { return }
        let id = UUID()
        watchID = id
        readingProgress = true
        watchTask = Task { [weak self, read] in
            defer {
                if let self, self.watchID == id {
                    self.watchTask = nil
                    self.readingProgress = false
                }
            }
            var readingVersion: Int?
            await MarketProgressPolling.run(read: {
                readingVersion = self?.receiptVersion
                return try await read(paths)
            }) { result in
                guard let self, self.watchID == id else { return false }
                // A start or cancellation receipt supersedes the in-flight read,
                // including a read returning no current job or a transport error.
                guard self.receiptVersion == readingVersion else { return self.job?.running == true }
                switch result {
                case .success(let latest):
                    if let latest {
                        self.update(latest, refreshHealth: refreshHealth)
                    } else {
                        if self.job?.running == true { refreshHealth() }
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

    func accept(_ receipt: MarketJob, paths: LedgerPaths, refreshHealth: @escaping () -> Void) {
        receiptVersion += 1
        progressUnavailable = false
        let wasRunning = job?.running == true
        update(receipt, refreshHealth: refreshHealth)
        if job?.running == true {
            watch(paths, refreshHealth: refreshHealth)
        } else if !wasRunning {
            refreshHealth()
        }
    }

    private func update(_ latest: MarketJob, refreshHealth: () -> Void) {
        if job?.jobId == latest.jobId, (job?.sequence ?? 0) > latest.sequence { return }
        let finished = job?.running == true && !latest.running
        if job?.jobId != latest.jobId || !latest.running { cancelFailed = false }
        job = latest
        if finished { refreshHealth() }
    }

    func cancel(_ paths: LedgerPaths, refreshHealth: @escaping () -> Void) {
        guard let job, job.running, !cancelling else { return }
        cancelling = true
        cancelFailed = false
        Task {
            defer { cancelling = false }
            do {
                if let latest = try await requestCancellation(paths, job.jobId), self.job?.jobId == job.jobId {
                    accept(latest, paths: paths, refreshHealth: refreshHealth)
                }
            } catch {
                if self.job?.jobId == job.jobId, self.job?.running == true { cancelFailed = true }
            }
            watch(paths, refreshHealth: refreshHealth)
        }
    }
}

@MainActor
final class SnapshotRunController: ObservableObject {
    struct Run {
        let plan: SnapshotReview
        var nextChunk = 0
        var checkedDays = 0
        var rebuilt = 0
        var outcome = "running"
        var stopRequested = false
        var error: String?
        var running: Bool { outcome == "running" }
        var needsFreshReview: Bool {
            ["stale_preview", "conflict", "not_found", "expired_market_data_review", "stale_market_data_review"].contains(error)
        }
    }

    @Published private(set) var run: Run?
    private var task: Task<Void, Never>?
    private let confirm: (LedgerPaths, String, Int) async throws -> SnapshotProgressReceipt

    init(confirm: @escaping (LedgerPaths, String, Int) async throws -> SnapshotProgressReceipt = MaintenanceClient.confirmSnapshot) {
        self.confirm = confirm
    }

    var canRetry: Bool {
        guard task == nil, let run else { return false }
        return !run.needsFreshReview && run.nextChunk < run.plan.chunks.count
    }

    func start(_ paths: LedgerPaths, plan: SnapshotReview, didFinish: @escaping () -> Void) {
        guard task == nil, !plan.chunks.isEmpty else { return }
        run = Run(plan: plan)
        retry(paths, didFinish: didFinish)
    }

    func stopAfterChunk() {
        guard run?.running == true else { return }
        run?.stopRequested = true
    }

    func stop() {
        run?.stopRequested = true
        task?.cancel()
        task = nil
    }

    func retry(_ paths: LedgerPaths, didFinish: @escaping () -> Void) {
        guard canRetry else { return }
        run?.outcome = "running"
        run?.stopRequested = false
        run?.error = nil
        task = Task { [weak self] in
            defer {
                if let self {
                    self.task = nil
                    if !Task.isCancelled { didFinish() }
                }
            }
            while let self, let current = self.run, current.nextChunk < current.plan.chunks.count {
                if current.stopRequested || Task.isCancelled {
                    self.run?.outcome = "cancelled"
                    return
                }
                do {
                    let receipt = try await self.confirm(paths, current.plan.planId, current.nextChunk)
                    guard !Task.isCancelled else { return }
                    self.run?.nextChunk += 1
                    self.run?.checkedDays = receipt.completedDays
                    self.run?.rebuilt += receipt.rebuiltCount
                    if receipt.done {
                        self.run?.outcome = "succeeded"
                        return
                    }
                    if self.run?.nextChunk == current.plan.chunks.count {
                        self.run?.outcome = "partial"
                        self.run?.error = "unknown"
                        return
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self.run?.outcome = current.checkedDays == 0 ? "failed" : "partial"
                    self.run?.error = maintenanceErrorCode(error)
                    return
                }
            }
        }
    }
}
