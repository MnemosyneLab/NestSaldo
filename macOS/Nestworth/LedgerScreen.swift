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
    @Published var activityKinds: Set<String> = []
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
        activityKinds = []
        range = nil
        scrollID = nil
        createRequest = kind.map { CreateRequest(accountID: id, kind: $0) }
    }

    func open(instrument id: String, activityID: String?) {
        accountID = nil
        instrumentID = id
        activityKinds = []
        range = nil
        selection = activityID
        showDetail = activityID != nil
        createRequest = nil
        scrollID = activityID
    }

    func openHistory(account: String?, instrument: String?, range: LedgerDayRange, activityID: String? = nil, kinds: [String] = []) {
        accountID = account
        instrumentID = instrument
        self.range = range
        activityKinds = Set(kinds)
        selection = activityID
        showDetail = activityID != nil
        createRequest = nil
        scrollID = activityID
    }

    func filter(in ledgerTimeZone: TimeZone) -> LedgerFilter {
        let calendar = LedgerCalendar(timeZone: ledgerTimeZone)
        return LedgerFilter(accountId: accountID, instrumentId: instrumentID, kinds: activityKinds.sorted(),
                            fromLocalDate: range.map { calendar.label($0.start) },
                            toLocalDate: range.map { calendar.label($0.end) })
    }

    func select(_ id: String) {
        selection = id
        showDetail = true
    }

    func showAll() {
        accountID = nil
        instrumentID = nil
        range = nil
        activityKinds = []
        selection = nil
        showDetail = false
        createRequest = nil
        scrollID = nil
    }
}

struct LedgerScreen: View {
    let paths: LedgerPaths?
    let strings: AppLocalization
    @ObservedObject var navigation: LedgerNavigation
    let openAccount: (String) -> Void
    let openInstrument: (String) -> Void
    let selectActivity: (String) -> Void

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
    @Environment(\.timeZone) private var ledgerTimeZone
    @State private var pages = LedgerPageState()
    @State private var revision = 0
    @State private var detail: LedgerActivityDetail?
    @State private var detailFailed = false
    @State private var detailRevision = 0
    @State private var editor: Editor?
    @State private var reversal: Reversal?
    @State private var investmentAmendment: InvestmentAmendment?
    private struct FilterDraft {
        var accountID, instrumentID: String?
        var kinds: Set<String> = []
        var range: LedgerDayRange?
    }

    @State private var filterDraft = FilterDraft()
    @State private var filtersOpen = false
    @State private var filterDatesOpen = false
    @FocusState private var focusedActivity: String?

    private static let regularRecordsWidth: CGFloat = 660
    private static let sideDetailWidth: CGFloat = 320
    private static var detailSplitWidth: CGFloat { regularRecordsWidth + sideDetailWidth + 1 }
    private static let dateColumnWidth: CGFloat = 110
    private static let kindColumnWidth: CGFloat = 120
    private static let amountColumnWidth: CGFloat = 250

    private struct AmountLine {
        let role: String?
        let value: String

        var spokenLabel: String { [role, value].compactMap { $0 }.joined(separator: " ") }
    }

    private var filter: LedgerFilter { navigation.filter(in: ledgerTimeZone) }
    private var query: LedgerPageState.Query { .init(filter: filter, revision: revision) }
    private var detailQuery: DetailQuery { DetailQuery(id: navigation.selection, revision: detailRevision) }
    private var selectedDetail: LedgerActivityDetail? { detail?.activity.id == navigation.selection ? detail : nil }

