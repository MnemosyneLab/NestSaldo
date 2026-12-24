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
                .padding(.vertical, MainPageLayout.inset)
                .mainPageColumn()
        }
        .scrollPosition($viewport)
        .onPixelScroll($viewport) { observation in
            switch observation {
            case .user(let value):
                measuredOffset = value
                correctedAfterLayout = false
                offset = value
            case .layout(let previous, let value):
                measuredOffset = value
                if !correctedAfterLayout, abs(previous - offset) < 0.5, abs(value - offset) >= 0.5 {
                    // A lazy stack can correct its estimated size after restoration.
                    correctedAfterLayout = true
                    viewport.scrollTo(y: offset)
                }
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

struct MaintenanceScreen: View {
    let paths: LedgerPaths?
    let strings: AppLocalization
    @ObservedObject var navigation: MaintenanceNavigation
    @ObservedObject var operations: MaintenanceOperations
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
        case rebuild
        case issue(MaintenanceIssue)
        case review(UUID, ReviewKind)

        var id: String {
            switch self {
            case .rebuild: "rebuild"
            case let .issue(issue): issue.id
            case let .review(id, _): id.uuidString
            }
        }
    }

    @Environment(\.themePalette) private var palette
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
                .task(id: paths) { operations.enter(paths) }
                .onChange(of: navigation.marketTarget) { _, target in
                    if target == nil { navigation.marketFocus = nil }
                }
                .onLedgerInvalidation(paths, scope: .maintenance) { operations.health.refresh(paths) }
                .sheet(item: $sheet, onDismiss: {
                    let action = pending
                    pending = nil
                    action?()
                }) { current in
                    switch current {
                    case .rebuild:
                        MaintenanceRebuildSheet(paths: paths, strings: strings, active: operations.active,
                                                onClose: { sheet = nil }, onRebuilt: {
                                                    operations.health.refresh(paths)
                                                    onMarketChanged()
                                                })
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
        .mainPage(strings: strings, filters: healthAppliedFilters, clearFilters: clearHealthFilters,
                  hasActions: paths != nil) {
            if let paths { pageActions(paths) }
        }
    }

    private var healthAppliedFilters: [AppliedPageFilter] {
        guard navigation.tab == .health, let range = navigation.healthDateRange else { return [] }
        return [.init(id: "maintenance-health-range", label: strings.maintenance("affectedDates"),
                      value: strings.assetPeriod(range)) { navigation.healthDateRange = nil }]
    }

    private func clearHealthFilters() {
        navigation.healthDateRange = nil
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
            if operations.market.job != nil || operations.snapshots.run != nil {
                progress(paths)
            }
            if operations.market.progressUnavailable && (operations.market.job == nil || operations.showSnapshotProgress) {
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
            operations.health.refresh(paths)
            onMarketChanged()
        }
        let onReview: (MarketSyncRequest) -> Void = { openReview(.market($0)) }
        if let history = navigation.visibleMarketHistory {
            VStack(alignment: .leading, spacing: 12) {
                tabPicker
                    .padding(.top, MainPageLayout.inset)
                    .mainPageColumn()
                if operations.market.progressUnavailable {
                    progressReadError(paths)
                        .mainPageColumn()
                }
                let visit = navigation.marketHistoryVisit
                if let catalog = operations.health.catalog {
                    MarketQuoteInspector(paths: paths, catalog: catalog, target: history.target, strings: strings,
                                         focus: nil, startsManual: false, initialHistory: history,
                                         onCloseHistory: { navigation.openMarketHistory(nil) },
                                         onHistoryChange: { navigation.updateMarketHistory($0, visit: visit) },
                                         onSaved: onSaved, onReview: onReview)
                        .id(visit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    VStack(spacing: 10) {
                        if operations.health.catalogFailed {
                            Label(strings.maintenance("market.failed"), systemImage: "exclamationmark.triangle")
                            Button(strings.text(.retry)) { operations.health.refresh(paths) }
                        } else {
                            ProgressView(strings.maintenance("market.loading"))
                        }
                        Button(strings.maintenance("market.done")) { navigation.openMarketHistory(nil) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .mainPageColumn()
                }
            }
        } else {
            let showsFX = navigation.tab == .fx
            let list = showsFX ? $navigation.fxList : $navigation.instrumentList
            MaintenanceQuotes(catalog: operations.health.catalog, loading: operations.health.readingCatalog, failed: operations.health.catalogFailed,
                              paths: paths, strings: strings, showsFX: showsFX, query: list.query, scrollOffset: list.scrollOffset,
                              selection: $navigation.marketTarget, manualPrefill: navigation.marketFocus,
                              onRefresh: { operations.health.refresh(paths) }, onReview: onReview, onSaved: onSaved) {
                tabPicker
                if operations.market.progressUnavailable { progressReadError(paths) }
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
            Divider()
            Button(strings.maintenance("rebuildAll")) { sheet = .rebuild }
                .disabled(operations.active)
                .accessibilityIdentifier("maintenance-review-rebuild")
        }
        .accessibilityIdentifier("maintenance-actions")
        PageRefreshButton(title: strings.maintenance("rescan"), id: "maintenance-rescan") {
            operations.health.refresh(paths)
            operations.watch(paths)
        }
        .disabled(operations.health.checking)
    }

    private var healthSummary: some View {
        let report = operations.health.report
        let issues = report?.issues ?? []
        let counted = issues.filter { $0.collapsed != true }
        let state = healthState(report)
        return SectionPanel(style: .prominent) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    StatusBadge(label: strings.maintenance(state.label), symbol: state.symbol, tone: state.tone)
                        .font(.headline)
                        .accessibilityIdentifier("maintenance-health-state")
                    Spacer(minLength: 0)
                    if let checkedAt = operations.health.checkedAt {
                        Text(strings.maintenance("checkedAt", strings.timestamp(checkedAt)))
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                }
                Text(strings.maintenance(state.next))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
        if operations.health.scanFailed { return ("scanFailed", "scanFailed.detail", .warning, "exclamationmark.circle") }
        if operations.active { return ("workRunning", "workRunning.detail", .neutral, "clock.arrow.circlepath") }
        if operations.health.stale || operations.health.checking || report == nil {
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
            StatusBadge(label: strings.maintenance("severityCount." + severity.rawValue, strings.count(count)),
                        symbol: severitySymbol(severity.rawValue), tone: severityTone(severity.rawValue))
                .font(.caption).monospacedDigit()
        }
    }

    private func healthTable(_ paths: LedgerPaths) -> some View {
        let sections = issueSections
        return MaintenancePageScroll(offset: $navigation.healthScrollOffset, accessibilityID: "maintenance-issues") {
            healthIntro(paths).padding(.bottom, 12).id(Self.healthIntroID)
            healthFilters.padding(.bottom, 9).id("maintenance-health-filters")
            if sections.isEmpty {
                emptyIssues(paths)
            } else {
                ForEach(sections, id: \.severity) { section in
                    GroupedSectionCard {
                        HStack(spacing: 8) {
                            Label(strings.maintenance("severity." + section.severity),
                                  systemImage: severitySymbol(section.severity))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.textTone(severityTone(section.severity)))
                            Spacer(minLength: 8)
                            Text(strings.count(section.issues.count))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityAddTraits(.isHeader)
                    } content: {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(section.issues.enumerated(), id: \.element.id) { index, issue in
                                issueRow(issue)
                                    .interactiveRow(cornerRadius: 6)
                                    .alternatingDataRow(index, showsDivider: index < section.issues.count - 1)
                                    .padding(.vertical, 1)
                                    .id(issue.id)
                            }
                        }
                    }
                    .padding(.bottom, 8)
                }
            }
        }
    }

    private var healthFilters: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                healthSearch.frame(minWidth: 180, maxWidth: 280)
                healthSeverity
                Spacer(minLength: 4)
                healthRelatedToggle
            }
            VStack(alignment: .leading, spacing: 8) {
                healthSearch
                healthSeverity
                healthRelatedToggle
            }
        }
    }

    private var healthSearch: some View {
        InlineSearchField(placeholder: strings.maintenance("searchIssues"), text: $navigation.healthQuery,
                          clearLabel: strings.catalog("catalog.clear"), accessibilityID: "maintenance-search")
    }

    private var healthSeverity: some View {
        GlassSegmentedPicker(title: strings.maintenance("severityFilter"), selection: $navigation.severity,
                             options: MaintenanceNavigation.Severity.allCases, accessibilityID: "maintenance-severity") {
            strings.maintenance("severity." + $0.rawValue)
        }
    }

    @ViewBuilder private var healthRelatedToggle: some View {
        if operations.health.report?.issues?.contains(where: { $0.collapsed == true }) == true {
            Toggle(strings.maintenance("showRelated"), isOn: $navigation.includeRelated)
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .accessibilityIdentifier("maintenance-show-related")
        }
    }

    @ViewBuilder private func emptyIssues(_ paths: LedgerPaths) -> some View {
        if operations.health.scanFailed {
            ProductStateView(title: strings.maintenance("scanFailed"), symbol: "exclamationmark.triangle",
                             detail: strings.maintenance("scanFailed.detail"), titleID: "maintenance-scan-error") {
                Button(strings.text(.retry)) { operations.health.refresh(paths) }
            }
        } else if operations.health.checking && operations.health.report == nil {
            ProgressView(strings.maintenance("checking")).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let filtered = navigation.severity != .all || !navigation.healthQuery.isEmpty || navigation.healthDateRange != nil
            ProductStateView(title: strings.maintenance(filtered ? "noMatchingIssues" : "noIssues"),
                             symbol: filtered ? "magnifyingglass" : "checkmark.seal",
                             detail: strings.maintenance(filtered ? "noMatchingIssues.detail" : "noIssues.detail"),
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
        let issues = operations.health.report?.issues ?? []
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
                    .foregroundStyle(palette.textTone(severityTone(issue.severity)))
                    .frame(width: 16).accessibilityHidden(true)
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
        let action = issueAction(issue)
        return EditorSheet(title: issueTitle(issue), issueField: Optional<String>.none, busy: false, dismissLocked: false,
                           preferredWidth: 505, scrollHeight: 280) {
            VStack(alignment: .leading, spacing: 11) {
                if issueTitle(issue) != issueKind(issue) {
                    Text(issueKind(issue)).font(.callout).foregroundStyle(.secondary)
                }
                StatusBadge(label: strings.maintenance("severity." + issue.severity),
                            symbol: severitySymbol(issue.severity), tone: severityTone(issue.severity))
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
                } else if action == nil && issue.kind != "fx_pending_publication" {
                    Text(strings.maintenance("noAutomaticRepair")).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        } banner: {
            EmptyView()
        } footer: {
            HStack {
                Button(strings.catalog(action == nil ? "catalog.ledger.done" : "catalog.cancel"), role: .cancel) { sheet = nil }
                    .keyboardShortcut(.cancelAction)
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
                if let action {
                    Button(strings.maintenance(action)) { act(on: issue) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("maintenance-issue-action")
                }
            }
        }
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
        MaintenanceReviewSheet(paths: paths, strings: strings, markets: operations.health.catalog,
                               findings: operations.health.stale ? [] : (operations.health.report?.issues ?? []),
                               marketRequest: { if case let .market(request) = kind { return request }; return nil }(),
                               snapshotRange: { if case let .snapshot(start, end) = kind { return (start, end) }; return nil }(),
                               active: operations.active, onIssue: act(on:), onClose: { sheet = nil },
                               onMarket: { result in
                                   operations.accept(result, paths: paths)
                                   if result.conflict { notice = strings.maintenance("jobConflict") }
                                   afterClosing(showHealthProgress)
                               }, onSnapshot: { plan in
                                   operations.startSnapshot(paths, plan: plan)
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

    private func severityTone(_ severity: String) -> ProductTone {
        switch severity {
        case "blocking": .loss
        case "warning": .warning
        default: .neutral
        }
    }

    private func reason(_ code: String?) -> String { strings.maintenanceLabel("reason", code) }

    private func statusRow(_ label: String, tone: ProductTone, symbol: String) -> some View {
        StatusBadge(label: label, symbol: symbol, tone: tone).font(.callout)
    }

    @ViewBuilder private func progress(_ paths: LedgerPaths) -> some View {
        if let snapshot = operations.snapshots.run, operations.showSnapshotProgress || operations.market.job == nil {
            snapshotProgress(snapshot, paths: paths)
        } else if let job = operations.market.job {
            marketProgress(job, paths: paths)
        }
    }

    private func snapshotProgress(_ snapshot: SnapshotRunController.Run, paths: LedgerPaths) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    jobBadge(snapshot.outcome, title: "snapshotWork")
                    Spacer()
                    if snapshot.running {
                        Button(strings.maintenance("stopAfterBatch")) { operations.snapshots.stopAfterChunk() }
                            .disabled(snapshot.stopRequested)
                            .accessibilityIdentifier("maintenance-stop-snapshot")
                    } else if ["cancelled", "failed", "partial"].contains(snapshot.outcome) {
                        Button(strings.text(.retry)) {
                            if snapshot.needsFreshReview {
                                openReview(.snapshot(snapshot.plan.startDate, snapshot.plan.endDate))
                            } else {
                                operations.retrySnapshot(paths)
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
                        Button(strings.maintenance("stop")) { operations.cancelMarket(paths) }
                            .disabled(operations.market.cancelling)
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
                if operations.market.progressUnavailable { progressReadError(paths) }
                if operations.market.cancelFailed {
                    Label(strings.maintenance("cancelFailed"), systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(palette.textTone(.loss))
                }
                if let first = job.firstBlockerReason ?? job.blockers?.first?.reason ?? job.prerequisites?.first?.reason {
                    Text(reason(first)).font(.caption).foregroundStyle(.secondary)
                } else if let code = job.errorCode {
                    Text(strings.maintenanceLabel("error", code, fallback: "reviewFailed"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if job.hasEvidence {
                    Button(strings.maintenance("workDetails")) { showWork = true }
                        .accessibilityIdentifier("maintenance-work-details")
                        .popover(isPresented: $showWork) {
                            MarketJobEvidence(paths: paths, strings: strings, catalog: operations.health.catalog, job: job)
                                .id(job.jobId)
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
            Button(strings.maintenance("progressUnavailable")) { operations.watch(paths) }
                .disabled(operations.market.readingProgress)
                .accessibilityIdentifier("maintenance-retry-progress")
        }
        .font(.caption)
    }

    private func jobBadge(_ outcome: String, title: String) -> some View {
        let tone: ProductTone = switch outcome {
        case "succeeded": .success
        case "failed": .loss
        case "running": .neutral
        default: .warning
        }
        let symbol = switch outcome {
        case "succeeded": "checkmark.circle"
        case "failed": "xmark.circle"
        default: "clock.arrow.circlepath"
        }
        let name = strings.maintenanceLabel("outcome", outcome, fallback: "unspecified")
        return StatusBadge(label: strings.maintenance(title) + " · " + name,
                           symbol: symbol, tone: tone)
            .font(.callout.weight(.semibold))
    }
}

private struct MarketJobEvidence: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    let catalog: MaintenanceCatalog?
    let job: MarketJob
    @State private var snapshot: MarketJob?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        Group {
            if failed && job.progressOnly {
                VStack(spacing: 8) {
                    Text(strings.maintenance("progressReadFailed"))
                    Button(strings.text(.retry)) { retry += 1 }
                }
                .padding(16)
            } else if let full = job.progressOnly ? snapshot : job {
                MarketWorkDetails(strings: strings, catalog: catalog, items: full.items ?? [],
                                  blockers: (full.blockers ?? []) + (full.prerequisites ?? []))
            } else {
                ProgressView().padding(16)
            }
        }
        .task(id: "\(job.sequence):\(retry)") {
            guard job.progressOnly, (snapshot?.sequence ?? -1) < job.sequence else { return }
            failed = false
            do {
                guard let full = try await MaintenanceClient.job(paths, id: job.jobId) else {
                    throw LedgerFailure.invalidResponse
                }
                try Task.checkCancellation()
                snapshot = full
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
