import SwiftUI

extension AppLocalization {
    func checks(_ key: String, _ arguments: String...) -> String {
        let template = catalog("catalog.tasks." + key)
        return arguments.isEmpty ? template : String(format: template, locale: locale, arguments: arguments)
    }
}

enum ChecksSection: String, CaseIterable {
    case reconciliation, review, upcoming
}

enum UpcomingFilter: String, CaseIterable {
    case all, attention, scheduled, eligible, checks
}

enum SessionFilter: String, CaseIterable {
    case all, inProgress = "in_progress", paused, completed
}

struct ChecksRoute: Equatable {
    var section = ChecksSection.reconciliation
    var accountID: String? = nil
    var sessionID: String? = nil
    var upcomingFilter = UpcomingFilter.all
}

extension Notification.Name {
    static let taskChecksChanged = Notification.Name("taskChecksChanged")
}

struct UpcomingItems: Decodable, Sendable {
    let asOf, localDate, timezone, windowStartOn, windowEndOn, completeness: String
    let scopeWarnings: [String]
    let counts: Counts
    let items: [Item]
    let dataChecks: [DataCheck]

    struct Counts: Decodable, Sendable {
        let attention, scheduled, eligible, dataChecks: Int
    }

    struct Target: Decodable, Sendable, Hashable {
        let kind: String
        let productId: String?
    }

    struct Item: Decodable, Sendable, Identifiable {
        let id, occurrenceKey, displayName, accountId, kind, phase, group, receiptBasis, amountRole, amountStatus: String
        let accountName, productId, maturityOn, eligibilityOn, estimatedReceiptOn, sortOn: String?
        let daysFromToday: Int?
        let amount: Money?
        let reasonCodes, assumptions: [String]
        let primaryTarget: Target
        let targets: [Target]
    }

    struct DataCheck: Decodable, Sendable, Identifiable {
        let id, displayName, category: String
        let productId, anchorOn, relatedActionId: String?
        let reasonCodes: [String]
        let target: Target
        let targets: [Target]
    }
}

struct ReviewAlertPage: Decodable, Sendable {
    let items: [Item]?
    let nextCursor, publishedOn: String?
    let projectionStatus: String
    let summary: Summary

    struct Summary: Decodable, Sendable {
        let actionableRules, matchedGroups: Int
    }

    struct Item: Decodable, Sendable, Identifiable {
        let instrumentId, displayName, instrumentType, currency, status: String
        let rules: [ReviewAlertRule]?
        var id: String { instrumentId }
    }
}

enum ChecksClient {
    struct Empty: Encodable, Sendable {}
    struct AlertRequest: Encodable, Sendable {
        struct Filter: Encodable, Equatable, Sendable {
            var status = "unignored"
            var instrumentType = ""
            var query = ""
        }
        var filter = Filter()
        var cursor = ""
        var pageSize = 25
    }

    static func sessions(_ paths: LedgerPaths) async throws -> [ReconciliationSession] {
        try await AccountService.call(paths, .reconciliation, "list_all", Empty())
    }

    static func upcoming(_ paths: LedgerPaths) async throws -> UpcomingItems {
        try await AccountService.call(paths, .tasks, "upcoming", Empty())
    }

