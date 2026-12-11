import SwiftUI

struct ReviewConfirmationSheet: View {
    let strings: AppLocalization
    let title, message: String
    var destructive = false
    var refreshAfterConflict: (() -> Void)? = nil
    let apply: () async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var issue: String?
    @State private var needsRefresh = false

    var body: some View {
        EditorSheet(title: title, issueField: Optional<String>.none, busy: working, dismissLocked: working,
                    preferredWidth: 390, scrollHeight: 200, maxWidth: 440) {
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } banner: {
            if let issue { InlineErrorBanner(message: issue) }
        } footer: {
            HStack {
                Button(strings.catalog("catalog.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button(title, role: destructive ? .destructive : nil) { submit() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(needsRefresh)
                    .accessibilityIdentifier("review-confirm-command")
            }
            .disabled(working)
        }
    }

    private func submit() {
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            do { try await apply(); dismiss() }
            catch {
                issue = AccountService.error(error, strings: strings)
                if AccountService.canReviewAgain(error) {
                    needsRefresh = true
                    refreshAfterConflict?()
                }
            }
        }
    }
}

struct ReviewIgnoreSheet: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    let item: ReviewAlertPage.Item
    let changed: () -> Void

    @Environment(\.dismiss) private var dismiss
    @AccessibilityFocusState private var issueFocused: Bool
    @State private var mode = "7"
    @State private var options: AccountFormContext?
    @State private var day: Date?
    @State private var request: ReviewClient.Ignore?
    @State private var working = false
    @State private var permanent = false
    @State private var issue: String?

