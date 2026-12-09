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
            if let paths {
                switch navigation.route.section {
                case .reconciliation:
                    ChecksReconciliation(paths: paths, strings: strings, navigation: navigation,
                                         visit: visit, openLedger: openLedger)
                case .review:
                    ChecksReview(paths: paths, strings: strings, navigation: navigation,
                                 openInstrument: openInstrument, openReturns: openReturns)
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
                PageActionMenu(title: strings.review("rules"), symbol: "slider.horizontal.3") {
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
            FilterPopover(strings: strings, width: 270,
                          cancel: { reviewFiltersOpen = false }, apply: applyReviewFilters) {
                InlineSearchField(placeholder: strings.review("search"), text: $reviewFilterDraft.query,
                                  clearLabel: strings.catalog("catalog.clear"), accessibilityID: "review-search")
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
            }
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
                    if old == nil {
                        ProductStateView(title: strings.checks("loadFailed"), symbol: "exclamationmark.triangle", detail: "") {
                            Button(strings.text(.retry), action: retry)
                        }
                    } else {
                        HStack(spacing: 8) {
                            StatusBadge(label: strings.checks("stale"), symbol: "exclamationmark.circle", tone: .warning)
                                .font(.caption)
                            Button(strings.text(.retry), action: retry)
                                .controlSize(.small)
                        }
                    }
                case .idle, .loading:
                    if read.value == nil {
                        ProgressView(strings.text(.ledgerLoading))
                            .frame(maxWidth: .infinity, minHeight: 160)
                    } else {
                        ProgressView(strings.text(.ledgerLoading)).controlSize(.small)
                    }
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
