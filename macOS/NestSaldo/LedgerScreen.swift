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
    func captureVisit() -> NavigationVisit {
        let scrollID = self.scrollID
        let scrollFilter = self.scrollFilter
        let loadedPage = self.loadedActivityPage
        let restore = VisitSnapshot(self, \.selection, \.showDetail, \.accountID, \.instrumentID,
                                         \.activityKinds, \.range)
        return NavigationVisit(.ledger(self.showDetail ? self.selection : nil, self.accountID, self.instrumentID, self.range, self.activityKinds)) { [weak self] in
            guard let self else { return }
            restore.apply(to: self)
            self.loadedActivityPage = loadedPage
            self.requestScroll(to: scrollID, filter: scrollFilter)
        }
    }

    @Published var selection: String?
    @Published var showDetail = false
    @Published var accountID: String?
    @Published var instrumentID: String?
    @Published var createRequest: CreateRequest?
    @Published private(set) var scrollRequest = ScrollRequest(activityID: nil)
    var scrollID: String?
    var scrollFilter: LedgerFilter?
    var visibleActivityIDs: [String] = []
    var loadedActivityPage: (filter: LedgerFilter, count: Int)?
    @Published var activityKinds: Set<String> = []
    @Published var range: LedgerDayRange?

    struct CreateRequest: Identifiable {
        let id = UUID()
        let accountID: String?
        let kind: String?
    }

    struct ScrollRequest: Equatable {
        let activityID: String?
        private let token = UUID()
    }

    func open(account id: String, posting kind: String? = nil) {
        accountID = id
        instrumentID = nil
        selection = nil
        showDetail = false
        activityKinds = []
        range = nil
        requestScroll(to: nil)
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
        requestScroll(to: activityID)
    }

    func openHistory(account: String?, instrument: String?, range: LedgerDayRange, activityID: String? = nil, kinds: [String] = []) {
        accountID = account
        instrumentID = instrument
        self.range = range
        activityKinds = Set(kinds)
        selection = activityID
        showDetail = activityID != nil
        createRequest = nil
        requestScroll(to: activityID)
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

    func requestScroll(to id: String?, filter: LedgerFilter? = nil) {
        scrollID = id
        scrollFilter = filter
        visibleActivityIDs = []
        scrollRequest = ScrollRequest(activityID: id)
    }

    func anchor(for filter: LedgerFilter) -> String? {
        guard scrollFilter == nil || scrollFilter == filter else { return nil }
        return scrollID
    }

    func showAll() {
        accountID = nil
        instrumentID = nil
        range = nil
        activityKinds = []
        selection = nil
        showDetail = false
        createRequest = nil
        requestScroll(to: nil)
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
    @State private var optionsRevision: Int?
    @Environment(\.timeZone) private var ledgerTimeZone
    @Environment(\.themePalette) private var palette
    @State private var pages = LedgerPageState()
    @State private var revision = 0
    @State private var detail: LedgerActivityDetail?
    @State private var detailFailed = false
    @State private var detailRevision = 0
    @State private var editor: Editor?
    @State private var posting: LedgerPostingRequest?
    @State private var reversal: Reversal?
    @State private var investmentAmendment: InvestmentAmendment?
    private struct FilterDraft {
        var accountID, instrumentID: String?
        var kinds: Set<String> = []
        var range: LedgerDayRange?
    }

    @State private var filterDraft = FilterDraft()
    @State private var filtersOpen = false
    @State private var filterKindsOpen = false
    @State private var filterDatesOpen = false
    @State private var activityScrollerInset: CGFloat = 0
    @FocusState private var focusedActivity: String?

    private static let regularRecordsWidth: CGFloat = 660
    private static let detailLayout = ListDetailLayout.detailSidebar(width: 432, minimumListWidth: 580)
    private static let listTypeWidth: CGFloat = 146
    private static let listAmountWidth: CGFloat = 154
    private static let listTimeWidth: CGFloat = 76
    private static let listColumnSpacing: CGFloat = 12
    private static let listRowInset: CGFloat = 13
    private var filter: LedgerFilter { navigation.filter(in: ledgerTimeZone) }
    private var query: LedgerPageState.Query { .init(filter: filter, revision: revision) }
    private var detailQuery: DetailQuery { DetailQuery(id: navigation.selection, revision: detailRevision) }
    private var selectedDetail: LedgerActivityDetail? { detail?.activity.id == navigation.selection ? detail : nil }

    var body: some View {
        Group {
            if let paths {
                ListDetailView(layout: Self.detailLayout, back: detailBack, accessibilityID: "ledger-detail") { width in
                    recordsSurface(paths, width: width)
                } detail: { compact in
                    detailSurface(compact: compact)
                }
                .task(id: query) { [query] in await load(paths, query: query) }
                .task(id: detailQuery) { await loadDetail(paths, query: detailQuery) }
                .onChange(of: navigation.scrollRequest) { _, request in
                    guard let target = request.activityID else { return }
                    if case let .ready(rows) = pages.phase(for: query),
                       rows.activities.contains(where: { $0.id == target }) { return }
                    revision += 1
                }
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
                .sheet(item: $posting) { request in
                    if let options {
                        LedgerPostingEditor(paths: paths, options: options, request: request, strings: strings) { id in
                            posting = nil
                            afterWrite(id)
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
                              belowWidth: Self.detailLayout.splitWidth, closesOnEscape: true,
                              replacesPageActions: true, splitCloseID: "ledger-detail-close", action: closeDetail)
    }

    private func recordsSurface(_ paths: LedgerPaths, width: CGFloat) -> some View {
        let contentWidth = max(0, width - 2 * MainPageLayout.inset)
        return VStack(alignment: .leading, spacing: 12) {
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
                    activityTable(rows.activities, width: contentWidth, compact: width < Self.regularRecordsWidth)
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
        let actions = options.map {
            LedgerPostingAction.available(in: $0, accountID: navigation.accountID, instrumentID: navigation.instrumentID)
        } ?? []
        return PageActionMenu(title: strings.ledger("entry.record"), symbol: "plus") {
            LedgerPostingMenu(actions: actions, strings: strings, identifierPrefix: "ledger-post-") {
                posting = LedgerPostingRequest(accountID: navigation.accountID, instrumentID: navigation.instrumentID, action: $0)
            }
        }
        .disabled(actions.isEmpty)
        .accessibilityIdentifier("ledger-new")
    }

    private var filters: some View {
        PageFilterButton(strings: strings, count: appliedFilters.count, id: "ledger-filters") {
            filterDraft = FilterDraft(accountID: navigation.accountID, instrumentID: navigation.instrumentID,
                                      kinds: navigation.activityKinds, range: navigation.range)
            filterKindsOpen = false
            filterDatesOpen = false
            filtersOpen = true
        }
        .popover(isPresented: $filtersOpen, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                if filterKindsOpen, let options {
                    kindChoices(options.activityKinds)
                } else if let options {
                    ResponsiveFormRows {
                        VStack(alignment: .leading, spacing: 9) {
                            if !filterDatesOpen {
                                let accounts = options.accounts.map {
                                    EntitySearchOption(id: $0.account.id, title: $0.account.name,
                                                       detail: $0.institutionName ?? strings.account("type." + $0.account.accountType))
                                }
                                LabeledContent(strings.ledger("account")) {
                                    EntitySearchPicker(title: strings.ledger("account"), options: accounts, selection: $filterDraft.accountID,
                                                       strings: strings, accessibilityID: "ledger-filter-account",
                                                       emptySelectionTitle: strings.ledger("allAccounts"))
                                }
                                if let instruments = options.instruments, !instruments.isEmpty {
                                    LabeledContent(strings.ledger("instrument")) {
                                        EntitySearchPicker(title: strings.ledger("instrument"), options: instruments.map {
                                            EntitySearchOption(id: $0.id, title: $0.name, detail: "")
                                        }, selection: $filterDraft.instrumentID, strings: strings, accessibilityID: "ledger-filter-instrument",
                                           emptySelectionTitle: strings.ledger("allInstruments"))
                                    }
                                }
                                kindPicker
                            }
                            if let calendar = options.calendar, let today = calendar.day(options.today) {
                                let range = LedgerDateRangePicker(title: strings.ledger("date"), selection: $filterDraft.range,
                                                                  dates: calendar, referenceDay: today, strings: strings,
                                                                  accessibilityID: "ledger-filter-dates", embeddedEditing: $filterDatesOpen)
                                if filterDatesOpen {
                                    range
                                } else {
                                    LabeledContent(strings.ledger("date")) { range }
                                }
                            }
                        }
                    }
                }
                if !filterDatesOpen && !filterKindsOpen {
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

    private var kindPicker: some View {
        let title = strings.ledger("kind")
        let names = kindNames(filterDraft.kinds)
        let summary = filterDraft.kinds.count > 1
            ? strings.ledger("selectedKinds", strings.count(filterDraft.kinds.count)) : names
        return LabeledContent(title) {
            Button {
                filterKindsOpen = true
            } label: {
                HStack(spacing: 8) {
                    Text(summary).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.caption).accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .help(names)
            .accessibilityLabel(title)
            .accessibilityValue(names)
            .accessibilityIdentifier("ledger-filter-kind")
        }
    }

    private func kindChoices(_ available: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(strings.ledger("kind")).font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(available + filterDraft.kinds.subtracting(available).sorted(), id: \.self) { kind in
                Toggle(strings.ledgerLabel("kind", kind), isOn: Binding(
                    get: { filterDraft.kinds.contains(kind) },
                    set: { selected in
                        if selected { filterDraft.kinds.insert(kind) }
                        else { filterDraft.kinds.remove(kind) }
                    }
                ))
                .accessibilityIdentifier("ledger-filter-kind-" + kind)
            }
            Divider()
            HStack {
                Button(strings.ledger("allKinds")) { filterDraft.kinds = [] }
                    .disabled(filterDraft.kinds.isEmpty)
                    .accessibilityIdentifier("ledger-filter-kind-all")
                Spacer(minLength: 8)
                Button(strings.ledger("done")) { filterKindsOpen = false }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("ledger-filter-kind-done")
            }
        }
        .toggleStyle(.checkbox)
        .onExitCommand { filterKindsOpen = false }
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
            let name = options?.instruments?.first(where: { $0.id == id })?.displayName ?? strings.text(.unavailable)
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

    private func activityTable(_ activities: [LedgerActivity], width: CGFloat, compact: Bool) -> some View {
        let names = LedgerActivityNames(options)
        let days = LedgerActivity.days(activities)
        return VStack(alignment: .leading, spacing: 0) {
            if !compact {
                activityColumns.frame(width: max(0, width - activityScrollerInset))
            }
            ScrollViewReader { reader in
                activityRows(days, names: names, width: width, compact: compact)
                    .onAppear { restoreActivityPosition(reader, to: navigation.anchor(for: filter)) }
                    .onChange(of: navigation.scrollRequest) { _, request in
                        restoreActivityPosition(reader, to: request.activityID ?? activities.first?.id)
                    }
            }
        }
    }

    private func restoreActivityPosition(_ reader: ScrollViewProxy, to id: String?) {
        if let id {
            // Leave room for the pinned date heading above the restored row.
            reader.scrollTo(id, anchor: UnitPoint(x: 0.5, y: 0.2))
        }
    }

    private func activityRows(_ days: [(date: String, activities: [LedgerActivity])], names: LedgerActivityNames, width: CGFloat, compact: Bool) -> some View {
        let displayedFilter = filter
        return ScrollView(.vertical) {
            LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                ForEach(days, id: \.date) { day in
                    Section {
                        ForEach(day.activities.enumerated(), id: \.element.id) { index, activity in
                            activityRow(activity, names: names, compact: compact).alternatingDataRow(index).id(activity.id)
                        }
                    } header: {
                        Label {
                            Text(strings.civilDate(day.date))
                        } icon: {
                            Image(systemName: "calendar").foregroundStyle(palette.accent)
                                .accessibilityHidden(true)
                        }
                        .font(.headline)
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Self.listRowInset)
                        .padding(.vertical, 10)
                        .background {
                            Color(nsColor: .controlBackgroundColor).overlay { Color.primary.opacity(0.045) }
                        }
                        .overlay(alignment: .bottom) { recordSeparator }
                        .overlay(alignment: .top) { recordSeparator.opacity(0.55) }
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("ledger-day-" + day.date)
                    } footer: {
                        Color.clear.frame(height: 12).accessibilityHidden(true)
                    }
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: .infinity)
            // Only the legacy scroller inset comes from the laid-out content.
            // The pane sets the width so the header cannot widen the scroll view.
            .onGeometryChange(for: CGFloat.self) { max(0, width - $0.size.width) } action: { activityScrollerInset = $0 }
        }
        // Save an anchor for return navigation without a live row-ID binding.
        // That binding lets the pinned stack reanchor on unrelated view updates.
        .onScrollTargetVisibilityChange(idType: String.self) { ids in
            guard displayedFilter == filter else { return }
            navigation.visibleActivityIDs = ids
            if let id = ids.first {
                navigation.scrollID = id
                navigation.scrollFilter = displayedFilter
            }
        }
        .accessibilityIdentifier(compact ? "ledger-compact-list" : "ledger-table")
        .frame(width: width)
    }

    private var activityColumns: some View {
        HStack(spacing: Self.listColumnSpacing) {
            Text(strings.ledger("kind")).frame(width: Self.listTypeWidth, alignment: .leading)
            Text(strings.ledger("list.record")).frame(maxWidth: .infinity, alignment: .leading)
            Text(strings.ledger("list.value")).frame(width: Self.listAmountWidth, alignment: .trailing)
            Text(strings.ledger("entry.time")).frame(width: Self.listTimeWidth, alignment: .trailing)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, Self.listRowInset)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ledger-list-columns")
    }

    private func activityRow(_ activity: LedgerActivity, names: LedgerActivityNames, compact: Bool) -> some View {
        let presentation = LedgerActivityPresentation(activity: activity, names: names, strings: strings)
        let title = presentation.title
        let information = presentation.listInformation
        let values = presentation.listValues
        let time = strings.withTimeZone(ledgerTimeZone).accountTime(activity.effectiveAt)
        let detail = [presentation.reason, presentation.listFee, activity.note].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let date = strings.civilDate(activity.effectiveLocalDate)
        let labelParts = [title, information] + values.map(\.value) + [detail, date, time]
        let label = labelParts.filter { !$0.isEmpty }.joined(separator: ", ")
        let selected = navigation.selection == activity.id
        return Button { selectActivity(activity.id) } label: {
            HStack(alignment: compact ? .top : .firstTextBaseline, spacing: Self.listColumnSpacing) {
                if compact {
                    LedgerActivityIcon(artwork: presentation.artwork)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.callout.weight(.semibold))
                        activityInformation(information, detail: detail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 3) {
                        activityValues(values)
                        activityTime(time)
                    }
                    .frame(width: 126, alignment: .trailing)
                } else {
                    HStack(spacing: 8) {
                        LedgerActivityIcon(artwork: presentation.artwork)
                        Text(title).font(.callout.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(width: Self.listTypeWidth, alignment: .leading)
                    activityInformation(information, detail: detail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    activityValues(values)
                        .frame(width: Self.listAmountWidth, alignment: .trailing)
                    activityTime(time).frame(width: Self.listTimeWidth, alignment: .trailing)
                }
            }
            .padding(.horizontal, Self.listRowInset)
            .padding(.vertical, 10)
            .themedSelection(selected)
            .overlay(alignment: .bottom) { recordSeparator.opacity(0.4).padding(.horizontal, Self.listRowInset) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($focusedActivity, equals: activity.id)
        .accessibilityLabel(label)
        .accessibilityIdentifier("ledger-row-" + activity.id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func activityInformation(_ information: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if !information.isEmpty {
                Text(information).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if !detail.isEmpty {
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(detail)
            }
        }
    }

    private func activityValues(_ values: [LedgerDataCell]) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            if values.isEmpty {
                Text(strings.text(.notAvailableMark)).foregroundStyle(.secondary)
            } else {
                ForEach(values.indices, id: \.self) { index in
                    let value = values[index]
                    Text(value.value)
                        .financialValueTone(value.tone)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .help(value.help ?? value.value)
                }
            }
        }
        .font(.callout.weight(.semibold).monospacedDigit())
    }

    private func activityTime(_ time: String) -> some View {
        Text(time).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
    }

    private var recordSeparator: some View {
        Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
            .accessibilityHidden(true)
    }

    private func detailSurface(compact: Bool) -> some View {
        VStack(spacing: 0) {
            // A deep link can finish loading detail before the account directory.
            // Wait for it so liability balances never briefly show as amounts owed.
            if let selection = selectedDetail, optionsRevision == revision {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) { activityDetail(selection) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(compact ? MainPageLayout.inset : 16)
                }
                .accessibilityIdentifier("ledger-detail")
#if DEBUG
                .task(id: selection.activity.id) { await QAWindowCapture.captureIfRequested(suffix: "ledger-detail") }
#endif
            } else if detailFailed || (navigation.selection != nil && accountContextFailed) {
                ProductStateView(title: strings.ledger("failed"), symbol: "exclamationmark.triangle",
                                 detail: strings.ledger("failed.detail")) {
                    Button(strings.text(.retry)) {
                        if accountContextFailed { revision += 1 }
                        detailRevision += 1
                    }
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

    private var accountContextFailed: Bool {
        guard optionsRevision != revision, case .failed = pages.phase(for: query) else { return false }
        return true
    }

    private func closeDetail() {
        navigation.showDetail = false
        if let id = navigation.selection, navigation.visibleActivityIDs.contains(id) {
            Task { @MainActor in
                await Task.yield()
                focusedActivity = id
            }
        }
    }

    @ViewBuilder
    private func activityDetail(_ selection: LedgerActivityDetail) -> some View {
        let activity = selection.activity
        let presentation = LedgerActivityPresentation(activity: activity, names: LedgerActivityNames(options), strings: strings)
        let dates = strings.withTimeZone(ledgerTimeZone)
        PageHeader(title: presentation.title,
                   artwork: activity.cardTransaction == nil ? nil : .catalogArtwork(presentation.artwork)) {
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
        SectionPanel {
            VStack(alignment: .leading, spacing: 9) {
                Text(strings.ledger("detail.record")).font(.headline).accessibilityAddTraits(.isHeader)
                exactRow(strings.ledger("entry.date"), strings.civilDate(activity.effectiveLocalDate))
                let time = dates.accountTime(activity.effectiveAt)
                if !time.isEmpty { exactRow(strings.ledger("entry.time"), time) }
                if !activity.reason.isEmpty {
                    exactRow(strings.ledger("entry.reason"), strings.ledgerLabel("reason", activity.reason))
                }
                if let rate = activity.transactionFxRate {
                    let base = activity.effects.first(where: { $0.role == "transfer_from" })?.money?.currency
                    let quote = activity.effects.first(where: { $0.role == "transfer_to" })?.money?.currency
                    let value = if let base, let quote { MoneyText.exchangeRate(rate, base: base, quote: quote, strings: strings) }
                        else { MoneyText.rate(rate, strings: strings) }
                    exactRow(strings.ledger("entry.rate"), value, raw: rate)
                }
                if let note = activity.note, !note.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        Text(strings.ledger("detail.note")).font(.caption).foregroundStyle(.secondary)
                        Text(note).textSelection(.enabled)
                    }
                }
            }
        }
        .accessibilityIdentifier("ledger-record-details")
        if !activity.effects.isEmpty {
            SectionPanel {
                VStack(alignment: .leading, spacing: 12) {
                    Text(strings.ledger("effects")).font(.headline).accessibilityAddTraits(.isHeader)
                    ForEach(activity.effects) { effect in
                        if effect.id != activity.effects.first?.id { Divider() }
                        effectRow(effect, presentation: presentation)
                    }
                }
            }
        }
        let resulting = presentation.resultingRows
        if !resulting.isEmpty {
            SectionPanel {
                VStack(alignment: .leading, spacing: 12) {
                    Text(strings.ledger("result")).font(.headline).accessibilityAddTraits(.isHeader)
                    LedgerDetailValueRows {
                        ForEach(Array(resulting.enumerated()), id: \.offset) { _, row in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.label).font(.callout.weight(.medium))
                                if let account = row.account {
                                    Text(account).font(.caption).foregroundStyle(.secondary)
                                }
                                if let instrument = row.instrument {
                                    Text(instrument).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            exactValue(row.value, raw: row.exact)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .accessibilityIdentifier("ledger-resulting-balances")
        }
    }

    private func effectRow(_ effect: LedgerEffect, presentation: LedgerActivityPresentation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !["amount", "quantity", "cost"].contains(effect.role) {
                Text(strings.ledgerLabel("role", effect.role)).font(.callout.weight(.semibold))
            }
            if let amount = presentation.effectAmount(effect) {
                changeValueRow(strings.ledger("role.amount"), amount.value, raw: amount.exact)
            }
            if let quantity = effect.quantity {
                changeValueRow(strings.ledger("role.quantity"), MoneyText.quantity(quantity, strings: strings), raw: quantity)
            }
            if let cost = effect.costUnitPrice {
                changeValueRow(strings.ledger("detail.unitCost"), MoneyText.quantity(cost, strings: strings), raw: cost)
            }
            let holder = effect.holdingId.flatMap { id in options?.holdings?.first(where: { $0.id == id }) }
            if let id = effect.accountId ?? holder?.accountId, let name = options?.accountName(id) {
                changeLinkRow(strings.ledger("account"), name: name, id: "ledger-account-" + id) { openAccount(id) }
            }
            if let id = effect.instrumentId ?? holder?.instrumentId,
               let name = presentation.names.instruments[id] {
                changeLinkRow(strings.ledger("instrument"), name: name, id: "ledger-instrument-" + id) { openInstrument(id) }
            }
        }
    }

    private func changeLinkRow(_ title: String, name: String, id: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).fixedSize()
                .accessibilityIdentifier(id + "-label")
            Button(action: action) {
                Text(name)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentShape(.rect)
            }
            .buttonStyle(.link)
            .accessibilityIdentifier(id)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func exactRow(_ title: String, _ value: String, raw: String? = nil) -> some View {
        DetailFactRow(label: title) {
            exactValue(value, raw: raw ?? value)
        }
    }

    private func changeValueRow(_ title: String, _ value: String, raw: String) -> some View {
        LedgerDetailValueRows {
            detailValueCells(title, value, raw: raw)
        }
    }

    @ViewBuilder
    private func detailValueCells(_ title: String, _ value: String, raw: String) -> some View {
        Text(title)
            .fixedSize(horizontal: false, vertical: true)
        exactValue(value, raw: raw)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func exactValue(_ value: String, raw: String) -> some View {
        Text(value).monospacedDigit()
            .multilineTextAlignment(.trailing)
            .textSelection(.enabled)
            .help(raw)
    }

    private func load(_ paths: LedgerPaths, query: LedgerPageState.Query) async {
        guard !Task.isCancelled, self.query == query else { return }
        let anchor = navigation.anchor(for: query.filter)
        if navigation.scrollFilter != query.filter { navigation.visibleActivityIDs = [] }
        navigation.scrollID = anchor
        navigation.scrollFilter = query.filter
        let count = navigation.loadedActivityPage.flatMap { $0.filter == query.filter ? $0.count : nil } ?? 0
        let (request, readFilter) = pages.begin(query, restoringCount: count)
        do {
            if optionsRevision != query.revision {
                let context = try await LedgerClient.options(paths)
                guard !Task.isCancelled, self.query == query else { return }
                options = context
                optionsRevision = query.revision
                presentRequestedEditor()
            }
            let page = try await LedgerClient.pageRestoring(readFilter, anchor: anchor) {
                try await LedgerClient.page(paths, filter: $0)
            }
            guard !Task.isCancelled, self.query == query else { return }
            if navigation.scrollID == anchor, !page.activities.contains(where: { $0.id == anchor }) {
                navigation.scrollID = page.activities.first?.id
            }
            pages.finish(request, page: page)
            navigation.loadedActivityPage = (query.filter, page.activities.count)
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
            if case let .ready(rows) = pages.phase(for: query) {
                navigation.loadedActivityPage = (query.filter, rows.activities.count)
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

// Children arrive in label/value pairs. One measurement of the value column
// sets the layout for the whole section, even when only one name needs to wrap.
struct LedgerDetailValueRows: Layout {
    private static let columnSpacing: CGFloat = 12
    private static let minimumLabelWidth: CGFloat = 88

    private static func labelColumnWidth(in width: CGFloat, widestLabel: CGFloat, widestValue: CGFloat) -> CGFloat? {
        // Long names get room to wrap. Short labels need only their ideal width.
        let available = width - widestValue - columnSpacing
        return available >= min(minimumLabelWidth, widestLabel) ? available : nil
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width, subviews: subviews)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = arrange(width: bounds.width, subviews: subviews, origin: bounds.origin)
    }

    private func arrange(width proposedWidth: CGFloat?, subviews: Subviews, origin: CGPoint? = nil) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let rows = stride(from: 0, to: subviews.count - 1, by: 2)
        let widestLabel = rows.map { subviews[$0].sizeThatFits(.unspecified).width }.max() ?? 0
        let widestValue = rows.map { subviews[$0 + 1].sizeThatFits(.unspecified).width }.max() ?? 0
        let idealWidth = widestLabel + Self.columnSpacing + widestValue
        let width = proposedWidth.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth
        let labelWidth = Self.labelColumnWidth(in: width, widestLabel: widestLabel, widestValue: widestValue)
        let labelProposal = ProposedViewSize(width: labelWidth ?? width, height: nil)
        let valueProposal = labelWidth == nil ? ProposedViewSize(width: width, height: nil) : .unspecified
        var height: CGFloat = 0

        for row in rows {
            if row > 0 { height += 12 }
            let label = subviews[row]
            let value = subviews[row + 1]
            let labelSize = label.dimensions(in: labelProposal)
            let valueSize = value.dimensions(in: valueProposal)
            let labelOffset: CGFloat
            let valueOffset: CGFloat
            if labelWidth != nil {
                let labelBaseline = labelSize[.firstTextBaseline]
                let valueBaseline = valueSize[.firstTextBaseline]
                let baseline = max(labelBaseline, valueBaseline)
                labelOffset = baseline - labelBaseline
                valueOffset = baseline - valueBaseline
            } else {
                labelOffset = 0
                valueOffset = labelSize.height + 3
            }
            if let origin {
                label.place(at: CGPoint(x: origin.x, y: origin.y + height + labelOffset),
                            anchor: .topLeading, proposal: labelProposal)
                value.place(at: CGPoint(x: origin.x + width, y: origin.y + height + valueOffset),
                            anchor: .topTrailing, proposal: valueProposal)
            }
            height += max(labelOffset + labelSize.height, valueOffset + valueSize.height)
        }
        return CGSize(width: width, height: height)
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
