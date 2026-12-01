import SwiftUI

extension AppLocalization {
    func ledger(_ key: String, _ arguments: String...) -> String {
        let template = catalog("catalog.ledger." + key)
        return arguments.isEmpty ? template : String(format: template, locale: locale, arguments: arguments)
    }

    func ledgerLabel(_ category: String, _ key: String) -> String {
        let name = "catalog.ledger." + category + "." + key
        let value = catalog(name)
        return value == name ? ledger("other") : value
    }
}

@MainActor
final class LedgerNavigation: ObservableObject {
    @Published var selection: String?
    @Published var showDetail = false
    @Published var accountID: String?
    @Published var instrumentID: String?
    @Published var createRequest: CreateRequest?
    @Published var scrollID: String?
    @Published var activityKind: String?
    @Published var range: LedgerDayRange?

    struct CreateRequest: Identifiable {
        let id = UUID()
        let accountID: String?
        let kind: String?
    }

    func open(account id: String, posting kind: String? = nil) {
        accountID = id
        instrumentID = nil
        selection = nil
        showDetail = false
        if let kind { createRequest = CreateRequest(accountID: id, kind: kind) }
    }

    func open(instrument id: String, activityID: String?) {
        accountID = nil
        instrumentID = id
        activityKind = nil
        range = nil
        selection = activityID
        showDetail = activityID != nil
    }

    func select(_ id: String) {
        selection = id
        showDetail = true
    }
}

struct LedgerScreen: View {
    let paths: LedgerPaths?
    let strings: AppLocalization
    @ObservedObject var navigation: LedgerNavigation
    let openAccount: (String) -> Void
    let openInstrument: (String) -> Void

    private struct Query: Equatable {
        let filter: LedgerFilter
        let revision: Int
    }

    private struct DetailQuery: Equatable {
        let id: String?
        let revision: Int
    }

    private struct Editor: Identifiable {
        let id = UUID()
        let accountID: String?
        let suggestedKind: String?
        let intent: LedgerEntryIntent
    }

    private struct Reversal: Identifiable {
        let id: String
    }

    private struct InvestmentAmendment: Identifiable {
        let id = UUID()
        let correction: InvestmentCorrection
    }

    @State private var options: LedgerFormContext?
    @State private var activities: [LedgerActivity] = []
    @State private var next: LedgerCursor?
    @State private var ready = false
    @State private var failed = false
    @State private var appendFailed = false
    @State private var appending = false
    @State private var revision = 0
    @State private var detail: LedgerActivityDetail?
    @State private var detailFailed = false
    @State private var detailRevision = 0
    @State private var editor: Editor?
    @State private var reversal: Reversal?
    @State private var investmentAmendment: InvestmentAmendment?
    @State private var filtersOpen = false

    private var filter: LedgerFilter {
        let calendar = options?.calendar
        return LedgerFilter(accountId: navigation.accountID, instrumentId: navigation.instrumentID,
                            kinds: navigation.activityKind.map { [$0] } ?? [],
                            fromLocalDate: navigation.range.flatMap { calendar?.label($0.start) },
                            toLocalDate: navigation.range.flatMap { calendar?.label($0.end) })
    }
    private var query: Query { Query(filter: filter, revision: revision) }
    private var detailQuery: DetailQuery { DetailQuery(id: navigation.selection, revision: detailRevision) }
    private var selectedDetail: LedgerActivityDetail? { detail?.activity.id == navigation.selection ? detail : nil }

