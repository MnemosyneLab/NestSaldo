import SwiftUI

struct MaintenancePageScroll<Content: View>: View {
    @Binding var offset: CGFloat
    @State private var viewport: ScrollPosition
    @State private var measuredOffset: CGFloat = 0
    @State private var correctedAfterLayout = false
    let accessibilityID: String
    let pinnedViews: PinnedScrollableViews
    let content: () -> Content

    init(offset: Binding<CGFloat>, accessibilityID: String, pinnedViews: PinnedScrollableViews = [],
         @ViewBuilder content: @escaping () -> Content) {
        _offset = offset
        _viewport = State(initialValue: ScrollPosition(y: offset.wrappedValue))
        self.accessibilityID = accessibilityID
        self.pinnedViews = pinnedViews
        self.content = content
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: pinnedViews, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(MainPageLayout.inset)
        }
        .scrollPosition($viewport)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            max(0, geometry.contentOffset.y + geometry.contentInsets.top)
        } action: { previous, value in
            measuredOffset = value
            // Initial layout and programmatic scrolls must not overwrite a visit.
            if viewport.isPositionedByUser {
                correctedAfterLayout = false
                offset = value
            } else if !correctedAfterLayout, abs(previous - offset) < 0.5, abs(value - offset) >= 0.5 {
                // The lazy stack can correct its estimated size after reaching
                // the restored point. Reapply once using that updated layout.
                correctedAfterLayout = true
                viewport.scrollTo(y: offset)
            }
        }
        .onChange(of: offset) { _, value in
            guard value != measuredOffset else { return }
            correctedAfterLayout = false
            viewport.scrollTo(y: value)
        }
        .scrollEdgeEffectStyle(.hard, for: .top)
        .accessibilityIdentifier(accessibilityID)
    }
}

extension AppLocalization {
    func maintenance(_ key: String, _ arguments: String...) -> String {
        let template = catalog("catalog.maintenance." + key)
        return arguments.isEmpty ? template : String(format: template, locale: locale, arguments: arguments)
    }

    func maintenanceRange(_ start: String?, _ end: String?) -> String? {
        guard let start, !start.isEmpty else { return nil }
        guard let end, end != start, !end.isEmpty else { return civilDate(start) }
        return text(.dateRange, civilDate(start), civilDate(end))
    }

    func maintenanceLabel(_ family: String, _ code: String?, fallback: String = "unspecified") -> String {
        guard let code, !code.isEmpty else { return maintenance(fallback) }
        let key = "catalog.maintenance." + family + "." + code
        let label = catalog(key)
        return label == key ? maintenance(fallback) : label
    }
}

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
            restore.apply(to: self)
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

private func maintenanceErrorCode(_ error: Error) -> String {
    if let field = error as? LedgerFieldFailure { return field.code }
    if let failure = error as? LedgerFailure, case let .backend(code) = failure { return code }
    return "unknown"
}

private func maintenanceIssueReason(_ issue: MaintenanceIssue) -> String? {
    if ["missing_agent_price", "missing_agent_fx"].contains(issue.kind) { return "agent_data_required" }
    return issue.reason ?? issue.code
}

struct MaintenanceScreen: View {
    let paths: LedgerPaths?
    let strings: AppLocalization
    @ObservedObject var navigation: MaintenanceNavigation
    let openMarketSettings: () -> Void
    let openAccount: (String) -> Void
    let openMarketHistory: (MarketTarget, String, WealthHistoryRange?) -> Void
    let recordAccountValue: (String) -> Void
    let onMarketChanged: () -> Void

    private static let healthIntroID = "maintenance-intro"

    private enum ReviewKind: Equatable {
        case market(MarketSyncRequest)
        case snapshot(String, String)
    }

    private enum Inspection: Identifiable {
        case issue(MaintenanceIssue)
        case review(UUID, ReviewKind)

        var id: String {
            switch self {
            case let .issue(issue): issue.id
            case let .review(id, _): id.uuidString
            }
        }
    }

    @State private var sheet: Inspection?
    @State private var pending: (() -> Void)?
    @State private var showWork = false
    @State private var notice: String?

    var body: some View {
        Group {
            if let paths {
                Group {
                    switch navigation.tab {
                    case .health: healthTable(paths)
                    case .instruments, .fx: marketContent(paths)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .task(id: paths) { navigation.enter(paths) }
                .onChange(of: navigation.marketTarget) { _, target in
                    if target == nil { navigation.marketFocus = nil }
                }
                .onReceive(NotificationCenter.default.publisher(for: .externalMCPLedgerChanged)) { _ in navigation.refresh(paths) }
                .sheet(item: $sheet, onDismiss: {
                    let action = pending
                    pending = nil
                    action?()
                }) { current in
                    switch current {
                    case let .issue(issue): issueInspector(issue)
                    case let .review(_, kind):
                        reviewSheet(paths, kind: kind)
                    }
                }
            } else {
                ProductStateView(title: strings.text(.ledgerUnconfigured), symbol: "folder",
                                 detail: strings.text(.ledgerUnconfiguredDetail)) {}
            }
        }
        .mainPage(strings: strings) {
            if let paths { pageActions(paths) }
        }
    }

    private var tabPicker: some View {
        GlassSegmentedPicker(title: strings.maintenance("areas"), selection: $navigation.tab,
                             options: MaintenanceNavigation.Tab.allCases, accessibilityID: "maintenance-tabs") {
            strings.maintenance("tab." + $0.rawValue)
        }
    }

    private func healthIntro(_ paths: LedgerPaths) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            tabPicker
            healthSummary
            if navigation.job != nil || navigation.snapshot != nil {
                progress(paths)
            }
            if navigation.progressUnavailable && (navigation.job == nil || navigation.showSnapshotProgress) {
                progressReadError(paths)
            }
            if let notice {
                statusRow(notice, tone: .warning, symbol: "info.circle")
                    .accessibilityIdentifier("maintenance-notice")
            }
        }
    }

