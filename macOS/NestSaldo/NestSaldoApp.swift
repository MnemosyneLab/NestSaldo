import AppKit
import SwiftUI

@main
struct NestSaldoApp: App {
    private static let isQABuild = Bundle.main.bundleIdentifier == "com.mnemosynelab.nestsaldo.qa"

    @AppStorage("language") private var language: AppLanguage = .system
    @AppStorage("appearance") private var appearance: AppAppearance = .system
    @StateObject private var preferences: WindowPreferences
    @StateObject private var commands = WindowCommandController()
    private let paths: LedgerPaths?
#if DEBUG
    private let testFixture: ComponentTestFixture?
#endif
    private let qaWindowSize: String?
    private let systemAppearanceForQA: NSAppearance.Name?
    private let increasedContrastForQA: Bool

    init() {
        let environment = ProcessInfo.processInfo.environment
        paths = LedgerPaths(environment: environment)
#if DEBUG
        testFixture = Self.isQABuild &&
            environment["NESTSALDO_DATABASE_PATH"] != nil && environment["NESTSALDO_SETTINGS_PATH"] != nil
            ? environment["NESTSALDO_QA_FIXTURE"].flatMap(ComponentTestFixture.init(rawValue:)) : nil
        let isolatedQA = paths != nil && Self.isQABuild &&
            environment["NESTSALDO_DATABASE_PATH"] != nil && environment["NESTSALDO_SETTINGS_PATH"] != nil
        systemAppearanceForQA = isolatedQA
            ? environment["NESTSALDO_QA_SYSTEM_APPEARANCE"].flatMap(AppAppearance.init(rawValue:)).flatMap(MainWindowBridge.name)
            : nil
        increasedContrastForQA = isolatedQA && environment["NESTSALDO_QA_CONTRAST"] == "increased"
#else
        systemAppearanceForQA = nil
        increasedContrastForQA = false
#endif
        qaWindowSize = Self.isQABuild ? environment["NESTSALDO_QA_WINDOW"] : nil
        _preferences = StateObject(wrappedValue: WindowPreferences(environment: environment))
    }