    var body: some View {
        Group {
            if let paths {
                GeometryReader { geometry in
                    let compact = geometry.size.width < 775
                    if compact && navigation.showDetail && navigation.selection != nil {
                        detailSurface(compact: true)
                    } else {
                        HStack(spacing: 0) {
                            recordsSurface(paths, compact: compact)
                            if !compact {
                                Divider()
                                detailSurface(compact: false).frame(width: 318)
                            }
                        }
                    }
                }
                .task(id: query) { await load(paths, query: query) }
                .task(id: detailQuery) { await loadDetail(paths, query: detailQuery) }
                .onChange(of: navigation.createRequest?.id) { presentRequestedEditor() }
                .onReceive(NotificationCenter.default.publisher(for: .externalMCPLedgerChanged)) { _ in
                    revision += 1
                    detailRevision += 1
                }
                .sheet(item: $editor) { request in
                    if let options {
                        LedgerEntryEditor(paths: paths, options: options, accountID: request.accountID,
                                          suggestedKind: request.suggestedKind, intent: request.intent, strings: strings) {
                            editor = nil
                            afterWrite($0)
                        }
                    }
                }
                .sheet(item: $investmentAmendment) { item in
                    if let options {
                        InvestmentEntryEditor(paths: paths, options: options, correction: item.correction,
                                              strings: strings) { id in
                            investmentAmendment = nil
                            afterWrite(id)
                        }
                    }
                }
                .sheet(item: $reversal) { item in
                    LedgerReversalReview(paths: paths, activityID: item.id, strings: strings, options: options) {
                        reversal = nil
                        afterWrite($0)
                    }
                }
            } else {
                ProductStateView(title: strings.text(.ledgerUnconfigured), symbol: "folder",
                                 detail: strings.text(.ledgerUnconfiguredDetail)) {}
            }
        }
    }

