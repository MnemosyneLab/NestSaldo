import SwiftUI

enum ReviewSheetRoute: String, CaseIterable, Identifiable {
    case rules, historyTitle, ignoredList
    var id: Self { self }
}

struct ChecksReview: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    @ObservedObject var navigation: ChecksNavigation
    let split: Bool
    let openInstrument, openReturns: (String) -> Void

    @State private var filtered = ChecksRead<Page>.idle
    @State private var reload = 0
    @State private var notice: String?
    @State private var confirmation: Confirmation?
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

    private enum Confirmation: Identifiable {
        case acknowledge(ReviewAlertRule, ReviewClient.Revision), ignore(ReviewAlertPage.Item)
        var id: String {
            switch self { case .acknowledge(let rule, _): rule.episodeId; case .ignore(let item): item.id }
        }
    }

    private var query: Query {
        .init(filter: navigation.reviewFilter, cursor: navigation.reviewCursors.last ?? "",
              revision: navigation.reviewRevision, reload: reload)
    }
    private let statuses = ["unignored", "all", "pending", "acknowledged", "ignored", "unknown", "confirming", "paused", "coverage"]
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
            filterBar
            if navigation.reviewing { ProgressView(strings.review("refresh")).controlSize(.small) }
            if let problem = navigation.reviewIssue ?? notice {
                Label(problem, systemImage: "info.circle").font(.callout).accessibilityIdentifier("review-feedback")
            }

            if split {
                HSplitView {
                    list.frame(minWidth: 300, idealWidth: 350)
                    detail.frame(minWidth: 345, maxWidth: .infinity).padding(.leading, 12)
                }
            } else if navigation.reviewSelection != nil {
                Button(strings.reconciliation("back"), systemImage: "chevron.left") { navigation.reviewSelection = nil }
                    .buttonStyle(.link).keyboardShortcut(.cancelAction)
                detail
            } else {
                list
            }
        }
        .task(id: query) { await load(query) }
        .sheet(item: $evidence) { rule in
            ReviewEvidenceSheet(paths: paths, strings: strings, id: rule.episodeId, title: rule.name, historical: false)
        }
        .sheet(item: $confirmation) { action in
            switch action {
            case .acknowledge(let rule, let command):
                ReviewConfirmationSheet(strings: strings, title: strings.review("acknowledge"), message: rule.name,
                                        refreshAfterConflict: changed) {
                    let _: ReviewClient.Result = try await ReviewClient.send(paths, "acknowledge", command)
                    changed()
                }
            case .ignore(let item):
                ReviewIgnoreSheet(paths: paths, strings: strings, item: item) { changed() }
            }
        }
    }

    private var filterBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { statusPicker.fixedSize(); typePicker.fixedSize(); search }
            VStack(alignment: .leading, spacing: 6) {
                HStack { statusPicker; typePicker }
                search
            }
        }
        .onChange(of: navigation.reviewFilter) {
            navigation.reviewCursors = [""]
            navigation.reviewSelection = nil
            filtered = .idle
            notice = nil
        }
    }
    private var statusPicker: some View {
        Picker(strings.review("statusFilter"), selection: $navigation.reviewFilter.status) {
            ForEach(statuses, id: \.self) { value in Text(strings.review("status." + value)).tag(value) }
        }
        .labelsHidden().accessibilityLabel(strings.review("statusFilter")).accessibilityIdentifier("review-status")
    }
    private var typePicker: some View {
        Picker(strings.review("typeFilter"), selection: $navigation.reviewFilter.instrumentType) {
            Text(strings.review("allTypes")).tag("")
            ForEach(["stock", "etf", "mutual_fund", "bank_investment_product", "bond", "precious_metal", "crypto", "other"], id: \.self) {
                Text(strings.review("types." + $0)).tag($0)
            }
        }
        .labelsHidden().accessibilityLabel(strings.review("typeFilter")).accessibilityIdentifier("review-instrument-type")
    }
    private var search: some View {
        TextField(strings.review("search"), text: $navigation.reviewFilter.query)
            .textFieldStyle(.roundedBorder).frame(minWidth: 115, maxWidth: 270)
            .accessibilityIdentifier("review-search")
    }

    private var list: some View {
        ChecksReadPanel(read: read, strings: strings, retry: retry) { page in
            let (quality, on) = page.publication
            if quality != "complete" {
                Label(strings.review("projectionStatus", strings.review("projection." + quality)), systemImage: "exclamationmark.circle")
                    .font(.callout)
            }
            if let on, !on.isEmpty { Text(strings.review("publishedOn", strings.civilDate(on))).font(.caption).foregroundStyle(.secondary) }
            switch page {
            case .alerts(let report):
                if (report.items ?? []).isEmpty {
                    Text(strings.review(query.filter == .init() ? "noAlerts" : "noFilterResults")).foregroundStyle(.secondary)
                }
                AlternatingRows(report.items ?? []) { item in
                    row(item.id, title: item.displayName, type: item.instrumentType, status: item.status)
                }
            case .coverage(let report):
                if (report.items ?? []).isEmpty { Text(strings.review("noCoverage")).foregroundStyle(.secondary) }
                AlternatingRows(report.items ?? []) { item in
                    row(item.id, title: item.displayName, type: item.instrumentType, status: item.status)
                }
            }
            if navigation.reviewCursors.count > 1 || page.next != nil {
                ChecksPager(strings: strings, previous: navigation.reviewCursors.count > 1, next: page.next != nil,
                            moveBack: { navigation.reviewCursors.removeLast(); navigation.reviewSelection = nil },
                            moveForward: {
                                if let next = page.next { navigation.reviewCursors.append(next); navigation.reviewSelection = nil }
                            })
            }
        }
    }

    private func row(_ id: String, title: String, type: String, status: String) -> some View {
        let selected = navigation.reviewSelection == id
        return Button {
            navigation.reviewSelection = id
        } label: {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).fontWeight(.medium)
                    Text(strings.review("types." + type)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(strings.review("status." + status)).font(.caption).foregroundStyle(.secondary)
            }
            .padding(8).contentShape(.rect)
        }
        .buttonStyle(.plain).themedSelection(selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("review-instrument-" + id)
    }

    private var detail: some View {
        ScrollView {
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
    }

    private var emptySelection: some View {
        Text(strings.review("selectReview")).foregroundStyle(.secondary)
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
        VStack(alignment: .leading, spacing: 10) {
            Text(item.displayName).font(.title3.weight(.semibold))
            links(item.id)
            ForEach(item.rules ?? []) { rule in
                SectionPanel {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(rule.name).font(.headline)
                        LabeledContent(strings.review("severity"), value: strings.review("priority." + rule.severity))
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
                        }
                        ForEach(rule.coverage ?? [], id: \.self) { reason in
                            Text(strings.reviewReason(reason)).font(.caption).foregroundStyle(.secondary)
                        }
                        Button(strings.review("dailyEvidence")) { evidence = rule }
                            .accessibilityIdentifier("review-evidence-" + rule.id)
                        if rule.actionable {
                            Button(strings.review("acknowledge")) {
                                confirmation = .acknowledge(rule, .init(episodeId: rule.episodeId, expectedRevision: rule.episodeRevision))
                            }
                                .buttonStyle(.borderedProminent).disabled(!read.isReady || navigation.reviewing)
                                .accessibilityIdentifier("review-acknowledge-" + rule.id)
                        }
                    }
                }
            }
            if item.status != "ignored" {
                Button(strings.review("ignore")) { confirmation = .ignore(item) }
                    .disabled(!read.isReady || navigation.reviewing)
                    .accessibilityIdentifier("review-ignore")
            }
        }
    }

    private func coverageDetail(_ item: ReviewCoveragePage.Group) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.displayName).font(.title3.weight(.semibold))
            links(item.id)
            if (item.rules ?? []).isEmpty {
                Text(strings.review("uncomputedHelp")).foregroundStyle(.secondary)
            }
            ForEach(item.rules ?? []) { rule in
                SectionPanel {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(rule.name).font(.headline)
                        Text(strings.review("status." + rule.state))
                        ReviewWindowDetails(value: rule.window, strings: strings)
                        ForEach(rule.missing ?? [], id: \.self) { reason in
                            Label(strings.reviewReason(reason), systemImage: "exclamationmark.circle").font(.caption)
                        }
                    }
                }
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
            if !filter.query.isEmpty { try await Task.sleep(for: .milliseconds(180)) }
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
            Text(strings.review("votes", strings.count(value.hitCount), strings.count(value.falseCount), strings.count(value.unknownCount)))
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
                if let actual = leaf.actual { LabeledContent(strings.review("observedValue"), value: display(actual, leaf: leaf)) }
                if let threshold = leaf.threshold { LabeledContent(strings.review("value"), value: display(threshold, leaf: leaf)) }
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
        }
    }
}
