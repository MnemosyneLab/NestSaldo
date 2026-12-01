import AppKit
import SwiftUI

@main
struct NestworthApp: App {
    @AppStorage("language") private var language: AppLanguage = .system
    @AppStorage("appearance") private var appearance: AppAppearance = .system
    @StateObject private var preferences: WindowPreferences
    @State private var settingsRequest = 0
    private let paths: LedgerPaths?
    private let narrow: Bool
    private let systemAppearanceForQA: NSAppearance.Name?

    init() {
        let environment = ProcessInfo.processInfo.environment
        paths = LedgerPaths(environment: environment)
#if DEBUG
        if paths != nil, environment["NESTWORTHUI_DATABASE_PATH"] != nil,
           environment["NESTWORTHUI_SETTINGS_PATH"] != nil,
           let value = environment["NESTWORTHUI_QA_SYSTEM_APPEARANCE"],
           let qaSystem = AppAppearance(rawValue: value) {
            systemAppearanceForQA = ApplicationAppearance.name(for: qaSystem)
        } else {
            systemAppearanceForQA = nil
        }
#else
        systemAppearanceForQA = nil
#endif
        narrow = environment["NESTWORTHUI_QA_WINDOW"] == "narrow"
        _preferences = StateObject(wrappedValue: WindowPreferences(environment: environment))
    }

    var body: some Scene {
        let saved = preferences.saved
        let languageChoice = preferences.languageOverride ?? saved.flatMap { AppLanguage(rawValue: $0.language) } ?? language
        let appearanceChoice = preferences.appearanceOverride ?? saved.flatMap { AppAppearance(rawValue: $0.appearance) } ?? appearance
        let basic = AppLocalization(AppLanguage.resolve(languageChoice, systemLocale: Locale.preferredLanguages.first ?? Locale.current.identifier))
        let strings = saved.map { basic.withFormat(decimal: $0.decimalSeparator, grouping: $0.groupingSeparator,
            date: $0.dateFormat, time: $0.timeFormat, timezone: $0.timezone) } ?? basic
        Window(strings.text(.qaName), id: "main") {
            Group {
                if let paths, saved == nil {
                    if let setup = preferences.setup {
                        OnboardingScreen(paths: paths, setup: setup, strings: strings) {
                            await preferences.load(paths, reopening: true)
                        }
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
                }
            }
                .environmentObject(preferences)
                .task { if let paths { await preferences.load(paths) } }
                .alert(strings.text(.preferencesError), isPresented: Binding(get: {
                    saved != nil && preferences.failure != nil
                }, set: { if !$0 { preferences.failure = nil } })) {
                    Button(strings.text(.previewDismiss)) { preferences.failure = nil }
                }
                .tint(accent(saved?.accent))
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    ManagementConnection.shared.close()
                }
                .environment(\.locale, strings.locale)
                .background {
                    ApplicationAppearance(choice: appearanceChoice, inheritedForQA: systemAppearanceForQA)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .frame(minWidth: 400, minHeight: 460)
        }
        .defaultSize(width: narrow ? 480 : 1050, height: narrow ? 1070 : 790)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button(strings.text(.settings) + "…") { settingsRequest += 1 }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(preferences.interactionBusy || preferences.setup != nil || (paths != nil && saved == nil))
            }
        }
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
    }

    private func accent(_ value: String?) -> Color? {
        switch value {
        case "indigo": .indigo
        case "lavender": .purple
        case "mint": .mint
        case "sky": .blue
        case "peach": .orange
        default: nil
        }
    }
}

private struct ApplicationAppearance: NSViewRepresentable {
    let choice: AppAppearance
    let inheritedForQA: NSAppearance.Name?
    @Environment(\.colorScheme) private var scheme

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
        view.scheme = scheme
        view.scheduleUpdate()
    }

    final class AppearanceView: NSView {
        var choice = AppAppearance.system
        var inheritedForQA: NSAppearance.Name?
        var scheme = ColorScheme.light
#if DEBUG
        private var evidence: Task<Void, Never>?
#endif

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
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
            let name = ApplicationAppearance.name(for: choice) ?? inheritedForQA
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
                let line = "\(self.choice.rawValue) app=\(app) override=\(window.appearance?.name.rawValue ?? "inherited") window=\(native) view=\(view) swiftui=\(self.scheme == .dark ? "dark" : "light")\n"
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
// Capture the real, on-screen QA window at its native backing scale. This
// stays inside the QA process and does not require screen recording access.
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
