import Foundation
import SwiftUI

struct NativePreferences: Codable, Equatable, Sendable {
    var appearance, accent, language: String
    var autoGenerateReports, autoUpdateReports: Bool
    var weekStart, dateFormat, timeFormat, currency: String
    var decimalSeparator, groupingSeparator, fxProvider, quoteCacheTTL: String
    var logLevel, logFilePath, systemLanguage: String
    var schemaVersion, decimalPlaces: Int
    var windowWidth, windowHeight: Double
}

struct PreferencesSnapshot: Decodable, Sendable {
    let preferences: NativePreferences
    let baseCurrency, historyTimezone: String?
    let fxProviders: [String]
    let keyConfigured: Bool
}

enum PreferencesClient {
    private static var language: String { Locale.preferredLanguages.first ?? Locale.current.identifier }

    static func load(paths: LedgerPaths) async throws -> PreferencesSnapshot {
        try await BridgeClient.withManagement(paths: paths) { handle in
            try BridgeClient.withText(language) { locale in
                try BridgeClient.read { nestsaldo_preferences(handle, locale, $0) }
            }
        }
    }

    static func save(paths: LedgerPaths, changes: [String: String]) async throws -> PreferencesSnapshot {
        let json = try String(decoding: JSONEncoder().encode(changes), as: UTF8.self)
        return try await BridgeClient.withManagement(paths: paths) { handle in
            try BridgeClient.withText(language) { locale in
                try BridgeClient.withText(json) { delta in
                    try BridgeClient.read { nestsaldo_preferences_save(handle, locale, delta, $0) }
                }
            }
        }
    }

    static func reset(paths: LedgerPaths) async throws -> PreferencesSnapshot {
        try await BridgeClient.withManagement(paths: paths) { handle in
            try BridgeClient.withText(language) { locale in
                try BridgeClient.read { nestsaldo_preferences_reset(handle, locale, $0) }
            }
        }
    }

    static func setKey(paths: LedgerPaths, value: String?) async throws -> Bool {
        struct Status: Decodable { let configured: Bool }
        let status: Status = try await BridgeClient.withManagement(paths: paths) { handle in
            if let value {
                return try BridgeClient.withText(value) { key in
                    try BridgeClient.read { nestsaldo_preferences_set_key(handle, key, $0) }
                }
            }
            return try BridgeClient.read { nestsaldo_preferences_remove_key(handle, $0) }
        }
        return status.configured
    }
}

@MainActor final class WindowPreferences: ObservableObject {
    @Published private(set) var saved: NativePreferences?
    private(set) var ledgerTimeZone: TimeZone = .gmt
    @Published private(set) var setup: LedgerStartup.Setup?
    @Published private(set) var setupLanguage: AppLanguage?
    @Published var failure: LedgerFailure?
    @Published private(set) var loading = false
    @Published private(set) var savingShortcut = false
    @Published var appearanceOverride: AppAppearance?
    @Published var languageOverride: AppLanguage?
    @Published var interactionBusy = false

    init(environment: [String: String]) {
        appearanceOverride = environment["NESTSALDO_QA_APPEARANCE"].flatMap(AppAppearance.init(rawValue:))
        languageOverride = environment["NESTSALDO_QA_LANGUAGE"].flatMap(AppLanguage.init(rawValue:))
    }

    func load(_ paths: LedgerPaths, reopening: Bool = false) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let startup = try await ManagementConnection.shared.startup(
                paths: paths, timezone: TimeZone.current.identifier, reopening: reopening
            )
            switch startup.state {
            case .empty:
                let snapshot = try await PreferencesClient.load(paths: paths)
                setupLanguage = AppLanguage(rawValue: snapshot.preferences.language)
                setup = try startup.setup()
            case .ready:
                let snapshot = try await PreferencesClient.load(paths: paths)
                guard let zone = snapshot.historyTimezone.flatMap(TimeZone.init(identifier:)) else {
                    throw LedgerFailure.invalidResponse
                }
                ledgerTimeZone = zone
                saved = snapshot.preferences
                setup = nil
                setupLanguage = nil
            }
            failure = nil
        } catch {
            setup = nil
            failure = error as? LedgerFailure ?? .invalidResponse
        }
    }

    // Explicit saved choices supersede QA launch hints. Other preferences
    // do not discard a per-run appearance or language override.
    func apply(_ value: NativePreferences) {
        if value.appearance != saved?.appearance { appearanceOverride = nil }
        if value.language != saved?.language { languageOverride = nil }
        saved = value
    }

    func shortcut(paths: LedgerPaths, field: String, value: String) {
        guard !savingShortcut else { return }
        savingShortcut = true
        Task {
            defer { savingShortcut = false }
            do {
                let updated = try await PreferencesClient.save(paths: paths, changes: [field: value])
                if setup != nil {
                    setupLanguage = AppLanguage(rawValue: updated.preferences.language)
                } else {
                    apply(updated.preferences)
                }
                if field == "appearance" { appearanceOverride = nil }
                if field == "language" { languageOverride = nil }
            } catch { failure = error as? LedgerFailure ?? .invalidResponse }
        }
    }
}
