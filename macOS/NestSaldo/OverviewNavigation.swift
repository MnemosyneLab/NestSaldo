import SwiftUI

@MainActor
final class OverviewNavigation: ObservableObject {
    func captureVisit() -> NavigationVisit {
        return NavigationVisit(.page(.overview), owner: self, snapshot: VisitSnapshot(self,
            \.trendSelection, \.selectedDay, \.trendTable,
            \.allocationTable, \.allocationNode, \.composition, \.breakdown, \.scrollOffset))
    }

    enum State {
        case unconfigured, loading, empty, loaded(Overview), failed(LedgerFailure)
    }

    enum TrendStatus {
        case loading, failed, ready(OverviewTrendResult)

        var result: OverviewTrendResult? {
            guard case let .ready(result) = self else { return nil }
            return result
        }
    }

    private struct TrendRequest: Equatable {
        let paths: LedgerPaths
        let selection: OverviewTrendSelection
        let id = UUID()
    }

    @Published private(set) var state: State = .loading
    @Published private(set) var refreshing = false
    @Published private(set) var refreshFailed = false
    @Published private(set) var operating: OverviewOperatingSummary?
    @Published private(set) var operatingFailed = false
    @Published var trendSelection = OverviewTrendSelection.initial {
        didSet {
            guard oldValue != trendSelection else { return }
            selectedDay = nil
            loadTrend(loadedPaths)
        }
    }
    @Published var selectedDay: String?
    @Published var trendTable = false
    @Published var allocationTable = false
    @Published var allocationNode: String?
    @Published var composition = OverviewCompositionSide.assets
    @Published var breakdown = OverviewBreakdownDimension.institution
    var scrollOffset: CGFloat = 0

    @Published private var trendState: (request: TrendRequest, status: TrendStatus)?
    private var retainedTrend: OverviewTrendResult?
    private var cachedTrends: [(range: ClosedRange<String>, result: OverviewTrendResult)] = []
    private let readOverview: (LedgerPaths) async throws -> Overview
    private let readOperating: (LedgerPaths) async throws -> OverviewOperatingSummary
    private let readTrend: (LedgerPaths, Overview, ClosedRange<String>?, String) async throws -> NetWorthTrend
    private var loadedPaths: LedgerPaths?
    private var overviewRequest: UUID?
    private var read: Task<Void, Never>?
    private(set) var trendRead: Task<Void, Never>?
    private(set) var operatingRead: Task<Void, Never>?

    init(readOverview: @escaping (LedgerPaths) async throws -> Overview = BridgeClient.loadOverview,
         readTrend: @escaping (LedgerPaths, Overview, ClosedRange<String>?, String) async throws -> NetWorthTrend = BridgeClient.loadOverviewTrend,
         readOperating: @escaping (LedgerPaths) async throws -> OverviewOperatingSummary = BridgeClient.loadOverviewOperatingSummary) {
        self.readOverview = readOverview
        self.readTrend = readTrend
        self.readOperating = readOperating
    }

    @discardableResult
    func refresh(_ paths: LedgerPaths?) -> Task<Void, Never>? {
        let task = load(paths)
        // A newly mounted dashboard starts its own summary read.
        if let paths, case .loaded = state { loadOperating(paths) }
        return task
    }

    @discardableResult
    func load(_ paths: LedgerPaths?) -> Task<Void, Never>? {
        read?.cancel()
        overviewRequest = nil
        invalidateTrend()
        // Each overview refresh starts a new set of range results.
        cachedTrends.removeAll(keepingCapacity: true)
        guard let paths else {
            retainedTrend = nil
            loadedPaths = nil
            refreshing = false
            state = .unconfigured
            return nil
        }
        if let loadedPaths, loadedPaths != paths {
            retainedTrend = nil
            trendSelection = .initial
            selectedDay = nil
            allocationNode = nil
            scrollOffset = 0
            operating = nil
            operatingFailed = false
            state = .loading
        }
        loadedPaths = paths
        if case .loaded = state {
            refreshing = true
        } else {
            refreshing = false
            state = .loading
        }
        refreshFailed = false
        let request = UUID()
        overviewRequest = request
        read = Task {
            do {
                let overview = try await readOverview(paths)
                guard !Task.isCancelled, overviewRequest == request else { return }
                state = overview.accountCount == 0 ? .empty : .loaded(overview)
            } catch {
                guard !Task.isCancelled, overviewRequest == request else { return }
                if case .loaded = state {
                    refreshFailed = true
                } else {
                    state = .failed(error as? LedgerFailure ?? .invalidResponse)
                }
            }
            refreshing = false
            loadTrend(paths)
        }
        return read
    }

