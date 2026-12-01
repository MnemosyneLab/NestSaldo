import SwiftUI
#if DEBUG
import AppKit
#endif

@main
struct NestworthApp: App {
    @AppStorage("language") private var language: AppLanguage = .system
    @AppStorage("appearance") private var appearance: AppAppearance = .system
    @State private var qaLanguage: AppLanguage?
    @State private var qaAppearance: AppAppearance?
    private let paths: LedgerPaths?
    private let narrow: Bool

    init() {
        let environment = ProcessInfo.processInfo.environment
        paths = LedgerPaths(environment: environment)
        narrow = environment["NESTWORTHUI_QA_WINDOW"] == "narrow"
        _qaLanguage = State(initialValue: environment["NESTWORTHUI_QA_LANGUAGE"].flatMap(AppLanguage.init(rawValue:)))
        _qaAppearance = State(initialValue: environment["NESTWORTHUI_QA_APPEARANCE"].flatMap(AppAppearance.init(rawValue:)))
    }

    var body: some Scene {
        let strings = AppLocalization(AppLanguage.resolve(qaLanguage ?? language,
            systemLocale: Locale.preferredLanguages.first ?? Locale.current.identifier))
        Window(strings.text(.qaName), id: "main") {
            AppSidebar(language: preference(session: $qaLanguage, stored: $language),
                       appearance: preference(session: $qaAppearance, stored: $appearance),
                       paths: paths, strings: strings)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    ManagementConnection.shared.close()
                }
                .environment(\.locale, strings.locale)
                .preferredColorScheme((qaAppearance ?? appearance).colorScheme)
                .frame(minWidth: 400, minHeight: 460)
        }
        .defaultSize(width: narrow ? 480 : 1050, height: narrow ? 1070 : 790)
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
    }

    private func preference<Value>(session: Binding<Value?>, stored: Binding<Value>) -> Binding<Value> {
        Binding {
            session.wrappedValue ?? stored.wrappedValue
        } set: { value in
            if session.wrappedValue != nil {
                session.wrappedValue = value
            } else {
                stored.wrappedValue = value
            }
        }
    }
}

#if DEBUG
// Capture the real, on-screen QA window at its native backing scale. This
// stays inside the QA process and does not require screen recording access.
@MainActor
enum QAWindowCapture {
    static func captureIfRequested() async {
        guard let destination = ProcessInfo.processInfo.environment["NESTWORTHUI_QA_CAPTURE_PATH"],
              destination.hasPrefix("/"), destination.hasSuffix(".png") else { return }
        // The dashboard has appeared. Give the window compositor its next frame.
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
