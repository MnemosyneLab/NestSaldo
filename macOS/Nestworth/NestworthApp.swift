import SwiftUI
#if DEBUG
import AppKit
#endif

@main
struct NestworthApp: App {
    private let environment = ProcessInfo.processInfo.environment

    var body: some Scene {
        let narrow = environment["NESTWORTHUI_QA_WINDOW"] == "narrow"
        Window("Nestworth QA", id: "overview") {
            Group {
                if let paths = LedgerPaths(environment: environment) {
                    OverviewScreen(paths: paths)
                } else {
                    AppSidebar()
                }
            }
            .preferredColorScheme(appearance)
            .frame(minWidth: 400, minHeight: 460)
        }
        .defaultSize(width: narrow ? 480 : 1050, height: narrow ? 1070 : 790)
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
    }

    private var appearance: ColorScheme? {
        switch environment["NESTWORTHUI_QA_APPEARANCE"] {
        case "light": .light
        case "dark": .dark
        default: nil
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
              let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Nestworth QA" }),
              let surface = window.contentView?.superview,
              let bitmap = surface.bitmapImageRepForCachingDisplay(in: surface.bounds) else { return }
        surface.cacheDisplay(in: surface.bounds, to: bitmap)
        if let data = bitmap.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(filePath: destination), options: .atomic)
        }
    }
}
#endif