    @ViewBuilder private func marketContent(_ paths: LedgerPaths) -> some View {
        let onSaved = {
            navigation.refresh(paths)
            onMarketChanged()
        }
        let onReview: (MarketSyncRequest) -> Void = { openReview(.market($0)) }
        if let history = navigation.visibleMarketHistory {
            VStack(alignment: .leading, spacing: 12) {
                tabPicker
                if navigation.progressUnavailable { progressReadError(paths) }
                let visit = navigation.marketHistoryVisit
                if let catalog = navigation.catalog {
                    MarketQuoteInspector(paths: paths, catalog: catalog, target: history.target, strings: strings,
                                         focus: nil, startsManual: false, initialHistory: history,
                                         onCloseHistory: { navigation.openMarketHistory(nil) },
                                         onHistoryChange: { navigation.updateMarketHistory($0, visit: visit) },
                                         onSaved: onSaved, onReview: onReview)
                        .id(visit)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(spacing: 10) {
                        if navigation.catalogFailed {
                            Label(strings.maintenance("market.failed"), systemImage: "exclamationmark.triangle")
                            Button(strings.text(.retry)) { navigation.refresh(paths) }
                        } else {
                            ProgressView(strings.maintenance("market.loading"))
                        }
                        Button(strings.maintenance("market.done")) { navigation.openMarketHistory(nil) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(MainPageLayout.inset)
        } else {
            let showsFX = navigation.tab == .fx
            let list = showsFX ? $navigation.fxList : $navigation.instrumentList
            MaintenanceQuotes(catalog: navigation.catalog, loading: navigation.readingCatalog, failed: navigation.catalogFailed,
                              paths: paths, strings: strings, showsFX: showsFX, query: list.query, scrollOffset: list.scrollOffset,
                              selection: $navigation.marketTarget, manualPrefill: navigation.marketFocus,
                              onRefresh: { navigation.refresh(paths) }, onReview: onReview, onSaved: onSaved) {
                tabPicker
                if navigation.progressUnavailable { progressReadError(paths) }
            }
            .id(navigation.tab)
        }
    }

    @ViewBuilder
    private func pageActions(_ paths: LedgerPaths) -> some View {
        Button {
            openReview(.market(MarketSyncRequest(scope: "repair_all")))
        } label: {
            PageActionLabel(title: strings.maintenance("repairAction"), symbol: "wrench.and.screwdriver")
        }
        .help(strings.maintenance("repairHistory"))
        .accessibilityIdentifier("maintenance-review-repair")
        PageActionMenu(title: strings.catalog("catalog.pageFilter.moreActions"), symbol: "ellipsis", iconOnly: true) {
            Button(strings.maintenance("updateLatest")) {
                openReview(.market(MarketSyncRequest(scope: "repair_all", latestOnly: true)))
            }
            .accessibilityIdentifier("maintenance-review-latest")
            Button(strings.maintenance("forceLatest")) {
                openReview(.market(MarketSyncRequest(scope: "repair_all", forceRecheck: true, latestOnly: true)))
            }
            .accessibilityIdentifier("maintenance-review-force")
        }
        .accessibilityIdentifier("maintenance-actions")
        PageRefreshButton(title: strings.maintenance("rescan"), id: "maintenance-rescan") {
            navigation.refresh(paths)
            navigation.watch(paths)
        }
        .disabled(navigation.checking)
    }

    private var healthSummary: some View {
        let report = navigation.health
        let issues = report?.issues ?? []
        let counted = issues.filter { $0.collapsed != true }
        let state = healthState(report)
        return SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    StatusBadge(label: strings.maintenance(state.label), symbol: state.symbol, tone: state.tone)
                        .font(.headline)
                        .accessibilityIdentifier("maintenance-health-state")
                    Spacer(minLength: 0)
                    if let checkedAt = navigation.checkedAt {
                        Text(strings.maintenance("checkedAt", strings.timestamp(checkedAt)))
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                }
                if let report {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { severityCounts(counted) }
                        VStack(alignment: .leading, spacing: 5) { severityCounts(counted) }
                    }
                    let dates = coverageDates(report)
                    if !dates.isEmpty {
                        Text(dates.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(strings.maintenance(state.next))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier("maintenance-summary")
    }

    private func coverageDates(_ report: MaintenanceHealth) -> [String] {
        var dates: [String] = []
        if let through = report.lastFinalizedMarketDate ?? report.coverageThrough, !through.isEmpty {
            dates.append(strings.maintenance("coverageThrough", strings.civilDate(through)))
        }
        if let since = report.incompleteSince, !since.isEmpty {
            dates.append(strings.maintenance("incompleteSince", strings.civilDate(since)))
        }
        return dates
    }

    private func healthState(_ report: MaintenanceHealth?) -> (label: String, next: String, tone: ProductTone, symbol: String) {
        if navigation.scanFailed { return ("scanFailed", "scanFailed.detail", .warning, "exclamationmark.circle") }
        if navigation.active { return ("workRunning", "workRunning.detail", .neutral, "clock.arrow.circlepath") }
        if navigation.stale || navigation.checking || report == nil {
            return ("checking", "checking.detail", .neutral, "arrow.trianglehead.clockwise")
        }
        if let report, !report.healthy {
            if report.executableCount > 0 { return ("needsAttention", "needsAttention.repair", .warning, "exclamationmark.circle") }
            if report.prerequisiteCount > 0 { return ("needsAttention", "needsAttention.prerequisites", .warning, "exclamationmark.circle") }
            return ("needsAttention", "needsAttention.reported", .warning, "exclamationmark.circle")
        }
        let pending = report?.issues?.contains {
            ["history_pending", "valuation_provisional"].contains($0.kind) || $0.code == "daily_reference_pending"
        } == true
        if pending { return ("pending", "pending.detail", .neutral, "clock") }
        return ("healthy", "healthy.detail", .success, "checkmark.circle")
    }

    @ViewBuilder private func severityCounts(_ counted: [MaintenanceIssue]) -> some View {
        ForEach(Array(MaintenanceNavigation.Severity.allCases.dropFirst()), id: \.self) { severity in
            let count = counted.filter { $0.severity == severity.rawValue }.count
            Label(strings.maintenance("severityCount." + severity.rawValue, strings.count(count)),
                  systemImage: severitySymbol(severity.rawValue))
                .font(.caption).monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    private func healthTable(_ paths: LedgerPaths) -> some View {
        let sections = issueSections
        return MaintenancePageScroll(offset: $navigation.healthScrollOffset, accessibilityID: "maintenance-issues",
                                     pinnedViews: .sectionHeaders) {
            healthIntro(paths).padding(.bottom, 12).id(Self.healthIntroID)
            healthFilters.padding(.bottom, 9).id("maintenance-health-filters")
            if sections.isEmpty {
                emptyIssues(paths)
            } else {
                ForEach(sections, id: \.severity) { section in
                    Section {
                        ForEach(section.issues.enumerated(), id: \.element.id) { index, issue in
                            issueRow(issue).alternatingDataRow(index).id(issue.id)
                        }
                    } header: {
                        Text(strings.maintenance("severity." + section.severity))
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 11).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(nsColor: .controlBackgroundColor))
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            }
        }
    }

    private var healthFilters: some View {
        VStack(alignment: .leading, spacing: 9) {
            ResponsiveFormRows {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent(strings.maintenance("searchIssues")) {
                        TextField(strings.maintenance("searchIssues"), text: $navigation.healthQuery)
                            .labelsHidden().accessibilityIdentifier("maintenance-search")
                    }
                    FormPickerRow(title: strings.maintenance("severityFilter"), selection: $navigation.severity,
                                  options: MaintenanceNavigation.Severity.allCases, accessibilityID: "maintenance-severity") {
                        strings.maintenance("severity." + $0.rawValue)
                    }
                    if navigation.health?.issues?.contains(where: { $0.collapsed == true }) == true {
                        Toggle(strings.maintenance("showRelated"), isOn: $navigation.includeRelated)
                            .toggleStyle(.checkbox)
                            .accessibilityIdentifier("maintenance-show-related")
                    }
                }
            }
            if let range = navigation.healthDateRange {
                HStack {
                    Label(strings.assetPeriod(range), systemImage: "calendar")
                    Button(strings.catalog("catalog.inputClear")) { navigation.healthDateRange = nil }
                        .accessibilityIdentifier("maintenance-clear-health-range")
                }
                .font(.callout)
                .accessibilityIdentifier("maintenance-health-range")
            }
        }
    }

    @ViewBuilder private func emptyIssues(_ paths: LedgerPaths) -> some View {
        if navigation.scanFailed {
            ProductStateView(title: strings.maintenance("scanFailed"), symbol: "exclamationmark.triangle",
                             detail: strings.maintenance("scanFailed.detail"), titleID: "maintenance-scan-error") {
                Button(strings.text(.retry)) { navigation.refresh(paths) }
            }
        } else if navigation.checking && navigation.health == nil {
            ProgressView(strings.maintenance("checking")).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let filtered = navigation.severity != .all || !navigation.healthQuery.isEmpty || navigation.healthDateRange != nil
            ProductStateView(title: strings.maintenance(filtered ? "noMatchingIssues" : "noIssues"),
                             symbol: "magnifyingglass", detail: strings.maintenance(filtered ? "noMatchingIssues.detail" : "noIssues.detail"),
                             titleID: "maintenance-empty-issues") {}
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private struct IssueGroup {
        let severity: String
        let issues: [MaintenanceIssue]
    }

    private var issueSections: [IssueGroup] {
        let terms = navigation.healthQuery.split(whereSeparator: \.isWhitespace)
        let issues = navigation.health?.issues ?? []
        let visible = issues.filter { issue in
            guard navigation.includeRelated || issue.collapsed != true,
                  navigation.severity == .all || navigation.severity.rawValue == issue.severity else { return false }
            if let filter = navigation.healthDateRange, let first = issue.rangeStart,
               first > filter.to || (issue.rangeEnd ?? first) < filter.from { return false }
            let name = issueTitle(issue) + " " + issueKind(issue)
            return terms.allSatisfy { name.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive], locale: strings.locale) != nil }
        }
        return ["blocking", "warning", "info"].compactMap { severity in
            let grouped = visible.filter { $0.severity == severity }
            guard !grouped.isEmpty else { return nil }
            let actionable = grouped.filter { issueAction($0) != nil }
            let reported = grouped.filter { issueAction($0) == nil }
            return IssueGroup(severity: severity, issues: actionable + reported)
        }
    }

    private func issueRow(_ issue: MaintenanceIssue) -> some View {
        Button { sheet = .issue(issue) } label: {
            HStack(spacing: 10) {
                Image(systemName: severitySymbol(issue.severity))
                    .foregroundStyle(.secondary).frame(width: 16).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(issueTitle(issue)).font(.callout.weight(.medium))
                    if issueTitle(issue) != issueKind(issue) {
                        Text(issueKind(issue)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                if let dates = strings.maintenanceRange(issue.rangeStart, issue.rangeEnd) {
                    Text(dates).font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing).monospacedDigit()
                }
                Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .contentShape(.rect)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color(nsColor: .separatorColor).opacity(0.6)).frame(height: 1)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("maintenance-issue-" + issue.id)
    }

    private func issueTitle(_ issue: MaintenanceIssue) -> String {
        if let a = issue.currencyA, let b = issue.currencyB { return a + " / " + b }
        if let label = issue.label, !label.isEmpty, label != issue.targetKey,
           !["snapshots", "portfolio", "valuation"].contains(label) { return label }
        return issueKind(issue)
    }

    private func issueKind(_ issue: MaintenanceIssue) -> String {
        strings.maintenanceLabel("issue", issue.kind, fallback: "issue.generic")
    }

    private func issueInspector(_ issue: MaintenanceIssue) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(title: issueTitle(issue), subtitle: issueTitle(issue) == issueKind(issue) ? nil : issueKind(issue)) {}
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    StatusBadge(label: strings.maintenance("severity." + issue.severity),
                                symbol: severitySymbol(issue.severity), tone: issue.severity == "blocking" ? .warning : .neutral)
                    if let range = strings.maintenanceRange(issue.rangeStart, issue.rangeEnd) {
                        LabeledContent(strings.maintenance("affectedDates"), value: range)
                    }
                    if let next = issue.nextCheckAt {
                        LabeledContent(strings.maintenance("nextCheck"), value: strings.accountDate(next))
                    }
                    let explanation = maintenanceIssueReason(issue)
                    if let explanation, !explanation.isEmpty {
                        let message = reason(explanation)
                        if message != strings.maintenance("unspecified") {
                            Text(message).foregroundStyle(.secondary)
                        }
                    }
                    if issue.collapsed == true {
                        Text(strings.maintenance("relatedDetail")).foregroundStyle(.secondary)
                    } else if issueAction(issue) == nil && issue.kind != "fx_pending_publication" {
                        Text(strings.maintenance("noAutomaticRepair")).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
            .frame(maxHeight: 245)
            Divider()
            HStack {
                if let target = issue.marketTarget, issue.action != "manual_entry", issue.action != "instrument_editor",
                   !(target.selection.kind == "fx" && issue.action == "repair" && issue.executable) {
                    Button(strings.maintenance("viewMarket")) {
                        let range = issue.rangeStart.map { WealthHistoryRange(from: $0, to: issue.rangeEnd ?? $0) }
                        afterClosing { openMarketHistory(target, issue.label ?? "", range) }
                    }
                        .accessibilityIdentifier("maintenance-view-market")
                } else if let id = issue.accountId, issue.action != "account_value" {
                    Button(strings.text(.accounts)) { afterClosing { openAccount(id) } }
                        .accessibilityIdentifier("maintenance-open-account")
                }
                Spacer()
                Button(strings.catalog("catalog.cancel"), role: .cancel) { sheet = nil }
                    .keyboardShortcut(.cancelAction)
                if let action = issueAction(issue) {
                    Button(strings.maintenance(action)) { act(on: issue) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("maintenance-issue-action")
                }
            }
        }
        .padding(18)
        .frame(minWidth: 340, idealWidth: 505, maxWidth: 505)
    }

    private func issueAction(_ issue: MaintenanceIssue) -> String? {
        guard issue.collapsed != true else { return nil }
        switch issue.action {
        case "manual_entry" where issue.marketTarget != nil: return "manualEntry"
        case "instrument_editor" where issue.marketTarget != nil: return "sourceSettings"
        case "provider_settings": return "providerSettings"
        case "account_value" where issue.accountId != nil: return "accountValue"
        case "repair" where issue.executable:
            return issue.marketTarget?.selection.kind == "fx" ? "market.getFX" : "previewRepair"
        default: return nil
        }
    }

    private func act(on issue: MaintenanceIssue) {
        switch issue.action {
        case "manual_entry", "instrument_editor":
            if let target = issue.marketTarget { showMarket(target, focus: issue) }
        case "provider_settings": afterClosing(openMarketSettings)
        case "account_value":
            if let id = issue.accountId { afterClosing { recordAccountValue(id) } }
        case "repair":
            if let target = issue.marketTarget, target.selection.kind == "fx" {
                showMarket(target, focus: issue)
            } else if issue.kind.hasPrefix("snapshot_"), let start = issue.rangeStart {
                afterClosing { openReview(.snapshot(start, issue.rangeEnd ?? start)) }
            } else {
                afterClosing { openReview(.market(issue.marketTarget?.request ?? MarketSyncRequest(scope: "repair_all"))) }
            }
        default: break
        }
    }

    private func showMarket(_ target: MarketTarget, focus: MaintenanceIssue) {
        afterClosing {
            navigation.openMarketHistory(nil)
            navigation.marketFocus = focus
            navigation.marketTarget = target
            navigation.tab = .init(target: target)
        }
    }

    private func afterClosing(_ action: @escaping () -> Void) {
        pending = action
        sheet = nil
    }

    private func openReview(_ kind: ReviewKind) {
        notice = nil
        sheet = .review(UUID(), kind)
    }

    private func reviewSheet(_ paths: LedgerPaths, kind: ReviewKind) -> some View {
        MaintenanceReviewSheet(paths: paths, strings: strings, markets: navigation.catalog,
                               findings: navigation.stale ? [] : (navigation.health?.issues ?? []),
                               marketRequest: { if case let .market(request) = kind { return request }; return nil }(),
                               snapshotRange: { if case let .snapshot(start, end) = kind { return (start, end) }; return nil }(),
                               active: navigation.active, onClose: { sheet = nil },
                               onMarket: { result in
                                   navigation.accept(result, paths: paths)
                                   if result.conflict { notice = strings.maintenance("jobConflict") }
                                   afterClosing(showHealthProgress)
                               }, onSnapshot: { plan in
                                   navigation.startSnapshot(paths, plan: plan)
                                   afterClosing(showHealthProgress)
                               })
    }

    private func showHealthProgress() {
        navigation.healthScrollOffset = 0
        navigation.tab = .health
    }

    private func severitySymbol(_ severity: String) -> String {
        switch severity {
        case "blocking": "exclamationmark.octagon"
        case "warning": "exclamationmark.triangle"
        default: "info.circle"
        }
    }

    private func reason(_ code: String?) -> String { strings.maintenanceLabel("reason", code) }

    private func statusRow(_ label: String, tone: ProductTone, symbol: String) -> some View {
        StatusBadge(label: label, symbol: symbol, tone: tone).font(.callout)
    }

    @ViewBuilder private func progress(_ paths: LedgerPaths) -> some View {
        if let snapshot = navigation.snapshot, navigation.showSnapshotProgress || navigation.job == nil {
            snapshotProgress(snapshot, paths: paths)
        } else if let job = navigation.job {
            marketProgress(job, paths: paths)
        }
    }

    private func snapshotProgress(_ snapshot: MaintenanceNavigation.SnapshotRun, paths: LedgerPaths) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    jobBadge(snapshot.outcome, title: "snapshotWork")
                    Spacer()
                    if snapshot.running {
                        Button(strings.maintenance("stopAfterBatch")) { navigation.stopSnapshot() }
                            .disabled(snapshot.stopRequested)
                            .accessibilityIdentifier("maintenance-stop-snapshot")
                    } else if ["cancelled", "failed", "partial"].contains(snapshot.outcome) {
                        Button(strings.text(.retry)) {
                            if ["conflict", "not_found", "expired_market_data_review", "stale_market_data_review"].contains(snapshot.error ?? "") {
                                openReview(.snapshot(snapshot.plan.startDate, snapshot.plan.endDate))
                            } else {
                                navigation.retrySnapshot(paths)
                            }
                        }
                        .accessibilityIdentifier("maintenance-retry-snapshot")
                    }
                }
                if snapshot.running { ProgressView(value: Double(snapshot.checkedDays), total: Double(max(1, snapshot.plan.dayCount))) }
                Text(strings.maintenance("snapshotProgress", strings.count(snapshot.rebuilt), strings.count(snapshot.plan.dayCount),
                                         strings.count(max(0, snapshot.plan.dayCount - snapshot.checkedDays))))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                if snapshot.stopRequested && snapshot.running {
                    Text(strings.maintenance("stopping")).font(.caption).foregroundStyle(.secondary)
                }
                if let code = snapshot.error { Text(strings.maintenanceLabel("error", code, fallback: "snapshotFailed")) }
            }
        }
        .accessibilityIdentifier("maintenance-snapshot-progress")
    }

    private func marketProgress(_ job: MarketJob, paths: LedgerPaths) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    let title = job.scope.latestOnly == true ? "marketWork" : "repairAction"
                    jobBadge(job.waitingForValuation ? "valuationPending" : job.outcome, title: title)
                    Spacer()
                    if job.running {
                        Button(strings.maintenance("stop")) { navigation.cancelMarket(paths) }
                            .disabled(navigation.cancelling)
                            .accessibilityIdentifier("maintenance-cancel-job")
                    } else if !job.waitingForValuation && ["partial", "failed", "cancelled"].contains(job.outcome) {
                        Button(strings.text(.retry)) { openReview(.market(job.scope)) }
                            .accessibilityIdentifier("maintenance-retry-job")
                    }
                }
                if job.running {
                    if job.estimatedRequests > 0 {
                        ProgressView(value: Double(min(job.completedRequests, job.estimatedRequests)), total: Double(job.estimatedRequests))
                    } else { ProgressView().controlSize(.small) }
                }
                Text(strings.maintenance("requestProgress", strings.count(job.completedRequests), strings.count(job.estimatedRequests),
                                         strings.count(max(0, job.estimatedRequests - job.completedRequests))))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Text(job.scope.latestOnly == true || (job.snapshotDaysPlanned == 0 && job.snapshotDaysRebuilt == 0)
                     ? strings.maintenance("quoteTargetProgress", strings.count(job.completedTargets), strings.count(job.targetCount))
                     : strings.maintenance("targetProgress", strings.count(job.completedTargets), strings.count(job.targetCount),
                                           strings.count(job.snapshotDaysRebuilt), strings.count(job.snapshotDaysPlanned)))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                if let next = job.nextEligibilityAt {
                    Text(strings.maintenance("rateNext", strings.accountDate(next))).font(.caption).foregroundStyle(.secondary)
                }
                if navigation.progressUnavailable { progressReadError(paths) }
                if navigation.cancelFailed {
                    Label(strings.maintenance("cancelFailed"), systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                let reasons = (job.blockers ?? []) + (job.prerequisites ?? [])
                if let first = reasons.first {
                    Text(reason(first.reason)).font(.caption).foregroundStyle(.secondary)
                } else if let code = job.errorCode {
                    Text(strings.maintenanceLabel("error", code, fallback: "reviewFailed"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                let items = job.items ?? []
                if !reasons.isEmpty || !items.isEmpty {
                    Button(strings.maintenance("workDetails")) { showWork = true }
                        .accessibilityIdentifier("maintenance-work-details")
                        .popover(isPresented: $showWork) {
                            MarketWorkDetails(strings: strings, catalog: navigation.catalog, items: items, blockers: reasons)
                        }
                }
            }
        }
        .accessibilityIdentifier("maintenance-market-progress")
    }

    private func progressReadError(_ paths: LedgerPaths) -> some View {
        HStack {
            Label(strings.maintenance("progressReadFailed"), systemImage: "exclamationmark.circle")
                .foregroundStyle(.secondary)
            Button(strings.maintenance("progressUnavailable")) { navigation.watch(paths) }
                .disabled(navigation.readingProgress)
                .accessibilityIdentifier("maintenance-retry-progress")
        }
        .font(.caption)
    }

    private func jobBadge(_ outcome: String, title: String) -> some View {
        let tone: ProductTone = outcome == "succeeded" ? .success : (outcome == "running" ? .neutral : .warning)
        let name = strings.maintenanceLabel("outcome", outcome, fallback: "unspecified")
        return StatusBadge(label: strings.maintenance(title) + " · " + name,
                           symbol: outcome == "succeeded" ? "checkmark.circle" : "clock.arrow.circlepath", tone: tone)
            .font(.callout.weight(.semibold))
    }
}

private struct MaintenanceReviewSheet: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    let markets: MaintenanceCatalog?
    let findings: [MaintenanceIssue]
    let marketRequest: MarketSyncRequest?
    let snapshotRange: (start: String, end: String)?
    let active: Bool
    let onClose: () -> Void
    let onMarket: (MarketStart) -> Void
    let onSnapshot: (SnapshotReview) -> Void

    @State private var market: MarketReview?
    @State private var snapshot: SnapshotReview?
    @State private var confirmed = false
    @State private var loading = true
    @State private var confirming = false
    @State private var errorCode: String?
    @State private var refresh = 0

    private var canExecute: Bool {
        guard !loading, !confirming, errorCode == nil, !active else { return false }
        if let market {
            return market.reviewId != nil && (market.estimatedRequestCount > 0 || market.snapshotWorkEstimate > 0)
        }
        return snapshot?.chunks.isEmpty == false
    }

    var body: some View {
        let title = if snapshotRange != nil { "reviewSnapshots" }
            else if marketRequest?.latestOnly == true { "reviewTitle" }
            else { "reviewRepairTitle" }
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(title: strings.maintenance(title)) {}
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if loading {
                        ProgressView(strings.maintenance("preparing"))
                            .accessibilityIdentifier("maintenance-review-loading")
                    } else if let market {
                        marketPlan(market)
                    } else if let snapshot {
                        snapshotPlan(snapshot)
                    }
                    if let errorCode {
                        StatusBadge(label: strings.maintenanceLabel("error", errorCode, fallback: "reviewFailed"),
                                    symbol: "exclamationmark.circle", tone: .warning)
                            .accessibilityIdentifier("maintenance-review-error")
                    }
                    if active {
                        Text(strings.maintenance("jobConflict"))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 3)
            }
            .frame(minHeight: 100, idealHeight: 320, maxHeight: 390)
            .accessibilityIdentifier("maintenance-review-content")
            Divider()
            HStack {
                if errorCode != nil {
                    Button(strings.maintenance("reviewAgain")) { refresh += 1 }
                        .disabled(loading || confirming)
                        .accessibilityIdentifier("maintenance-review-again")
                }
                Spacer()
                Button(strings.catalog("catalog.cancel"), role: .cancel, action: onClose)
                    .disabled(confirming)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("maintenance-review-cancel")
                Button(strings.maintenance("runPlan"), action: confirm)
                    .disabled(!canExecute)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("maintenance-confirm-plan")
            }
            .controlSize(.regular)
        }
        .padding(18)
        .frame(minWidth: 350, idealWidth: 530, maxWidth: 530)
        .interactiveDismissDisabled(confirming)
        .task(id: refresh) { await prepare() }
        .onDisappear {
            guard !confirmed, let snapshot else { return }
            Task { try? await MaintenanceClient.discardSnapshot(paths, planId: snapshot.planId) }
        }
    }

    private func marketPlan(_ plan: MarketReview) -> some View {
        let blockers = planBlockers(plan)
        return VStack(alignment: .leading, spacing: 9) {
            if plan.estimatedRequestCount == 0 && plan.snapshotWorkEstimate == 0 {
                StatusBadge(label: strings.maintenance(blockers.isEmpty ? "noWork" : "blocked"),
                            symbol: blockers.isEmpty ? "info.circle" : "exclamationmark.circle",
                            tone: blockers.isEmpty ? .neutral : .warning)
                    .accessibilityIdentifier("maintenance-plan-blocked")
            } else if !blockers.isEmpty {
                StatusBadge(label: strings.maintenance("partialPlan"), symbol: "info.circle", tone: .warning)
                    .accessibilityIdentifier("maintenance-plan-partial")
            }
            LabeledContent(strings.maintenance("plannedRequests"), value: strings.count(plan.estimatedRequestCount))
            LabeledContent(strings.maintenance("plannedSnapshotDays"), value: strings.count(plan.snapshotWorkEstimate))
            if let expiry = plan.expiresAt {
                Text(strings.maintenance("reviewExpiry", strings.accountDate(expiry))).font(.caption).foregroundStyle(.secondary)
            }
            MarketWorkList(strings: strings, catalog: markets, items: plan.items ?? [], blockers: blockers)
        }
    }

    private func planBlockers(_ plan: MarketReview) -> [MarketBlocker] {
        var blockers = plan.unresolved ?? []
        guard plan.scope.latestOnly != true else { return blockers }
        var known = Set(blockers.map(\.targetKey))
        for issue in findings where issue.collapsed != true && issue.severity == "blocking" && !issue.executable {
            guard issueInScope(issue, plan.scope), known.insert(issue.targetKey).inserted else { continue }
            blockers.append(MarketBlocker(targetKey: issue.targetKey, code: issue.code ?? issue.kind,
                                          reason: maintenanceIssueReason(issue) ?? issue.kind, label: issue.label,
                                          startDate: issue.rangeStart, endDate: issue.rangeEnd))
        }
        return blockers
    }

    private func issueInScope(_ issue: MaintenanceIssue, _ scope: MarketSyncRequest) -> Bool {
        switch scope.scope {
        case "instrument": issue.instrumentId != nil && issue.instrumentId == scope.instrumentId
        case "fx":
            issue.currencyA != nil && issue.currencyB != nil &&
                Set([issue.currencyA, issue.currencyB]) == Set([scope.currencyA, scope.currencyB])
        case "repair_all": true
        default: false
        }
    }

    private func snapshotPlan(_ plan: SnapshotReview) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if let dates = strings.maintenanceRange(plan.startDate, plan.endDate) {
                LabeledContent(strings.maintenance("affectedDates"), value: dates)
            }
            LabeledContent(strings.maintenance("plannedSnapshotDays"), value: strings.count(plan.dayCount))
            LabeledContent(strings.maintenance("batchCount"), value: strings.count(plan.chunks.count))
            Text(strings.maintenance("snapshotLocal")).foregroundStyle(.secondary)
            Text(strings.maintenance("snapshotRescan")).foregroundStyle(.secondary)
        }
    }

    private func prepare() async {
        loading = true
        errorCode = nil
        market = nil
        if let snapshot {
            try? await MaintenanceClient.discardSnapshot(paths, planId: snapshot.planId)
        }
        snapshot = nil
        defer { loading = false }
        do {
            if let marketRequest {
                let result = try await MaintenanceClient.review(paths, marketRequest)
                if !Task.isCancelled { market = result }
            } else if let range = snapshotRange {
                let result = try await MaintenanceClient.reviewSnapshot(paths, start: range.start, end: range.end)
                if Task.isCancelled { try? await MaintenanceClient.discardSnapshot(paths, planId: result.planId) }
                else { snapshot = result }
            }
        } catch {
            guard !Task.isCancelled else { return }
            errorCode = maintenanceErrorCode(error)
        }
    }

    private func confirm() {
        guard canExecute else { return }
        if let snapshot {
            confirmed = true
            onSnapshot(snapshot)
        } else if let market {
            confirming = true
            Task {
                defer { confirming = false }
                do {
                    let result = try await MaintenanceClient.confirm(paths, market)
                    confirmed = true
                    onMarket(result)
                } catch { errorCode = maintenanceErrorCode(error) }
            }
        }
    }
}

struct MarketWorkDetails: View {
    let strings: AppLocalization
    let catalog: MaintenanceCatalog?
    let items: [MarketWork]
    let blockers: [MarketBlocker]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(strings.maintenance("jobDetailsTitle")).font(.headline)
            Divider()
            let list = MarketWorkList(strings: strings, catalog: catalog, items: items, blockers: blockers,
                                      measuresAllRows: true)
            if items.count + blockers.count > 4 {
                ScrollView { list.padding(.trailing, 8) }
                    .frame(height: 264)
                    .accessibilityIdentifier("maintenance-work-scroll")
            } else {
                list.fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(width: 390)
        .background(.background, in: .rect(cornerRadius: 20))
    }
}

private struct MarketWorkList: View {
    let strings: AppLocalization
    let catalog: MaintenanceCatalog?
    let items: [MarketWork]
    let blockers: [MarketBlocker]
    var measuresAllRows = false

