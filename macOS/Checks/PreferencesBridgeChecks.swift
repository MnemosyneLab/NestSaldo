import Foundation

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@main
enum PreferencesBridgeChecks {
    static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["NESTSALDO_DATABASE_PATH"] != nil, environment["NESTSALDO_SETTINGS_PATH"] != nil,
              let paths = LedgerPaths(environment: environment), CommandLine.arguments.count == 2
        else { throw CheckFailure("Use the native preference checks with isolated fixtures") }
        defer { ManagementConnection.shared.close() }
        switch CommandLine.arguments[1] {
        case "themes": try await themes(paths)
        case "themes-reopen": try await reopenTheme(paths)
        case "themes-reopen-legacy": try await reopenLegacyTheme(paths)
        case "themes-reopen-reset":
            let loaded = try await PreferencesClient.load(paths: paths)
            try check(loaded.preferences.accent == "system" && loaded.preferences.appearance == "system",
                      "System defaults were lost on reopen")
            print("Fresh process: System Default and System appearance persisted after reset.")
        case "mutate": try await mutate(paths)
        case "reopen": try await reopen(paths)
        case "removed":
            let snapshot = try await PreferencesClient.load(paths: paths)
            try check(!snapshot.keyConfigured, "Key revocation not persisted")
            print("Fresh process: key revocation persisted.")
        case "empty":
            let before = try await PreferencesClient.load(paths: paths)
            try check(before.baseCurrency == nil && before.historyTimezone == nil, "Empty ledger exposed household information")
            let after = try await PreferencesClient.save(paths: paths, changes: ["language": "ja", "appearance": "dark"])
            try check(after.baseCurrency == nil && after.preferences.language == "ja", "Empty-ledger preferences not saved")
            print("Empty ledger: preferences saved without introducing a household.")
        default: throw CheckFailure("Unknown command")
        }
    }

    private static func check(_ value: Bool, _ description: String) throws {
        if !value { throw CheckFailure(description) }
    }

    private static func themes(_ paths: LedgerPaths) async throws {
        let settings = URL(filePath: paths.settings)
        try check(!FileManager.default.fileExists(atPath: settings.path), "Expected a fresh settings path")
        let startup = try await ManagementConnection.shared.startup(
            paths: paths, timezone: TimeZone.current.identifier, reopening: false
        )
        try check(startup.state == .ready, "Expected an initialized synthetic ledger")
        let initial = try await PreferencesClient.load(paths: paths)
        var expected = initial.preferences
        try check(expected.appearance == "system" && expected.accent == "system", "Unexpected defaults")
        for accent in ["blue", "purple", "pink", "red", "orange", "yellow", "green", "gray",
                       "mint", "sky", "peach", "system", "indigo", "lavender", "warm_copper", "glacier_blue"] {
            let saved = try await PreferencesClient.save(paths: paths, changes: ["accent": accent])
            expected.accent = accent
            try check(saved.preferences == expected, "Accent changed another preference or did not round-trip: \(accent)")
        }
        for appearance in ["light", "system", "dark"] {
            let saved = try await PreferencesClient.save(paths: paths, changes: ["appearance": appearance])
            expected.appearance = appearance
            try check(saved.preferences == expected, "Appearance changed another preference: \(appearance)")
        }

        let bytesBeforeInvalid = try Data(contentsOf: settings)
        do {
            _ = try await PreferencesClient.save(paths: paths, changes: ["accent": "unknown_palette"])
            throw CheckFailure("An invalid accent was accepted")
        } catch LedgerFailure.backend("validation") {
        } catch let failure as LedgerFieldFailure where failure.code == "validation" {
        }
        let afterInvalid = try await PreferencesClient.load(paths: paths)
        let bytesAfterInvalid = try Data(contentsOf: settings)
        try check(afterInvalid.preferences == expected && bytesAfterInvalid == bytesBeforeInvalid,
                  "An invalid accent modified settings")
        print("Initial System defaults, all current and legacy accent IDs, three independent appearance values, and atomic rejection passed.")
    }

    private static func reopenTheme(_ paths: LedgerPaths) async throws {
        let loaded = try await PreferencesClient.load(paths: paths)
        try check(loaded.preferences.accent == "glacier_blue" && loaded.preferences.appearance == "dark",
                  "Glacier Blue or Dark was lost on reopen")
        let saved = try await PreferencesClient.save(paths: paths, changes: ["accent": "sky"])
        var expected = loaded.preferences
        expected.accent = "sky"
        try check(saved.preferences == expected, "Saving the legacy sky accent changed an unrelated setting")
        print("Fresh process: Glacier Blue and Dark persisted. Saved exact legacy sky accent.")
    }

    private static func reopenLegacyTheme(_ paths: LedgerPaths) async throws {
        let loaded = try await PreferencesClient.load(paths: paths)
        try check(loaded.preferences.accent == "sky" && loaded.preferences.appearance == "dark",
                  "Reopening rewrote the legacy accent")
        let reset = try await PreferencesClient.reset(paths: paths)
        try check(reset.preferences.accent == "system" && reset.preferences.appearance == "system",
                  "Reset should restore System Default and System appearance")
        print("Fresh process: legacy sky unchanged. Reset restored System Default and System appearance.")
    }

    @MainActor private static func mutate(_ paths: LedgerPaths) async throws {
        let url = URL(filePath: paths.settings)
        var legacy = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
        legacy["timezone"] = "America/Los_Angeles"
        try JSONSerialization.data(withJSONObject: legacy).write(to: url, options: .atomic)
        let window = WindowPreferences(environment: [:])
        await window.load(paths)
        let timeZone = window.ledgerTimeZone
        let saved = window.saved
        let formatter = AppLocalization(.english).withTimeZone(timeZone)
        try check(saved != nil && formatter.accountDate("2026-12-02T02:00:00Z") == "2026-12-02 02:00",
                  "The ledger time zone must own presentation despite a legacy setting")
        let initial = try await PreferencesClient.load(paths: paths)
        try check(initial.baseCurrency == "CNY" && initial.historyTimezone == "UTC" &&
                  initial.fxProviders.contains("frankfurter") && !initial.keyConfigured, "Incorrect household or market catalog")
        for language in ["en", "zh-CN", "zh-TW", "ja"] {
            let saved = try await PreferencesClient.save(paths: paths, changes: ["language": language])
            try check(saved.preferences.language == language, "Language not applied: \(language)")
        }
        let first = try await PreferencesClient.save(paths: paths, changes: ["appearance": "dark", "accent": "lavender",
            "timeFormat": "12h", "dateFormat": "day-first", "groupingSeparator": "space",
            "decimalSeparator": ",", "quoteCacheTTL": "3h", "fxProvider": "frankfurter", "logLevel": "debug"])
        let logURL = URL(filePath: first.preferences.logFilePath).standardizedFileURL
        let expectedLog = URL(filePath: paths.settings).deletingLastPathComponent().appending(path: "logs/nestsaldo.log").standardizedFileURL
        try check(logURL == expectedLog, "Diagnostics path escaped fixture")
        let record = try String(contentsOf: logURL, encoding: .utf8)
        try check(record.contains("settings saved"), "No actual diagnostic record")

        let sample = "synthetic-local-preferences-check"
        let configured = try await PreferencesClient.setKey(paths: paths, value: sample)
        try check(configured, "Synthetic key not configured")
        let changed = try await PreferencesClient.save(paths: paths, changes: ["quoteCacheTTL": "24h", "accent": "mint"])
        var expected = first.preferences
        expected.quoteCacheTTL = "24h"
        expected.accent = "mint"
        try check(changed.preferences == expected && changed.keyConfigured, "A partial update replaced an unrelated preference")
        let prefs = URL(filePath: paths.settings)
        let bytes = try Data(contentsOf: prefs)
        for invalid in [["decimalSeparator": ".", "groupingSeparator": "."], ["timezone": "Asia/Singapore"], ["quoteCacheTTL": "2h"]] {
            do {
                _ = try await PreferencesClient.save(paths: paths, changes: invalid)
                throw CheckFailure("Accepted invalid preferences")
            } catch LedgerFailure.backend("validation") {
            } catch let failure as LedgerFieldFailure where failure.code == "validation" {
            }
            let verified = try await PreferencesClient.load(paths: paths)
            try check(verified.preferences == expected && verified.keyConfigured && (try? Data(contentsOf: prefs)) == bytes,
                      "Rejected patch changed preferences")
        }
        do {
            _ = try await PreferencesClient.setKey(paths: paths, value: "  ")
            throw CheckFailure("Accepted an empty credential")
        } catch let failure as LedgerFieldFailure {
            try check(failure.code == "validation" && failure.field == "coingecko_api_key", "Wrong credential validation")
        }
        let replacement = try await PreferencesClient.setKey(paths: paths, value: sample + "-replacement")
        try check(replacement, "Could not replace the synthetic credential")
        let reset = try await PreferencesClient.reset(paths: paths)
        try check(reset.keyConfigured && reset.preferences.appearance == "system" && reset.preferences.language == "system" &&
                  reset.preferences.dateFormat == "iso" && reset.preferences.quoteCacheTTL == "12h" &&
                  reset.preferences.logLevel == "off", "Reset changed credentials or failed to restore defaults")
        let afterResetLog = try Data(contentsOf: logURL)
        let persisted = try await PreferencesClient.save(paths: paths, changes: ["language": "zh-TW", "appearance": "light",
            "dateFormat": "month-first", "quoteCacheTTL": "1h"])
        try check(persisted.keyConfigured && (try? Data(contentsOf: logURL)) == afterResetLog, "Logging continued after reset to off")
        let presentation = try String(contentsOf: prefs, encoding: .utf8)
        let logs = try String(contentsOf: logURL, encoding: .utf8)
        try check(!presentation.contains(sample) && !logs.contains(sample), "Credential appeared in presentation file or diagnostics")
        print("Four languages, partial updates, real diagnostic log and disabled logging, invalid patches, key replacement and reset passed.")
    }

    private static func reopen(_ paths: LedgerPaths) async throws {
        let snapshot = try await PreferencesClient.load(paths: paths)
        let saved = snapshot.preferences
        try check(snapshot.keyConfigured && saved.appearance == "light" && saved.language == "zh-TW" &&
                  saved.dateFormat == "month-first" && saved.quoteCacheTTL == "1h", "Saved preferences or credential lost after restart")
        let configured = try await PreferencesClient.setKey(paths: paths, value: nil)
        try check(!configured, "Credential deletion failed")
        print("Fresh process: market, presentation and configured status persisted. Credential removed.")
    }
}