    static func reviewAlerts(_ paths: LedgerPaths, _ request: AlertRequest = .init()) async throws -> ReviewAlertPage {
        try await AccountService.call(paths, .tasks, "review_alerts", request)
    }
}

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
    @Published var sessionFilter = SessionFilter.all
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

    var openCount: Int? {
        sessions.value?.filter { $0.status == "in_progress" || $0.status == "paused" }.count
    }

    var sidebarCount: Int? {
        guard let review = reviews.value?.summary.actionableRules, let attention = upcoming.value?.counts.attention
        else { return nil }
        return review + attention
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
        self.paths = paths
        route = .init()
        sessionFilter = .all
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
        case .upcoming: read(section, \.upcoming) { try await ChecksClient.upcoming(paths) }
        }
    }

    func evaluateReviews(strings: AppLocalization) {
        guard let paths, !reviewing else { return }
        reviewing = true
        reviewIssue = nil
        Task {
            defer { reviewing = false }
            do {
                let _: ReviewClient.Result = try await ReviewClient.send(paths, "reconcile", ChecksClient.Empty())
                refresh(.review)
            } catch {
                reviewIssue = AccountService.error(error, strings: strings)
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

struct TasksChecksScreen: View {
    let paths: LedgerPaths?
    let strings: AppLocalization
    @ObservedObject var navigation: ChecksNavigation
    let visit: (ChecksRoute) -> Void
    let openLedger: (String, String) -> Void
    let openInstrument: (String) -> Void
    let openReturns: (String) -> Void
    let openMaintenance: (String?) -> Void
    @State private var createSession = false
    @State private var reviewSheet: ReviewSheetRoute?
    @State private var reviewFiltersOpen = false
    @State private var reviewFilterDraft = ChecksClient.AlertRequest.Filter()
    @FocusState private var reviewSearchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GlassSegmentedPicker(title: strings.text(.tasks), selection: section,
                                 options: ChecksSection.allCases, accessibilityID: "tasks-sections") { option in
                let title = strings.checks(option.rawValue)
                guard let count = navigation.count(option), count > 0 else { return title }
                return strings.checks("withCount", title, strings.count(count))
            }
            if navigation.allClear {
                Label(strings.checks("allClear"), systemImage: "checkmark.circle")
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("tasks-all-clear")
            }
            if let paths {
                switch navigation.route.section {
                case .reconciliation:
                    ChecksReconciliation(paths: paths, strings: strings, navigation: navigation,
                                         visit: visit, openLedger: openLedger)
                case .review:
                    ChecksReview(paths: paths, strings: strings, navigation: navigation,
                                 detailBack: detailBack, openInstrument: openInstrument, openReturns: openReturns)
                case .upcoming:
                    ChecksUpcoming(paths: paths, strings: strings, navigation: navigation,
                                   openMaintenance: openMaintenance)
                }
            } else {
                ProductStateView(title: strings.text(.ledgerUnconfigured), symbol: "folder",
                                 detail: strings.text(.ledgerUnconfiguredDetail)) {}
            }
        }
        .padding(MainPageLayout.inset)
        .mainPage(strings: strings, back: detailBack, filters: filters, clearFilters: clearFilter) {
            if navigation.route.section == .reconciliation, let paths {
                Button {
                    createSession = true
                } label: {
                    PageActionLabel(title: strings.reconciliation("start"), symbol: "plus", iconOnly: true)
                }
                .disabled(navigation.sessions.value == nil)
                .accessibilityIdentifier("tasks-reconciliation-start")
                .sheet(isPresented: $createSession) {
                    ChecksReconciliationStart(paths: paths, strings: strings, sessions: navigation.sessions.value ?? []) { session in
                        var route = navigation.route
                        route.sessionID = session.id
                        route.accountID = nil
                        visit(route)
                    }
                }
            }
            if navigation.route.section == .review {
                reviewFilterButton
                PageActionMenu(title: strings.checks("review"), symbol: "ellipsis", iconOnly: true) {
                    ForEach(ReviewSheetRoute.allCases) { destination in
                        Button(strings.review(destination.rawValue)) { reviewSheet = destination }
                    }
                }
                .accessibilityIdentifier("tasks-review-actions")
            }
            PageRefreshButton(title: strings.checks("refresh"), id: "tasks-refresh") {
                if navigation.route.section == .review {
                    navigation.evaluateReviews(strings: strings)
                } else {
                    navigation.refresh(navigation.route.section)
                }
            }
            .disabled(paths == nil || navigation.reviewing)
        }
        .sheet(item: $reviewSheet) { route in
            if let paths {
                ReviewManagementSheet(paths: paths, strings: strings, route: route) { navigation.refresh(.review) }
            }
        }
    }

    private var detailBack: PageBackAction? {
        let width = ListDetailLayout.workspace.splitWidth + 2 * MainPageLayout.inset
        let title = strings.catalog("catalog.closeDetail")
        switch navigation.route.section {
        case .reconciliation where navigation.route.sessionID != nil:
            return PageBackAction(title: strings.reconciliation("history"), id: "tasks-session-back",
                                  replacesPageActions: true) {
                var route = navigation.route
                route.sessionID = nil
                visit(route)
            }
        case .review where navigation.reviewSelection != nil:
            return PageBackAction(title: title, id: "review-detail-back", belowWidth: width,
                                  closesOnEscape: true, replacesPageActions: true, splitCloseID: "review-detail-close") {
                navigation.reviewSelection = nil
            }
        default:
            return nil
        }
    }

    private var section: Binding<ChecksSection> {
        Binding(get: { navigation.route.section }, set: { newValue in
            guard newValue != navigation.route.section else { return }
            visit(ChecksRoute(section: newValue))
        })
    }

    private var filters: [AppliedPageFilter] {
        switch navigation.route.section {
        case .reconciliation where navigation.sessionFilter != .all:
            [.init(id: "task-session-status", label: strings.checks("status"),
                   value: strings.reconciliation("status." + navigation.sessionFilter.rawValue), remove: clearFilter)]
        case .upcoming where navigation.route.upcomingFilter != .all:
            [.init(id: "task-upcoming-group", label: strings.checks("upcoming"),
                   value: strings.checks("group." + navigation.route.upcomingFilter.rawValue), remove: clearFilter)]
        case .review:
            reviewChips
        default: []
        }
    }

    private func clearFilter() {
        switch navigation.route.section {
        case .reconciliation: navigation.sessionFilter = .all; navigation.sessionPage = 0
        case .upcoming:
            navigation.route.upcomingFilter = .all
            navigation.upcomingLimit = 12
            navigation.upcomingScrollID = nil
        case .review: navigation.reviewFilter = .init(); navigation.reviewCursors = [""]
        }
    }

    private var reviewFilterButton: some View {
        PageFilterButton(strings: strings, count: reviewChips.count, id: "tasks-review-filters") {
            reviewFilterDraft = navigation.reviewFilter
            reviewFiltersOpen = true
        }
        .disabled(paths == nil)
        .popover(isPresented: $reviewFiltersOpen, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 11) {
                TextField(strings.review("search"), text: $reviewFilterDraft.query)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("review-search")
                    .focused($reviewSearchFocused)
                    .onSubmit(applyReviewFilters)
                ResponsiveFormRows {
                    VStack(alignment: .leading, spacing: 9) {
                        FormPickerRow(title: strings.review("statusFilter"), selection: $reviewFilterDraft.status,
                                      options: ["unignored", "all", "pending", "acknowledged", "ignored",
                                                "unknown", "confirming", "paused", "coverage"],
                                      accessibilityID: "review-status") { strings.review("status." + $0) }
                        FormPickerRow(title: strings.review("typeFilter"), selection: $reviewFilterDraft.instrumentType,
                                      options: ["", "stock", "etf", "mutual_fund", "bank_investment_product",
                                                "bond", "precious_metal", "crypto", "other"],
                                      accessibilityID: "review-instrument-type", optionImage: DirectoryIcons.instrumentTypeMenuImage) {
                            $0.isEmpty ? strings.review("allTypes") : strings.review("types." + $0)
                        }
                    }
                }
                Divider()
                PageFilterFormActions(strings: strings, cancel: { reviewFiltersOpen = false }, apply: applyReviewFilters)
            }
            .padding(14)
            .frame(width: 270)
            .defaultFocus($reviewSearchFocused, true)
        }
    }

    private func applyReviewFilters() {
        var filter = reviewFilterDraft
        filter.query = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
        navigation.reviewFilter = filter
        reviewFiltersOpen = false
    }

    private var reviewChips: [AppliedPageFilter] {
        let filter = navigation.reviewFilter
        var chips: [AppliedPageFilter] = []
        if filter.status != "unignored" {
            chips.append(.init(id: "review-status", label: strings.review("statusFilter"),
                               value: strings.review("status." + filter.status)) { navigation.reviewFilter.status = "unignored" })
        }
        if !filter.instrumentType.isEmpty {
            chips.append(.init(id: "review-type", label: strings.review("typeFilter"),
                               value: strings.review("types." + filter.instrumentType)) { navigation.reviewFilter.instrumentType = "" })
        }
        if !filter.query.isEmpty {
            chips.append(.init(id: "review-search", label: strings.review("search"), value: filter.query) { navigation.reviewFilter.query = "" })
        }
        return chips
    }

}

struct ChecksReadPanel<Value, Content: View>: View {
    let read: ChecksRead<Value>
    let strings: AppLocalization
    let retry: () -> Void
    var scrollID: Binding<String?>? = nil
    @ViewBuilder let content: (Value) -> Content

    var body: some View {
        if let scrollID {
            scroll.scrollPosition(id: scrollID, anchor: .top)
        } else {
            scroll
        }
    }

    private var scroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                switch read {
                case .failed(let old):
                    Label(strings.checks(old == nil ? "loadFailed" : "stale"), systemImage: "exclamationmark.circle")
                    Button(strings.text(.retry), action: retry)
                case .idle, .loading:
                    ProgressView(strings.text(.ledgerLoading)).controlSize(.small)
                case .ready: EmptyView()
                }
                if let value = read.value { content(value) }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.vertical, 2)
            .scrollTargetLayout(isEnabled: scrollID != nil)
        }
    }
}
