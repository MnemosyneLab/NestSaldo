import AppKit
import SwiftUI

struct AppSidebar: View {
    @EnvironmentObject private var windowPreferences: WindowPreferences
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.calendar) private var ledgerCalendar
    @State private var clockRevision = 0
    @Environment(\.themePalette) private var palette
    @Binding var language: AppLanguage
    @Binding var appearance: AppAppearance
    let paths: LedgerPaths?
    let strings: AppLocalization
    @ObservedObject var commands: WindowCommandController

    @AppStorage("sidebarCollapsed") private var sidebarCollapsed = false
    @StateObject private var router = WindowRouter()
    @State private var settingsChanges: [String: String] = [:]
    private var selection: SidebarPage { router.selection }
    private var overviewNavigation: OverviewNavigation { router.overviewNavigation }
    private var accountsNavigation: AccountsNavigation { router.accountsNavigation }
    private var ledgerNavigation: LedgerNavigation { router.ledgerNavigation }
    private var investmentNavigation: InvestmentNavigation { router.investmentNavigation }
    private var historyNavigation: WealthHistoryNavigation { router.historyNavigation }
    private var assetChangesNavigation: AssetChangesNavigation { router.assetChangesNavigation }
    private var returnNavigation: ReturnAnalysisNavigation { router.returnNavigation }
    private var maintenanceNavigation: MaintenanceNavigation { router.maintenanceNavigation }
    private var directoryNavigation: DirectoryNavigation { router.directoryNavigation }
    private var checksNavigation: ChecksNavigation { router.checksNavigation }
    @State private var objectNames: [String: String] = [:]
    @State private var narrowExpanded = false
    @State private var isNarrowWindow = false
    @State private var manualRefreshRevision: UInt64 = 0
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
            let narrow = window.size.width < WindowToolbarMetrics.sidebarOverlayWidth
            let mode: SidebarMode = narrow
                ? (narrowExpanded ? .overlay : .rail)
                : (sidebarCollapsed ? .rail : .docked)

            SidebarPresentation(reservedWidth: mode.reservedWidth, sidebarWidth: mode.sidebarWidth) { reservedWidth, sidebarWidth in
                workspace(mode: mode, narrow: narrow, windowWidth: window.size.width,
                          reservedWidth: reservedWidth, sidebarWidth: sidebarWidth)
            }
            .animation(sidebarAnimation, value: mode)
            .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
            .onAppear { isNarrowWindow = narrow }
            .onChange(of: narrow) { _, updated in
                isNarrowWindow = updated
                dismissOverlay()
            }
        }
        .modifier(ExternalMCPChanges(paths: paths, observing: selection.observesLedger,
                                     observingReports: selection == .wealthReports &&
                                         (windowPreferences.saved?.autoGenerateReports == true ||
                                          windowPreferences.saved?.autoUpdateReports == true),
                                     center: router.invalidation))
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            clockRevision += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange)) { _ in
            clockRevision += 1
        }
        .task(id: DayObservation(paths: paths, timeZone: ledgerCalendar.timeZone,
                                 active: scenePhase == .active, clockRevision: clockRevision)) {
            checksNavigation.activate(paths)
            guard paths != nil, scenePhase == .active else { return }
            await checksNavigation.monitorUpcomingDay(in: ledgerCalendar)
        }
        .onLedgerInvalidation(paths, scope: .checks) { checksNavigation.refreshAll() }
        .onLedgerInvalidation(paths, scope: .maintenance) {
            if selection != .maintenance { router.maintenanceOperations.health.markStale() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .taskChecksChanged)) { _ in
            checksNavigation.refreshAll()
            if let paths, selection == .overview { overviewNavigation.loadOperating(paths) }
        }
        .environment(\.ledgerInvalidation, router.invalidation)
        .containerBackground(windowBackground, for: .window)
        .onAppear {
            commands.sync(router: router, sidebarCollapsed: isNarrowWindow ? !narrowExpanded : sidebarCollapsed)
        }
        .onChange(of: router.navigationRevision) {
            commands.sync(router: router, sidebarCollapsed: isNarrowWindow ? !narrowExpanded : sidebarCollapsed)
        }
        .onChange(of: sidebarCollapsed) {
            commands.sync(router: router, sidebarCollapsed: isNarrowWindow ? !narrowExpanded : sidebarCollapsed)
        }
        .onChange(of: narrowExpanded) {
            commands.sync(router: router, sidebarCollapsed: isNarrowWindow ? !narrowExpanded : sidebarCollapsed)
        }
        .onChange(of: isNarrowWindow) {
            commands.sync(router: router, sidebarCollapsed: isNarrowWindow ? !narrowExpanded : sidebarCollapsed)
        }
        .onChange(of: commands.request) { _, request in
            guard let request else { return }
            handleWindowCommand(request.command)
        }
        .navigationTitle(strings.text(selection.sidebarTitle))
        .toolbar(removing: .title)
    }

    private func handleWindowCommand(_ command: WindowCommand) {
        if !command.allowsAttachedSheet, NSApp.keyWindow?.attachedSheet != nil {
            return
        }
        switch command {
        case .navigate(let page):
            if page == .assetChanges || page == .returns {
                navigate(page)
            } else {
                chooseSidebarItem(page)
            }
        case .navigateBack:
            router.move(backward: true)
            dismissOverlay()
        case .navigateForward:
            router.move(backward: false)
            dismissOverlay()
        case .toggleSidebar:
            if isNarrowWindow {
                narrowExpanded.toggle()
            } else {
                sidebarCollapsed.toggle()
            }
        case .newTransaction:
            guard paths != nil else { return }
            navigate(.transactions) {
                ledgerNavigation.createRequest = LedgerNavigation.CreateRequest(accountID: nil, kind: nil)
            }
        case .openReconciliation:
            guard paths != nil else { return }
            openChecks(ChecksRoute(section: .reconciliation))
        case .openLocalBackup:
            guard paths != nil else { return }
            navigate(.settings) { router.settingsSection = .data }
        case .openSettings:
            navigate(.settings)
        case .focusSearch:
            NotificationCenter.default.post(name: .nestsaldoFocusSearch, object: nil)
        case .refreshCurrentView:
            guard let paths else { return }
            manualRefreshRevision &+= 1
            router.invalidation.send(.init(paths: paths, revision: manualRefreshRevision, scope: .all))
            if selection == .overview {
                overviewNavigation.load(paths)
                overviewNavigation.loadOperating(paths)
            }
        }
    }

    private struct DayObservation: Equatable {
        let paths: LedgerPaths?
        let timeZone: TimeZone
        let active: Bool
        let clockRevision: Int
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
        let gutter = MainPageLayout.gutter(for: windowWidth - reservedWidth)
        let sidebar = WindowNavigationButton(title: strings.text(mode == .rail ? .expandSidebar : .collapseSidebar),
                                             symbol: "sidebar.left", id: "sidebar-toggle",
                                             shortcut: mode == .overlay ? KeyboardShortcut(.escape, modifiers: []) : nil) {
            if narrow {
                narrowExpanded.toggle()
            } else {
                sidebarCollapsed.toggle()
            }
        }
        let header = MainPageHeader(title: strings.text(selection.sidebarTitle),
                                    contentLeading: reservedWidth + gutter + MainPageLayout.inset,
                                    windowWidth: windowWidth, sidebar: sidebar,
                                    back: historyButton(backward: true), forward: historyButton(backward: false))
        return LedgerDataTableScrollReader { detail }
            .environment(\.mainPageHeader, header)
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
                            .onHover { inside in
                                if inside { clearHoveredPage() }
                            }
                        group(.activity, pages: [.overview, .transactions, .accounts, .investments, .reviews], labelOpacity: labelOpacity, badgeOpacity: badgeOpacity)
                        group(.insights, pages: [.wealthReports, .assetHistory, .assetChanges], labelOpacity: labelOpacity, badgeOpacity: badgeOpacity)

                        Spacer(minLength: 6)
                            .contentShape(Rectangle())
                            .onHover { inside in
                                if inside { clearHoveredPage() }
                            }

                        group(.manage, pages: [.directory, .maintenance, .settings], labelOpacity: labelOpacity, badgeOpacity: badgeOpacity)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                    .padding(.bottom, 6)
                    .frame(minHeight: viewport.size.height)
                    .background(alignment: .topLeading) {
                        if (drag == nil || reduceTransparency), let frame = rowFrames[activeGlassPage] {
                            selectionGlass(in: frame, target: activeGlassPage)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if !reduceTransparency, let drag, let frame = rowFrames[drag.source] {
                            selectionGlass(in: frame, target: drag.source)
                        }
                    }
                    .coordinateSpace(.named(navigationSpace))
                    .onHover { inside in
                        if !inside { clearHoveredPage() }
                    }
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

    private var activeGlassPage: SidebarPage {
        drag?.source ?? (windowPreferences.interactionBusy ? nil : hoveredPage) ?? selection.sidebarItem
    }

    private func selectionGlass(in frame: CGRect, target: SidebarPage) -> some View {
        let lifted = drag != nil
        let hovering = !lifted && hoveredPage == target && !windowPreferences.interactionBusy
        let pressed = !lifted && pressedPage == target
        let expanded = lifted || pressed
        let translation = drag?.translation ?? .zero
        let fill = reduceTransparency ? (target == selection.sidebarItem ? 0.16 : 0.10) : (hovering ? 0.12 : 0.08)
        let settle: Animation? = reduceMotion || lifted ? nil : .spring(duration: 0.24, bounce: 0.20)
        let isCompact = frame.width < 60
        let scaleX: CGFloat = reduceMotion ? 1 : expanded ? (isCompact ? 1.08 : 1.025) : (hovering ? (isCompact ? 1.06 : 1.02) : 1)
        let scaleY: CGFloat = reduceMotion ? 1 : expanded ? 1.07 : (hovering ? 1.05 : 1)
        return Capsule()
            .fill(.primary.opacity(fill))
            .glassEffect(reduceTransparency ? .identity : .regular.interactive(), in: .capsule)
            .overlay {
                if palette.increasedContrast {
                    Capsule().strokeBorder(.primary.opacity(0.45), lineWidth: 1.25)
                }
            }
            .shadow(color: reduceTransparency || !hovering ? .clear : .black.opacity(0.08), radius: 3, y: 1)
            .opacity(lifted && !reduceTransparency ? 0.62 : 1)
            .frame(width: frame.width, height: frame.height)
            .scaleEffect(x: scaleX, y: scaleY)
            .offset(x: frame.minX + min(7, max(-7, translation.width * 0.16)),
                    y: frame.minY + translation.height)
            .animation(settle, value: expanded)
            .animation(settle, value: hovering)
            .animation(settle, value: target)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func setHoveredPage(_ page: SidebarPage) {
        if hoveredPage != page {
            hoveredPage = page
        }
    }

    private func clearHoveredPage() {
        if hoveredPage != nil {
            hoveredPage = nil
        }
    }

    private func slideSelection(from page: SidebarPage) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(navigationSpace))
            .updating($drag) { value, state, _ in
                state = SidebarDrag(source: page, translation: value.translation)
            }
            .onEnded { value in
                guard visibleNavigation.contains(value.location),
                      let target = rowFrames.first(where: { $0.value.contains(value.location) }) else { return }
                chooseSidebarItem(target.key)
            }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .overview:
            OverviewScreen(paths: paths, strings: strings, navigation: overviewNavigation,
                           openAccount: openAccount, openAccounts: openOverviewAccounts, openInvestments: openInvestments,
                           openLastMonthReport: { start in
                               guard let paths else { return }
                               navigate(.wealthReports) { router.reportsNavigation.openMonth(start, paths: paths) }
                           },
                           openWealthHistory: openOverviewHistory, openMaintenance: openOverviewMaintenance,
                           openLedger: openOverviewLedger, checks: checksNavigation, openChecks: openChecks)
        case .accounts:
            AccountsScreen(paths: paths, strings: strings, navigation: accountsNavigation, openLedger: openAccountLedger,
                           openReconciliation: openAccountReconciliation,
                           openAnalysis: openAccountAnalysis, openInstrument: openAccountInstrument,
                           openInvestments: openInvestments, selectAccount: selectAccount, showAccountList: showAccountList)
        case .transactions:
            LedgerScreen(paths: paths, strings: strings, navigation: ledgerNavigation, openAccount: openAccount,
                         openInstrument: openInstrument, selectActivity: selectActivity)
        case .investments:
            InvestmentsScreen(paths: paths, strings: strings, navigation: investmentNavigation, openAccount: openAccount,
                              openLedger: openInstrumentLedger, selectInstrument: selectInstrument)
        case .wealthReports:
            WealthReportsScreen(paths: paths, strings: strings, weekStart: windowPreferences.saved?.weekStart ?? "monday",
                                navigation: router.reportsNavigation,
                                openHistory: openWealthHistoryFromChanges, openChanges: openChangesFromReturns,
                                openReturns: openReturnsFromChanges, openActivity: openOverviewLedger,
                                openAccount: openAccount, openMaintenance: openOverviewMaintenance)
        case .assetHistory:
            WealthHistoryScreen(paths: paths, strings: strings, navigation: historyNavigation,
                                openLedger: openHistoryLedger, openAccount: openAccount,
                                openInstrument: openInstrument, openMaintenance: openHistoryMaintenance,
                                openAssetChanges: openAssetChangesFromHistory)
        case .assetChanges:
            AssetChangesScreen(paths: paths, strings: strings, navigation: assetChangesNavigation,
                                openLedger: openAssetChangesLedger, openWealthHistory: openWealthHistoryFromChanges,
                                openMaintenance: openAssetChangesMaintenance,
                                openReturns: { handoff in
                                    if let handoff { openReturnsFromChanges(handoff) }
                                    else { navigate(.returns) }
                                })
        case .returns:
            ReturnAnalysisScreen(paths: paths, strings: strings, weekStart: windowPreferences.saved?.weekStart ?? "monday",
                                 navigation: returnNavigation, openAssetChanges: { query in
                                     if let query { openChangesFromReturns(query) }
                                     else { navigate(.assetChanges) }
                                 },
                                 openLedger: openReturnsLedger,
                                 openMaintenance: openAssetChangesMaintenance)
        case .maintenance:
            MaintenanceScreen(paths: paths, strings: strings, navigation: maintenanceNavigation,
                              operations: router.maintenanceOperations,
                              openMarketSettings: openMarketSettings, openAccount: openAccount,
                              openMarketHistory: openHistoryMaintenance,
                              recordAccountValue: { openLedger($0, posting: "value_update") },
                              onMarketChanged: { overviewNavigation.invalidateCache() })
        case .settings:
            NativeSettingsScreen(paths: paths, strings: strings, section: $router.settingsSection, changes: $settingsChanges)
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
        navigate(.assetChanges) { assetChangesNavigation.openLinkedQuery(query) }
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
        navigate(.settings) { router.settingsSection = .market }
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
        openInstrument(id, accountID: investmentNavigation.accountID)
    }

    private func openInstrument(_ id: String, accountID: String?, fromAccount: Bool = false) {
        guard selection != .investments || investmentNavigation.selectedID != id ||
                investmentNavigation.accountID != accountID else { return }
        navigate(.investments) {
            investmentNavigation.detailTab = .holdings
            investmentNavigation.range = "1y"
            investmentNavigation.performancePeriod = .month
            investmentNavigation.open(instrumentID: id, accountID: accountID, fromAccount: fromAccount)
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
            checksNavigation.open(route)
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
        openInstrument(id, accountID: nil)
    }

    private func openAccountInstrument(_ instrumentID: String, _ accountID: String) {
        openInstrument(instrumentID, accountID: accountID, fromAccount: true)
    }

    private func openInstrumentLedger(_ id: String, activityID: String?) {
        navigate(.transactions) { ledgerNavigation.open(instrument: id, activityID: activityID) }
    }

    private func chooseSidebarItem(_ item: SidebarPage) {
        navigate(router.sidebarDestination(item)) {
            if item == .reviews { checksNavigation.prepareSidebarVisit() }
        }
    }

    private func navigate(_ page: SidebarPage, configure: () -> Void = {}) {
        router.navigate(page, configure: configure)
        dismissOverlay()
    }

    private func historyButton(backward: Bool) -> WindowNavigationButton {
        let target = router.destination(backward: backward)
        let key = backward ? "navigation.back" : "navigation.forward"
        let name = target.map { target in
            let page = target.page.sidebarTitle == target.page.title
                ? strings.text(target.page.sidebarTitle)
                : strings.text(target.page.sidebarTitle) + " · " + strings.text(target.page.title)
            let destination = target.object.flatMap { objectNames[$0] }.map { page + " · " + $0 } ?? page
            return strings.catalog(key + ".to", destination)
        } ?? strings.catalog(key)
        return WindowNavigationButton(title: name, symbol: backward ? "chevron.backward" : "chevron.forward",
                                      id: backward ? "navigation-back" : "navigation-forward",
                                      enabled: target != nil && !windowPreferences.interactionBusy) {
            router.move(backward: backward)
            dismissOverlay()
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
                .onHover { inside in
                    if inside { clearHoveredPage() }
                }
            rows(pages, labelOpacity: labelOpacity, badgeOpacity: badgeOpacity)
        }
    }

    private func rows(_ pages: [SidebarPage], labelOpacity: Double, badgeOpacity: Double) -> some View {
        VStack(spacing: 2) {
            ForEach(pages, id: \.self) { page in
                let title = strings.text(page.sidebarTitle)
                let count = page == .reviews ? (checksNavigation.sidebarCount ?? 0) : 0
                let selected = selection.sidebarItem == page
                let rowShape = Capsule()
                Button {
                    chooseSidebarItem(page)
                } label: {
                    Label {
                        HStack(spacing: 6) {
                            Text(title)
                                .lineLimit(1)
                                .foregroundStyle(selected ? palette.accent : Color.primary)
                            if count > 0 {
                                Spacer(minLength: 2)
                                Text(count > 99 ? "99+" : strings.count(count))
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(palette.accent)
                                    .fixedSize()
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
                                        .foregroundStyle(palette.primaryText)
                                        .padding(.horizontal, 3)
                                        .background(palette.primaryFill, in: .capsule)
                                        .fixedSize()
                                        .offset(x: 12, y: -6)
                                        .opacity(badgeOpacity)
                                        .accessibilityHidden(true)
                                }
                                if page == .maintenance {
                                    SidebarMaintenanceIndicator(operations: router.maintenanceOperations,
                                                                overview: overviewNavigation,
                                                                showsOverview: selection == .overview)
                                        .offset(x: 5, y: -3)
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
                .buttonStyle(SidebarRowFeedback(dragging: drag != nil) { pressed in
                    if pressed { pressedPage = page }
                    else if pressedPage == page { pressedPage = nil }
                })
                .onHover { inside in
                    if inside { setHoveredPage(page) }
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
                .accessibilityIdentifier(page == .assetChanges ? "sidebar-analysis" : "sidebar-\(page.rawValue)")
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
                    .interactiveRow(cornerRadius: 14)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .help(strings.text(appearance.menuKey))
            .accessibilityLabel(strings.text(.appearanceToggle))
            .accessibilityValue(strings.text(appearance.menuKey))
            .accessibilityIdentifier("sidebar-appearance")
        }
        .font(.callout)
        .padding(.horizontal, collapsed ? 0 : 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) {
            Rectangle().fill(palette.panelBorder).frame(height: palette.increasedContrast ? 1 : 0.5)
                .padding(.horizontal, collapsed ? 10 : 14)
                .accessibilityHidden(true)
        }
    }
}

private struct SidebarMaintenanceIndicator: View {
    @ObservedObject var operations: MaintenanceOperations
    @ObservedObject var overview: OverviewNavigation
    let showsOverview: Bool
    @Environment(\.themePalette) private var palette

    private var hasIssues: Bool {
        if let report = operations.health.report, !operations.health.stale { return !report.healthy }
        if showsOverview, case .loaded(let summary) = overview.state {
            return !summary.missingInputs.isEmpty
        }
        return false
    }

    var body: some View {
        if hasIssues {
            Circle()
                .fill(palette.textTone(.warning))
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
        }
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
    let dragging: Bool
    let onPressChanged: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        let pressed = isEnabled && configuration.isPressed && !dragging
        return configuration.label
            .onChange(of: pressed) { _, pressed in onPressChanged(pressed) }
    }
}

private struct SidebarLabelStyle: LabelStyle {
    let opacity: Double

    func makeBody(configuration: Configuration) -> some View {
        // Keep the icon in a fixed column and allow long titles to truncate
        // before the badge so the expanded label stays inside the sidebar.
        HStack(spacing: 8) {
            configuration.icon.frame(width: 18)
            if opacity > 0 {
                configuration.title
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(opacity)
            }
        }
    }
}

enum SidebarPage: String {
    case overview, accounts, investments
    case reviews, transactions
    case wealthReports, assetHistory, returns, assetChanges
    case directory, maintenance, settings

    var sidebarItem: Self { self == .returns ? .assetChanges : self }
    var sidebarTitle: AppText { sidebarItem == .assetChanges ? .analysis : title }

    var observesLedger: Bool { self != .settings }

    var title: AppText {
        switch self {
        case .overview: .overview
        case .accounts: .accounts
        case .investments: .investmentAssets
        case .reviews: .tasks
        case .transactions: .ledgerActivity
        case .wealthReports: .wealthReports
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
        case .wealthReports: "doc.text"
        case .assetHistory: "calendar"
        case .returns: "chart.xyaxis.line"
        case .assetChanges: "chart.xyaxis.line"
        case .directory: "person.2"
        case .maintenance: "arrow.clockwise"
        case .settings: "gearshape"
        }
    }
}
