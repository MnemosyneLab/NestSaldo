import SwiftUI

private extension MarketReview {
    var hasWork: Bool { estimatedRequestCount > 0 || snapshotWorkEstimate > 0 }
}

struct MaintenanceReviewSheet: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    let markets: MaintenanceCatalog?
    let findings: [MaintenanceIssue]
    let marketRequest: MarketSyncRequest?
    let snapshotRange: (start: String, end: String)?
    let active: Bool
    let onIssue: (MaintenanceIssue) -> Void
    let onClose: () -> Void
    let onMarket: (MarketStart) -> Void
    let onSnapshot: (SnapshotReview) -> Void

    @AccessibilityFocusState private var errorFocused: Bool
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
            return market.reviewId != nil && market.hasWork
        }
        return snapshot?.chunks.isEmpty == false
    }

    var body: some View {
        let title = if snapshotRange != nil { "reviewSnapshots" }
            else if marketRequest?.latestOnly == true { "reviewTitle" }
            else { "reviewRepairTitle" }
        EditorSheet(title: strings.maintenance(title), issueField: errorCode != nil ? "error" : nil,
                    busy: confirming, dismissLocked: confirming, preferredWidth: 530, scrollHeight: 380) {
            VStack(alignment: .leading, spacing: 10) {
                if loading {
                    ProgressView(strings.maintenance("preparing"))
                        .accessibilityIdentifier("maintenance-review-loading")
                } else if let market {
                    marketPlan(market)
                } else if let snapshot {
                    snapshotPlan(snapshot)
                }
                if active {
                    StatusBadge(label: strings.maintenance("jobConflict"), symbol: "clock.arrow.circlepath", tone: .warning)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 3)
            .accessibilityIdentifier("maintenance-review-content")
        } banner: {
            if let errorCode {
                FormIssueBanner(message: strings.maintenanceLabel("error", errorCode, fallback: "reviewFailed"),
                                id: "maintenance-review-error", focus: $errorFocused)
            }
        } footer: {
            let noWork = market?.hasWork == false
            HStack {
                Button(strings.catalog(noWork ? "catalog.ledger.done" : "catalog.cancel"), role: .cancel, action: onClose)
                    .disabled(confirming)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("maintenance-review-cancel")
                if errorCode != nil {
                    Button(strings.maintenance("reviewAgain")) { refresh += 1 }
                        .disabled(loading || confirming)
                        .accessibilityIdentifier("maintenance-review-again")
                }
                Spacer()
                if confirming { ProgressView().controlSize(.small) }
                if !noWork {
                    Button(strings.maintenance("runPlan"), action: confirm)
                        .disabled(!canExecute)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("maintenance-confirm-plan")
                }
            }
        }
        .task(id: refresh) { await prepare() }
        .onDisappear {
            guard !confirmed, let snapshot else { return }
            Task { try? await MaintenanceClient.discardSnapshot(paths, planId: snapshot.planId) }
        }
    }

    private func marketPlan(_ plan: MarketReview) -> some View {
        let blockers = planBlockers(plan)
        return VStack(alignment: .leading, spacing: 9) {
            if !plan.hasWork {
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
            MarketWorkList(strings: strings, catalog: markets, items: plan.items ?? [], blockers: blockers,
                           findings: findings, onIssue: onIssue)
                .disabled(active || confirming || errorCode != nil)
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
                VerticalScrollView(trailingPadding: 8) { list }
                    .frame(height: 264)
                    .accessibilityIdentifier("maintenance-work-scroll")
            } else {
                list.fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(width: 390)
    }
}

extension MarketBlocker {
    func manualIssue(in findings: [MaintenanceIssue]) -> MaintenanceIssue? {
        // Only route to the ledger's own manual action for this target and date.
        findings.first { issue in
            issue.targetKey == targetKey && issue.action == "manual_entry" && issue.marketTarget != nil &&
                issue.collapsed != true && !issue.executable && issue.severity == "blocking" &&
                (startDate == nil || issue.rangeStart == startDate)
        }
    }
}

private struct MarketWorkList: View {
    let strings: AppLocalization
    let catalog: MaintenanceCatalog?
    let items: [MarketWork]
    let blockers: [MarketBlocker]
    var measuresAllRows = false
    var findings: [MaintenanceIssue] = []
    var onIssue: ((MaintenanceIssue) -> Void)?
    @Environment(\.themePalette) private var palette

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
                let title = blocker.label.flatMap { $0.isEmpty ? nil : $0 } ?? targetName(blocker.targetKey)
                HStack(spacing: 8) {
                    row(title: title, dates: strings.maintenanceRange(blocker.startDate, blocker.endDate),
                        detail: strings.maintenanceLabel("reason", blocker.reason),
                        status: nil, symbol: "exclamationmark.circle", tone: .warning)
                        .accessibilityIdentifier("maintenance-work-issue-\(index)")
                    if let onIssue, let issue = blocker.manualIssue(in: findings) {
                        Button(strings.maintenance("manualEntry")) { onIssue(issue) }
                            .fixedSize(horizontal: true, vertical: false)
                            .accessibilityLabel(strings.maintenance("enterFor", title))
                            .accessibilityIdentifier("maintenance-plan-action-\(index)")
                    }
                }
                .overlay(alignment: .bottom) { Divider().accessibilityHidden(true) }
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
                    .overlay(alignment: .bottom) { Divider().accessibilityHidden(true) }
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
                    Image(systemName: symbol).foregroundStyle(palette.textTone(.warning)).accessibilityHidden(true)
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
        if let instrument = catalog?.instruments.first(where: { "instrument:" + $0.id == key }) { return instrument.displayName }
        if let pair = catalog?.fxPairs.first(where: {
            let code = $0.currencyA + ":" + $0.currencyB
            let slash = $0.currencyA + "/" + $0.currencyB
            return [code, slash, "fx:" + code, "fx:" + slash].contains(key)
        }) { return pair.currencyA + " / " + pair.currencyB }
        if key == "snapshots" { return strings.maintenance("snapshotWork") }
        return strings.maintenance("workItem")
    }
}

struct MaintenanceRebuildSheet: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    let active: Bool
    let onClose: () -> Void
    let onRebuilt: () -> Void
    @AccessibilityFocusState private var issueFocused: Bool
    @State private var rebuilding = false
    @State private var rebuilt: LocalRebuildResult?
    @State private var issue: String?

    var body: some View {
        EditorSheet(title: strings.maintenance("rebuildAll"), issueField: issue,
                    busy: rebuilding, dismissLocked: rebuilding, preferredWidth: 460, scrollHeight: 140) {
            VStack(alignment: .leading, spacing: 10) {
                Text(strings.localData("rebuildDetail"))
                if rebuilding {
                    ProgressView(strings.localData("rebuilding"))
                } else if let rebuilt {
                    StatusBadge(label: strings.localData("rebuilt", strings.civilDate(rebuilt.from), strings.civilDate(rebuilt.to),
                                                         strings.count(rebuilt.snapshotDays), strings.count(rebuilt.incompleteDays)),
                                symbol: "checkmark.circle", tone: .success)
                        .accessibilityIdentifier("maintenance-rebuilt")
                } else if active {
                    StatusBadge(label: strings.maintenance("jobConflict"), symbol: "clock.arrow.circlepath", tone: .warning)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } banner: {
            if let issue {
                FormIssueBanner(message: strings.localData(issue), id: "maintenance-rebuild-error", focus: $issueFocused)
            }
        } footer: {
            HStack {
                Button(strings.catalog(rebuilt == nil ? "catalog.cancel" : "catalog.ledger.done"), action: onClose)
                    .disabled(rebuilding)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("maintenance-close-rebuild")
                Spacer()
                if rebuilt == nil {
                    Button(strings.localData("rebuild"), action: rebuild)
                        .disabled(active || rebuilding)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("maintenance-confirm-rebuild")
                }
            }
        }
    }

    private func rebuild() {
        guard !active, !rebuilding, rebuilt == nil else { return }
        rebuilding = true
        issue = nil
        Task {
            defer { rebuilding = false }
            do {
                rebuilt = try await LocalDataClient.rebuild(paths)
                onRebuilt()
            } catch {
                issue = LocalRestoreFile.errorKey(error)
                issueFocused = true
            }
        }
    }
}