    var body: some Scene {
        let saved = preferences.saved
        let languageChoice = preferences.languageOverride ?? saved.flatMap { AppLanguage(rawValue: $0.language) }
            ?? preferences.setupLanguage ?? language
        let appearanceChoice = preferences.appearanceOverride ?? saved.flatMap { AppAppearance(rawValue: $0.appearance) } ?? appearance
        let appearanceBinding = Binding(get: { appearanceChoice }, set: { value in
            if let paths { preferences.shortcut(paths: paths, field: "appearance", value: value.rawValue) }
            else if preferences.appearanceOverride != nil { preferences.appearanceOverride = value }
            else { appearance = value }
        })
        let workspaceUnavailable = preferences.interactionBusy || preferences.setup != nil || (paths != nil && saved == nil)
        let commandsDisabled = workspaceUnavailable || commands.hasAttachedSheet
        let calendar = LedgerCalendar(timeZone: preferences.ledgerTimeZone).calendar
        let basic = AppLocalization(AppLanguage.resolve(languageChoice, systemLocale: Locale.preferredLanguages.first ?? Locale.current.identifier))
            .withTimeZone(calendar.timeZone)
        let strings = saved.map { basic.withFormat(decimal: $0.decimalSeparator, grouping: $0.groupingSeparator,
            date: $0.dateFormat, time: $0.timeFormat) } ?? basic
        Window(strings.text(.appName), id: "main") {
            ThemeScope(theme: AppTheme(saved: saved?.accent), forceIncreasedContrast: increasedContrastForQA) {
                Group {
                    if let paths, saved == nil {
                        if let setup = preferences.setup {
                            OnboardingScreen(paths: paths, setup: setup, strings: strings, language: Binding(
                                get: { languageChoice },
                                set: { preferences.shortcut(paths: paths, field: "language", value: $0.rawValue) }
                            )) {
                                await preferences.load(paths, reopening: true)
                            }
                            .disabled(preferences.savingShortcut)
                        } else if let failure = preferences.failure {
                            ProductStateView(title: strings.text(failure.title), symbol: "exclamationmark.triangle",
                                             detail: strings.text(failure.detail), titleID: "overview-error-title") {
                                Button(strings.text(.retry)) { Task { await preferences.load(paths, reopening: true) } }
                                    .keyboardShortcut(.defaultAction)
                                    .accessibilityIdentifier("overview-retry")
                            }
                        } else {
                            ProgressView(strings.text(.ledgerLoading))
                        }
                    } else {
                        AppSidebar(language: Binding(get: { languageChoice }, set: { value in
                            if let paths { preferences.shortcut(paths: paths, field: "language", value: value.rawValue) }
                            else if preferences.languageOverride != nil { preferences.languageOverride = value }
                            else { language = value }
                        }), appearance: appearanceBinding, paths: paths, strings: strings, commands: commands)
                        .id(paths)
                    }
                }
#if DEBUG
                    .modifier(ComponentFixtureHost(fixture: testFixture, strings: strings))
#endif
                    .environmentObject(preferences)
                    .disclosureGroupStyle(FullWidthDisclosureStyle())
                    .task { if let paths { await preferences.load(paths) } }
                    .alert(strings.text(.preferencesError), isPresented: Binding(get: {
                        (saved != nil || preferences.setup != nil) && preferences.failure != nil
                    }, set: { if !$0 { preferences.failure = nil } })) {
                        Button(strings.text(.previewDismiss)) { preferences.failure = nil }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                        ManagementConnection.shared.close()
                    }
                    .environment(\.locale, strings.locale)
                    .environment(\.calendar, calendar)
                    .environment(\.timeZone, calendar.timeZone)
                    .background {
                        MainWindowBridge(commands: commands, choice: appearanceChoice,
                                         inheritedForQA: systemAppearanceForQA, increasedForQA: increasedContrastForQA)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .frame(minWidth: 400, minHeight: 460)
            }
        }
        .defaultSize(width: qaWindowSize == "narrow" || qaWindowSize == "short" ? 480 : 1050,
                     height: qaWindowSize == "short" ? 610 : qaWindowSize == "narrow" ? 1070 : 790)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(strings.text(.aboutApp)) {
                    NSApp.orderFrontStandardAboutPanel(options: [.applicationName: strings.text(.appName)])
                }
            }
            CommandGroup(replacing: .appSettings) {
                Button(strings.text(.settings) + "…") { commands.send(.openSettings) }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(commandsDisabled)
            }
            CommandGroup(after: .newItem) {
                Button(strings.catalog("navigation.menu.newTransaction")) { commands.send(.newTransaction) }
                    .keyboardShortcut("n", modifiers: .command)
                    .disabled(commandsDisabled || paths == nil)
                Button(strings.catalog("navigation.menu.reconcileAccounts")) { commands.send(.openReconciliation) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(commandsDisabled || paths == nil)
                Divider()
                Button(strings.catalog("navigation.menu.localBackup")) { commands.send(.openLocalBackup) }
                    .keyboardShortcut("b", modifiers: [.command, .shift])
                    .disabled(commandsDisabled || paths == nil)
            }
            CommandGroup(after: .textEditing) {
                Divider()
                Button(strings.catalog("navigation.menu.find")) { commands.send(.focusSearch) }
                    .keyboardShortcut("f", modifiers: .command)
                    .disabled(workspaceUnavailable)
            }
            CommandGroup(after: .sidebar) {
                Button(strings.text(commands.sidebarCollapsed ? .expandSidebar : .collapseSidebar)) {
                    commands.send(.toggleSidebar)
                }
                .keyboardShortcut("s", modifiers: [.command, .control])
                .disabled(commandsDisabled)
                Divider()
                Button(strings.catalog("navigation.menu.refresh")) { commands.send(.refreshCurrentView) }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(commandsDisabled || paths == nil)
                Divider()
                Picker(strings.catalog("navigation.menu.appearance"), selection: appearanceBinding) {
                    ForEach(AppAppearance.allCases, id: \.self) { option in
                        Text(strings.text(option.menuKey)).tag(option)
                    }
                }
                .disabled(commandsDisabled || preferences.savingShortcut)
            }
            CommandMenu(strings.catalog("navigation.menu.go")) {
                Button(strings.catalog("navigation.back")) { commands.send(.navigateBack) }
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(commandsDisabled || !commands.canGoBack)
                Button(strings.catalog("navigation.forward")) { commands.send(.navigateForward) }
                    .keyboardShortcut("]", modifiers: .command)
                    .disabled(commandsDisabled || !commands.canGoForward)
                Divider()
                Button(strings.text(.overview)) { commands.send(.navigate(.overview)) }
                    .keyboardShortcut("1", modifiers: .command)
                    .disabled(commandsDisabled)
                Button(strings.text(.ledgerActivity)) { commands.send(.navigate(.transactions)) }
                    .keyboardShortcut("2", modifiers: .command)
                    .disabled(commandsDisabled)
                Button(strings.text(.accounts)) { commands.send(.navigate(.accounts)) }
                    .keyboardShortcut("3", modifiers: .command)
                    .disabled(commandsDisabled)
                Button(strings.text(.investmentAssets)) { commands.send(.navigate(.investments)) }
                    .keyboardShortcut("4", modifiers: .command)
                    .disabled(commandsDisabled)
                Button(strings.text(.tasks)) { commands.send(.navigate(.reviews)) }
                    .keyboardShortcut("5", modifiers: .command)
                    .disabled(commandsDisabled)
                Divider()
                Button(strings.text(.wealthReports)) { commands.send(.navigate(.wealthReports)) }
                    .keyboardShortcut("6", modifiers: .command)
                    .disabled(commandsDisabled)
                Button(strings.text(.wealthHistory)) { commands.send(.navigate(.assetHistory)) }
                    .keyboardShortcut("7", modifiers: .command)
                    .disabled(commandsDisabled)
                Button(strings.text(.assetChanges)) { commands.send(.navigate(.assetChanges)) }
                    .keyboardShortcut("8", modifiers: .command)
                    .disabled(commandsDisabled)
                Button(strings.text(.returnAnalysis)) { commands.send(.navigate(.returns)) }
                    .keyboardShortcut("8", modifiers: [.command, .option])
                    .disabled(commandsDisabled)
                Divider()
                Button(strings.text(.directory)) { commands.send(.navigate(.directory)) }
                    .keyboardShortcut("9", modifiers: .command)
                    .disabled(commandsDisabled)
                Button(strings.text(.maintenance)) { commands.send(.navigate(.maintenance)) }
                    .keyboardShortcut("0", modifiers: .command)
                    .disabled(commandsDisabled)
            }
        }
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
    }
}

