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
    @State private var marketSettingsRequested = false
    @State private var narrowExpanded = false
    @Namespace private var navigationSpace
    @State private var rowFrames: [SidebarPage: CGRect] = [:]
    @State private var visibleNavigation = CGRect.zero
    @GestureState private var drag: SidebarDrag?
    @Environment(\.accessibilityShowBorders) private var showControlBorders
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { window in
            let narrow = window.size.width < 680
            let mode: SidebarMode = narrow
                ? (narrowExpanded ? .overlay : .rail)
                : (sidebarCollapsed ? .rail : .docked)

            HStack(spacing: 0) {
                Color.clear.frame(width: mode.reservedWidth)
                contentSurface(docked: mode == .docked)
            }
            .background {
                if colorScheme == .dark && !reduceTransparency {
                    Color.black.opacity(0.42)
                        .ignoresSafeArea(.container, edges: .top)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .trailing) {
                if mode == .overlay {
                    // A click here only closes the sidebar. The dashboard keeps
                    // its layout and cannot receive the same click.
                    Color.clear
                        .frame(width: window.size.width - mode.sidebarWidth)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: dismissOverlay)
                        .accessibilityHidden(true)
                        .transition(.identity)
                }
            }
            .overlay(alignment: .leading) {
                sidebar(collapsed: mode == .rail)
                    .disabled(windowPreferences.interactionBusy)
                    .frame(width: mode.sidebarWidth)
                    .clipped()
                    .background {
                        if mode == .overlay {
                            overlayMaterial
                        }
                    }
            }
            .animation(sidebarAnimation, value: sidebarCollapsed)
            .animation(narrow ? sidebarAnimation : nil, value: narrowExpanded)
            .onChange(of: selection) { _, page in
                if page != .settings { marketSettingsRequested = false }
            }
            .toolbarBackgroundVisibility(mode == .docked ? .hidden : .visible, for: .windowToolbar)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    let title = strings.text(mode == .rail ? .expandSidebar : .collapseSidebar)
                    Button {
                        if narrow {
                            narrowExpanded.toggle()
                        } else {
                            sidebarCollapsed.toggle()
                        }
                    } label: {
                        Label(title, systemImage: "sidebar.left")
                    }
                    .labelStyle(.iconOnly)
                    .keyboardShortcut(mode == .overlay ? KeyboardShortcut(.escape, modifiers: []) : nil)
                    .help(title)
                    .accessibilityIdentifier("sidebar-toggle")
                }
            }
            .onChange(of: narrow) { dismissOverlay() }
        }
        .modifier(ExternalMCPChanges(paths: paths, observing: selection == .overview || selection == .directory || selection == .accounts || selection == .transactions || selection == .investments || selection == .assetHistory || selection == .assetChanges || selection == .returns))
        .containerBackground(windowMaterial, for: .window)
        .onChange(of: settingsRequest) {
            selection = .settings
            dismissOverlay()
        }
        .navigationTitle(strings.text(selection.title))
    }

    private var sidebarAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.24)
    }

    private var windowMaterial: AnyShapeStyle {
        reduceTransparency
            ? AnyShapeStyle(Color(nsColor: .underPageBackgroundColor))
            : AnyShapeStyle(.regularMaterial)
    }

    private func contentSurface(docked: Bool) -> some View {
        let radius: CGFloat = 12
        return detail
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
                // Under the transparent native toolbar, extend only the
                // surface. Page content and controls stay inside the safe area.
                UnevenRoundedRectangle(
                    topLeadingRadius: docked ? radius : 0,
                    bottomLeadingRadius: radius
                )
                .fill(Color(nsColor: .windowBackgroundColor).mix(with: .black, by: 0.035))
                .ignoresSafeArea(.container, edges: docked ? .top : [])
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

    private func sidebar(collapsed: Bool) -> some View {
        VStack(spacing: 0) {
            GeometryReader { viewport in
                ScrollView {
                    ZStack(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 14) {
                            brand(collapsed: collapsed)
                            rows([.overview, .accounts, .liquidity, .investments], collapsed: collapsed)
                            group(.activity, pages: [.reviews, .transactions], collapsed: collapsed)
                            group(.insights, pages: [.assetHistory, .returns, .assetChanges], collapsed: collapsed)

                            Spacer(minLength: 6)

                            group(.manage, pages: [.directory, .maintenance, .componentPreview, .settings], collapsed: collapsed)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                        .frame(minHeight: viewport.size.height)

                        if let frame = rowFrames[drag?.source ?? selection] {
                            selectionGlass(in: frame)
                                .layoutPriority(-1)
                                .zIndex(drag != nil && !reduceTransparency ? 1 : -1)
                        }
                    }
                    .coordinateSpace(.named(navigationSpace))
                }
                .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, rect in
                    visibleNavigation = rect
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(strings.text(.navigation))
                .accessibilityIdentifier("sidebar-navigation")
            }

            preferences(collapsed: collapsed)
                .disabled(windowPreferences.savingShortcut)
        }
    }

    private func selectionGlass(in frame: CGRect) -> some View {
        let lifted = drag != nil
        let translation = drag?.translation ?? .zero
        let glass: Glass = lifted ? .clear : .regular.tint(palette.selectionFill)
        let settle: Animation? = reduceMotion || lifted ? nil : .spring(duration: 0.24, bounce: 0.12)
        return Capsule()
            .fill(reduceTransparency ? palette.selectionFill : .clear)
            .glassEffect(reduceTransparency ? .identity : glass.interactive(), in: .capsule)
            .overlay {
                if palette.increasedContrast {
                    Capsule().strokeBorder(palette.selectionOutline, lineWidth: 1.25)
                }
            }
            .opacity(lifted && !reduceTransparency ? 0.62 : 1)
            .frame(width: frame.width, height: frame.height)
            .scaleEffect(x: lifted && !reduceMotion ? 1.025 : 1, y: lifted && !reduceMotion ? 1.14 : 1)
            .offset(x: frame.minX + min(7, max(-7, translation.width * 0.16)),
                    y: frame.minY + translation.height)
            .animation(settle, value: lifted)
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
                selection = target.key
                dismissOverlay()
            }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .overview:
            OverviewScreen(paths: paths, strings: strings, navigation: overviewNavigation,
                           openAccount: openAccount, openAccounts: openOverviewAccounts, openInvestments: openInvestments,
                           openWealthHistory: openOverviewHistory, openMaintenance: openOverviewMaintenance,
                           openLedger: openOverviewLedger)
        case .accounts:
            AccountsScreen(paths: paths, strings: strings, navigation: accountsNavigation, openLedger: openLedger, openInvestments: openInvestments)
        case .transactions:
            LedgerScreen(paths: paths, strings: strings, navigation: ledgerNavigation, openAccount: openAccount, openInstrument: openInstrument)
        case .investments:
            InvestmentsScreen(paths: paths, strings: strings, navigation: investmentNavigation, openAccount: openAccount,
                              openLedger: openInstrumentLedger)
        case .assetHistory:
            WealthHistoryScreen(paths: paths, strings: strings, navigation: historyNavigation,
                                openLedger: openHistoryLedger, openAccount: openAccount,
                                openInstrument: openInstrument, openMaintenance: openHistoryMaintenance,
                                openAssetChanges: openAssetChangesFromHistory, returnToChanges: showAssetChanges)
        case .assetChanges:
            AssetChangesScreen(paths: paths, strings: strings, navigation: assetChangesNavigation,
                                openLedger: openAssetChangesLedger, openWealthHistory: openWealthHistoryFromChanges,
                                returnToHistory: showWealthHistory, openMaintenance: openAssetChangesMaintenance,
                                openReturns: openReturnsFromChanges, returnToReturns: showReturns)
        case .returns:
            ReturnAnalysisScreen(paths: paths, strings: strings, weekStart: windowPreferences.saved?.weekStart ?? "monday",
                                 navigation: returnNavigation, openAssetChanges: openChangesFromReturns,
                                 returnToAssetChanges: showAssetChanges, openLedger: openReturnsLedger,
                                 openMaintenance: openAssetChangesMaintenance)
        case .maintenance:
            MaintenanceScreen(paths: paths, strings: strings, navigation: maintenanceNavigation,
                              openMarketSettings: openMarketSettings, openAccount: openAccount,
                              recordAccountValue: { openLedger($0, posting: "value_update") },
                              onMarketChanged: { overviewNavigation.load(paths) })
        case .settings:
            NativeSettingsScreen(paths: paths, strings: strings, initiallyShowingMarket: marketSettingsRequested)
        case .directory:
            DirectoryScreen(paths: paths, strings: strings, openAccount: openAccount)
        case .componentPreview:
            ComponentPreviewScreen(strings: strings)
        default:
            let title = strings.text(selection.title)
            Text(strings.text(.placeholder, title))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("page-placeholder")
                .padding(MainPageLayout.inset)
        }
    }

    private func showReturns() {
        selection = .returns
        dismissOverlay()
    }

    private func openReturnsFromChanges(_ handoff: ReturnAnalysisNavigation.Handoff) {
        returnNavigation.open(handoff)
        showReturns()
    }

    private func openChangesFromReturns(_ query: AssetChangesQuery) {
        assetChangesNavigation.openFromReturns(query)
        showAssetChanges()
    }

    private func openReturnsLedger(_ hint: ReturnAnalysisContributionItem.HistoryHint) {
        guard let range = returnNavigation.context?.catalog.localRange(.init(from: hint.from, to: hint.to)) else { return }
        let kinds = hint.kinds ?? []
        ledgerNavigation.openHistory(account: hint.accountId, instrument: hint.instrumentId,
                                     range: range, kind: kinds.count == 1 ? kinds.first : nil)
        selection = .transactions
        dismissOverlay()
    }

    private func showAssetChanges() {
        selection = .assetChanges
        dismissOverlay()
    }

    private func showWealthHistory() {
        selection = .assetHistory
        dismissOverlay()
    }

    private func openOverviewAccounts(_ filter: LedgerAccountFilter) {
        accountsNavigation.filter = filter
        accountsNavigation.query = ""
        accountsNavigation.selectedID = nil
        accountsNavigation.showCompactDetail = false
        accountsNavigation.openedDirectly = false
        accountsNavigation.firstVisibleID = nil
        selection = .accounts
        dismissOverlay()
    }

    private func openOverviewHistory(_ day: String?, _ range: WealthHistoryRange?) {
        if let day { historyNavigation.openFromOverview(day, range: range) }
        showWealthHistory()
    }

    private func openOverviewMaintenance(_ target: MarketTarget?, _ range: WealthHistoryRange?) {
        maintenanceNavigation.healthScrollID = nil
        maintenanceNavigation.marketQuery = ""
        openHistoryMaintenance(target, "", range: range)
    }

    private func openOverviewLedger(_ id: String?, _ day: String?, _ timezone: String?) {
        if let day, let dates = timezone.flatMap(TimeZone.init(identifier:)).map(LedgerCalendar.init(timeZone:)),
           let date = dates.day(day) {
            ledgerNavigation.openHistory(account: nil, instrument: nil, range: dates.singleDay(date), activityID: id)
        } else {
            ledgerNavigation.showAll()
        }
        selection = .transactions
        dismissOverlay()
    }

    private func openAssetChangesFromHistory(_ dates: WealthHistoryRange, _ account: String?) {
        assetChangesNavigation.openFromHistory(dates, account: account)
        showAssetChanges()
    }

    private func openWealthHistoryFromChanges(_ day: String, _ dates: WealthHistoryRange) {
        historyNavigation.openFromChanges(day, range: dates)
        showWealthHistory()
    }

    private func openAssetChangesLedger(_ link: AssetChangeDayLink, _ dates: WealthHistoryRange) {
        guard let range = assetChangesNavigation.context?.localRange(dates) else { return }
        ledgerNavigation.openHistory(account: link.accountId, instrument: link.instrumentId,
                                     range: range, activityID: link.activityId)
        selection = .transactions
        dismissOverlay()
    }

    private func openAssetChangesMaintenance(_ dates: WealthHistoryRange) {
        maintenanceNavigation.severity = .all
        maintenanceNavigation.healthQuery = ""
        maintenanceNavigation.healthDateRange = dates
        maintenanceNavigation.healthScrollID = nil
        maintenanceNavigation.tab = .health
        selection = .maintenance
        dismissOverlay()
    }

    private func openHistoryLedger(_ accountID: String, _ instrumentID: String?, _ range: LedgerDayRange) {
        ledgerNavigation.openHistory(account: accountID, instrument: instrumentID, range: range)
        selection = .transactions
        dismissOverlay()
    }

    private func openHistoryMaintenance(_ target: MarketTarget?, _ name: String, _ dates: WealthHistoryRange) {
        openHistoryMaintenance(target, name, range: dates)
    }

    private func openHistoryMaintenance(_ target: MarketTarget?, _ name: String, range dates: WealthHistoryRange?) {
        maintenanceNavigation.marketFocus = nil
        maintenanceNavigation.historicalMarketRange = dates
        if let target {
            maintenanceNavigation.marketKind = target.selection.kind == "fx" ? .fx : .instruments
            maintenanceNavigation.marketTarget = target
            maintenanceNavigation.tab = .market
        } else {
            maintenanceNavigation.severity = .all
            maintenanceNavigation.healthQuery = name
            maintenanceNavigation.healthDateRange = dates
            maintenanceNavigation.tab = .health
        }
        selection = .maintenance
        dismissOverlay()
    }

    private func openMarketSettings() {
        marketSettingsRequested = true
        selection = .settings
        dismissOverlay()
    }

    private func openAccount(_ id: String) {
        accountsNavigation.open(id, directly: true)
        selection = .accounts
        dismissOverlay()
    }

    private func openLedger(_ accountID: String, posting kind: String?) {
        ledgerNavigation.open(account: accountID, posting: kind)
        selection = .transactions
        dismissOverlay()
    }

    private func openInvestments(_ accountID: String) {
        investmentNavigation.open(accountID: accountID)
        selection = .investments
        dismissOverlay()
    }

    private func openInstrument(_ id: String) {
        investmentNavigation.open(instrumentID: id)
        selection = .investments
        dismissOverlay()
    }

    private func openInstrumentLedger(_ id: String, activityID: String?) {
        ledgerNavigation.open(instrument: id, activityID: activityID)
        selection = .transactions
        dismissOverlay()
    }

    private func brand(collapsed: Bool) -> some View {
        HStack(spacing: 8) {
            Image(.brandMark)
                .resizable()
                .scaledToFit()
                .frame(width: 29, height: 29)
            if !collapsed {
                Image(.brandWordmark)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 120, height: 24)
            }
        }
        .padding(.horizontal, collapsed ? 0 : 8)
        .frame(maxWidth: .infinity, alignment: collapsed ? .center : .leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strings.text(.appName))
    }

    private func group(_ title: AppText, pages: [SidebarPage], collapsed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if !collapsed {
                Text(strings.text(title))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .accessibilityAddTraits(.isHeader)
            }
            rows(pages, collapsed: collapsed)
        }
    }

    private func rows(_ pages: [SidebarPage], collapsed: Bool) -> some View {
        VStack(spacing: 2) {
            ForEach(pages, id: \.self) { page in
                let title = strings.text(page.title)
                let selected = selection == page
                let rowShape = Capsule()
                Button {
                    selection = page
                    dismissOverlay()
                } label: {
                    Label {
                        Text(title)
                    } icon: {
                        Image(systemName: page.symbol)
                            .foregroundStyle(selected ? palette.accent : Color(nsColor: .secondaryLabelColor))
                    }
                        .labelStyle(SidebarLabelStyle(collapsed: collapsed))
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .padding(.horizontal, collapsed ? 0 : 9)
                        .frame(maxWidth: .infinity, minHeight: 31, alignment: collapsed ? .center : .leading)
                        .contentShape(rowShape)
                        .overlay {
                            if showControlBorders {
                                rowShape.strokeBorder(selected ? palette.selectionOutline : Color.secondary)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                }
                .buttonStyle(.plain)
                .onGeometryChange(for: CGRect.self) { [navigationSpace] proxy in
                    proxy.frame(in: .named(navigationSpace))
                } action: { frame in
                    rowFrames[page] = frame
                }
                .highPriorityGesture(slideSelection(from: page))
                .help(title)
                .accessibilityLabel(title)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .accessibilityIdentifier("sidebar-\(page.rawValue)")
            }
        }
    }

    private func preferences(collapsed: Bool) -> some View {
        let layout = collapsed ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
        let languageTitle = strings.text(.language)
        return layout {
            Menu {
                Picker(languageTitle, selection: $language) {
                    ForEach(AppLanguage.allCases, id: \.self) { option in
                        Text(strings.text(option.menuKey)).tag(option)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label {
                    Text(collapsed ? languageTitle : strings.text(language.menuKey))
                } icon: {
                    // The native menu button can derive its AX description from the image.
                    if let icon = NSImage(systemSymbolName: "character.bubble", accessibilityDescription: languageTitle) {
                        Image(nsImage: icon)
                    }
                }
                .labelStyle(SidebarLabelStyle(collapsed: collapsed))
                .lineLimit(1)
            }
            .menuIndicator(collapsed ? .hidden : .visible)
            .menuStyle(.borderlessButton)
            .help(languageTitle)
            .accessibilityLabel(languageTitle)
            .accessibilityValue(strings.text(language.menuKey))
            .accessibilityIdentifier("sidebar-language")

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
}

private struct SidebarLabelStyle: LabelStyle {
    let collapsed: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.frame(width: 18)
            if !collapsed {
                configuration.title
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }
}

private enum SidebarPage: String {
    case overview, accounts, liquidity, investments
    case reviews, transactions
    case assetHistory, returns, assetChanges
    case directory, maintenance, componentPreview, settings

    var title: AppText {
        switch self {
        case .overview: .overview
        case .accounts: .accounts
        case .liquidity: .availableFunds
        case .investments: .investmentAssets
        case .reviews: .tasks
        case .transactions: .ledgerActivity
        case .assetHistory: .wealthHistory
        case .returns: .returnAnalysis
        case .assetChanges: .assetChanges
        case .directory: .directory
        case .maintenance: .maintenance
        case .componentPreview: .componentPreview
        case .settings: .settings
        }
    }

    var symbol: String {
        switch self {
        case .overview: "house"
        case .accounts: "wallet.bifold"
        case .liquidity: "banknote"
        case .investments: "chart.pie"
        case .reviews: "checklist"
        case .transactions: "list.bullet.rectangle"
        case .assetHistory: "calendar"
        case .returns: "chart.xyaxis.line"
        case .assetChanges: "arrow.left.arrow.right"
        case .directory: "person.2"
        case .maintenance: "arrow.clockwise"
        case .componentPreview: "square.grid.2x2"
        case .settings: "gearshape"
        }
    }
}
