import SwiftUI

extension AppLocalization {
    func wealthReport(_ key: String, _ arguments: String...) -> String {
        let template = catalog("catalog.wealthReports." + key)
        return arguments.isEmpty ? template : String(format: template, locale: locale, arguments: arguments)
    }

    func reportRange(_ period: WealthReportPeriod) -> String {
        let from = period.available ? period.from : period.start
        let to = period.available ? period.to : period.end
        return from == to ? civilDate(from) : text(.dateRange, civilDate(from), civilDate(to))
    }
}

extension WealthReportRow {
    var canCreate: Bool { period.available && !period.preview && version == 0 }

    var reportState: String {
        if period.preview { return "preview" }
        if version == 0 { return "missing" }
        return stale ? "stale" : "saved"
    }

    var verification: WealthReportVerification {
        WealthReportVerification(reason: staleReason, from: staleFrom)
    }
}

// A verification date is the possible start of an impact, never a claim
// that a balance changed. Keep dates as civil labels in the ledger's zone.
struct WealthReportVerification {
    let reason: String
    let from: String?

    init(reason: String?, from: String?) {
        let code = reason ?? "unverified"
        switch code {
        case "activity", "valuation", "price", "fx", "multiple":
            self.reason = code
            self.from = from.flatMap { LedgerCalendar(timeZone: .gmt).day($0) == nil ? nil : $0 }
        case "policy":
            self.reason = "policy"
            self.from = nil
        default:
            self.reason = "unverified"
            self.from = nil
        }
    }

    func label(_ strings: AppLocalization) -> String {
        let cause = strings.wealthReport("reason." + reason)
        guard let from else { return cause }
        return strings.wealthReport("possibleFrom", strings.civilDate(from), cause)
    }

    static func summary(_ rows: [WealthReportRow], strings: AppLocalization) -> String {
        let impacts = rows.map(\.verification)
        let reasons = Set(impacts.map(\.reason))
        let dates = impacts.compactMap(\.from)
        // The earliest known date is unsafe as a lower bound if even one
        // report has an unknown impact window.
        let reason = reasons.count == 1 ? reasons.first : (reasons.contains("unverified") ? "unverified" : "multiple")
        let first = dates.count == impacts.count ? dates.min() : nil
        let impact = WealthReportVerification(reason: reason, from: first)
        return strings.wealthReport("recheck", impact.label(strings))
    }
}

@MainActor
final class WealthReportsNavigation: ObservableObject {
    static let kinds = ["week", "month", "quarter", "year"]

    struct Reading {
        // Only an explicit historical selection stays fixed as the list refreshes.
        private(set) var pinnedVersion: Int?
        var currency: String?
        var metric = WealthHistoryMetric.netWorth
        var selectedDay: String?
        var trendTable = false
        var topics = WealthReportTopicState()
        var highlightsOpen = true
        var sourcesOpen = false
        var sourcePage = 0
        var compare = false
        var comparisonVersion: Int?

        func version(for row: WealthReportRow) -> Int {
            pinnedVersion ?? row.version
        }

        mutating func selectVersion(_ version: Int, latest: Int) {
            pinnedVersion = version == latest ? nil : version
            comparisonVersion = nil
            sourcePage = 0
        }

        mutating func followLatest() {
            pinnedVersion = nil
            compare = false
            comparisonVersion = nil
            sourcePage = 0
        }
    }

    struct Selection {
        var kind = "month"
        var year = ""
        var state = "all"
        var weekRule: String?
        var periodID: String?
        var noLastMonth = false
    }

    struct ListScope: Equatable {
        let paths: LedgerPaths
        let weekStart: String
    }

    typealias ListRead = KeyedRead<ListScope, Int, WealthReportList>

    struct Generation {
        var total: Int
        var singlePeriodID: String?
        var changed = 0
        var unchanged = 0
        var failed: [WealthReportPeriod] = []
        var completed: Int { changed + unchanged + failed.count }
        var cancelled = false
    }