private struct MainWindowBridge: NSViewRepresentable {
    let commands: WindowCommandController
    let choice: AppAppearance
    let inheritedForQA: NSAppearance.Name?
    let increasedForQA: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    static func name(for choice: AppAppearance) -> NSAppearance.Name? {
        switch choice {
        case .system: nil
        case .light: .aqua
        case .dark: .darkAqua
        }
    }

    func makeNSView(context: Context) -> WindowView {
        let view = WindowView()
        view.commands = commands
        return view
    }

    func updateNSView(_ view: WindowView, context: Context) {
        view.choice = choice
        view.inheritedForQA = inheritedForQA
        view.increasedForQA = increasedForQA
        view.scheme = scheme
        view.swiftUIContrast = contrast
        view.scheduleUpdate()
    }

    final class WindowView: NSView {
        weak var commands: WindowCommandController?
        var choice = AppAppearance.system
        var inheritedForQA: NSAppearance.Name?
        var increasedForQA = false
        var scheme = ColorScheme.light
        var swiftUIContrast = ColorSchemeContrast.standard
#if DEBUG
        private var evidence: Task<Void, Never>?
#endif

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            commands?.observeSheets(in: window)
            if ProcessInfo.processInfo.environment["NESTSALDO_QA_WINDOW"] == nil {
                let name = "NestSaldoMainWindow"
                if window.frameAutosaveName != name {
                    window.setFrameUsingName(name)
                    window.setFrameAutosaveName(name)
                }
            }
            scheduleUpdate()
        }