    var body: some View {
        if measuresAllRows {
            // Measure both groups before scrolling so differently sized rows keep their positions.
            VStack(alignment: .leading, spacing: 0) { rows }
        } else {
            LazyVStack(alignment: .leading, spacing: 0) { rows }
        }
    }

    @ViewBuilder private var rows: some View {
        if !blockers.isEmpty {
            heading("jobIssues")
            ForEach(blockers.indices, id: \.self) { index in
                let blocker = blockers[index]
                row(title: blocker.label.flatMap { $0.isEmpty ? nil : $0 } ?? targetName(blocker.targetKey),
                    dates: strings.maintenanceRange(blocker.startDate, blocker.endDate),
                    detail: strings.maintenanceLabel("reason", blocker.reason),
                    status: nil, symbol: "exclamationmark.circle", tone: .warning)
                    .accessibilityIdentifier("maintenance-work-issue-\(index)")
            }
        }
        if !items.isEmpty {
            heading("jobItems").padding(.top, blockers.isEmpty ? 0 : 10)
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                let success = ["fetched", "rebuilt"].contains(item.status)
                let warning = ["failed", "blocked", "rate_limited"].contains(item.status)
                row(title: item.label.flatMap { $0.isEmpty ? nil : $0 } ?? targetName(item.targetKey),
                    dates: strings.maintenanceRange(item.startDate, item.endDate),
                    detail: item.detail.flatMap(itemExplanation),
                    status: strings.maintenanceLabel("item", item.status, fallback: "workItem"),
                    symbol: success ? "checkmark.circle" : warning ? "exclamationmark.circle" : "circle",
                    tone: success ? .success : warning ? .warning : .neutral)
                    .accessibilityIdentifier("maintenance-work-item-\(index)")
            }
        }
    }