    private func recordsSurface(_ paths: LedgerPaths, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack { addButton; Spacer(); filters }
                VStack(alignment: .leading, spacing: 8) { addButton; filters }
            }
            if !ready && !failed {
                ProgressView(strings.ledger("loading")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if activities.isEmpty {
                ProductStateView(title: strings.ledger(failed ? "failed" : "empty"), symbol: failed ? "exclamationmark.triangle" : "list.bullet",
                                 detail: strings.ledger(failed ? "failed.detail" : "empty.detail"), titleID: "ledger-empty") {
                    if failed { Button(strings.text(.retry)) { revision += 1 } }
                }
            } else {
                if failed {
                    HStack {
                        Text(strings.ledger("failed"))
                        Button(strings.text(.retry)) { revision += 1 }
                    }.foregroundStyle(.secondary)
                }
                if compact { compactList } else { activityTable }
                if next != nil {
                    HStack {
                        if appendFailed { Text(strings.ledger("failed")).foregroundStyle(.secondary) }
                        Spacer()
                        if appending {
                            ProgressView().controlSize(.small)
                        } else {
                            Button(strings.ledger(appendFailed ? "retry" : "loadOlder")) { appendPage(paths) }
                                .accessibilityIdentifier("ledger-load-older")
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
#if DEBUG
        .task { await QAWindowCapture.captureIfRequested(suffix: "ledger") }
#endif
    }

    private var addButton: some View {
        Button {
            editor = Editor(accountID: navigation.accountID, suggestedKind: nil, intent: .record)
        } label: {
            Label(strings.ledger("entry.record"), systemImage: "plus")
        }
        .buttonStyle(.borderedProminent)
        .disabled(options == nil)
        .accessibilityIdentifier("ledger-new")
    }

    private var filters: some View {
        Button { filtersOpen.toggle() } label: {
            Label(strings.account("filters"), systemImage: filter == LedgerFilter()
                  ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityIdentifier("ledger-filters")
        .popover(isPresented: $filtersOpen) {
            VStack(alignment: .leading, spacing: 12) {
                if let options {
                    let accounts = options.accounts.map {
                        EntitySearchOption(id: $0.account.id, title: $0.account.name,
                                           detail: $0.institutionName ?? strings.account("type." + $0.account.accountType))
                    }
                    EntitySearchPicker(title: strings.ledger("account"), options: accounts, selection: $navigation.accountID,
                                       strings: strings, accessibilityID: "ledger-filter-account",
                                       emptySelectionTitle: strings.ledger("allAccounts"))
                    if let instruments = options.instruments, !instruments.isEmpty {
                        EntitySearchPicker(title: strings.ledger("instrument"), options: instruments.map {
                            EntitySearchOption(id: $0.id, title: $0.name, detail: "")
                        }, selection: $navigation.instrumentID, strings: strings, accessibilityID: "ledger-filter-instrument",
                           emptySelectionTitle: strings.ledger("allInstruments"))
                    }
                    Picker(strings.ledger("kind"), selection: $navigation.activityKind) {
                        Text(strings.ledger("allKinds")).tag(nil as String?)
                        ForEach(options.activityKinds, id: \.self) { kind in
                            Text(strings.ledgerLabel("kind", kind)).tag(Optional(kind))
                        }
                    }
                    .accessibilityIdentifier("ledger-filter-kind")
                    if let calendar = options.calendar, let today = calendar.day(options.today) {
                        LedgerDateRangePicker(title: strings.ledger("date"), selection: $navigation.range,
                                              dates: calendar, referenceDay: today, strings: strings,
                                              accessibilityID: "ledger-filter-dates")
                    }
                }
                Button(strings.account("clearFilters")) {
                    navigation.accountID = nil
                    navigation.instrumentID = nil
                    navigation.activityKind = nil
                    navigation.range = nil
                }
                .disabled(filter == LedgerFilter())
            }
            .padding(14)
            .frame(width: 275)
        }
    }

    private var activityTable: some View {
        Table(activities, selection: $navigation.selection) {
            TableColumn(strings.ledger("date")) { activity in
                Text(strings.civilDate(activity.effectiveLocalDate)).monospacedDigit()
            }
            .width(min: 86, ideal: 95)
            TableColumn(strings.ledger("kind")) { activity in
                Text(strings.ledgerLabel("kind", activity.kind))
            }
            .width(min: 83, ideal: 120)
            TableColumn(strings.ledger("account")) { activity in
                Text(accountsLabel(activity)).lineLimit(1)
            }
            .width(min: 86, ideal: 108)
            TableColumn(strings.ledger("amount")) { activity in
                Text(amountLabel(activity)).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 88, ideal: 113)
        }
        .accessibilityIdentifier("ledger-table")
    }

    private var compactList: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(activities) { activity in
                    Button { navigation.select(activity.id) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(strings.ledgerLabel("kind", activity.kind)).font(.callout.weight(.semibold))
                                Text(accountsLabel(activity)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 4) {
                                Text(amountLabel(activity)).monospacedDigit()
                                Text(strings.civilDate(activity.effectiveLocalDate))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(activity.id == navigation.selection ? Color.accentColor.opacity(0.17) : .clear,
                                    in: .rect(cornerRadius: 8))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("ledger-row-" + activity.id)
                    .accessibilityAddTraits(activity.id == navigation.selection ? .isSelected : [])
                    .id(activity.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollPosition(id: $navigation.scrollID)
        .accessibilityIdentifier("ledger-compact-list")
    }

    private func detailSurface(compact: Bool) -> some View {
        VStack(spacing: 0) {
            if compact {
                HStack {
                    Button { navigation.showDetail = false } label: {
                        Label(strings.text(.ledgerActivity), systemImage: "chevron.backward")
                    }
                    .accessibilityIdentifier("ledger-detail-back")
                    Spacer()
                }
                .padding(12)
                Divider()
            }
            if let selection = selectedDetail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) { activityDetail(selection) }
                        .padding(16)
                }
                .accessibilityIdentifier("ledger-detail")
#if DEBUG
                .task(id: selection.activity.id) { await QAWindowCapture.captureIfRequested(suffix: "ledger-detail") }
#endif
            } else if detailFailed {
                ProductStateView(title: strings.ledger("failed"), symbol: "exclamationmark.triangle",
                                 detail: strings.ledger("failed.detail")) {
                    Button(strings.text(.retry)) { detailRevision += 1 }
                }
            } else if navigation.selection != nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProductStateView(title: strings.ledger("choose"), symbol: "list.bullet.rectangle",
                                 detail: strings.ledger("choose.detail")) {}
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func activityDetail(_ selection: LedgerActivityDetail) -> some View {
        let activity = selection.activity
        PageHeader(title: strings.ledgerLabel("kind", activity.kind), subtitle: strings.accountDate(activity.effectiveAt)) {
            if selection.undoEligible || selection.fixDraft != nil || selection.repeatDraft != nil {
                Menu {
                    if let draft = selection.fixDraft, selection.fixEligible {
                        Button(strings.ledger("entry.fix")) {
                            let correction = InvestmentCorrection(original: activity, draft: draft)
                            if correction.operation != nil {
                                investmentAmendment = InvestmentAmendment(correction: correction)
                            } else {
                                editor = Editor(accountID: draft.accountId, suggestedKind: draft.kind,
                                                intent: .fix(original: activity, draft: draft))
                            }
                        }
                        .accessibilityIdentifier("ledger-fix")
                    }
                    if selection.undoEligible {
                        Button(strings.ledger("undo"), role: .destructive) { reversal = Reversal(id: activity.id) }
                            .accessibilityIdentifier("ledger-undo")
                    }
                    if let draft = selection.repeatDraft {
                        Button(strings.ledger("entry.repeat")) {
                            editor = Editor(accountID: draft.accountId, suggestedKind: draft.kind,
                                            intent: .repeatEntry(original: activity, draft: draft))
                        }
                        .accessibilityIdentifier("ledger-repeat")
                    }
                } label: {
                    Label(strings.ledger("actions"), systemImage: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .accessibilityIdentifier("ledger-actions")
            }
        }
        if let id = activity.reversesActivityId {
            Button(strings.ledger("original")) { navigation.select(id) }
                .buttonStyle(.link)
        }
        if let id = selection.reversedById {
            Button(strings.ledger("reversal")) { navigation.select(id) }.buttonStyle(.link)
        }
        if activity.correctionGroupId != nil {
            StatusBadge(label: strings.ledger("correction"), symbol: "arrow.trianglehead.clockwise", tone: .neutral)
        }
        if !activity.reason.isEmpty {
            LabeledContent(strings.ledger("entry.reason"), value: strings.ledgerLabel("reason", activity.reason))
        }
        if let note = activity.note, !note.isEmpty {
            Text(note).textSelection(.enabled)
        }
        if let rate = activity.transactionFxRate {
            exactRow(strings.ledger("entry.rate"), rate)
        }
        if !activity.effects.isEmpty {
            SectionPanel {
                VStack(alignment: .leading, spacing: 12) {
                    Text(strings.ledger("effects")).font(.headline)
                    ForEach(activity.effects) { effect in
                        effectRow(effect)
                    }
                }
            }
        }
        if let resulting = activity.resulting, !resulting.isEmpty {
            SectionPanel {
                VStack(alignment: .leading, spacing: 12) {
                    Text(strings.ledger("result")).font(.headline)
                    ForEach(Array(resulting.enumerated()), id: \.offset) { _, point in
                        let label = point.accountId.flatMap { options?.accountName($0) } ?? point.name
                        if let amount = point.amount, let currency = point.currency {
                            exactRow(label, Money(amount: amount, currency: currency).display(strings))
                        } else if let quantity = point.quantity {
                            exactRow(label, quantity)
                        }
                    }
                }
            }
        }
    }

    private func effectRow(_ effect: LedgerEffect) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            exactRow(strings.ledgerLabel("role", effect.role), effect.money?.display(strings) ?? effect.quantity ?? strings.text(.notAvailableMark))
            let holder = effect.holdingId.flatMap { id in options?.holdings?.first(where: { $0.id == id }) }
            if let id = effect.accountId ?? holder?.accountId, let name = options?.accountName(id) {
                Button(options?.disambiguatedAccount(id, fallback: name) ?? name) { openAccount(id) }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("ledger-account-" + id)
            }
            if let id = effect.instrumentId, let name = options?.instruments?.first(where: { $0.id == id })?.name {
                Button(name) { openInstrument(id) }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("ledger-instrument-" + id)
            }
        }
    }

    private func exactRow(_ title: String, _ value: String) -> some View {
        LabeledContent(title) { Text(value).monospacedDigit().textSelection(.enabled) }
    }

    private func accountsLabel(_ activity: LedgerActivity) -> String {
        var visited: Set<String> = []
        let linkedAccounts = activity.effects.compactMap { effect in
            effect.accountId ?? options?.holdings?.first(where: { $0.id == effect.holdingId })?.accountId
        }
        let ids = linkedAccounts + (activity.resulting?.compactMap(\.accountId) ?? [])
        let names = ids.filter { visited.insert($0).inserted }.compactMap { options?.accountName($0) }
        if !names.isEmpty { return names.joined(separator: " · ") }
        if let id = activity.effects.compactMap(\.instrumentId).first,
           let name = options?.instruments?.first(where: { $0.id == id })?.name { return name }
        return strings.text(.notAvailableMark)
    }

    private func amountLabel(_ activity: LedgerActivity) -> String {
        let effects = activity.effects.filter { $0.money != nil }
        if let first = effects.first, let money = first.money {
            if let received = effects.first(where: { $0.direction != first.direction && $0.money?.currency != money.currency }),
               let destination = received.money {
                return money.display(strings) + " · " + destination.display(strings)
            }
            return money.display(strings)
        }
        return activity.effects.compactMap(\.quantity).first ?? strings.text(.notAvailableMark)
    }

    private func load(_ paths: LedgerPaths, query: Query) async {
        failed = false
        do {
            if options == nil || query.revision > 0 {
                let context = try await LedgerClient.options(paths)
                guard !Task.isCancelled else { return }
                options = context
                presentRequestedEditor()
            }
            var readFilter = query.filter
            if ready { readFilter.limit = max(readFilter.limit, min(activities.count, 200)) }
            let page = try await LedgerClient.page(paths, filter: readFilter)
            guard !Task.isCancelled, filter == query.filter else { return }
            activities = page.activities
            next = page.hasMore ? page.next : nil
            ready = true
            appendFailed = false
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }

    private func appendPage(_ paths: LedgerPaths) {
        guard let next, !appending else { return }
        let current = query
        appending = true
        appendFailed = false
        Task {
            defer { appending = false }
            do {
                let page = try await LedgerClient.page(paths, filter: current.filter.continuing(from: next))
                guard query == current else { return }
                let existing = Set(activities.map(\.id))
                activities.append(contentsOf: page.activities.filter { !existing.contains($0.id) })
                self.next = page.hasMore ? page.next : nil
            } catch {
                if query == current { appendFailed = true }
            }
        }
    }

    private func loadDetail(_ paths: LedgerPaths, query: DetailQuery) async {
        detailFailed = false
        guard let id = query.id else { detail = nil; return }
        do {
            let value = try await LedgerClient.detail(paths, id: id)
            guard !Task.isCancelled, id == navigation.selection else { return }
            detail = value
        } catch {
            guard !Task.isCancelled else { return }
            detail = nil
            detailFailed = true
        }
    }

    private func presentRequestedEditor() {
        guard options != nil, let request = navigation.createRequest else { return }
        navigation.createRequest = nil
        editor = Editor(accountID: request.accountID, suggestedKind: request.kind, intent: .record)
    }

    private func afterWrite(_ id: String) {
        navigation.select(id)
        revision += 1
        detailRevision += 1
    }
}

private struct LedgerReversalReview: View {
    let paths: LedgerPaths
    let activityID: String
    let strings: AppLocalization
    let options: LedgerFormContext?
    let completed: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var plan: LedgerPlan?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(strings.ledger("undo.title")).font(.title2.weight(.semibold))
            Text(strings.ledger("undo.detail")).foregroundStyle(.secondary)
            if let plan {
                ForEach(Array((plan.preview.review ?? []).enumerated()), id: \.offset) { _, change in
                    let label = options?.disambiguatedAccount(change.accountId, fallback: change.accountName) ?? change.accountName
                    let unit = change.currency.map { " " + $0 } ?? ""
                    LabeledContent(label) {
                        Text(strings.ledger("change", change.before + unit, change.after + unit)).monospacedDigit()
                    }
                }
            }
            if let error {
                StatusBadge(label: error, symbol: "exclamationmark.circle", tone: .loss)
                    .accessibilityIdentifier("ledger-undo-error")
            }
            HStack {
                Button(strings.catalog("catalog.cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if let plan {
                    Button(strings.ledger("undo.confirm"), role: .destructive) { confirm(plan) }
                        .accessibilityIdentifier("ledger-undo-confirm")
                } else if error != nil {
                    Button(strings.text(.retry)) { Task { await load() } }
                }
            }
            .disabled(busy)
        }
        .padding(20)
        .frame(minWidth: 360, idealWidth: 480)
        .interactiveDismissDisabled()
        .task { await load() }
    }

    private func load() async {
        busy = true
        defer { busy = false }
        error = nil
        do { plan = try await LedgerClient.preview(paths, operation: "undo", activityID: activityID) }
        catch { self.error = strings.ledger("entry.previewError") }
    }

    private func confirm(_ plan: LedgerPlan) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let result = try await LedgerClient.confirm(paths, planID: plan.planId)
                completed(result.activity.id)
            } catch LedgerFailure.backend("stale_preview") {
                self.plan = nil
                error = strings.ledger("entry.stale")
            } catch let failure as LedgerFieldFailure where failure.code == "not_found" && failure.field == "planId" {
                self.plan = nil
                error = strings.ledger("entry.stale")
            } catch {
                self.error = strings.ledger("entry.confirmError")
            }
        }
    }

    private func cancel() {
        guard !busy else { return }
        busy = true
        Task {
            if let plan { try? await LedgerClient.discard(paths, planID: plan.planId) }
            dismiss()
        }
    }
}
