import AppKit
import SwiftUI

@main
struct NestworthApp: App {
    private static let isQABuild = Bundle.main.bundleIdentifier == "com.mnemosynelab.nestworth.qa"

    @AppStorage("language") private var language: AppLanguage = .system
    @AppStorage("appearance") private var appearance: AppAppearance = .system
    @StateObject private var preferences: WindowPreferences
    @State private var settingsRequest = 0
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
            environment["NESTWORTHUI_DATABASE_PATH"] != nil && environment["NESTWORTHUI_SETTINGS_PATH"] != nil
            ? environment["NESTWORTHUI_QA_FIXTURE"].flatMap(ComponentTestFixture.init(rawValue:)) : nil
        let isolatedQA = paths != nil && Self.isQABuild &&
            environment["NESTWORTHUI_DATABASE_PATH"] != nil && environment["NESTWORTHUI_SETTINGS_PATH"] != nil
        systemAppearanceForQA = isolatedQA
            ? environment["NESTWORTHUI_QA_SYSTEM_APPEARANCE"].flatMap(AppAppearance.init(rawValue:)).flatMap(ApplicationAppearance.name)
            : nil
        increasedContrastForQA = isolatedQA && environment["NESTWORTHUI_QA_CONTRAST"] == "increased"
#else
        systemAppearanceForQA = nil
        increasedContrastForQA = false
#endif
        qaWindowSize = Self.isQABuild ? environment["NESTWORTHUI_QA_WINDOW"] : nil
        _preferences = StateObject(wrappedValue: WindowPreferences(environment: environment))
    }

    var body: some Scene {
        let saved = preferences.saved
        let languageChoice = preferences.languageOverride ?? saved.flatMap { AppLanguage(rawValue: $0.language) }
            ?? preferences.setupLanguage ?? language
        let appearanceChoice = preferences.appearanceOverride ?? saved.flatMap { AppAppearance(rawValue: $0.appearance) } ?? appearance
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
                        }), appearance: Binding(get: { appearanceChoice }, set: { value in
                            if let paths { preferences.shortcut(paths: paths, field: "appearance", value: value.rawValue) }
                            else if preferences.appearanceOverride != nil { preferences.appearanceOverride = value }
                            else { appearance = value }
                        }), paths: paths, strings: strings, settingsRequest: settingsRequest)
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
                        ApplicationAppearance(choice: appearanceChoice, inheritedForQA: systemAppearanceForQA,
                                              increasedForQA: increasedContrastForQA)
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
                Button(strings.text(.settings) + "…") { settingsRequest += 1 }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(preferences.interactionBusy || preferences.setup != nil || (paths != nil && saved == nil))
            }
        }
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
    }
}

private struct ApplicationAppearance: NSViewRepresentable {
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

    func makeNSView(context: Context) -> AppearanceView { AppearanceView() }

    func updateNSView(_ view: AppearanceView, context: Context) {
        view.choice = choice
        view.inheritedForQA = inheritedForQA
        view.increasedForQA = increasedForQA
        view.scheme = scheme
        view.swiftUIContrast = contrast
        view.scheduleUpdate()
    }

    final class AppearanceView: NSView {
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
            if let window, ProcessInfo.processInfo.environment["NESTWORTHUI_QA_WINDOW"] == nil {
                let name = "NestworthMainWindow"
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
            let requested = ApplicationAppearance.name(for: choice) ?? inheritedForQA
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
            guard let log = ProcessInfo.processInfo.environment["NESTWORTHUI_QA_APPEARANCE_LOG"],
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
        guard let path = ProcessInfo.processInfo.environment["NESTWORTHUI_QA_CAPTURE_PATH"],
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