    @Published var selection = Selection()
    @Published var reading = Reading()
    @Published var generation: Generation?
    @Published private(set) var generatedDetails: [String: WealthReportDetail] = [:]
    @Published private(set) var busy = false
    @Published var revision = 0
    var indexOffset: CGFloat = 0
    var detailOffset: CGFloat = 0
    private var owner: LedgerPaths?
    private var generationTask: Task<Void, Never>?
    private var generationToken = UUID()

    func captureVisit() -> NavigationVisit {
        NavigationVisit(.page(.wealthReports), owner: self,
                        snapshot: VisitSnapshot(self, \.selection, \.reading, \.indexOffset, \.detailOffset))
    }

    // Only the explicit Overview action may generate the month printed on
    // its button. The request never participates in back/forward snapshots.
    private var requestedMonth: String?

    func openMonth(_ start: String, paths: LedgerPaths) {
        prepare(paths)
        selection = Selection()
        open(nil)
        indexOffset = 0
        requestedMonth = start
    }

    func takeMonthRequest(for paths: LedgerPaths) -> String? {
        guard owner == paths else { return nil }
        defer { requestedMonth = nil }
        return requestedMonth
    }

    func cancelMonthRequest() {
        requestedMonth = nil
    }

    func loadList(_ task: ReportReadTask<ListScope>, into read: Binding<ListRead>,
                  operation: () async throws -> WealthReportList) async {
        let scope = task.scope
        prepare(scope.paths)
        await task.load(read, operation: operation)
        // A failed refresh can leave a previous list on screen. Keep the
        // requested month for a retry until the current read succeeds.
        let result = read.wrappedValue
        guard !Task.isCancelled, owner == scope.paths, revision == task.revision,
              !result.failed(for: scope, revision: task.revision),
              result.hasValue(for: scope, revision: task.revision),
              let list = result.value(for: scope, revision: task.revision) else { return }
        reconcileWeeks(list.rows, weekStart: scope.weekStart)
        for row in list.rows where row.version > 0 {
            if let cached = generatedDetails[row.id], row.version >= cached.version {
                generatedDetails.removeValue(forKey: row.id)
            }
        }
        guard let month = takeMonthRequest(for: scope.paths), selection.periodID == nil,
              selection.kind == "month" else { return }
        let row = list.rows.first { $0.period.kind == "month" && $0.period.start == month && !$0.period.preview }
        selection.noLastMonth = row == nil
        openOrCreate(row, paths: scope.paths)
    }

    func isGenerating(_ period: WealthReportPeriod) -> Bool {
        busy && generation?.singlePeriodID == period.id
    }

    func prepare(_ paths: LedgerPaths) {
        guard owner != paths else { return }
        if owner != nil {
            generationTask?.cancel()
            generationTask = nil
            generationToken = UUID()
            selection = Selection()
            requestedMonth = nil
            reading = Reading()
            indexOffset = 0
            detailOffset = 0
            generation = nil
            generatedDetails = [:]
            busy = false
        }
        owner = paths
    }

    func open(_ row: WealthReportRow?) {
        selection.periodID = row?.period.id
        requestedMonth = nil
        reading = Reading()
        detailOffset = 0
        if !busy { generation = nil }
    }

    func step(to row: WealthReportRow) {
        let previous = reading
        open(row)
        reading.currency = previous.currency
        reading.metric = previous.metric
    }

    // Creation is limited to explicit create actions. Restoring a visit, stepping
    // through periods and viewing a stale report must never write an archive.
    func openOrCreate(_ row: WealthReportRow?, paths: LedgerPaths) {
        open(row)
        if let row, row.canCreate { generate([row.period], paths: paths, single: true) }
    }