    var body: some View {
        Group {
            if let paths {
                GeometryReader { geometry in
                    let showsDetail = navigation.showDetail && navigation.selection != nil
                    let split = showsDetail && geometry.size.width >= Self.detailSplitWidth
                    let overlay = showsDetail && !split
                    let recordsWidth = geometry.size.width - (split ? Self.sideDetailWidth + 1 : 0)
                    ZStack {
                        HStack(spacing: 0) {
                            recordsSurface(paths, compact: recordsWidth < Self.regularRecordsWidth)
                            if split {
                                Divider()
                                detailSurface(compact: false)
                                    .frame(width: Self.sideDetailWidth)
                                    .accessibilityElement(children: .contain)
                                    .accessibilityIdentifier("ledger-detail-pane")
                            }
                        }
                        .disabled(overlay)
                        .accessibilityHidden(overlay)
                        .allowsHitTesting(!overlay)

                        if overlay {
                            detailSurface(compact: true)
                                .background(Color(nsColor: .windowBackgroundColor))
                                .accessibilityElement(children: .contain)
                                .accessibilityIdentifier("ledger-detail-overlay")
                        }
                    }
                }
                .task(id: query) { [query] in await load(paths, query: query) }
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
        .mainPage(strings: strings, back: detailBack, filters: appliedFilters, clearFilters: clearFilters) {
            if paths != nil {
                filters
                addButton
            }
        }
    }

    private var detailBack: PageBackAction? {
        guard navigation.showDetail && navigation.selection != nil else { return nil }
        return PageBackAction(title: strings.ledger("closeDetail"), id: "ledger-detail-back",
                              belowWidth: Self.detailSplitWidth, closesOnEscape: true,
                              replacesPageActions: true, action: closeDetail)
    }

    private func recordsSurface(_ paths: LedgerPaths, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            switch pages.phase(for: query) {
            case .loading:
                ProgressView(strings.ledger("loading")).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("ledger-loading")
            case .failed:
                recordsMessage(failed: true)
            case let .ready(rows):
                if rows.activities.isEmpty {
                    recordsMessage(failed: false)
                } else {
                    activityTable(rows.activities, compact: compact)
                    if rows.next != nil {
                        HStack {
                            if rows.appendFailed { Text(strings.ledger("failed")).foregroundStyle(.secondary) }
                            Spacer()
                            if rows.appending {
                                ProgressView().controlSize(.small)
                            } else {
                                Button(strings.ledger(rows.appendFailed ? "retry" : "loadOlder")) { appendPage(paths) }
                                    .accessibilityIdentifier("ledger-load-older")
                            }
                        }
                    }
                }
            }
        }
        .padding(MainPageLayout.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
#if DEBUG
        .task { await QAWindowCapture.captureIfRequested(suffix: "ledger") }
#endif
    }

    private func recordsMessage(failed: Bool) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 8) {
                Label(strings.ledger(failed ? "failed" : "empty"),
                      systemImage: failed ? "exclamationmark.triangle" : "list.bullet")
                    .font(.headline)
                    .accessibilityIdentifier(failed ? "ledger-load-error" : "ledger-empty")
                Text(strings.ledger(failed ? "failed.detail" : "empty.detail")).foregroundStyle(.secondary)
                if failed { Button(strings.text(.retry)) { revision += 1 } }
            }
        }
    }

    private var addButton: some View {
        Button {
            editor = Editor(accountID: navigation.accountID, suggestedKind: nil, intent: .record)
        } label: {
            PageActionLabel(title: strings.ledger("entry.record"), symbol: "plus")
        }
        .help(strings.ledger("entry.record"))
        .disabled(options == nil)
        .accessibilityIdentifier("ledger-new")
    }

    private var filters: some View {
        PageFilterButton(strings: strings, count: appliedFilters.count, id: "ledger-filters") {
            filterDraft = FilterDraft(accountID: navigation.accountID, instrumentID: navigation.instrumentID,
                                      kinds: navigation.activityKinds, range: navigation.range)
            filterDatesOpen = false
            filtersOpen = true
        }
        .popover(isPresented: $filtersOpen, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                if let options {
                    if !filterDatesOpen {
                        let accounts = options.accounts.map {
                            EntitySearchOption(id: $0.account.id, title: $0.account.name,
                                               detail: $0.institutionName ?? strings.account("type." + $0.account.accountType))
                        }
                        EntitySearchPicker(title: strings.ledger("account"), options: accounts, selection: $filterDraft.accountID,
                                           strings: strings, accessibilityID: "ledger-filter-account",
                                           emptySelectionTitle: strings.ledger("allAccounts"))
                        if let instruments = options.instruments, !instruments.isEmpty {
                            EntitySearchPicker(title: strings.ledger("instrument"), options: instruments.map {
                                EntitySearchOption(id: $0.id, title: $0.name, detail: "")
                            }, selection: $filterDraft.instrumentID, strings: strings, accessibilityID: "ledger-filter-instrument",
                               emptySelectionTitle: strings.ledger("allInstruments"))
                        }
                        kindChoices(options.activityKinds)
                    }
                    if let calendar = options.calendar, let today = calendar.day(options.today) {
                        LedgerDateRangePicker(title: strings.ledger("date"), selection: $filterDraft.range,
                                              dates: calendar, referenceDay: today, strings: strings,
                                              accessibilityID: "ledger-filter-dates", embeddedEditing: $filterDatesOpen)
                    }
                }
                if !filterDatesOpen {
                    Divider()
                    PageFilterFormActions(strings: strings, cancel: { filtersOpen = false }) {
                        navigation.accountID = filterDraft.accountID
                        navigation.instrumentID = filterDraft.instrumentID
                        navigation.activityKinds = filterDraft.kinds
                        navigation.range = filterDraft.range
                        filtersOpen = false
                    }
                }
            }
            .padding(14)
            .frame(width: 275)
        }
    }

    private func kindChoices(_ available: [String]) -> some View {
        DisclosureGroup {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Button(strings.ledger("allKinds")) { filterDraft.kinds = [] }
                        .disabled(filterDraft.kinds.isEmpty)
                        .accessibilityIdentifier("ledger-filter-kind-all")
                    ForEach(available + filterDraft.kinds.subtracting(available).sorted(), id: \.self) { kind in
                        Toggle(strings.ledgerLabel("kind", kind), isOn: Binding(
                            get: { filterDraft.kinds.contains(kind) },
                            set: { selected in
                                if selected { filterDraft.kinds.insert(kind) }
                                else { filterDraft.kinds.remove(kind) }
                            }
                        )).accessibilityIdentifier("ledger-filter-kind-" + kind)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 145)
        } label: {
            LabeledContent(strings.ledger("kind"), value: kindNames(filterDraft.kinds))
        }
        .accessibilityIdentifier("ledger-filter-kind")
    }

    private func kindNames(_ kinds: Set<String>) -> String {
        guard !kinds.isEmpty else { return strings.ledger("allKinds") }
        return kinds.sorted().map { strings.ledgerLabel("kind", $0) }
            .formatted(.list(type: .and).locale(strings.locale))
    }

    private var appliedFilters: [AppliedPageFilter] {
        var result: [AppliedPageFilter] = []
        if let id = navigation.accountID {
            let fallback = options?.accounts.first(where: { $0.account.id == id })?.account.name ?? strings.text(.unavailable)
            result.append(.init(id: "account", label: strings.ledger("account"),
                                value: options?.disambiguatedAccount(id, fallback: fallback) ?? fallback) {
                navigation.accountID = nil
            })
        }
        if let id = navigation.instrumentID {
            let name = options?.instruments?.first(where: { $0.id == id })?.name ?? strings.text(.unavailable)
            result.append(.init(id: "instrument", label: strings.ledger("instrument"), value: name) {
                navigation.instrumentID = nil
            })
        }
        if !navigation.activityKinds.isEmpty {
            result.append(.init(id: "kind", label: strings.ledger("kind"), value: kindNames(navigation.activityKinds)) {
                navigation.activityKinds = []
            })
        }
        if let from = filter.fromLocalDate, let to = filter.toLocalDate {
            result.append(.init(id: "dates", label: strings.ledger("date"),
                                value: strings.assetPeriod(.init(from: from, to: to))) { navigation.range = nil })
        }
        return result
    }

    private func clearFilters() {
        navigation.accountID = nil
        navigation.instrumentID = nil
        navigation.activityKinds = []
        navigation.range = nil
    }

    private func activityTable(_ activities: [LedgerActivity], compact: Bool) -> some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                Section {
                    ForEach(activities.enumerated(), id: \.element.id) { index, activity in
                        activityRow(activity, compact: compact).alternatingDataRow(index).id(activity.id)
                    }
                } header: {
                    activityHeader(compact: compact)
                }
            }
            .scrollTargetLayout()
        }
        .scrollPosition(id: $navigation.scrollID)
        .accessibilityIdentifier(compact ? "ledger-compact-list" : "ledger-table")
    }

    private func activityHeader(compact: Bool) -> some View {
        HStack(spacing: 14) {
            if !compact {
                Text(strings.ledger("date")).frame(width: Self.dateColumnWidth, alignment: .leading)
            }
            Text(strings.ledger("kind"))
                .frame(width: compact ? nil : Self.kindColumnWidth, alignment: .leading)
            if !compact {
                Text(strings.ledger("account")).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer(minLength: 0)
            }
            Text(strings.ledger("amount"))
                .frame(width: compact ? nil : Self.amountColumnWidth, alignment: .trailing)
        }
        .font(.callout.weight(.semibold))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(alignment: .bottom) { recordSeparator }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("ledger-table-header")
    }

    private func activityRow(_ activity: LedgerActivity, compact: Bool) -> some View {
        let date = strings.civilDate(activity.effectiveLocalDate)
        let kind = strings.ledgerLabel("kind", activity.kind)
        let account = accountsLabel(activity)
        let amounts = amountLines(activity)
        let selected = navigation.selection == activity.id
        return Button { selectActivity(activity.id) } label: {
            Group {
                if compact {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 14) {
                            compactActivityText(date: date, kind: kind, account: account)
                                .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
                            displayedAmounts(amounts)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            compactActivityText(date: date, kind: kind, account: account)
                            displayedAmounts(amounts).frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }
                } else {
                    HStack(alignment: .top, spacing: 14) {
                        Text(date).monospacedDigit()
                            .frame(width: Self.dateColumnWidth, alignment: .leading)
                        Text(kind).lineLimit(2).help(kind)
                            .frame(width: Self.kindColumnWidth, alignment: .leading)
                        Text(account).lineLimit(2).help(account)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        displayedAmounts(amounts)
                            .frame(width: Self.amountColumnWidth, alignment: .trailing)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .themedSelection(selected)
            .overlay(alignment: .bottom) { recordSeparator.opacity(0.6) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($focusedActivity, equals: activity.id)
        .help(account)
        .accessibilityLabel(([date, kind, account] + amounts.map(\.spokenLabel)).joined(separator: ", "))
        .accessibilityIdentifier("ledger-row-" + activity.id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var recordSeparator: some View {
        Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
            .accessibilityHidden(true)
    }

    private func compactActivityText(date: String, kind: String, account: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(kind).font(.callout.weight(.semibold)).lineLimit(2).help(kind)
            Text(account).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(account)
            Text(date).font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private func displayedAmounts(_ lines: [AmountLine]) -> some View {
        VStack(alignment: .trailing, spacing: 5) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                VStack(alignment: .trailing, spacing: 1) {
                    if let role = line.role {
                        Text(role).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(line.value).monospacedDigit().lineLimit(1)
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
        .multilineTextAlignment(.trailing)
    }

    private func detailSurface(compact: Bool) -> some View {
        VStack(spacing: 0) {
            if !compact {
                HStack {
                    Spacer()
                    let label = strings.ledger("closeDetail")
                    Button(action: closeDetail) {
                        Label(label, systemImage: "xmark").labelStyle(.iconOnly)
                    }
                    .keyboardShortcut(.cancelAction)
                    .help(label)
                    .accessibilityIdentifier("ledger-detail-close")
                }
                .padding(12)
                Divider()
            }
            if let selection = selectedDetail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) { activityDetail(selection) }
                        .padding(compact ? MainPageLayout.inset : 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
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

    private func closeDetail() {
        navigation.showDetail = false
        if let id = navigation.selection, case let .ready(rows) = pages.phase(for: query), rows.activities.contains(where: { $0.id == id }) {
            Task { @MainActor in
                await Task.yield()
                focusedActivity = id
            }
        }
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
            Button(strings.ledger("original")) { selectActivity(id) }
                .buttonStyle(.link)
        }
        if let id = selection.reversedById {
            Button(strings.ledger("reversal")) { selectActivity(id) }.buttonStyle(.link)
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
            let effects = activity.effects
            let base = effects.first(where: { $0.role == "transfer_from" })?.money?.currency
            let quote = effects.first(where: { $0.role == "transfer_to" })?.money?.currency
            let value = if let base, let quote { MoneyText.exchangeRate(rate, base: base, quote: quote, strings: strings) }
                else { MoneyText.rate(rate, strings: strings) }
            exactRow(strings.ledger("entry.rate"), value, raw: rate)
        }
        if !activity.effects.isEmpty {
            SectionPanel {
                VStack(alignment: .leading, spacing: 12) {
                    Text(strings.ledger("effects")).font(.headline)
                    AlternatingRows(activity.effects) { effect in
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
                        let label = options?.disambiguatedAccount(point.accountId, fallback: point.name) ?? point.name
                        if let amount = point.amount, let currency = point.currency {
                            exactRow(label, MoneyText.format(amount, currency: currency, strings: strings), raw: amount)
                        } else if let quantity = point.quantity {
                            exactRow(label, MoneyText.quantity(quantity, strings: strings), raw: quantity)
                        }
                    }
                }
            }
        }
    }

    private func effectRow(_ effect: LedgerEffect) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            exactRow(strings.ledgerLabel("role", effect.role),
                     effect.money?.display(strings) ?? effect.quantity.map { MoneyText.quantity($0, strings: strings) }
                         ?? strings.text(.notAvailableMark),
                     raw: effect.money?.exactDescription ?? effect.quantity)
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

    private func exactRow(_ title: String, _ value: String, raw: String? = nil) -> some View {
        DetailFactRow(label: title) {
            Text(value).monospacedDigit()
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
                .help(raw ?? value)
        }
        .frame(maxWidth: MainPageLayout.factsWidth, alignment: .leading)
    }

    private func accountsLabel(_ activity: LedgerActivity) -> String {
        var visited: Set<String> = []
        let linkedAccounts = activity.effects.compactMap { effect in
            effect.accountId ?? options?.holdings?.first(where: { $0.id == effect.holdingId })?.accountId
        }
        let ids = linkedAccounts + (activity.resulting?.compactMap(\.accountId) ?? [])
        let names = ids.filter { visited.insert($0).inserted }.compactMap { id -> String? in
            guard let options, let name = options.accountName(id) else { return nil }
            return options.disambiguatedAccount(id, fallback: name)
        }
        if !names.isEmpty { return names.joined(separator: " · ") }
        if let id = activity.effects.compactMap(\.instrumentId).first,
           let name = options?.instruments?.first(where: { $0.id == id })?.name { return name }
        return strings.text(.notAvailableMark)
    }

    private func amountLines(_ activity: LedgerActivity) -> [AmountLine] {
        let effects = activity.effects
        if activity.kind == "cash_transfer" || activity.kind == "fx_conversion",
           let sent = effects.first(where: { $0.role == "transfer_from" })?.money,
           let received = effects.first(where: { $0.role == "transfer_to" })?.money,
           sent.currency != received.currency {
            let exchange = activity.kind == "fx_conversion"
            return [
                AmountLine(role: exchange ? strings.ledger("entry.sold") : strings.ledgerLabel("role", "transfer_from"),
                           value: sent.display(strings)),
                AmountLine(role: exchange ? strings.ledger("entry.bought") : strings.ledgerLabel("role", "transfer_to"),
                           value: received.display(strings))
            ]
        }
        let value = effects.compactMap(\.money).first?.display(strings)
            ?? effects.compactMap(\.quantity).first.map { MoneyText.quantity($0, strings: strings) }
            ?? strings.text(.notAvailableMark)
        return [AmountLine(role: nil, value: value)]
    }

    private func load(_ paths: LedgerPaths, query: LedgerPageState.Query) async {
        guard !Task.isCancelled, self.query == query else { return }
        let (request, readFilter) = pages.begin(query)
        do {
            if options == nil || query.revision > 0 {
                let context = try await LedgerClient.options(paths)
                guard !Task.isCancelled, self.query == query else { return }
                options = context
                presentRequestedEditor()
            }
            let page = try await LedgerClient.page(paths, filter: readFilter)
            guard !Task.isCancelled, self.query == query else { return }
            pages.finish(request, page: page)
        } catch {
            if !Task.isCancelled, self.query == query { pages.finish(request, page: nil) }
        }
    }

    private func appendPage(_ paths: LedgerPaths) {
        guard let (request, readFilter) = pages.beginAppend(query) else { return }
        Task {
            let page = try? await LedgerClient.page(paths, filter: readFilter)
            guard !Task.isCancelled, query == request.query else { return }
            pages.finishAppend(request, page: page)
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