        func scheduleUpdate() {
            // Set the preference after the view is attached to its own window.
            DispatchQueue.main.async { [weak self] in self?.applyChoice() }
        }

        private func applyChoice() {
            guard window != nil else { return }
            // SwiftUI owns the host window's appearance. Set the process preference
            // so the title bar, glass compositing and SwiftUI all inherit together.
            let app = NSApplication.shared
            let requested = MainWindowBridge.name(for: choice) ?? inheritedForQA
            let name: NSAppearance.Name?
            if increasedForQA {
                let base = requested ?? app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
                name = base == .darkAqua ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua
            } else {
                name = requested
            }
            if app.appearance?.name != name {
                app.appearance = name.flatMap(NSAppearance.init(named:))
            }
#if DEBUG
            guard let log = ProcessInfo.processInfo.environment["NESTSALDO_QA_APPEARANCE_LOG"],
                  log.hasPrefix("/") else { return }
            evidence?.cancel()
            evidence = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, let self, let window = self.window else { return }
                let matches: [NSAppearance.Name] = [.aqua, .darkAqua]
                let app = NSApp.effectiveAppearance.bestMatch(from: matches)?.rawValue ?? "unknown"
                let native = window.effectiveAppearance.bestMatch(from: matches)?.rawValue ?? "unknown"
                let view = self.effectiveAppearance.bestMatch(from: matches)?.rawValue ?? "unknown"
                let applicationAppearance = NSApp.appearance?.name.rawValue ?? "inherited"
                let nativeAppearance = window.effectiveAppearance.name.rawValue
                let swiftContrast = self.swiftUIContrast == .increased ? "increased" : "standard"
                let themeContrast = self.increasedForQA ? "increased" : swiftContrast
                let line = "\(self.choice.rawValue) app=\(app) override=\(window.appearance?.name.rawValue ?? "inherited") window=\(native) view=\(view) swiftui=\(self.scheme == .dark ? "dark" : "light") appAppearance=\(applicationAppearance) windowAppearance=\(nativeAppearance) swiftuiContrast=\(swiftContrast) themeContrast=\(themeContrast)\n"
                let url = URL(filePath: log)
                let data = Data(line.utf8)
                if let handle = try? FileHandle(forWritingTo: url) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                } else {
                    try? data.write(to: url)
                }
                await QAWindowCapture.captureIfRequested(suffix: "appearance-" + self.choice.rawValue)
            }
#endif
        }
    }
}

#if DEBUG
// View-cache image for debug tooling. Use WindowServer captures to inspect
// visual effects and composited materials.
@MainActor
enum QAWindowCapture {
    static func captureIfRequested(suffix: String? = nil) async {
        guard let path = ProcessInfo.processInfo.environment["NESTSALDO_QA_CAPTURE_PATH"],
              path.hasPrefix("/"), path.hasSuffix(".png") else { return }
        let destination = suffix.map { String(path.dropLast(4)) + "-" + $0 + ".png" } ?? path
        // Give the window compositor its next frame.
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled,
              let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
              let surface = window.contentView?.superview,
              let bitmap = surface.bitmapImageRepForCachingDisplay(in: surface.bounds) else { return }
        surface.cacheDisplay(in: surface.bounds, to: bitmap)
        if let data = bitmap.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(filePath: destination), options: .atomic)
        }
    }
}
#endif