    // Go lists all weeks for the current preference and only saved weeks for
    // previous preferences. A restored visit or ledger change may reference a removed period.
    func reconcileWeeks(_ rows: [WealthReportRow], weekStart: String) {
        if let id = selection.periodID {
            if let row = rows.first(where: { $0.id == id }) {
                if selection.kind == "week" {
                    selection.weekRule = row.period.weekStart == weekStart ? nil : row.period.weekStart
                }
            } else {
                open(nil)
            }
        }
        guard let rule = selection.weekRule else { return }
        if !rows.contains(where: { $0.period.kind == "week" && $0.period.weekStart == rule }) {
            selection.weekRule = nil
            if selection.kind == "week" { selection.year = "" }
        }
    }

    // A batch commits one report at a time. Stopping does not roll back published versions.
    func generate(_ rows: [WealthReportPeriod], paths: LedgerPaths, single: Bool = false, comparingTo previous: Int? = nil) {
        guard !busy, !rows.isEmpty, paths == owner else { return }
        generationTask?.cancel()
        let token = UUID()
        generationToken = token
        busy = true
        generation = Generation(total: rows.count, singlePeriodID: single ? rows.first?.id : nil)
        generationTask = Task { [weak self] in
            for period in rows {
                guard let self, self.owner == paths, self.generationToken == token,
                      !Task.isCancelled, self.generation?.cancelled == false else { break }
                do {
                    let result = try await WealthReportsClient.generate(paths, period)
                    guard self.owner == paths, self.generationToken == token, !Task.isCancelled else { return }
                    if result.changed { self.generation?.changed += 1 } else { self.generation?.unchanged += 1 }
                    if single || self.selection.periodID == period.id {
                        self.generatedDetails[period.id] = result
                    }
                    if single, self.selection.periodID == period.id, self.reading.pinnedVersion == nil {
                        self.reading.followLatest()
                        if result.changed, let previous, result.versions.contains(previous), previous != result.version {
                            self.reading.compare = true
                            self.reading.comparisonVersion = previous
                            self.detailOffset = 0
                        }
                    }
                } catch is CancellationError {
                    guard self.owner == paths, self.generationToken == token else { return }
                    self.generation?.cancelled = true
                    break
                } catch {
                    guard self.owner == paths, self.generationToken == token else { return }
                    self.generation?.failed.append(period)
                }
            }
            guard let self, self.owner == paths, self.generationToken == token else { return }
            self.generationTask = nil
            self.busy = false
            self.revision += 1
        }
    }
}

struct WealthReportsScreen: View {
    let paths: LedgerPaths?
    let strings: AppLocalization
    let weekStart: String
    @ObservedObject var navigation: WealthReportsNavigation
    let openHistory: (String, WealthHistoryRange) -> Void
    let openChanges: (AssetChangesQuery) -> Void
    let openReturns: (ReturnAnalysisNavigation.Handoff) -> Void
    let openActivity: (String?, String?, String?) -> Void
    let openAccount: (String) -> Void
    let openMaintenance: (MarketTarget?, WealthHistoryRange?) -> Void

    private typealias Scope = WealthReportsNavigation.ListScope