    private func heading(_ key: String) -> some View {
        Text(strings.maintenance(key)).font(.caption.weight(.semibold))
            .foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            .padding(.bottom, 4)
    }

    private func row(title: String, dates: String?, detail: String?, status: String?,
                     symbol: String, tone: ProductTone) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if status == nil {
                    Image(systemName: symbol).foregroundStyle(.orange).accessibilityHidden(true)
                }
                Text(title).font(.callout.weight(.semibold))
                Spacer(minLength: 8)
                if let status {
                    StatusBadge(label: status, symbol: symbol, tone: tone).font(.caption)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            if let dates {
                Text(strings.maintenance("jobDates", dates)).monospacedDigit()
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) { Divider().accessibilityHidden(true) }
        .accessibilityElement(children: .combine)
    }

    private func itemExplanation(_ code: String) -> String? {
        for family in ["reason", "error"] {
            let key = "catalog.maintenance." + family + "." + code
            let value = strings.catalog(key)
            if value != key { return value }
        }
        return nil
    }

    private func targetName(_ key: String) -> String {
        if let match = items.first(where: { $0.targetKey == key })?.label, !match.isEmpty { return match }
        if let instrument = catalog?.instruments.first(where: { "instrument:" + $0.id == key }) { return instrument.name }
        if let pair = catalog?.fxPairs.first(where: {
            let code = $0.currencyA + ":" + $0.currencyB
            let slash = $0.currencyA + "/" + $0.currencyB
            return [code, slash, "fx:" + code, "fx:" + slash].contains(key)
        }) { return pair.currencyA + " / " + pair.currencyB }
        if key == "snapshots" { return strings.maintenance("snapshotWork") }
        return strings.maintenance("workItem")
    }
}