    func loadTrend(_ paths: LedgerPaths?) {
        guard paths == loadedPaths else { return }
        invalidateTrend()
        guard let paths, overviewRequest != nil, !refreshing, case .loaded(let overview) = state else { return }
        let request = TrendRequest(paths: paths, selection: trendSelection)
        let preset = request.selection.shortcut ?? "1m"
        let range = request.selection.range ?? overview.trendRange(for: preset)
        if let range, let cached = cachedTrends.first(where: { $0.range == range }) {
            retainedTrend = cached.result
            trendState = (request, .ready(cached.result))
            return
        }
        trendState = (request, .loading)
        trendRead = Task {
            let status: TrendStatus
            do {
                let trend = try await readTrend(paths, overview, range, preset)
                status = .ready(OverviewTrendResult(id: request.id, trend: trend))
            } catch {
                status = .failed
            }
            guard !Task.isCancelled, trendState?.request == request, loadedPaths == paths,
                  trendSelection == request.selection else { return }
            if let result = status.result {
                retainedTrend = result
                if let range {
                    cachedTrends.append((range, result))
                    if cachedTrends.count > 12 { cachedTrends.removeFirst() }
                }
            }
            trendState = (request, status)
        }
    }

    func trendStatus(for paths: LedgerPaths?) -> TrendStatus {
        guard let paths, let trendState, trendState.request.paths == paths,
              trendState.request.selection == trendSelection else { return .loading }
        return trendState.status
    }

    func isCurrentTrend(_ result: OverviewTrendResult, for paths: LedgerPaths?) -> Bool {
        trendStatus(for: paths).result?.id == result.id
    }

    func visibleTrend(for paths: LedgerPaths?) -> OverviewTrendResult? {
        paths == loadedPaths ? retainedTrend : nil
    }

    private func invalidateTrend() {
        trendRead?.cancel()
        trendRead = nil
        trendState = nil
    }

    func loadOperating(_ paths: LedgerPaths) {
        operatingRead?.cancel()
        operatingFailed = false
        operatingRead = Task {
            do {
                let value = try await readOperating(paths)
                guard !Task.isCancelled else { return }
                operating = value
            } catch {
                guard !Task.isCancelled else { return }
                operating = nil
                operatingFailed = true
            }
        }
    }

    func invalidateCache() {
        invalidateTrend()
        cachedTrends.removeAll(keepingCapacity: true)
    }

    func cancel() {
        read?.cancel()
        overviewRequest = nil
        invalidateTrend()
        operatingRead?.cancel()
        refreshing = false
    }
}

struct OverviewTrendResult {
    let id: UUID
    let trend: NetWorthTrend
    let points: [DailyChartPoint]
    let connections: [DailyChartConnection]
    let records: [String: NetWorthTrend.Point]

    init(id: UUID, trend: NetWorthTrend) {
        self.id = id
        self.trend = trend
        points = trend.chartPoints
        connections = DailyChartConnection.make(daily: points, shown: points)
        records = Dictionary(uniqueKeysWithValues: trend.points.map { ($0.localDate, $0) })
    }

    var range: WealthHistoryRange? {
        guard let from = trend.startDate, let to = trend.endDate else { return nil }
        return WealthHistoryRange(from: from, to: to)
    }

    func historyDay(selection: String?) -> String? {
        if let point = selection.flatMap({ records[$0] }) {
            return point.current == true ? "current" : point.localDate
        }
        guard let end = trend.endDate else { return nil }
        return end == trend.currentDate ? "current" : end
    }

    func dayGap(selection: String?) -> WealthHistoryRange? {
        guard let point = selection.flatMap({ records[$0] }),
              point.current != true, point.verifiedAmount == nil else { return nil }
        return .init(from: point.localDate, to: point.localDate)
    }

    var periodGaps: WealthHistoryRange? {
        guard let missing = trend.historicalCoverage?.missingDays, missing > 0,
              let first = trend.points.first(where: { $0.current != true }),
              let last = trend.points.last(where: { $0.current != true }) else { return nil }
        return .init(from: first.localDate, to: last.localDate)
    }
}

enum OverviewTrendSelection: Equatable {
    case preset(String)
    case dates(ClosedRange<String>, shortcut: String?)

    static let initial = Self.preset("1m")

    var range: ClosedRange<String>? {
        guard case .dates(let range, _) = self else { return nil }
        return range
    }

    var shortcut: String? {
        switch self {
        case let .preset(key): key
        case let .dates(_, shortcut): shortcut
        }
    }
}

enum OverviewBreakdownDimension: String, CaseIterable {
    case institution, accountType, member, group

    func items(_ overview: Overview) -> [OverviewBreakdown] {
        switch self {
        case .institution: overview.byInstitution
        case .accountType: overview.byAccountType
        case .member: overview.byMember
        case .group: overview.byGroup
        }
    }

    func filter(_ key: String) -> LedgerAccountFilter? {
        guard !key.isEmpty, key != "unassigned" else { return nil }
        switch self {
        case .institution: return LedgerAccountFilter(institutionId: key)
        case .accountType: return LedgerAccountFilter(accountType: key)
        case .member: return LedgerAccountFilter(memberId: key)
        case .group: return LedgerAccountFilter(groupId: key)
        }
    }

    @MainActor
    func artwork(for item: OverviewBreakdown) -> EntityIcon.Artwork {
        let key = item.iconKey ?? ""
        switch self {
        case .institution:
            return DirectoryIcons.institutionArtwork(key, id: item.key, automaticType: item.institutionIconType)
        case .accountType: return DirectoryIcons.accountArtwork(key, type: item.key, usesTypeIcon: true)
        case .member: return DirectoryIcons.artwork(key, kind: .directory(.member, id: item.key))
        case .group: return DirectoryIcons.artwork(key, kind: .directory(.group, id: item.key))
        }
    }
}

