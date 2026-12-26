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

struct LedgerScreen: View {
    let paths: LedgerPaths?
    let strings: AppLocalization
    @ObservedObject var navigation: LedgerNavigation
    let openAccount: (String) -> Void
    let openInstrument: (String) -> Void
    let selectActivity: (String) -> Void

    struct DetailQuery: Equatable {
        typealias Read = KeyedRead<String, Int, LedgerActivityDetail>

        let id: String?
        let revision: Int

        @MainActor
        func load(_ read: Binding<Read>, current: () -> Self,
                  fetch: (String) async throws -> LedgerActivityDetail) async {
            guard !Task.isCancelled, self == current() else { return }
            guard let id else { read.wrappedValue = Read(); return }
            let ticket = read.wrappedValue.begin(id, revision: revision, retainingValue: false)
            let result = try? await fetch(id)
            guard !Task.isCancelled, self == current() else { return }
            read.wrappedValue.finish(ticket, value: result?.activity.id == id ? result : nil)
        }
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
    @Environment(\.mainPageHeader) private var pageHeader
    @Environment(\.timeZone) private var ledgerTimeZone
    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var scheme
    @State private var pages = LedgerPageState()
    @State private var revision = 0
    @State private var detail = DetailQuery.Read()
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

    var body: some View {
        Group {
            if let paths {
                ListDetailView(layout: Self.detailLayout, accessibilityID: "ledger-detail") { width in
                    recordsSurface(paths, width: width)
                } detail: { compact in
                    detailSurface(compact: compact)
                }
                .mainPageColumn(inset: 0)
                .task(id: query) { [query] in await load(paths, query: query) }
                .task(id: detailQuery) { [detailQuery] in
                    await detailQuery.load($detail, current: { self.detailQuery }) { id in
                        try await LedgerClient.detail(paths, id: id)
                    }
                }
                .onChange(of: navigation.scrollRequest) { _, request in
                    guard let target = request.anchor else { return }
                    if case let .ready(rows) = pages.phase(for: query),
                       rows.activities.contains(where: { $0.id == target }) { return }
                    revision += 1
                }
                .onChange(of: navigation.createRequest?.id) { presentRequestedEditor() }
                .onLedgerInvalidation(paths, scope: [.activity, .directory, .accounts]) {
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
        .mainPage(strings: strings, back: detailBack, filters: appliedFilters, clearFilters: clearFilters,
                  hasActions: paths != nil) {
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
                    if rows.previous != nil { pagingButton(paths, rows: rows, newer: true) }
                    activityTable(rows.activities, width: contentWidth, compact: width < Self.regularRecordsWidth)
                    if rows.next != nil { pagingButton(paths, rows: rows, newer: false) }
                }
            }
        }
        .padding(MainPageLayout.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
#if DEBUG
        .task { await QAWindowCapture.captureIfRequested(suffix: "ledger") }
#endif
    }

    private func pagingButton(_ paths: LedgerPaths, rows: LedgerPageState.Rows, newer: Bool) -> some View {
        let failed = newer ? rows.newerFailed : rows.appendFailed
        return HStack {
            if failed { Text(strings.ledger("failed")).foregroundStyle(.secondary) }
            Spacer()
            if rows.appending {
                ProgressView().controlSize(.small)
            } else {
                Button(strings.ledger(failed ? "retry" : newer ? "loadNewer" : "loadOlder")) {
                    appendPage(paths, newer: newer)
                }
                .accessibilityIdentifier(newer ? "ledger-load-newer" : "ledger-load-older")
            }
        }
    }

    private func recordsMessage(failed: Bool) -> some View {
        ProductStateView(title: strings.ledger(failed ? "failed" : "empty"),
                         symbol: failed ? "exclamationmark.triangle" : "list.bullet",
                         detail: strings.ledger(failed ? "failed.detail" : "empty.detail"),
                         titleID: failed ? "ledger-load-error" : "ledger-empty") {
            if failed { Button(strings.text(.retry)) { revision += 1 } }
        }
    }

    private var addButton: some View {
        let actions = options.map {
            LedgerPostingAction.available(in: $0, accountID: navigation.accountID, instrumentID: navigation.instrumentID)
        } ?? []
        return PageActionMenu(title: strings.ledger("entry.record"), symbol: "plus") {
            LedgerPostingMenu(actions: actions, strings: strings, identifierPrefix: "ledger-post-",
                              cardPaymentOnly: options.map { LedgerPostingAction.cardPaymentOnly(in: $0, accountID: navigation.accountID) } ?? false) {
                posting = LedgerPostingRequest(accountID: navigation.accountID, instrumentID: navigation.instrumentID, action: $0)
            }
        }
        .disabled(actions.isEmpty)
        .accessibilityIdentifier("ledger-new")
    }

    private var filterWidth: CGFloat {
        guard filterDatesOpen, let pageHeader,
              pageHeader.windowWidth >= LedgerDateRangePicker.wideWindowMinimumWidth
        else { return 275 }
        return LedgerDateRangePicker.wideCalendarsWidth + 32
    }

    private var filters: some View {
        PageFilterButton(strings: strings, count: appliedFilters.count, id: "ledger-filters") {
            filterDraft = FilterDraft(accountID: navigation.accountID, instrumentID: navigation.instrumentID,
                                      kinds: navigation.activityKinds, range: navigation.range)
            filterDatesOpen = false
            filtersOpen = true
        }
        .disabled(options == nil)
        .popover(isPresented: $filtersOpen, arrowEdge: .bottom) {
            FilterPopover(strings: strings, width: filterWidth,
                          scrollsWhenNeeded: !filterDatesOpen,
                          showsActions: !filterDatesOpen,
                          cancel: { filtersOpen = false }, apply: {
                navigation.accountID = filterDraft.accountID
                navigation.instrumentID = filterDraft.instrumentID
                navigation.activityKinds = filterDraft.kinds
                navigation.range = filterDraft.range
                filtersOpen = false
            }) {
                if let options {
                    ResponsiveFormRows {
                        VStack(alignment: .leading, spacing: 9) {
                            if !filterDatesOpen {
                                LabeledContent(strings.ledger("account")) {
                                    EntitySearchPicker.account(title: strings.ledger("account"), accounts: options.accounts,
                                                               selection: $filterDraft.accountID, strings: strings,
                                                               accessibilityID: "ledger-filter-account",
                                                               emptySelectionTitle: strings.ledger("allAccounts"))
                                }
                                if let instruments = options.instruments, !instruments.isEmpty {
                                    LabeledContent(strings.ledger("instrument")) {
                                        EntitySearchPicker.instrument(title: strings.ledger("instrument"),
                                                                      instruments: instruments,
                                                                      selection: $filterDraft.instrumentID, strings: strings,
                                                                      accessibilityID: "ledger-filter-instrument",
                                                                      emptySelectionTitle: strings.ledger("allInstruments"))
                                    }
                                }
                                kindPicker(options.activityKinds)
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
            }
        }
    }

    private func kindPicker(_ available: [String]) -> some View {
        let title = strings.ledger("kind")
        let kinds = available + filterDraft.kinds.subtracting(available).sorted()
        return LabeledContent(title) {
            EntitySearchPicker(title: title, options: kinds.map {
                EntitySearchOption(id: $0, title: strings.ledgerLabel("kind", $0), detail: "")
            }, selection: $filterDraft.kinds, strings: strings, accessibilityID: "ledger-filter-kind",
                               emptySelectionTitle: strings.ledger("allKinds"),
                               optionArtwork: { DirectoryIcons.activityKindArtwork($0.id) })
        }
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
        let shape = RoundedRectangle(cornerRadius: DataTableStyle.cornerRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            if !compact {
                let headerShape = UnevenRoundedRectangle(
                    topLeadingRadius: DataTableStyle.cornerRadius,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: DataTableStyle.cornerRadius,
                    style: .continuous
                )
                activityColumns
                    .padding(.trailing, activityScrollerInset)
                    .frame(width: width, alignment: .leading)
                    .background(DataTableStyle.headerBackground(scheme: scheme), in: headerShape)
                    .overlay(alignment: .bottom) {
                        DataTableStyle.headerDivider(scheme: scheme, increasedContrast: palette.increasedContrast)
                            .frame(height: palette.increasedContrast ? 1 : 0.5)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
            }
            ScrollViewReader { reader in
                activityRows(days, names: names, width: width, compact: compact)
                    .onAppear { restoreActivityPosition(reader, to: navigation.anchor(for: filter)) }
                    .onChange(of: navigation.scrollRequest) { _, request in
                        restoreActivityPosition(reader, to: request.anchor ?? activities.first?.id)
                    }
            }
        }
        .background(palette.panelSurface, in: shape)
        .overlay {
            shape.strokeBorder(DataTableStyle.borderColor(scheme: scheme, increasedContrast: palette.increasedContrast),
                               lineWidth: palette.increasedContrast ? 1 : 0.75)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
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
        return VerticalScrollView {
            LazyVStack(spacing: 2, pinnedViews: .sectionHeaders) {
                ForEach(days, id: \.date) { day in
                    Section {
                        ForEach(day.activities.enumerated(), id: \.element.id) { index, activity in
                            activityRow(activity, names: names, compact: compact)
                                .alternatingDataRow(index, showsDivider: index < day.activities.count - 1)
                                .id(activity.id)
                        }
                    } header: {
                        Label {
                            Text(strings.civilDate(day.date))
                        } icon: {
                            Image(systemName: "calendar").foregroundStyle(palette.accent)
                                .accessibilityHidden(true)
                        }
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Self.listRowInset)
                        .padding(.vertical, 7)
                        .background { palette.panelSurface }
                        .overlay(alignment: .bottom) {
                            Rectangle()
                                .fill(palette.panelBorder)
                                .frame(height: 0.5)
                                .accessibilityHidden(true)
                        }
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("ledger-day-" + day.date)
                    } footer: {
                        Color.clear.frame(height: 8).accessibilityHidden(true)
                    }
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: .infinity)
            // Match the fixed header to the document width in either scroller style.
            .onGeometryChange(for: CGFloat.self) { max(0, width - $0.size.width) } action: { activityScrollerInset = $0 }
        }
        // Save an anchor for return navigation without a live row-ID binding.
        // That binding lets the pinned stack reanchor on unrelated view updates.
        .onScrollTargetVisibilityChange(idType: String.self) { ids in
            guard displayedFilter == filter else { return }
            navigation.visibleActivityIDs = ids
            if let id = ids.first {
                navigation.scrollBookmark = .init(anchor: id, scope: displayedFilter)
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
        let detail = [presentation.reason, activity.note].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let date = strings.civilDate(activity.effectiveLocalDate)
        let labelParts = [title, information] + values.map(\.value) + [presentation.listFee ?? "", detail, date, time]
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
                        activityValues(values, fee: presentation.listFee)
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
                    activityValues(values, fee: presentation.listFee)
                        .frame(width: Self.listAmountWidth, alignment: .trailing)
                    activityTime(time).frame(width: Self.listTimeWidth, alignment: .trailing)
                }
            }
            .padding(.horizontal, Self.listRowInset)
            .padding(.vertical, 9)
            .interactiveRow(cornerRadius: 6)
            .themedSelection(selected)
            .overlay(alignment: .leading) {
                if selected {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(palette.accent)
                        .frame(width: 3)
                        .padding(.vertical, 4)
                        .padding(.leading, 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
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

    private func activityValues(_ values: [LedgerDataCell], fee: String?) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            if values.isEmpty {
                Text(strings.text(.notAvailableMark)).foregroundStyle(.secondary)
            } else {
                ForEach(values.indices, id: \.self) { index in
                    let value = values[index]
                    FinancialValueText(value.value, role: .row, tone: value.tone, help: value.help ?? value.value)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                }
            }
            if let fee {
                Text(fee)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func activityTime(_ time: String) -> some View {
        Text(time).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
    }

    private func detailSurface(compact: Bool) -> some View {
        VStack(spacing: 0) {
            // A deep link can finish loading detail before the account directory.
            // Wait for it so liability balances never briefly show as amounts owed.
            if let id = navigation.selection, let selection = detail.value(for: id, revision: detailRevision),
               optionsRevision == revision {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) { activityDetail(selection) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(MainPageLayout.inset)
                }
                .scrollEdgeEffectStyle(.hard, for: .top)
                .accessibilityIdentifier("ledger-detail")
#if DEBUG
                .task(id: selection.activity.id) { await QAWindowCapture.captureIfRequested(suffix: "ledger-detail") }
#endif
            } else if let id = navigation.selection, detail.failed(for: id, revision: detailRevision) || accountContextFailed {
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
        SectionPanel(style: .prominent) {
            VStack(alignment: .leading, spacing: 9) {
                activityDetailHeader(selection, presentation: presentation)
                ForEach(Array(presentation.monetaryListValues.enumerated()), id: \.offset) { _, value in
                    let tone = value.tone ?? .neutral
                    let symbol = value.tone == .success ? "arrow.down.left" :
                        value.tone == .loss ? "arrow.up.right" : "arrow.left.arrow.right"
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: symbol)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(value.tone.map(palette.textTone) ?? Color.secondary)
                            .frame(width: 30, height: 30)
                            .background(palette.pillBackground(tone), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(palette.pillBorder(tone), lineWidth: palette.increasedContrast ? 1 : 0.5)
                                    .allowsHitTesting(false)
                            }
                            .accessibilityHidden(true)
                        FinancialAmountText(formatted: value.value, decimalSeparator: strings.decimalSeparator,
                                            size: 28, tone: value.tone)
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                            .help(value.help ?? value.value)
                    }
                }
            }
        }
        if activity.reversesActivityId != nil || selection.reversedById != nil || activity.correctionGroupId != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { correctionLinks(selection) }
                VStack(alignment: .leading, spacing: 6) { correctionLinks(selection) }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.pillBackground(.warning), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(palette.pillBorder(.warning), lineWidth: palette.increasedContrast ? 1 : 0.5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        SectionPanel {
            VStack(alignment: .leading, spacing: 9) {
                Text(strings.ledger("detail.record")).font(.headline).accessibilityAddTraits(.isHeader)
                recordRow(strings.ledger("entry.date"), strings.civilDate(activity.effectiveLocalDate))
                let time = dates.accountTime(activity.effectiveAt)
                if !time.isEmpty { recordRow(strings.ledger("entry.time"), time) }
                if !activity.reason.isEmpty {
                    recordRow(strings.ledger("entry.reason"), strings.ledgerLabel("reason", activity.reason))
                }
                if let rate = activity.transactionFxRate {
                    let base = activity.effects.first(where: { $0.role == "transfer_from" })?.money?.currency
                    let quote = activity.effects.first(where: { $0.role == "transfer_to" })?.money?.currency
                    let value = if let base, let quote { MoneyText.exchangeRate(rate, base: base, quote: quote, strings: strings) }
                        else { MoneyText.rate(rate, strings: strings) }
                    DetailFactRow(label: strings.ledger("entry.rate")) {
                        exactValue(value, raw: rate)
                    }
                }
                if let note = activity.note, !note.isEmpty {
                    Divider().opacity(0.6)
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
                        if effect.id != activity.effects.first?.id { Divider().opacity(0.6) }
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

    private func activityDetailHeader(_ selection: LedgerActivityDetail, presentation: LedgerActivityPresentation) -> some View {
        let activity = selection.activity
        return PageHeader(title: presentation.title, artwork: .catalogArtwork(presentation.artwork)) {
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
    }

    @ViewBuilder private func correctionLinks(_ selection: LedgerActivityDetail) -> some View {
        if selection.activity.correctionGroupId != nil {
            StatusBadge(label: strings.ledger("correction"), symbol: "arrow.trianglehead.clockwise", tone: .warning,
                        style: .inline)
        }
        if let id = selection.activity.reversesActivityId {
            Button(strings.ledger("original"), systemImage: "arrow.uturn.backward") { selectActivity(id) }
                .buttonStyle(.link)
                .foregroundStyle(palette.textTone(.warning))
        }
        if let id = selection.reversedById {
            Button(strings.ledger("reversal"), systemImage: "arrow.uturn.forward") { selectActivity(id) }
                .buttonStyle(.link)
                .foregroundStyle(palette.textTone(.warning))
        }
    }

    private func effectRow(_ effect: LedgerEffect, presentation: LedgerActivityPresentation) -> some View {
        let amount = presentation.effectAmount(effect)
        let quantity = effect.quantity
        let cost = effect.costUnitPrice
        return VStack(alignment: .leading, spacing: 6) {
            if !["amount", "quantity", "cost"].contains(effect.role) {
                Text(strings.ledgerLabel("role", effect.role)).font(.callout.weight(.semibold))
            }
            if amount != nil || quantity != nil || cost != nil {
                LedgerDetailValueRows {
                    if let amount {
                        detailValueCells(strings.ledger("role.amount"), amount.value, raw: amount.exact,
                                         tone: presentation.effectTone(effect))
                    }
                    if let quantity {
                        detailValueCells(strings.ledger("role.quantity"), MoneyText.quantity(quantity, strings: strings), raw: quantity)
                    }
                    if let cost {
                        detailValueCells(strings.ledger("detail.unitCost"), MoneyText.quantity(cost, strings: strings), raw: cost)
                    }
                }
            }
            let holder = effect.holdingId.flatMap { id in options?.holdings?.first(where: { $0.id == id }) }
            if let id = effect.accountId ?? holder?.accountId, let name = options?.accountName(id) {
                let artwork = options?.accounts.first { $0.id == id }.map(DirectoryIcons.accountArtwork)
                changeLinkRow(strings.ledger("account"), name: name, id: "ledger-account-" + id,
                              artwork: artwork ?? .symbol("creditcard")) { openAccount(id) }
            }
            if let id = effect.instrumentId ?? holder?.instrumentId,
               let name = presentation.names.instruments[id] {
                let artwork = options?.instruments?.first { $0.id == id }.map(DirectoryIcons.instrumentArtwork)
                changeLinkRow(strings.ledger("instrument"), name: name, id: "ledger-instrument-" + id,
                              artwork: artwork ?? .symbol("chart.line.uptrend.xyaxis")) { openInstrument(id) }
            }
        }
    }

    private func changeLinkRow(_ title: String, name: String, id: String, artwork: EntityIcon.Artwork,
                               action: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).fixedSize()
                .accessibilityIdentifier(id + "-label")
            Button(action: action) {
                HStack(spacing: 6) {
                    EntityIcon(artwork: artwork, size: 20)
                    Text(name)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.forward").font(.caption2).accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.link)
            .accessibilityIdentifier(id)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func recordRow(_ title: String, _ value: String) -> some View {
        DetailFactRow(label: title) {
            Text(value)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func detailValueCells(_ title: String, _ value: String, raw: String, tone: ProductTone? = nil) -> some View {
        Text(title)
            .fixedSize(horizontal: false, vertical: true)
        exactValue(value, raw: raw, tone: tone)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func exactValue(_ value: String, raw: String, tone: ProductTone? = nil) -> some View {
        FinancialValueText(value, role: .body, tone: tone, help: raw)
            .multilineTextAlignment(.trailing)
            .textSelection(.enabled)
    }

    private func load(_ paths: LedgerPaths, query: LedgerPageState.Query) async {
        guard !Task.isCancelled, self.query == query else { return }
        let anchor = navigation.anchor(for: query.filter)
        if navigation.scrollBookmark.scope != query.filter { navigation.visibleActivityIDs = [] }
        navigation.scrollBookmark = .init(anchor: anchor, scope: query.filter)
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
            if navigation.scrollBookmark.anchor == anchor, !page.activities.contains(where: { $0.id == anchor }) {
                navigation.scrollBookmark.anchor = page.activities.first?.id
            }
            pages.finish(request, page: page)
            navigation.loadedActivityPage = (query.filter, page.activities.count)
        } catch {
            if !Task.isCancelled, self.query == query { pages.finish(request, page: nil) }
        }
    }

    private func appendPage(_ paths: LedgerPaths, newer: Bool) {
        guard let (request, readFilter) = pages.beginAppend(query, newer: newer) else { return }
        Task {
            let page = try? await LedgerClient.page(paths, filter: readFilter)
            guard !Task.isCancelled, query == request.query else { return }
            pages.finishAppend(request, page: page)
            if case let .ready(rows) = pages.phase(for: query) {
                navigation.loadedActivityPage = (query.filter, rows.activities.count)
                if newer, let id = page?.activities.last?.id {
                    navigation.requestScroll(to: id, filter: query.filter)
                }
            }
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
