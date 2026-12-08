import AppKit
import SwiftUI

struct AppSidebar: View {
    @EnvironmentObject private var windowPreferences: WindowPreferences
    @Environment(\.themePalette) private var palette
    @Binding var language: AppLanguage
    @Binding var appearance: AppAppearance
    let paths: LedgerPaths?
    let strings: AppLocalization
    let settingsRequest: Int

    @AppStorage("sidebarCollapsed") private var sidebarCollapsed = false
    @State private var selection: SidebarPage = .overview
    @StateObject private var overviewNavigation = OverviewNavigation()
    @StateObject private var accountsNavigation = AccountsNavigation()
    @StateObject private var ledgerNavigation = LedgerNavigation()
    @StateObject private var investmentNavigation = InvestmentNavigation()
    @StateObject private var maintenanceNavigation = MaintenanceNavigation()
    @StateObject private var historyNavigation = WealthHistoryNavigation()
    @StateObject private var assetChangesNavigation = AssetChangesNavigation()
    @StateObject private var returnNavigation = ReturnAnalysisNavigation()
    @StateObject private var directoryNavigation = DirectoryNavigation()
    @StateObject private var checksNavigation = ChecksNavigation()
    @State private var settingsSection = PreferenceSection.general
    @State private var settingsChanges: [String: String] = [:]
    @State private var destinations = NavigationHistory<NavigationVisit>()
    @State private var objectNames: [String: String] = [:]
    @State private var narrowExpanded = false
    @Namespace private var navigationSpace
    @State private var rowFrames: [SidebarPage: CGRect] = [:]
    @State private var visibleNavigation = CGRect.zero
    @State private var hoveredPage: SidebarPage?
    @State private var pressedPage: SidebarPage?
    @GestureState private var drag: SidebarDrag?
    @Environment(\.accessibilityShowBorders) private var showControlBorders
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { window in
            let narrow = window.size.width < 680
            let mode: SidebarMode = narrow
                ? (narrowExpanded ? .overlay : .rail)
                : (sidebarCollapsed ? .rail : .docked)

            SidebarPresentation(reservedWidth: mode.reservedWidth, sidebarWidth: mode.sidebarWidth) { reservedWidth, sidebarWidth in
                workspace(mode: mode, narrow: narrow, windowWidth: window.size.width,
                          reservedWidth: reservedWidth, sidebarWidth: sidebarWidth)
            }
            .animation(sidebarAnimation, value: mode)
            .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
            .onChange(of: narrow) { dismissOverlay() }
        }
        .modifier(ExternalMCPChanges(paths: paths, observing: selection == .overview || selection == .directory || selection == .accounts || selection == .transactions || selection == .investments || selection == .assetHistory || selection == .assetChanges || selection == .returns || selection == .reviews))
        .task(id: paths) { checksNavigation.activate(paths) }
        .onReceive(NotificationCenter.default.publisher(for: .externalMCPLedgerChanged)) { _ in checksNavigation.refreshAll() }
        .onReceive(NotificationCenter.default.publisher(for: .taskChecksChanged)) { _ in
            checksNavigation.refreshAll()
            if let paths, selection == .overview { overviewNavigation.loadOperating(paths) }
        }
        .containerBackground(windowBackground, for: .window)
        .onChange(of: settingsRequest) {
            navigate(.settings)
        }
        .navigationTitle(strings.text(selection.title))
        .toolbar(removing: .title)
    }

    private var sidebarAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.40)
    }

    private func workspace(mode: SidebarMode, narrow: Bool, windowWidth: CGFloat,
                           reservedWidth: CGFloat, sidebarWidth: CGFloat) -> some View {
        let expansion = SidebarMode.expansion(at: sidebarWidth)
        let dockedExpansion = SidebarMode.expansion(at: reservedWidth)
        let overlayExpansion = max(0, expansion - dockedExpansion)
        return HStack(spacing: 0) {
            Color.clear.frame(width: reservedWidth)
            contentSurface(mode: mode, narrow: narrow, windowWidth: windowWidth,
                           reservedWidth: reservedWidth, dockedExpansion: dockedExpansion)
        }
        .animation(nil, value: reservedWidth)
        .background {
            if !reduceTransparency {
                SidebarWindowMaterial()
                    .ignoresSafeArea(.container, edges: .top)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .trailing) {
            if mode == .overlay {
                // Consume the click without forwarding it to the page.
                Color.clear
                    .frame(width: max(0, windowWidth - sidebarWidth))
                    .contentShape(Rectangle())
                    .onTapGesture(perform: dismissOverlay)
                    .accessibilityHidden(true)
                    .transition(.identity)
            }
        }
        .overlay(alignment: .leading) {
            sidebar(collapsed: mode == .rail, expansion: expansion)
                .disabled(windowPreferences.interactionBusy)
                .frame(width: sidebarWidth)
                .clipped()
                .background {
                    if overlayExpansion > 0 {
                        overlayMaterial.opacity(Double(overlayExpansion))
                    }
                }
                .animation(nil, value: sidebarWidth)
        }
    }

    private var windowBackground: Color {
        reduceTransparency ? Color(nsColor: .underPageBackgroundColor) : .clear
    }

    private func contentSurface(mode: SidebarMode, narrow: Bool, windowWidth: CGFloat,
                                reservedWidth: CGFloat, dockedExpansion: CGFloat) -> some View {
        let radius: CGFloat = 12
        let gutter = max(0, windowWidth - reservedWidth - MainPageLayout.maximumWidth) / 2
        let sidebar = WindowNavigationButton(title: strings.text(mode == .rail ? .expandSidebar : .collapseSidebar),
                                             symbol: "sidebar.left", id: "sidebar-toggle",
                                             shortcut: mode == .overlay ? KeyboardShortcut(.escape, modifiers: []) : nil) {
            if narrow {
                narrowExpanded.toggle()
            } else {
                sidebarCollapsed.toggle()
            }
        }
        let header = MainPageHeader(title: strings.text(selection.title),
                                    contentLeading: reservedWidth + gutter + MainPageLayout.inset,
                                    windowWidth: windowWidth, sidebar: sidebar,
                                    back: historyButton(backward: true), forward: historyButton(backward: false))
        return detail
            .environment(\.mainPageHeader, header)
            .keyframeAnimator(initialValue: 1.0, trigger: selection) { content, opacity in
                content.opacity(opacity)
            } keyframes: { _ in
                MoveKeyframe(reduceMotion ? 1.0 : 0.45)
                CubicKeyframe(1.0, duration: reduceMotion ? 0 : 0.16)
            }
            .frame(maxWidth: MainPageLayout.maximumWidth, maxHeight: .infinity, alignment: .topLeading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipShape(.rect(bottomLeadingRadius: radius))
            .background {
                UnevenRoundedRectangle(bottomLeadingRadius: radius)
                    .fill(palette.pageSurface)
                    .background {
                        // Blend the docked page surface into the native toolbar.
                        UnevenRoundedRectangle(topLeadingRadius: radius, bottomLeadingRadius: radius)
                            .fill(palette.pageSurface)
                            .ignoresSafeArea(.container, edges: .top)
                            .opacity(Double(dockedExpansion))
                    }
                .allowsHitTesting(false)
            }
    }

    private var overlayMaterial: some View {
        let shape = UnevenRoundedRectangle(bottomTrailingRadius: 14, topTrailingRadius: 14)
        return ZStack {
            if reduceTransparency {
                shape.fill(Color(nsColor: .underPageBackgroundColor))
            } else {
                Color.clear
                    .glassEffect(.regular, in: shape)
            }
            shape.strokeBorder(.primary.opacity(0.08))
        }
        .shadow(color: .black.opacity(0.18), radius: 9, x: 4)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func dismissOverlay() {
        narrowExpanded = false
    }

    private func sidebar(collapsed: Bool, expansion: CGFloat) -> some View {
        // Leave room for the title before it fades in. Shortening the sidebar
        // follows the same curve in reverse.
        let labelOpacity = Double(min(1, max(0, (expansion - 0.35) / 0.60)))
        let badgeOpacity = Double(max(0, 1 - expansion / 0.35))
        return VStack(spacing: 0) {
            GeometryReader { viewport in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        brand(expansion: expansion, labelOpacity: labelOpacity)
                        rows([.overview, .accounts, .investments], labelOpacity: labelOpacity, badgeOpacity: badgeOpacity)
                        group(.activity, pages: [.reviews, .transactions], labelOpacity: labelOpacity, badgeOpacity: badgeOpacity)
                        group(.insights, pages: [.assetHistory, .returns, .assetChanges], labelOpacity: labelOpacity, badgeOpacity: badgeOpacity)

                        Spacer(minLength: 6)

                        group(.manage, pages: [.directory, .maintenance, .settings], labelOpacity: labelOpacity, badgeOpacity: badgeOpacity)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                    .padding(.bottom, 6)
                    .frame(minHeight: viewport.size.height)
                    .background(alignment: .topLeading) {
                        if (drag == nil || reduceTransparency), let frame = rowFrames[drag?.source ?? selection] {
                            selectionGlass(in: frame)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if !reduceTransparency, let drag, let frame = rowFrames[drag.source] {
                            selectionGlass(in: frame)
                        }
                    }
                    .coordinateSpace(.named(navigationSpace))
                }
                .scrollIndicators(.never, axes: .vertical)
                .scrollBounceBehavior(.basedOnSize)
                .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, rect in
                    visibleNavigation = rect
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(strings.text(.navigation))
                .accessibilityIdentifier("sidebar-navigation")
            }

            preferences(collapsed: collapsed)
                .disabled(windowPreferences.savingShortcut)
                .animation(sidebarAnimation, value: collapsed)
        }
    }

    private func selectionGlass(in frame: CGRect) -> some View {
        let lifted = drag != nil
        let expanded = lifted || pressedPage == selection
        let translation = drag?.translation ?? .zero
        let fill = reduceTransparency ? 0.16 : hoveredPage == (drag?.source ?? selection) ? 0.15 : 0.08
        let settle: Animation? = reduceMotion || lifted ? nil : .spring(duration: 0.24, bounce: 0.12)
        return Capsule()
            .fill(.primary.opacity(fill))
            .glassEffect(reduceTransparency ? .identity : .regular.interactive(), in: .capsule)
            .overlay {
                if palette.increasedContrast {
                    Capsule().strokeBorder(.primary.opacity(0.45), lineWidth: 1.25)
                }
            }
            .opacity(lifted && !reduceTransparency ? 0.62 : 1)
            .frame(width: frame.width, height: frame.height)
            .scaleEffect(x: expanded && !reduceMotion ? 1.025 : 1, y: expanded && !reduceMotion ? 1.07 : 1)
            .offset(x: frame.minX + min(7, max(-7, translation.width * 0.16)),
                    y: frame.minY + translation.height)
            .animation(settle, value: expanded)
            .animation(settle, value: selection)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func slideSelection(from page: SidebarPage) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(navigationSpace))
            .updating($drag) { value, state, _ in
                state = SidebarDrag(source: page, translation: value.translation)
            }
            .onEnded { value in
                guard visibleNavigation.contains(value.location),
                      let target = rowFrames.first(where: { $0.value.contains(value.location) }) else { return }
                navigate(target.key)
            }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .overview:
            OverviewScreen(paths: paths, strings: strings, navigation: overviewNavigation,
                           openAccount: openAccount, openAccounts: openOverviewAccounts, openInvestments: openInvestments,
                           openWealthHistory: openOverviewHistory, openMaintenance: openOverviewMaintenance,
                           openLedger: openOverviewLedger, checks: checksNavigation, openChecks: openChecks)
        case .accounts:
            AccountsScreen(paths: paths, strings: strings, navigation: accountsNavigation, openLedger: openAccountLedger,
                           openReconciliation: openAccountReconciliation,
                           openAnalysis: openAccountAnalysis, openInstrument: openInstrument,
                           openInvestments: openInvestments, selectAccount: selectAccount, showAccountList: showAccountList)
        case .transactions:
            LedgerScreen(paths: paths, strings: strings, navigation: ledgerNavigation, openAccount: openAccount,
                         openInstrument: openInstrument, selectActivity: selectActivity)
        case .investments:
            InvestmentsScreen(paths: paths, strings: strings, navigation: investmentNavigation, openAccount: openAccount,
                              openLedger: openInstrumentLedger, selectInstrument: selectInstrument)
        case .assetHistory:
            WealthHistoryScreen(paths: paths, strings: strings, navigation: historyNavigation,
                                openLedger: openHistoryLedger, openAccount: openAccount,
                                openInstrument: openInstrument, openMaintenance: openHistoryMaintenance,
                                openAssetChanges: openAssetChangesFromHistory)
        case .assetChanges:
            AssetChangesScreen(paths: paths, strings: strings, navigation: assetChangesNavigation,
                                openLedger: openAssetChangesLedger, openWealthHistory: openWealthHistoryFromChanges,
                                openMaintenance: openAssetChangesMaintenance,
                                openReturns: openReturnsFromChanges)
        case .returns:
            ReturnAnalysisScreen(paths: paths, strings: strings, weekStart: windowPreferences.saved?.weekStart ?? "monday",
                                 navigation: returnNavigation, openAssetChanges: openChangesFromReturns,
                                 openLedger: openReturnsLedger,
                                 openMaintenance: openAssetChangesMaintenance)
        case .maintenance:
            MaintenanceScreen(paths: paths, strings: strings, navigation: maintenanceNavigation,
                              openMarketSettings: openMarketSettings, openAccount: openAccount,
                              openMarketHistory: openHistoryMaintenance,
                              recordAccountValue: { openLedger($0, posting: "value_update") },
                              onMarketChanged: { overviewNavigation.load(paths) })
        case .settings:
            NativeSettingsScreen(paths: paths, strings: strings, section: $settingsSection, changes: $settingsChanges)
                .mainPage(strings: strings)
        case .directory:
            DirectoryScreen(paths: paths, strings: strings, openAccount: openAccount, navigation: directoryNavigation) { entry in
                navigate(.directory) {
                    directoryNavigation.open(entry)
                    if let entry { objectNames[entry.id] = entry.name }
                }
            }
        case .reviews:
            TasksChecksScreen(paths: paths, strings: strings, navigation: checksNavigation,
                              visit: openChecks, openLedger: openAccountLedger, openInstrument: openInstrument,
                              openReturns: { id in navigate(.returns) { returnNavigation.openInstrument(id) } },
                              openMaintenance: openUpcomingMaintenance)
        }
    }

    private func openReturnsFromChanges(_ handoff: ReturnAnalysisNavigation.Handoff) {
        navigate(.returns) { returnNavigation.open(handoff) }
    }

    private func openChangesFromReturns(_ query: AssetChangesQuery) {
        navigate(.assetChanges) { assetChangesNavigation.openFromReturns(query) }
    }

    private func openReturnsLedger(_ hint: ReturnAnalysisContributionItem.HistoryHint) {
        guard let range = returnNavigation.context?.catalog.localRange(.init(from: hint.from, to: hint.to)) else { return }
        navigate(.transactions) {
            ledgerNavigation.openHistory(account: hint.accountId, instrument: hint.instrumentId,
                                         range: range, kinds: hint.kinds ?? [])
        }
    }

    private func openOverviewAccounts(_ filter: LedgerAccountFilter) {
        navigate(.accounts) {
            accountsNavigation.filter = filter
            accountsNavigation.query = ""
            accountsNavigation.selectedID = nil
            accountsNavigation.openedDirectly = false
            accountsNavigation.firstVisibleID = nil
        }
    }

    private func openOverviewHistory(_ day: String?, _ range: WealthHistoryRange?) {
        navigate(.assetHistory) {
            if let day { historyNavigation.openFromOverview(day, range: range) }
        }
    }

    private func openOverviewMaintenance(_ target: MarketTarget?, _ range: WealthHistoryRange?) {
        navigate(.maintenance) {
            maintenanceNavigation.healthScrollOffset = 0
            maintenanceNavigation.instrumentList.query = ""
            maintenanceNavigation.fxList.query = ""
            configureMaintenance(target, "", range: range)
        }
    }

    private func openOverviewLedger(_ id: String?, _ day: String?, _ timezone: String?) {
        navigate(.transactions) {
            if let day, let dates = timezone.flatMap(TimeZone.init(identifier:)).map(LedgerCalendar.init(timeZone:)),
               let date = dates.day(day) {
                ledgerNavigation.openHistory(account: nil, instrument: nil, range: dates.singleDay(date), activityID: id)
            } else {
                ledgerNavigation.showAll()
            }
        }
    }

    private func openAssetChangesFromHistory(_ dates: WealthHistoryRange, _ account: String?) {
        navigate(.assetChanges) { assetChangesNavigation.openFromHistory(dates, account: account) }
    }

    private func openWealthHistoryFromChanges(_ day: String, _ dates: WealthHistoryRange) {
        navigate(.assetHistory) { historyNavigation.openFromChanges(day, range: dates) }
    }

    private func openAssetChangesLedger(_ link: AssetChangeDayLink, _ dates: WealthHistoryRange) {
        guard let range = assetChangesNavigation.context?.localRange(dates) else { return }
        navigate(.transactions) {
            ledgerNavigation.openHistory(account: link.accountId, instrument: link.instrumentId,
                                         range: range, activityID: link.activityId)
        }
    }

    private func openAssetChangesMaintenance(_ dates: WealthHistoryRange) {
        navigate(.maintenance) {
            maintenanceNavigation.healthScrollOffset = 0
            configureMaintenance(nil, "", range: dates)
        }
    }

    private func openHistoryLedger(_ accountID: String, _ instrumentID: String?, _ range: LedgerDayRange) {
        navigate(.transactions) {
            ledgerNavigation.openHistory(account: accountID, instrument: instrumentID, range: range)
        }
    }

    private func openHistoryMaintenance(_ target: MarketTarget?, _ name: String, _ dates: WealthHistoryRange?) {
        navigate(.maintenance) { configureMaintenance(target, name, range: dates) }
    }

    private func configureMaintenance(_ target: MarketTarget?, _ name: String, range dates: WealthHistoryRange?) {
        maintenanceNavigation.openMarketHistory(target.map { MarketHistoryDestination(target: $0, range: dates) })
        if let target {
            maintenanceNavigation.tab = .init(target: target)
        } else {
            maintenanceNavigation.severity = .all
            maintenanceNavigation.healthQuery = name
            maintenanceNavigation.healthDateRange = dates
            maintenanceNavigation.tab = .health
        }
    }

    private func openMarketSettings() {
        navigate(.settings) { settingsSection = .market }
    }

    private func showAccountList() {
        navigate(.accounts) {
            accountsNavigation.selectedID = nil
            accountsNavigation.openedDirectly = false
        }
    }

    private func selectAccount(_ id: String, _ name: String) {
        objectNames[id] = name
        navigate(.accounts) { accountsNavigation.open(id) }
    }

    private func selectActivity(_ id: String) {
        navigate(.transactions) { ledgerNavigation.select(id) }
    }

    private func selectInstrument(_ id: String) {
        guard selection != .investments || investmentNavigation.selectedID != id else { return }
        navigate(.investments) {
            investmentNavigation.detailTab = .holdings
            investmentNavigation.range = "1y"
            investmentNavigation.performancePeriod = .month
            investmentNavigation.open(instrumentID: id)
        }
    }

    private func openAccount(_ id: String) {
        navigate(.accounts) { accountsNavigation.open(id, directly: true) }
    }

    private func openAccountLedger(_ accountID: String, _ activityID: String?) {
        navigate(.transactions) {
            ledgerNavigation.open(account: accountID)
            if let activityID { ledgerNavigation.select(activityID) }
        }
    }

    private func openChecks(_ route: ChecksRoute) {
        navigate(.reviews) {
            if route.section != checksNavigation.route.section { checksNavigation.reviewSelection = nil }
            checksNavigation.route = route
        }
    }

    private func openAccountReconciliation(_ account: String, _ session: String?) {
        openChecks(.init(accountID: account, sessionID: session))
    }

    private func openUpcomingMaintenance(_ day: String?) {
        navigate(.maintenance) {
            maintenanceNavigation.openMarketHistory(nil)
            maintenanceNavigation.tab = .health
            maintenanceNavigation.severity = .all
            maintenanceNavigation.healthQuery = ""
            maintenanceNavigation.healthScrollOffset = 0
            maintenanceNavigation.healthDateRange = day.map { .init(from: $0, to: $0) }
        }
    }

    private func openAccountAnalysis(_ id: String, _ returns: Bool) {
        let range = [assetChangesNavigation.readyQuery?.range, returnNavigation.readyQuery?.range]
            .compactMap { $0 }.first
        if returns {
            navigate(.returns) { returnNavigation.openAccount(id, range: range) }
        } else {
            navigate(.assetChanges) { assetChangesNavigation.openAccount(id, range: range) }
        }
    }

    private func openLedger(_ accountID: String, posting kind: String?) {
        navigate(.transactions) { ledgerNavigation.open(account: accountID, posting: kind) }
    }

    private func openInvestments(_ accountID: String) {
        navigate(.investments) { investmentNavigation.open(accountID: accountID) }
    }

    private func openInstrument(_ id: String) {
        selectInstrument(id)
    }

    private func openInstrumentLedger(_ id: String, activityID: String?) {
        navigate(.transactions) { ledgerNavigation.open(instrument: id, activityID: activityID) }
    }

    private func navigate(_ page: SidebarPage, configure: () -> Void = {}) {
        let before = capture(selection)
        configure()
        let after = capture(page)
        destinations.update(before, then: after, same: { $0.target == $1.target })
        selection = page
        dismissOverlay()
    }

    private func historyButton(backward: Bool) -> WindowNavigationButton {
        let visit = backward ? destinations.previous : destinations.next
        let key = backward ? "navigation.back" : "navigation.forward"
        let name = visit.map { visit in
            let page = strings.text(visit.target.page.title)
            let destination = visit.target.object.flatMap { objectNames[$0] }.map { page + " · " + $0 } ?? page
            return strings.catalog(key + ".to", destination)
        } ?? strings.catalog(key)
        return WindowNavigationButton(title: name, symbol: backward ? "chevron.backward" : "chevron.forward",
                                      id: backward ? "navigation-back" : "navigation-forward",
                                      enabled: visit != nil && !windowPreferences.interactionBusy) {
            let current = capture(selection)
            let destination = destinations.move(backward ? -1 : 1, saving: current)
            if let destination {
                ledgerNavigation.createRequest = nil
                maintenanceNavigation.marketTarget = nil
                maintenanceNavigation.marketFocus = nil
                destination.restore()
                selection = destination.target.page
                dismissOverlay()
            }
        }
    }

    private func capture(_ page: SidebarPage) -> NavigationVisit {
        switch page {
        case .overview:
            return NavigationVisit(.page(page), restore: navigationSnapshot(overviewNavigation,
                \.trendSelection, \.selectedDay, \.trendTable,
                \.allocationTable, \.allocationNode, \.composition, \.breakdown, \.scrollOffset))
        case .accounts:
            let state = accountsNavigation
            return NavigationVisit(.accounts(state.selectedID, state.filter),
                restore: navigationSnapshot(state, \.selectedID, \.firstVisibleID, \.query,
                                            \.filter, \.groupByInstitution, \.openedDirectly, \.detailScrollID, \.cashHistoryOpen))
        case .transactions:
            let state = ledgerNavigation
            let scrollID = state.scrollID
            let scrollFilter = state.scrollFilter
            let loadedPage = state.loadedActivityPage
            let restore = navigationSnapshot(state, \.selection, \.showDetail, \.accountID, \.instrumentID,
                                             \.activityKinds, \.range)
            return NavigationVisit(.ledger(state.showDetail ? state.selection : nil, state.accountID, state.instrumentID, state.range, state.activityKinds)) {
                restore()
                state.loadedActivityPage = loadedPage
                state.requestScroll(to: scrollID, filter: scrollFilter)
            }
        case .investments:
            let state = investmentNavigation
            return NavigationVisit(.investment(state.selectedID, state.accountID, state.viewTab),
                restore: navigationSnapshot(state, \.selectedID, \.accountID, \.search, \.includeClosed,
                                            \.sort, \.detailTab, \.range, \.scrollID, \.viewTab, \.catalogSearch, \.showArchivedInstruments, \.performancePeriod,
                                            \.portfolioRange, \.portfolioShortcut, \.portfolioDay, \.portfolioScrollID))
        case .assetHistory:
            let state = historyNavigation
            return NavigationVisit(.wealth(state.day, state.range),
                restore: navigationSnapshot(state, \.day, \.comparison, \.range, \.dimension, \.category,
                                            \.role, \.expanded, \.changesOnly, \.scrollID))
        case .assetChanges:
            let state = assetChangesNavigation
            return NavigationVisit(.analysis(page, state.query),
                restore: navigationSnapshot(state, \.query, \.mode, \.categoryType, \.metric, \.granularity,
                                            \.scrollID, \.selectedShortcut, \.preservesReturnsRange))
        case .returns:
            let state = returnNavigation
            return NavigationVisit(.analysis(page, state.query),
                restore: navigationSnapshot(state, \.query, \.mode, \.trendDisplay, \.month, \.yearView,
                                            \.trendDay, \.contribution, \.shortcut, \.scrollID))
        case .maintenance:
            let state = maintenanceNavigation
            let history = state.marketHistory
            let restore = navigationSnapshot(state, \.tab, \.severity, \.healthQuery, \.healthScrollOffset, \.healthDateRange,
                                             \.includeRelated, \.instrumentList, \.fxList)
            return NavigationVisit(.maintenance(state.tab, state.healthDateRange, state.visibleMarketHistory)) {
                restore()
                state.openMarketHistory(history)
            }
        case .directory:
            let state = directoryNavigation
            return NavigationVisit(.directory(state.kind, state.details[state.kind]?.id),
                restore: navigationSnapshot(state, \.kind, \.queries, \.selection, \.archiveFilters, \.details))
        case .settings:
            let destination = settingsSection
            let binding = $settingsSection
            return NavigationVisit(.settings(destination), restore: { binding.wrappedValue = destination })
        case .reviews:
            let state = checksNavigation
            return NavigationVisit(.checks(state.route),
                restore: navigationSnapshot(state, \.route, \.sessionFilter, \.sessionPage, \.sessionScrollID,
                                            \.reviewFilter, \.reviewSelection, \.reviewCursors, \.upcomingLimit,
                                            \.upcomingScrollID))
        }
    }

    private func brand(expansion: CGFloat, labelOpacity: Double) -> some View {
        Image(.brandMark)
            .resizable()
            .scaledToFit()
            .frame(width: 34 + 6 * expansion, height: 34)
            .overlay(alignment: .leading) {
                Text(strings.text(.appName))
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .tracking(0.35)
                    .foregroundStyle(palette.brandWordmark)
                    .lineLimit(1)
                    .fixedSize()
                    .offset(x: 40 + 6 * expansion)
                    .opacity(labelOpacity)
            }
            .padding(.leading, 1 + 7 * expansion)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(strings.text(.appName))
            .accessibilityIdentifier("sidebar-brand")
    }

    private func group(_ title: AppText, pages: [SidebarPage], labelOpacity: Double, badgeOpacity: Double) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(strings.text(title))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 9)
                .opacity(labelOpacity)
                .accessibilityHidden(labelOpacity == 0)
                .accessibilityAddTraits(.isHeader)
            rows(pages, labelOpacity: labelOpacity, badgeOpacity: badgeOpacity)
        }
    }

    private func rows(_ pages: [SidebarPage], labelOpacity: Double, badgeOpacity: Double) -> some View {
        VStack(spacing: 2) {
            ForEach(pages, id: \.self) { page in
                let title = strings.text(page.title)
                let count = page == .reviews ? (checksNavigation.sidebarCount ?? 0) : 0
                let selected = selection == page
                let rowShape = Capsule()
                Button {
                    navigate(page)
                } label: {
                    Label {
                        HStack(spacing: 6) {
                            Text(title).foregroundStyle(selected ? palette.accent : Color.primary)
                            if count > 0 {
                                Spacer(minLength: 2)
                                Text(count > 99 ? "99+" : strings.count(count))
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(palette.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(palette.accentPillBackground, in: .capsule)
                            }
                        }
                    } icon: {
                        Image(systemName: page.symbol)
                            .foregroundStyle(selected ? palette.accent : Color(nsColor: .secondaryLabelColor))
                            .overlay(alignment: .topTrailing) {
                                if count > 0 {
                                    Text(count > 99 ? "99+" : strings.count(count))
                                        .font(.caption2.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .padding(.horizontal, 3)
                                        .background(.regularMaterial, in: .capsule)
                                        .fixedSize()
                                        .offset(x: 12, y: -6)
                                        .opacity(badgeOpacity)
                                        .accessibilityHidden(true)
                                }
                            }
                    }
                        .labelStyle(SidebarLabelStyle(opacity: labelOpacity))
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .padding(.horizontal, 9)
                        .frame(maxWidth: .infinity, minHeight: 31, alignment: .leading)
                        .contentShape(rowShape)
                        .overlay {
                            if showControlBorders {
                                rowShape.strokeBorder(selected ? Color.primary.opacity(0.45) : .secondary)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                }
                .buttonStyle(SidebarRowFeedback(hovered: hoveredPage == page, selected: selected,
                                                dragging: drag != nil, reduceMotion: reduceMotion) { pressed in
                    if pressed { pressedPage = page }
                    else if pressedPage == page { pressedPage = nil }
                })
                .onHover { inside in
                    if inside { hoveredPage = page }
                    else if hoveredPage == page { hoveredPage = nil }
                }
                .onGeometryChange(for: CGRect.self) { [navigationSpace] proxy in
                    proxy.frame(in: .named(navigationSpace))
                } action: { frame in
                    rowFrames[page] = frame
                }
                .highPriorityGesture(slideSelection(from: page))
                .help(title)
                .accessibilityLabel(count > 0 ? strings.checks("withCount", title, strings.count(count)) : title)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .accessibilityIdentifier("sidebar-\(page.rawValue)")
            }
        }
    }

    private func preferences(collapsed: Bool) -> some View {
        let layout = collapsed ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
        return layout {
            LanguageMenu(language: $language, strings: strings, showsSelection: !collapsed,
                         accessibilityID: "sidebar-language")

            if !collapsed { Spacer(minLength: 0) }

            Button {
                appearance = appearance.next
            } label: {
                Image(systemName: appearance.symbol)
                    .frame(width: 26, height: 28)
            }
            .buttonStyle(.borderless)
            .help(strings.text(appearance.menuKey))
            .accessibilityLabel(strings.text(.appearanceToggle))
            .accessibilityValue(strings.text(appearance.menuKey))
            .accessibilityIdentifier("sidebar-appearance")
        }
        .font(.callout)
        .padding(.horizontal, collapsed ? 0 : 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
    }
}

private struct SidebarWindowMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        // Show more backdrop color while keeping the window behind the navigation blurred.
        view.material = .menu
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private struct SidebarDrag {
    let source: SidebarPage
    let translation: CGSize
}

private enum SidebarMode {
    case docked, rail, overlay

    private static let railWidth: CGFloat = 60
    private static let expandedWidth: CGFloat = 232

    var reservedWidth: CGFloat {
        self == .docked ? Self.expandedWidth : Self.railWidth
    }

    var sidebarWidth: CGFloat {
        self == .rail ? Self.railWidth : Self.expandedWidth
    }

    static func expansion(at width: CGFloat) -> CGFloat {
        min(1, max(0, (width - railWidth) / (expandedWidth - railWidth)))
    }
}

private struct SidebarPresentation<Content: View>: View, Animatable {
    nonisolated var reservedWidth: CGFloat
    nonisolated var sidebarWidth: CGFloat
    @ViewBuilder let content: (CGFloat, CGFloat) -> Content

    // Sample both widths in the same layout pass so the docked page and
    // the sidebar share one edge throughout the animation.
    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(reservedWidth, sidebarWidth) }
        set {
            reservedWidth = newValue.first
            sidebarWidth = newValue.second
        }
    }

    var body: some View {
        content(reservedWidth, sidebarWidth)
    }
}

private struct SidebarRowFeedback: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let hovered: Bool
    let selected: Bool
    let dragging: Bool
    let reduceMotion: Bool
    let onPressChanged: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        let pressed = isEnabled && configuration.isPressed && !dragging
        let hovering = isEnabled && hovered && !dragging
        let opacity = selected ? 0 : pressed ? 0.15 : hovering ? 0.08 : 0
        return configuration.label
            .background {
                Capsule()
                    .fill(.primary.opacity(opacity))
                    .scaleEffect(x: pressed && !reduceMotion ? 1.025 : 1,
                                 y: pressed && !reduceMotion ? 1.07 : 1)
                    .animation(reduceMotion || dragging ? nil : .easeOut(duration: 0.13), value: pressed)
                    .animation(reduceMotion || dragging ? nil : .easeOut(duration: 0.13), value: hovering)
                    .transaction { if dragging { $0.animation = nil } }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onChange(of: pressed) { _, pressed in onPressChanged(pressed) }
    }
}

private struct SidebarLabelStyle: LabelStyle {
    let opacity: Double

    func makeBody(configuration: Configuration) -> some View {
        // The icon column has the same origin in both modes. Keep the title
        // from affecting the row's size as the sidebar reveals it.
        configuration.icon.frame(width: 18)
            .overlay(alignment: .leading) {
                configuration.title
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .offset(x: 26)
                    .opacity(opacity)
                    .accessibilityHidden(opacity == 0)
            }
    }
}

private enum SidebarPage: String {
    case overview, accounts, investments
    case reviews, transactions
    case assetHistory, returns, assetChanges
    case directory, maintenance, settings

    var title: AppText {
        switch self {
        case .overview: .overview
        case .accounts: .accounts
        case .investments: .investmentAssets
        case .reviews: .tasks
        case .transactions: .ledgerActivity
        case .assetHistory: .wealthHistory
        case .returns: .returnAnalysis
        case .assetChanges: .assetChanges
        case .directory: .directory
        case .maintenance: .maintenance
        case .settings: .settings
        }
    }

    var symbol: String {
        switch self {
        case .overview: "house"
        case .accounts: "wallet.bifold"
        case .investments: "chart.pie"
        case .reviews: "checklist"
        case .transactions: "list.bullet.rectangle"
        case .assetHistory: "calendar"
        case .returns: "chart.xyaxis.line"
        case .assetChanges: "arrow.left.arrow.right"
        case .directory: "person.2"
        case .maintenance: "arrow.clockwise"
        case .settings: "gearshape"
        }
    }
}

struct NavigationHistory<Visit> {
    private(set) var entries: [Visit] = []
    private(set) var index = 0

    var previous: Visit? { entries.indices.contains(index - 1) ? entries[index - 1] : nil }
    var next: Visit? { entries.indices.contains(index + 1) ? entries[index + 1] : nil }

    mutating func update(_ before: Visit, then after: Visit, same: (Visit, Visit) -> Bool) {
        if entries.isEmpty { entries.append(before) }
        else { entries[index] = before }
        if same(before, after) {
            entries[index] = after
            return
        }
        entries.removeSubrange((index + 1)..<entries.count)
        entries.append(after)
        if entries.count > 64 { entries.removeFirst() }
        index = entries.count - 1
    }

    mutating func move(_ direction: Int, saving current: Visit) -> Visit? {
        let destination = index + direction
        guard entries.indices.contains(destination), entries.indices.contains(index) else { return nil }
        entries[index] = current
        index = destination
        return entries[index]
    }
}

private enum NavigationTarget: Equatable {
    case page(SidebarPage)
    case accounts(String?, LedgerAccountFilter)
    case ledger(String?, String?, String?, LedgerDayRange?, Set<String>)
    case investment(String?, String?, InvestmentNavigation.ViewTab)
    case wealth(String?, WealthHistoryRange?)
    case analysis(SidebarPage, AssetChangesQuery)
    case maintenance(MaintenanceNavigation.Tab, WealthHistoryRange?, MarketHistoryDestination?)
    case directory(DirectoryKind, String?)
    case settings(PreferenceSection)
    case checks(ChecksRoute)

    var page: SidebarPage {
        switch self {
        case let .page(page), let .analysis(page, _): page
        case .accounts: .accounts
        case .ledger: .transactions
        case .investment: .investments
        case .wealth: .assetHistory
        case .maintenance: .maintenance
        case .directory: .directory
        case .settings: .settings
        case .checks: .reviews
        }
    }

    var object: String? {
        switch self {
        case let .accounts(id, _): id
        case let .ledger(_, account, instrument, _, _): account ?? instrument
        case let .investment(id, account, _): id ?? account
        case let .analysis(_, query): query.scopeId
        case let .directory(_, id): id
        default: nil
        }
    }
}

private struct NavigationVisit {
    let target: NavigationTarget
    let restore: @MainActor () -> Void

    init(_ target: NavigationTarget, restore: @escaping @MainActor () -> Void) {
        self.target = target
        self.restore = restore
    }
}

@MainActor
private func navigationSnapshot<Owner: AnyObject, each Value>(
    _ owner: Owner, _ paths: repeat ReferenceWritableKeyPath<Owner, each Value>
) -> @MainActor () -> Void {
    // Capture only visit values. Loaded data, sheets and edit requests stay with their owner.
    var restores: [@MainActor () -> Void] = []
    func field<T>(_ path: ReferenceWritableKeyPath<Owner, T>) -> @MainActor () -> Void {
        let value = owner[keyPath: path]
        return { owner[keyPath: path] = value }
    }
    repeat restores.append(field(each paths))
    return { for restore in restores { restore() } }
}
