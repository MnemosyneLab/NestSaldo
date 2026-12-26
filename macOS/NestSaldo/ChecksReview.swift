import SwiftUI

extension StatusBadge {
    static func reviewPriority(_ severity: String, strings: AppLocalization) -> Self {
        Self(label: strings.review("priority." + severity),
             symbol: severity == "p0" ? "exclamationmark.triangle" : "flag",
             tone: severity == "p0" ? .loss : severity == "p1" ? .warning : .neutral)
    }
}

enum ReviewSheetRoute: String, CaseIterable, Identifiable {
    case rules, historyTitle, ignoredList
    var id: Self { self }
}

struct ChecksReview: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    @ObservedObject var navigation: ChecksNavigation
    let openInstrument, openReturns: (String) -> Void

    @State private var filtered = ChecksRead<Page>.idle
    @State private var reload = 0
    @State private var notice: String?
    @State private var acknowledgeBusyID: String?
    @State private var ignoreTarget: ReviewAlertPage.Item?
    @State private var evidence: ReviewAlertRule?

    private enum Page {
        case alerts(ReviewAlertPage), coverage(ReviewCoveragePage)
        var next: String? {
            switch self { case .alerts(let p): p.nextCursor; case .coverage(let p): p.nextCursor }
        }
        var publication: (String, String?) {
            switch self {
            case .alerts(let p): (p.projectionStatus, p.publishedOn)
            case .coverage(let p): (p.projectionStatus, p.publishedOn)
            }
        }
    }

    private struct Query: Equatable {
        let filter: ChecksClient.AlertRequest.Filter
        let cursor: String
        let revision, reload: Int
        var coverage: Bool { ["unknown", "confirming", "paused", "coverage"].contains(filter.status) }
        var defaults: Bool { filter == .init() && cursor.isEmpty }
    }

    private var query: Query {
        .init(filter: navigation.reviewFilter, cursor: navigation.reviewCursors.last ?? "",
              revision: navigation.reviewRevision, reload: reload)
    }
    private var read: ChecksRead<Page> {
        guard query.defaults else { return filtered }
        switch navigation.reviews {
        case .idle: return .idle
        case .loading(let old): return .loading(old.map(Page.alerts))
        case .failed(let old): return .failed(old.map(Page.alerts))
        case .ready(let page): return .ready(.alerts(page))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if navigation.reviewing { ProgressView(strings.review("refresh")).controlSize(.small).mainPageColumn() }
            if let problem = navigation.reviewIssue ?? notice {
                SemanticBanner(message: problem, tone: navigation.reviewIssue != nil ? .loss : .warning,
                               symbol: "exclamationmark.circle")
                    .mainPageColumn()
                    .accessibilityIdentifier("review-feedback")
            }

            ListDetailView(layout: .workspace, accessibilityID: "review-detail") { _ in
                list
            } detail: { _ in
                detail.padding(.horizontal, MainPageLayout.inset)
            }
        }
        .onChange(of: navigation.reviewFilter) {
            navigation.reviewCursors = [""]
            navigation.reviewSelection = nil
            filtered = .idle
            notice = nil
        }
        .task(id: query) { await load(query) }
        .sheet(item: $evidence) { rule in
            ReviewEvidenceSheet(paths: paths, strings: strings, id: rule.episodeId, title: rule.name, historical: false)
        }
        .sheet(item: $ignoreTarget) { item in
            ReviewIgnoreSheet(paths: paths, strings: strings, item: item) { changed() }
        }
    }

    private var list: some View {
        ChecksReadPanel(read: read, strings: strings, retry: retry) { page in
            let (quality, on) = page.publication
            if quality != "complete" {
                SemanticBanner(message: strings.review("projectionStatus", strings.review("projection." + quality)),
                               tone: .warning, symbol: "exclamationmark.circle")
            }
            if let on, !on.isEmpty { Text(strings.review("publishedOn", strings.civilDate(on))).font(.caption).foregroundStyle(.secondary) }
            switch page {
            case .alerts(let report):
                if (report.items ?? []).isEmpty {
                    PanelEmptyState(title: strings.review(query.filter == .init() ? "noAlerts" : "noFilterResults"),
                                    symbol: "checkmark.seal")
                }
                VStack(spacing: 0) {
                    AlternatingRows(report.items ?? [], isSelected: { navigation.reviewSelection == $0.id }, interactive: true) { item in
                        row(item.id, title: item.displayName, type: item.instrumentType, status: item.status,
                            rules: item.rules ?? [])
                    }
                }
            case .coverage(let report):
                if (report.items ?? []).isEmpty {
                    PanelEmptyState(title: strings.review("noCoverage"), symbol: "list.clipboard")
                }
                VStack(spacing: 0) {
                    AlternatingRows(report.items ?? [], isSelected: { navigation.reviewSelection == $0.id }, interactive: true) { item in
                        row(item.id, title: item.displayName, type: item.instrumentType, status: item.status)
                    }
                }
            }
            if navigation.reviewCursors.count > 1 || page.next != nil {
                ChecksPager(strings: strings, previous: navigation.reviewCursors.count > 1, next: page.next != nil,
                            pageNumber: navigation.reviewCursors.count,
                            moveBack: { navigation.reviewCursors.removeLast(); navigation.reviewSelection = nil },
                            moveForward: {
                                if let next = page.next { navigation.reviewCursors.append(next); navigation.reviewSelection = nil }
                            })
            }
        }
    }

    private func row(_ id: String, title: String, type: String, status: String, rules: [ReviewAlertRule] = []) -> some View {
        let selected = navigation.reviewSelection == id
        let (tone, symbol): (ProductTone, String) = switch status {
        case "pending", "triggered": (.warning, "bell.badge")
        case "unknown", "coverage": (.loss, "exclamationmark.circle")
        case "acknowledged", "resolved", "healthy": (.success, "checkmark.circle")
        case "ignored": (.neutral, "bell.slash")
        case "confirming", "paused": (.neutral, "pause.circle")
        default: (.neutral, "info.circle")
        }
        let priority = ["p0", "p1", "p2"].first { severity in rules.contains { $0.severity == severity } }
        return Button {
            navigation.reviewSelection = id
        } label: {
            HStack(spacing: 10) {
                EntityIcon(artwork: DirectoryIcons.instrumentTypeArtwork(type), size: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).fontWeight(.medium).lineLimit(1)
                    Text(strings.review("types." + type)).font(.caption).foregroundStyle(.secondary)
                    if !rules.isEmpty {
                        Text(strings.review("triggeredCount", strings.count(rules.count)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 3) {
                    if let priority {
                        StatusBadge(label: priority.uppercased(), symbol: "flag",
                                    tone: priority == "p0" ? .loss : priority == "p1" ? .warning : .neutral)
                            .accessibilityLabel(strings.review("priority." + priority))
                    }
                    StatusBadge(label: strings.review("status." + status), symbol: symbol, tone: tone,
                                style: priority == nil ? .pill : .inline)
                }
                .font(.caption)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("review-instrument-" + id)
    }

    private var detail: some View {
        VerticalScrollView {
            VStack(alignment: .leading, spacing: 12) {
                switch read.value {
                case .alerts(let page):
                    if let item = page.items?.first(where: { $0.id == navigation.reviewSelection }) {
                        alertDetail(item)
                    } else { emptySelection }
                case .coverage(let page):
                    if let item = page.items?.first(where: { $0.id == navigation.reviewSelection }) {
                        coverageDetail(item)
                    } else { emptySelection }
                case nil: emptySelection
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollEdgeEffectStyle(.hard, for: .top)
    }

    private var emptySelection: some View {
        ProductStateView(title: strings.review("selectReview"), symbol: "bell.badge", detail: "") {}
            .frame(maxWidth: .infinity, minHeight: 240)
    }

    private func links(_ instrument: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { holdingLink(instrument); performanceLink(instrument) }.fixedSize()
            VStack(alignment: .leading) { holdingLink(instrument); performanceLink(instrument) }
        }.buttonStyle(.link)
    }
    private func holdingLink(_ instrument: String) -> some View {
        Button(strings.review("viewHoldings")) { openInstrument(instrument) }
    }
    private func performanceLink(_ instrument: String) -> some View {
        Button(strings.review("viewPerformance")) { openReturns(instrument) }
    }

    private func alertDetail(_ item: ReviewAlertPage.Item) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(title: item.displayName, subtitle: strings.review("types." + item.instrumentType),
                       artwork: DirectoryIcons.instrumentTypeArtwork(item.instrumentType)) {
                if item.status != "ignored" {
                    Button(strings.review("ignore")) { ignoreTarget = item }
                        .disabled(!read.isReady || navigation.reviewing)
                        .accessibilityIdentifier("review-ignore")
                }
            }
            links(item.id)
            ForEach(item.rules ?? []) { rule in
                SectionPanel {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(rule.name).font(.headline)
                            Spacer(minLength: 6)
                            StatusBadge.reviewPriority(rule.severity, strings: strings).font(.caption)
                        }
                        LabeledContent(strings.review("handling"), value: strings.review("status." + rule.status))
                        ReviewWindowDetails(value: rule.window, strings: strings)
                        if !rule.triggeredOn.isEmpty {
                            Text(strings.review("alertOrigin", strings.civilDate(rule.firstHitOn), strings.civilDate(rule.triggeredOn)))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let assessment = rule.latestResult {
                            DisclosureGroup(strings.review("latestAssessment")) {
                                ReviewAssessmentDetails(value: assessment, strings: strings)
                            }
                            .disclosureGroupStyle(FullWidthDisclosureStyle())
                        }
                        ForEach(rule.coverage ?? [], id: \.self) { reason in
                            Text(strings.reviewReason(reason)).font(.caption).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 8) {
                            Button(strings.review("dailyEvidence")) { evidence = rule }
                                .accessibilityIdentifier("review-evidence-" + rule.id)
                            if rule.actionable {
                                Button(strings.review("acknowledge")) {
                                    acknowledge(rule)
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(!read.isReady || navigation.reviewing || acknowledgeBusyID != nil)
                                .accessibilityIdentifier("review-acknowledge-" + rule.id)
                                if acknowledgeBusyID == rule.id {
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private func coverageDetail(_ item: ReviewCoveragePage.Group) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(title: item.displayName, subtitle: strings.review("types." + item.instrumentType),
                       artwork: DirectoryIcons.instrumentTypeArtwork(item.instrumentType)) {}
            links(item.id)
            if (item.rules ?? []).isEmpty {
                Text(strings.review("uncomputedHelp")).foregroundStyle(.secondary)
            }
            ForEach(item.rules ?? []) { rule in
                SectionPanel {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(rule.name).font(.headline)
                            Spacer(minLength: 4)
                            StatusBadge(label: strings.review("status." + rule.state),
                                        symbol: rule.state == "covered" ? "checkmark.circle" : "exclamationmark.circle",
                                        tone: rule.state == "covered" ? .success : .warning)
                                .font(.caption)
                        }
                        ReviewWindowDetails(value: rule.window, strings: strings)
                        ForEach(rule.missing ?? [], id: \.self) { reason in
                            Label(strings.reviewReason(reason), systemImage: "exclamationmark.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func acknowledge(_ rule: ReviewAlertRule) {
        guard acknowledgeBusyID == nil else { return }
        acknowledgeBusyID = rule.id
        notice = nil
        let command = ReviewClient.Revision(episodeId: rule.episodeId, expectedRevision: rule.episodeRevision)
        Task {
            defer { acknowledgeBusyID = nil }
            do {
                let _: ReviewClient.Result = try await ReviewClient.send(paths, "acknowledge", command)
                changed()
            } catch {
                notice = AccountService.error(error, strings: strings)
                if AccountService.canReviewAgain(error) { changed() }
            }
        }
    }

    private func retry() {
        if query.defaults { navigation.refresh(.review) } else { reload += 1 }
    }

    private func changed() {
        navigation.refresh(.review)
    }

    private func load(_ query: Query) async {
        guard !query.defaults else { return }
        let previous = filtered.value
        filtered = .loading(previous)
        do {
            var filter = query.filter
            filter.query = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
            if filter.status == "coverage" { filter.status = "all" }
            let request = ChecksClient.AlertRequest(filter: filter, cursor: query.cursor)
            let result: Page
            if query.coverage {
                result = .coverage(try await ReviewClient.send(paths, "coverage", request))
            } else {
                result = .alerts(try await ChecksClient.reviewAlerts(paths, request))
            }
            guard !Task.isCancelled else { return }
            filtered = .ready(result)
        } catch {
            guard !Task.isCancelled else { return }
            if !query.cursor.isEmpty, (error as? LedgerFieldFailure)?.field == "cursor" {
                notice = strings.review("cursorExpired")
                navigation.reviewCursors = [""]
                navigation.reviewSelection = nil
            } else { filtered = .failed(previous) }
        }
    }
}

struct ReviewWindowDetails: View {
    let value: ReviewWindow
    let strings: AppLocalization
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !value.windowStart.isEmpty && !value.windowEnd.isEmpty {
                Text(strings.text(.dateRange, strings.civilDate(value.windowStart), strings.civilDate(value.windowEnd)))
            }
            let totalDays = max(value.hitCount + value.falseCount + value.unknownCount, value.hitCount)
            let summary = strings.review("votes", strings.count(value.hitCount), strings.count(totalDays))
            if value.unknownCount > 0 {
                Text(summary + " · " + strings.review("status.unknown") + " " + strings.count(value.unknownCount))
            } else {
                Text(summary)
            }
        }.font(.callout).foregroundStyle(.secondary).monospacedDigit()
    }
}

struct ReviewAssessmentDetails: View {
    let value: ReviewAssessment
    let strings: AppLocalization
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(strings.civilDate(value.on) + " · " + truth(value.truth)).fontWeight(.medium)
            if let predicate = value.predicate {
                ReviewConditionSummary(node: predicate, strings: strings)
            }
            ForEach(Array((value.leaves ?? []).enumerated()), id: \.offset) { _, leaf in
                Divider()
                Text(strings.review("metrics." + leaf.metric) + " · " + truth(leaf.truth)).fontWeight(.medium)
                if let actual = leaf.actual {
                    LabeledContent(strings.review("observedValue")) {
                        Text(display(actual, leaf: leaf)).font(.financialAmount(.callout))
                    }
                }
                if let threshold = leaf.threshold {
                    LabeledContent(strings.review("value")) {
                        Text(display(threshold, leaf: leaf)).font(.financialAmount(.callout))
                    }
                }
                if let on = leaf.effectiveOn { Text(strings.civilDate(on)).foregroundStyle(.secondary) }
                if let baseline = leaf.baselineOn { Text(strings.review("baseline", strings.civilDate(baseline))) }
                if let fx = leaf.fx {
                    if let rate = fx.rate, !rate.isEmpty {
                        LabeledContent(strings.review("fxMode"), value: MoneyText.rate(rate, strings: strings))
                    }
                    if let date = fx.date, !date.isEmpty {
                        Text(strings.review("baseline", strings.civilDate(date))).foregroundStyle(.secondary)
                    }
                    if let reason = fx.reason, !reason.isEmpty, reason != leaf.reason {
                        Text(strings.reviewReason(reason)).foregroundStyle(.secondary)
                    }
                }
                if let reason = leaf.reason { Label(strings.reviewReason(reason), systemImage: "exclamationmark.circle") }
            }
        }
        .font(.callout)
        .padding(.vertical, 4)
    }
    private func truth(_ key: String) -> String {
        strings.review(key == "true" ? "conditionTrue" : key == "false" ? "conditionFalse" : "conditionUnknown")
    }
    private func display(_ exact: String, leaf: ReviewAssessment.Leaf) -> String {
        if let currency = leaf.currency, !currency.isEmpty {
            return MoneyText.format(exact, currency: currency, strings: strings)
        }
        if ["price_change", "annualized"].contains(leaf.metric) { return MoneyText.percentage(exact, strings: strings) }
        return exact
    }
}

private struct ReviewConditionSummary: View {
    let node: ReviewPredicate
    let strings: AppLocalization
    var body: some View {
        if let leaf = node.leaf {
            Text([strings.review("metrics." + leaf.metric), leaf.comparison, leaf.currency]
                .compactMap { $0 }.joined(separator: " "))
        } else {
            DisclosureGroup(strings.review(node.group == "all" ? "allConditions" : "anyCondition")) {
                ForEach(Array(node.children.enumerated()), id: \.offset) { _, child in
                    ReviewConditionSummary(node: child, strings: strings)
                }
            }
            .disclosureGroupStyle(FullWidthDisclosureStyle())
        }
    }
}