    @State private var listRead = WealthReportsNavigation.ListRead()
    @State private var batch: ReportBatchMode?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.calendar) private var ledgerCalendar

    private var scope: Scope? { paths.map { Scope(paths: $0, weekStart: weekStart) } }
    private var list: WealthReportList? { scope.flatMap { listRead.retainedValue(for: $0) } }
    private var selection: WealthReportsNavigation.Selection { navigation.selection }
    private var currentRow: WealthReportRow? {
        guard let id = selection.periodID else { return nil }
        return list?.rows.first { $0.period.id == id }
    }

    var body: some View {
        Group {
            if let scope {
                let task = ReportReadTask(scope: scope, revision: navigation.revision, retry: 0)
                let failed = listRead.failed(for: scope, revision: navigation.revision)
                VStack(alignment: .leading, spacing: 0) {
                    if failed {
                        InlineErrorBanner(message: strings.wealthReport("loadFailed"), retryTitle: strings.text(.retry),
                                          retry: refresh)
                            .padding(.horizontal, MainPageLayout.inset)
                    }
                    generationNotice(scope.paths)
                    if let list {
                        if let row = currentRow {
                            WealthReportReadingView(paths: scope.paths, strings: strings, list: list, row: row, weekStart: weekStart,
                                                    navigation: navigation, series: series(list),
                                                    openHistory: openHistory, openChanges: openChanges, openReturns: openReturns,
                                                    openActivity: openActivity, openAccount: openAccount,
                                                    openMaintenance: openMaintenance)
                        } else {
                            index(list)
                        }
                    } else if !failed {
                        PanelLoadingState(title: strings.text(.ledgerLoading))
                    }
                }
                .task(id: task) {
                    await navigation.loadList(task, into: $listRead) {
                        try await WealthReportsClient.list(scope.paths, weekStart: scope.weekStart)
                    }
                }
                .sheet(item: $batch) { mode in
                    if let list {
                        WealthReportBatchSheet(list: list, strings: strings, mode: mode, kind: selection.kind,
                                               weekStart: scope.weekStart) { periods in
                            batch = nil
                            navigation.generate(periods, paths: scope.paths)
                        }
                    }
                }
            } else {
                ProductStateView(title: strings.text(.ledgerUnconfigured), symbol: "folder",
                                 detail: strings.text(.ledgerUnconfiguredDetail)) {}
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onLedgerInvalidation(paths, scope: [.reports, .reportArchive], refresh: refresh)
        .onChange(of: scenePhase) { _, phase in if phase == .active { refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange)) { _ in refresh() }
        .task(id: "\(list?.timezone ?? "")|\(list?.today ?? "")") {
            let now = Date.now
            var calendar = ledgerCalendar
            if let id = list?.timezone, let zone = TimeZone(identifier: id) {
                calendar.timeZone = zone
            }
            guard let boundary = calendar.dateInterval(of: .day, for: now)?.end else { return }
            let delay = max(1, boundary.timeIntervalSince(now) + 1)
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return }
            refresh()
        }
        .mainPage(strings: strings, back: back) {
            PageRefreshButton(title: strings.wealthReport("refresh"), id: "wealth-reports-refresh", action: refresh)
            if currentRow == nil {
                Button { batch = .missing } label: {
                    PageActionLabel(title: strings.wealthReport("batch"), symbol: "calendar.badge.plus")
                }
                .disabled(list == nil || navigation.busy)
                .help(strings.wealthReport("batch"))
                .accessibilityIdentifier("wealth-reports-batch")
            }
        }
    }

    private var back: PageBackAction? {
        guard currentRow != nil else { return nil }
        return PageBackAction(title: strings.text(.wealthReports), id: "wealth-reports-back", closesOnEscape: true) {
            navigation.open(nil)
        }
    }

    private func refresh() { navigation.revision += 1 }

    private func series(_ list: WealthReportList) -> [WealthReportRow] {
        list.rows.filter {
            $0.period.kind == selection.kind &&
                (selection.kind != "week" || $0.period.weekStart == (selection.weekRule ?? weekStart))
        }
    }

    private func index(_ list: WealthReportList) -> some View {
        let rows = series(list)
        let history = rows.filter { !$0.period.preview }
        let stale = list.rows.filter { !$0.period.preview && $0.version > 0 && $0.stale }
        let years = Set(history.map { String($0.period.end.prefix(4)) }).sorted(by: >)
        let filtered = history.filter {
            (selection.year.isEmpty || $0.period.end.hasPrefix(selection.year)) &&
                (selection.state == "all" || selection.state == $0.reportState)
        }
        return MaintenancePageScroll(offset: $navigation.indexOffset, accessibilityID: "wealth-reports-index") {
            VStack(alignment: .leading, spacing: 14) {
                typeSelector(list)
                if !stale.isEmpty {
                    let bannerMessage = stale.count == 1
                        ? strings.wealthReport("needsUpdateOne")
                        : strings.wealthReport("needsUpdate", strings.count(stale.count))
                    SemanticBanner(message: bannerMessage,
                                   detail: WealthReportVerification.summary(stale, strings: strings),
                                   tone: .warning, symbol: "clock.arrow.circlepath",
                                   actionTitle: strings.wealthReport("review"), actionID: "wealth-reports-review") {
                        batch = .stale
                    }
                    .disabled(navigation.busy)
                }
                if selection.noLastMonth {
                    SemanticBanner(message: strings.wealthReport("noLastMonth"),
                                   tone: .neutral, symbol: "info.circle")
                }
                if let preview = rows.first(where: { $0.period.preview }) {
                    SectionPanel(style: .prominent) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                Text(list.householdName)
                                    .font(.headline).accessibilityAddTraits(.isHeader)
                                CurrencyCodeLabel(code: list.baseCurrency, locale: strings.locale)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            reportRow(preview)
                        }
                    }
                }
                SectionPanel {
                    VStack(alignment: .leading, spacing: 10) {
                        ChartHeader(title: strings.wealthReport("history"), subtitle: strings.wealthReport("household", list.baseCurrency)) {
                            filters(years)
                        }
                        if filtered.isEmpty {
                            PanelEmptyState(title: strings.wealthReport(history.isEmpty ? "noHistory" : "noMatches"),
                                            symbol: "calendar", minHeight: 68)
                        } else {
                            LazyVStack(spacing: 0) {
                                AlternatingRows(filtered, interactive: false) { row in
                                    reportRow(row)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func typeSelector(_ list: WealthReportList) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                kinds
                Spacer(minLength: 12)
                weekRule(list)
            }
            VStack(alignment: .leading, spacing: 8) {
                kinds
                weekRule(list)
            }
        }
    }

    private var kinds: some View {
        GlassSegmentedPicker(title: strings.wealthReport("type"), selection: $navigation.selection.kind,
                             options: WealthReportsNavigation.kinds, accessibilityID: "wealth-reports-kind") {
            strings.wealthReport($0)
        }
        .onChange(of: selection.kind) {
            navigation.selection.year = ""
            navigation.selection.state = "all"
            navigation.selection.noLastMonth = false
        }
    }

    @ViewBuilder private func weekRule(_ list: WealthReportList) -> some View {
        if selection.kind == "week", list.rows.contains(where: { $0.period.kind == "week" && $0.period.weekStart != weekStart }) {
            Picker(strings.wealthReport("weekRule"), selection: Binding(
                get: { selection.weekRule ?? weekStart },
                set: { navigation.selection.weekRule = $0; navigation.selection.year = "" }
            )) {
                ForEach(["monday", "sunday"], id: \.self) { rule in
                    Text(strings.wealthReport(rule)).tag(rule)
                }
            }
            .fixedSize()
        }
    }

    private func filters(_ years: [String]) -> some View {
        HStack(spacing: 6) {
            Picker(strings.wealthReport("yearFilter"), selection: $navigation.selection.year) {
                Text(strings.wealthReport("allYears")).tag("")
                ForEach(years, id: \.self) { Text(verbatim: $0).tag($0) }
            }
            .accessibilityIdentifier("wealth-reports-year")
            Picker(strings.wealthReport("status"), selection: $navigation.selection.state) {
                ForEach(["all", "saved", "stale", "missing"], id: \.self) {
                    Text(strings.wealthReport($0)).tag($0)
                }
            }
            .accessibilityIdentifier("wealth-reports-status")
        }
        .labelsHidden().fixedSize()
    }

    private func reportRow(_ row: WealthReportRow) -> some View {
        let period = row.period
        return Button {
            if let paths { navigation.openOrCreate(row, paths: paths) }
        } label: {
            HStack(spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        periodLabel(row)
                        Spacer(minLength: 12)
                        rowAmounts(row).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        periodLabel(row)
                        rowAmounts(row)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if period.available {
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .interactiveRow(cornerRadius: 8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!period.available || (row.canCreate && navigation.busy))
        .accessibilityIdentifier("wealth-report-" + period.kind + "-" + period.start)
    }

    private func periodLabel(_ row: WealthReportRow) -> some View {
        let badgeTone: ProductTone = switch row.reportState {
        case "saved": .success
        case "stale": .warning
        default: .neutral
        }
        let badgeSymbol: String = switch row.reportState {
        case "saved": "checkmark.circle.fill"
        case "stale": "clock.arrow.circlepath"
        case "preview": "clock"
        default: "doc.badge.plus"
        }
        var notes: [String] = []
        if row.version > 0 { notes.append(strings.wealthReport("version", strings.count(row.version))) }
        if row.stale { notes.append(strings.wealthReport("reason." + row.verification.reason)) }
        if row.period.start < row.period.from { notes.append(strings.wealthReport("sinceOpening")) }
        return VStack(alignment: .leading, spacing: 5) {
            Text(strings.reportRange(row.period)).font(.body.weight(.medium)).monospacedDigit()
            HStack(spacing: 8) {
                StatusBadge(label: strings.wealthReport(row.reportState), symbol: badgeSymbol, tone: badgeTone)
                    .font(.caption)
                if !notes.isEmpty {
                    Text(notes.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .help(row.stale ? row.verification.label(strings) : "")
                }
            }
        }
    }

    @ViewBuilder private func rowAmounts(_ row: WealthReportRow) -> some View {
        if row.period.preview || row.version == 0 {
            Text(strings.wealthReport(row.period.preview ? (row.period.available ? "openPreview" : "noClosed") : "create"))
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    rowAmount(row.closing, change: false)
                    rowAmount(row.change, change: true)
                }.fixedSize()
                VStack(alignment: .leading, spacing: 5) {
                    rowAmount(row.closing, change: false)
                    rowAmount(row.change, change: true)
                }
            }
        }
    }

    private func rowAmount(_ amount: WealthReportAmount?, change: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(change ? strings.asset("change") : strings.text(.netWorth))
                .font(.caption).foregroundStyle(.secondary)
            WealthReportValue(amount: amount, strings: strings, change: change, selectable: false)
        }
    }

    private func batchResultMessage(_ progress: WealthReportsNavigation.Generation) -> String {
        if progress.total == 1 && progress.failed.isEmpty {
            return strings.wealthReport(progress.changed > 0 ? "generated" : "unchanged")
        }
        var parts: [String] = []
        if progress.changed > 0 { parts.append(strings.wealthReport("resultSaved", strings.count(progress.changed))) }
        if progress.unchanged > 0 { parts.append(strings.wealthReport("resultUnchanged", strings.count(progress.unchanged))) }
        if !progress.failed.isEmpty { parts.append(strings.wealthReport("resultFailed", strings.count(progress.failed.count))) }
        let skipped = max(0, progress.total - progress.completed)
        if skipped > 0 { parts.append(strings.wealthReport("resultSkipped", strings.count(skipped))) }
        return parts.isEmpty ? strings.wealthReport("unchanged") : parts.joined(separator: " · ")
    }

    @ViewBuilder private func generationNotice(_ paths: LedgerPaths) -> some View {
        if let progress = navigation.generation,
           navigation.busy || !progress.failed.isEmpty || progress.total > 1 ||
            (currentRow?.stale != true && navigation.reading.pinnedVersion == nil &&
             (progress.singlePeriodID == nil || progress.singlePeriodID == currentRow?.id)) {
            Group {
                if navigation.busy {
                    SectionPanel(style: .inset) {
                        HStack(spacing: 12) {
                            ProgressView(value: Double(progress.completed), total: Double(progress.total)) {
                                Text(strings.wealthReport("progress", strings.count(progress.completed), strings.count(progress.total)))
                                    .font(.callout)
                            }
                            if progress.total > 1 {
                                Button(strings.wealthReport("stop")) { navigation.generation?.cancelled = true }
                                    .disabled(progress.cancelled)
                            }
                        }
                    }
                } else {
                    let hasFailure = !progress.failed.isEmpty
                    let tone: ProductTone = hasFailure ? .loss : (progress.changed > 0 ? .success : .neutral)
                    let symbol = hasFailure ? "exclamationmark.circle" : (progress.changed > 0 ? "checkmark.circle.fill" : "checkmark.circle")
                    HStack(spacing: 8) {
                        SemanticBanner(message: batchResultMessage(progress), tone: tone, symbol: symbol,
                                       actionTitle: hasFailure ? strings.text(.retry) : nil,
                                       action: hasFailure ? {
                                           navigation.generate(progress.failed, paths: paths, single: progress.total == 1)
                                       } : nil)
                        Button { navigation.generation = nil } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(strings.catalog("catalog.closeDetail"))
                    }
                }
            }
            .padding(.horizontal, MainPageLayout.inset)
            .padding(.bottom, 8)
            .accessibilityIdentifier("wealth-reports-progress")
        }
    }
}

enum ReportBatchMode: String, Identifiable, CaseIterable {
    case missing, stale, existing, since
    var id: String { rawValue }

    func includes(_ row: WealthReportRow, weekStart: String) -> Bool {
        guard !row.period.preview, row.period.available else { return false }
        switch self {
        case .missing:
            return row.version == 0 && (row.period.kind != "week" || row.period.weekStart == weekStart)
        case .stale: return row.version > 0 && row.stale
        case .existing, .since: return row.version > 0
        }
    }
}

private struct WealthReportBatchSheet: View {
    let list: WealthReportList
    let strings: AppLocalization
    let weekStart: String
    let submit: ([WealthReportPeriod]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var mode: ReportBatchMode
    @State private var types: Set<String>
    @State private var range: LedgerDayRange?
    @State private var start: Date?
    @State private var excluded: Set<String> = []

    init(list: WealthReportList, strings: AppLocalization, mode: ReportBatchMode, kind: String, weekStart: String,
         submit: @escaping ([WealthReportPeriod]) -> Void) {
        self.list = list
        self.strings = strings
        self.weekStart = weekStart
        self.submit = submit
        _mode = State(initialValue: mode)
        _types = State(initialValue: mode == .missing ? [kind] : Set(WealthReportsNavigation.kinds))
    }

    private func matches(_ row: WealthReportRow, dates: LedgerCalendar) -> Bool {
        guard types.contains(row.period.kind), mode.includes(row, weekStart: weekStart) else { return false }
        if mode == .since {
            guard let start else { return false }
            return row.period.end >= dates.label(start)
        }
        guard let range else { return true }
        return row.period.end >= dates.label(range.start) && row.period.start <= dates.label(range.end)
    }

    var body: some View {
        if let zone = TimeZone(identifier: list.timezone),
           let first = LedgerCalendar(timeZone: zone).day(list.originDate),
           let last = LedgerCalendar(timeZone: zone).day(list.today), first <= last {
            editor(dates: LedgerCalendar(timeZone: zone), bounds: first...last)
        } else {
            ProductStateView(title: strings.wealthReport("loadFailed"), symbol: "calendar", detail: "") {
                Button(strings.catalog("catalog.cancel")) { dismiss() }
            }
            .frame(width: 390, height: 240)
        }
    }

    private func editor(dates: LedgerCalendar, bounds: ClosedRange<Date>) -> some View {
        let candidates = list.rows.filter { matches($0, dates: dates) }
        let selected = candidates.filter { !excluded.contains($0.period.id) }
        let allSelected = !candidates.isEmpty && selected.count == candidates.count
        return EditorSheet(title: strings.wealthReport("batchTitle"), issueField: Optional<String>.none,
                           busy: false, dismissLocked: false, preferredWidth: 570, scrollHeight: 420, maxWidth: 700) {
            VStack(alignment: .leading, spacing: 14) {
                ResponsiveFormRows {
                    VStack(alignment: .leading, spacing: 10) {
                        FormPickerRow(title: strings.wealthReport("operation"), selection: $mode,
                                      options: ReportBatchMode.allCases, accessibilityID: "wealth-batch-mode") {
                            strings.wealthReport("batch." + $0.rawValue)
                        }
                        LabeledContent(strings.wealthReport("type")) {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 105))], alignment: .leading, spacing: 6) {
                                ForEach(WealthReportsNavigation.kinds, id: \.self) { kind in
                                    Toggle(strings.wealthReport(kind), isOn: Binding(
                                        get: { types.contains(kind) },
                                        set: { if $0 { types.insert(kind) } else { types.remove(kind) } }
                                    ))
                                    .toggleStyle(.checkbox)
                                    .accessibilityIdentifier("wealth-batch-" + kind)
                                }
                            }
                        }
                        if mode == .since {
                            LedgerDateField(title: strings.wealthReport("since"), selection: $start,
                                            dates: dates, strings: strings, accessibilityID: "wealth-batch-start",
                                            lowerBound: bounds.lowerBound, upperBound: bounds.upperBound)
                        } else {
                            LabeledContent(strings.asset("period")) {
                                LedgerDateRangePicker(title: strings.asset("period"), selection: $range, dates: dates,
                                                      referenceDay: bounds.upperBound, strings: strings,
                                                      accessibilityID: "wealth-batch-range", allowedDays: bounds)
                            }
                        }
                    }
                }
                if mode == .missing, types.contains("week") {
                    Text(strings.wealthReport("batchWeekStart", strings.wealthReport(weekStart)))
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("wealth-batch-week-start")
                } else if mode != .missing {
                    Text(strings.wealthReport("retention"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                if mode == .since, start == nil {
                    PanelEmptyState(title: strings.wealthReport("chooseStartDate"), symbol: "calendar")
                } else if candidates.isEmpty {
                    PanelEmptyState(title: strings.wealthReport("noMatches"), symbol: "calendar")
                } else {
                    if candidates.count > 1 {
                        HStack {
                            Spacer()
                            Button(strings.wealthReport(allSelected ? "deselectAll" : "selectAll")) {
                                if allSelected {
                                    excluded = Set(candidates.map(\.period.id))
                                } else {
                                    excluded.subtract(candidates.map(\.period.id))
                                }
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                    }
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(candidates, id: \.period.id) { row in
                            Toggle(isOn: Binding(get: { !excluded.contains(row.period.id) }, set: { enabled in
                                if enabled { excluded.remove(row.period.id) } else { excluded.insert(row.period.id) }
                            })) {
                                let kind = row.period.kind == "week"
                                    ? strings.wealthReport("weekStarting", strings.wealthReport(row.period.weekStart))
                                    : strings.wealthReport(row.period.kind)
                                let title = kind + " · " + strings.reportRange(row.period)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(title + " · " + strings.wealthReport(row.reportState)).monospacedDigit()
                                    if row.stale {
                                        Text(row.verification.label(strings)).font(.caption).financialValueTone(.warning)
                                    }
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                }
            }
            .padding(.trailing, 4)
        } banner: {
            EmptyView()
        } footer: {
            HStack {
                Button(strings.catalog("catalog.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(strings.wealthReport("run", strings.count(selected.count))) {
                    submit(selected.map(\.period))
                }
                .disabled(selected.isEmpty)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("wealth-batch-run")
            }
        }
        .onChange(of: mode) { _, newMode in
            excluded.removeAll()
            if newMode == .since && start == nil {
                start = bounds.lowerBound
            }
        }
    }
}