    var body: some View {
        EditorSheet(title: strings.review("ignore"), issueField: issue != nil ? "issue" : nil,
                    busy: working, dismissLocked: working, preferredWidth: 420, scrollHeight: 260) {
            ResponsiveFormRows {
                VStack(alignment: .leading, spacing: 11) {
                    Text(item.displayName).font(.headline)
                    FormPickerRow(title: strings.review("handling"), selection: $mode,
                                  options: ["7", "30", "date", "permanent"],
                                  accessibilityID: "review-ignore-mode") {
                        switch $0 {
                        case "7", "30": strings.review("ignoreDays", $0)
                        case "date": strings.review("ignoreUntil")
                        default: strings.review("ignorePermanent")
                        }
                    }
                    if mode == "date" {
                        if let calendar = options?.calendar, let today = options.flatMap({ calendar.day($0.today) }),
                           let minimum = calendar.calendar.date(byAdding: .day, value: 1, to: today) {
                            LedgerDateField(title: strings.review("resumeOn"), selection: $day, dates: calendar,
                                            strings: strings, clock: { today }, accessibilityID: "review-ignore-date",
                                            lowerBound: minimum)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
            }
            .padding(.vertical, 3)
        } banner: {
            if let issue {
                FormIssueBanner(message: issue, id: "review-ignore-error", focus: $issueFocused)
            }
        } footer: {
            HStack {
                Button(strings.catalog("catalog.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button(strings.review("ignore")) {
                    if mode == "permanent" && request == nil { permanent = true } else { submit() }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(mode == "date" && day == nil)
                .accessibilityIdentifier("review-ignore-submit")
            }
            .disabled(working)
        }
        .onChange(of: mode) { request = nil }
        .onChange(of: day) { request = nil }
        .task {
            do { options = try await AccountClient.options(paths) }
            catch { issue = AccountService.error(error, strings: strings) }
        }
        .alert(strings.review("ignorePermanent"), isPresented: $permanent) {
            Button(strings.catalog("catalog.cancel"), role: .cancel) {}
            Button(strings.review("ignorePermanent"), role: .destructive) { submit() }
        } message: { Text(strings.review("permanentConfirm", item.displayName)) }
    }

    private func submit() {
        guard !working else { return }
        let date = mode == "date" ? day.flatMap { options?.calendar?.label($0) } : nil
        let value = request ?? ReviewClient.Ignore(instrumentId: item.id, mode: mode == "permanent" ? mode : "until_date",
                                                   days: Int(mode), untilOn: date)
        request = value
        working = true
        Task {
            defer { working = false }
            do {
                let _: ReviewSuppression = try await ReviewClient.send(paths, "ignore", value)
                changed()
                dismiss()
            } catch {
                issue = AccountService.error(error, strings: strings)
                if AccountService.canReviewAgain(error) { request = nil }
            }
        }
    }
}

struct ReviewEvidenceSheet: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    let id, title: String
    let historical: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var read = ChecksRead<ReviewEvidencePage>.idle
    @State private var events = ChecksRead<ReviewEventsPage>.idle
    @State private var cursors = [""]
    @State private var eventCursors = [""]
    @State private var selected: String?
    @State private var version = 0
    @State private var showEvents = false

    var body: some View {
        EditorSheet(title: title, issueField: Optional<String>.none, busy: false, dismissLocked: false,
                    preferredWidth: 500, scrollHeight: 470, maxWidth: 580) {
            VStack(alignment: .leading, spacing: 12) {
                if historical {
                    ResponsiveFormRows {
                        FormPickerRow(title: strings.review("historical"), selection: $showEvents,
                                      options: [false, true], accessibilityID: "review-evidence-mode") {
                            strings.review($0 ? "historyEvents" : "dailyEvidence")
                        }
                    }
                } else {
                    Text(strings.review("dailyEvidence")).foregroundStyle(.secondary)
                }
                if showEvents {
                    ChecksReadPanel(read: events, strings: strings, retry: { version += 1 }, scrolls: false) { page in
                        if (page.items ?? []).isEmpty {
                            ProductStateView(title: strings.review("historyEmptyPage"), symbol: "clock.arrow.circlepath", detail: "") {}
                        }
                        AlternatingRows(page.items ?? []) { event in
                            LabeledContent(strings.review("historyEvent." + event.kind), value: strings.accountDate(event.createdAt))
                        }
                        if eventCursors.count > 1 || page.nextCursor != nil {
                            ChecksPager(strings: strings, previous: eventCursors.count > 1, next: page.nextCursor != nil,
                                        pageNumber: eventCursors.count,
                                        moveBack: { eventCursors.removeLast() },
                                        moveForward: { if let cursor = page.nextCursor { eventCursors.append(cursor) } })
                        }
                    }
                } else {
                    ChecksReadPanel(read: read, strings: strings, retry: { version += 1 }, scrolls: false) { page in
                        Text(strings.review("conditionVersion", strings.count(page.conditionVersion))).font(.caption)
                        if let rows = page.items, !rows.isEmpty {
                            ResponsiveFormRows {
                                FormPickerRow(title: strings.review("selectDay"), selection: $selected,
                                              options: rows.map { Optional($0.on) },
                                              accessibilityID: "review-evidence-date") { day in
                                    day.map(strings.civilDate) ?? ""
                                }
                            }
                            if let result = rows.first(where: { $0.on == selected }) {
                                ReviewAssessmentDetails(value: result, strings: strings)
                            }
                        } else {
                            ProductStateView(title: strings.review("noDailyEvidence"), symbol: "calendar", detail: "") {}
                        }
                        if let known = page.latestKnownResult, known.on != selected {
                            DisclosureGroup(strings.review("latestKnown")) { ReviewAssessmentDetails(value: known, strings: strings) }
                                .disclosureGroupStyle(FullWidthDisclosureStyle())
                        }
                        if cursors.count > 1 || page.nextCursor != nil {
                            ChecksPager(strings: strings, previous: cursors.count > 1, next: page.nextCursor != nil,
                                        pageNumber: cursors.count,
                                        moveBack: { cursors.removeLast() },
                                        moveForward: { if let cursor = page.nextCursor { cursors.append(cursor) } })
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 300, alignment: .topLeading)
        } banner: {
            EmptyView()
        } footer: {
            HStack {
                Spacer()
                Button(strings.catalog("catalog.ledger.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .task(id: [String(version), cursors.last ?? "", eventCursors.last ?? "", String(showEvents)]) { await load() }
    }

    private func load() async {
        let cursor = showEvents ? eventCursors.last ?? "" : cursors.last ?? ""
        do {
            if showEvents {
                events = .loading(events.value)
                let value: ReviewEventsPage = try await ReviewClient.send(paths, "events", ReviewClient.Page(cursor: cursor, episodeId: id))
                if !Task.isCancelled { events = .ready(value) }
            } else {
                read = .loading(read.value)
                let value: ReviewEvidencePage = try await ReviewClient.send(paths, "evidence", ReviewClient.Page(cursor: cursor, episodeId: id))
                if !Task.isCancelled {
                    read = .ready(value)
                    selected = value.items?.first?.on
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            if !cursor.isEmpty, (error as? LedgerFieldFailure)?.field == "cursor" {
                if showEvents { eventCursors = [""] } else { cursors = [""] }
            } else if showEvents { events = .failed(events.value) }
            else { read = .failed(read.value) }
        }
    }
}

struct ReviewManagementSheet: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    let route: ReviewSheetRoute
    let changed: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var rules = ChecksRead<[ReviewRule]>.idle
    @State private var suppressed = ChecksRead<[ReviewSuppression]>.idle
    @State private var history = ChecksRead<ReviewEpisodeHistoryPage>.idle
    @State private var catalog: LedgerFormContext?
    @State private var ruleID: String?
    @State private var historyInstrument: String?
    @State private var historyStatus = "all"
    @State private var cursors = [""]
    @State private var version = 0
    @State private var editing: EditRoute?
    @State private var confirm: RuleCommand?
    @State private var seen: ReviewEpisodeHistoryPage.Item?
    @State private var actionBusyID: String?
    @State private var actionIssue: String?

    private struct EditRoute: Identifiable {
        var rule: ReviewRule?
        let id = UUID()
    }

    private struct RuleCommand: Identifiable {
        let request: ReviewClient.Revision
        let title, message, operation: String
        var save: ReviewClient.RuleSave?
        var id: String { request.mutationId }
    }

    var body: some View {
        EditorSheet(title: strings.review(route.rawValue), issueField: Optional<String>.none,
                    busy: actionBusyID != nil, dismissLocked: actionBusyID != nil,
                    preferredWidth: 540, scrollHeight: 470, maxWidth: 620, titleID: "review-management-title") {
            Group {
                switch route {
                case .rules: ruleList
                case .ignoredList: ignoredList
                case .historyTitle: historyList
                }
            }
            .frame(maxWidth: .infinity, minHeight: 300, alignment: .topLeading)
        } banner: {
            if let actionIssue {
                InlineErrorBanner(message: actionIssue)
            }
        } footer: {
            HStack {
                if actionBusyID != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button(strings.catalog("catalog.ledger.done")) { dismiss() }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("review-management-close")
            }
        }
        .task(id: [String(version), cursors.last ?? "", ruleID ?? ""]) { await load() }
        .sheet(item: $editing) { destination in
            ReviewRuleEditor(paths: paths, strings: strings, rule: destination.rule) { refresh() }
        }
        .sheet(item: $confirm) { command in
            ReviewConfirmationSheet(strings: strings, title: command.title, message: command.message,
                                    destructive: command.operation == "archive",
                                    refreshAfterConflict: refresh) {
                if let save = command.save {
                    let _: ReviewRule = try await ReviewClient.send(paths, "update", save)
                } else {
                    let _: ReviewClient.Result = try await ReviewClient.send(paths, command.operation, command.request)
                }
                refresh()
            }
        }
        .sheet(item: $seen) { item in
            ReviewEvidenceSheet(paths: paths, strings: strings, id: item.episodeId,
                                title: item.instrumentDisplayName + " · " + item.ruleName, historical: true)
        }
    }

    private var ruleList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(strings.review("newRule"), systemImage: "plus") { editing = .init() }
                .buttonStyle(.borderedProminent).accessibilityIdentifier("review-new-rule")
            ChecksReadPanel(read: rules, strings: strings, retry: { version += 1 }, scrolls: false) { rows in
                if rows.isEmpty {
                    ProductStateView(title: strings.review("noRules"), symbol: "list.bullet.rectangle", detail: "") {}
                }
                VStack(spacing: 0) {
                    AlternatingRows(rows) { rule in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .center, spacing: 6) {
                                Text(rule.name).font(.headline)
                                Spacer(minLength: 4)
                                let state = rule.archivedAt != nil ? "archived" : (rule.enabled ? "enabled" : "paused")
                                let severityTone: ProductTone = rule.severity == "P0" ? .loss : (rule.severity == "P1" ? .warning : .neutral)
                                StatusBadge(label: strings.review("priority." + rule.severity),
                                            symbol: rule.severity == "P0" ? "exclamationmark.triangle" : "flag",
                                            tone: severityTone).font(.caption)
                                StatusBadge(label: strings.review(state),
                                            symbol: rule.archivedAt != nil ? "archivebox" : (rule.enabled ? "checkmark.circle" : "pause.circle"),
                                            tone: rule.archivedAt != nil ? .neutral : (rule.enabled ? .success : .warning)).font(.caption)
                            }
                            Text(rule.spec.schedule.timezone).font(.caption).foregroundStyle(.secondary)
                            if rule.archivedAt == nil { ruleActions(rule) }
                        }.padding(.vertical, 5)
                    }
                }
                pager(rows.count == 25 ? rows.last?.id : nil)
            }
        }
    }

    private func ruleActions(_ rule: ReviewRule) -> some View {
        HStack {
            Button(strings.review("editRule"), systemImage: "pencil") { editing = .init(rule: rule) }
            Button(strings.review(rule.enabled ? "pause" : "enable"), systemImage: rule.enabled ? "pause.circle" : "play.circle") {
                let save = ReviewClient.RuleSave(ruleId: rule.id, name: rule.name, severity: rule.severity,
                                                 expectedRevision: rule.rowRevision, enabled: !rule.enabled, spec: rule.spec)
                performDirectAction(id: rule.id) {
                    let _: ReviewRule = try await ReviewClient.send(paths, "update", save)
                }
            }
            Button(strings.review("archive"), systemImage: "archivebox", role: .destructive) {
                confirm = .init(request: .init(ruleId: rule.id, expectedRevision: rule.rowRevision),
                                title: strings.review("archive"), message: strings.review("archiveConfirm", rule.name),
                                operation: "archive")
            }
        }
        .controlSize(.small)
        .disabled(!rules.isReady || actionBusyID != nil)
    }

    private var ignoredList: some View {
        ChecksReadPanel(read: suppressed, strings: strings, retry: { version += 1 }, scrolls: false) { rows in
            if rows.isEmpty {
                ProductStateView(title: strings.review("noSuppressions"), symbol: "bell.slash", detail: "") {}
            }
            VStack(spacing: 0) {
                AlternatingRows(rows) { item in
                    let name = instrumentName(item.instrumentID)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(name).font(.headline)
                        Text(item.mode == "permanent" ? strings.review("ignorePermanent")
                             : strings.review("suppressedUntil", strings.civilDate(item.untilOn)))
                        Button(strings.review("resume")) {
                            let command = ReviewClient.Revision(suppressionId: item.id, expectedRevision: item.revision)
                            performDirectAction(id: item.id) {
                                let _: ReviewClient.Result = try await ReviewClient.send(paths, "clear", command)
                            }
                        }
                        .controlSize(.small)
                        .disabled(!suppressed.isReady || actionBusyID != nil)
                    }
                }
            }
            pager(rows.count == 25 ? rows.last?.id : nil)
        }
    }

    private func performDirectAction(id: String, _ work: @escaping () async throws -> Void) {
        guard actionBusyID == nil else { return }
        actionBusyID = id
        actionIssue = nil
        Task {
            defer { actionBusyID = nil }
            do {
                try await work()
                refresh()
            } catch {
                actionIssue = AccountService.error(error, strings: strings)
                if AccountService.canReviewAgain(error) { refresh() }
            }
        }
    }

    private var historyList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ResponsiveFormRows {
                VStack(alignment: .leading, spacing: 8) {
                    let historyRules = rules.value ?? []
                    let instruments = catalog?.instruments ?? []
                    FormPickerRow(title: strings.review("historyRule"), selection: $ruleID,
                                  options: [nil] + historyRules.map { Optional($0.id) }) { id in
                        historyRules.first { $0.id == id }?.name ?? strings.review("selectRule")
                    }
                    .onChange(of: ruleID) { cursors = [""] }
                    let instrumentTitle = strings.review("instrumentCondition")
                    LabeledContent(instrumentTitle) {
                        EntitySearchPicker.instrument(title: instrumentTitle, instruments: instruments,
                                                      selection: $historyInstrument, strings: strings,
                                                      accessibilityID: "review-history-instrument",
                                                      fallback: strings.review("unknownInvestment"),
                                                      emptySelectionTitle: strings.checks("all"))
                    }
                    FormPickerRow(title: strings.review("statusFilter"), selection: $historyStatus,
                                  options: ["all", "pending", "acknowledged", "resolved"]) {
                        strings.review("status." + $0)
                    }
                }
            }
            if ruleID != nil {
                ChecksReadPanel(read: history, strings: strings, retry: { version += 1 }, scrolls: false) { page in
                    let rows = (page.items ?? []).filter {
                        (historyInstrument == nil || historyInstrument == $0.instrumentId) &&
                        (historyStatus == "all" || historyStatus == $0.status)
                    }
                    if rows.isEmpty {
                        ProductStateView(title: strings.review("historyEmptyPage"), symbol: "clock.arrow.circlepath", detail: "") {}
                    }
                    VStack(spacing: 0) {
                        AlternatingRows(rows, interactive: true) { item in
                            Button {
                                seen = item
                            } label: {
                                HStack(alignment: .center, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.instrumentDisplayName).fontWeight(.semibold)
                                        Text(strings.civilDate(item.triggeredOn))
                                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                        if let reason = item.resolvedReason, !reason.isEmpty {
                                            Text(strings.review("historyReason." + reason))
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer(minLength: 4)
                                    StatusBadge(label: strings.review("status." + item.status),
                                                symbol: item.status == "resolved" ? "checkmark.circle" : "bell",
                                                tone: item.status == "resolved" ? .success : .warning)
                                        .font(.caption)
                                    Image(systemName: "chevron.forward")
                                        .font(.caption2).foregroundStyle(.secondary)
                                        .accessibilityHidden(true)
                                }
                                .padding(.vertical, 4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                    pager(page.nextCursor)
                }
            } else if case .failed = rules {
                Button(strings.text(.retry)) { version += 1 }
            } else if case .loading = rules {
                ProgressView().controlSize(.small)
            }
        }
    }

    private func instrumentName(_ id: String) -> String {
        catalog?.instruments?.first(where: { $0.id == id })?.displayName ?? strings.review("unknownInvestment")
    }
    private func pager(_ next: String?) -> some View {
        ChecksPager(strings: strings, previous: cursors.count > 1, next: next != nil,
                    pageNumber: cursors.count,
                    moveBack: { cursors.removeLast() }, moveForward: { if let next { cursors.append(next) } })
    }
    private func refresh() {
        version += 1
        changed()
    }

    private func load() async {
        let cursor = cursors.last ?? ""
        let currentRule = ruleID
        do {
            switch route {
            case .rules:
                rules = .loading(rules.value)
                let result: [ReviewRule] = try await ReviewClient.send(paths, "rules", ReviewClient.Page(cursor: cursor))
                if !Task.isCancelled { rules = .ready(result) }
            case .ignoredList:
                suppressed = .loading(suppressed.value)
                async let result: [ReviewSuppression] = ReviewClient.send(paths, "suppressions", ReviewClient.Page(cursor: cursor))
                if catalog == nil { catalog = try await LedgerClient.options(paths) }
                let value = try await result
                if !Task.isCancelled { suppressed = .ready(value) }
            case .historyTitle:
                if catalog == nil { catalog = try await LedgerClient.options(paths) }
                if rules.value == nil {
                    var values = [ReviewRule]()
                    var next = ""
                    repeat {
                        let batch: [ReviewRule] = try await ReviewClient.send(paths, "rules", ReviewClient.Page(cursor: next))
                        try Task.checkCancellation()
                        values.append(contentsOf: batch)
                        next = batch.count == 25 ? batch.last?.id ?? "" : ""
                    } while !next.isEmpty
                    rules = .ready(values)
                }
                if let currentRule {
                    history = .loading(history.value)
                    let result: ReviewEpisodeHistoryPage = try await ReviewClient.send(paths, "history",
                        ReviewClient.Page(cursor: cursor, ruleId: currentRule))
                    if !Task.isCancelled { history = .ready(result) }
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            if !cursor.isEmpty, (error as? LedgerFieldFailure)?.field == "cursor" { cursors = [""]; return }
            switch route {
            case .rules: rules = .failed(rules.value)
            case .ignoredList: suppressed = .failed(suppressed.value)
            case .historyTitle:
                if rules.value == nil { rules = .failed(nil) }
                history = .failed(history.value)
            }
        }
    }
}
