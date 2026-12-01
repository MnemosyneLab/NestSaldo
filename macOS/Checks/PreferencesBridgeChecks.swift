import Foundation

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@main
enum PreferencesBridgeChecks {
    static func main() async throws {
        guard let paths = LedgerPaths(environment: ProcessInfo.processInfo.environment), CommandLine.arguments.count == 2
        else { throw CheckFailure("Run scripts/test-native-preferences") }
        defer { ManagementConnection.shared.close() }
        switch CommandLine.arguments[1] {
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

    private static func mutate(_ paths: LedgerPaths) async throws {
        let initial = try await PreferencesClient.load(paths: paths)
        try check(initial.baseCurrency == "CNY" && initial.historyTimezone == "UTC" &&
                  initial.fxProviders.contains("frankfurter") && !initial.keyConfigured, "Incorrect household or market catalog")
        for language in ["en", "zh-CN", "zh-TW", "ja"] {
            let saved = try await PreferencesClient.save(paths: paths, changes: ["language": language])
            try check(saved.preferences.language == language, "Language not applied: \(language)")
        }
        let first = try await PreferencesClient.save(paths: paths, changes: ["appearance": "dark", "accent": "lavender",
            "timezone": "Asia/Singapore", "timeFormat": "12h", "dateFormat": "day-first", "groupingSeparator": "space",
            "decimalSeparator": ",", "quoteCacheTTL": "3h", "fxProvider": "frankfurter", "logLevel": "debug"])
        let logURL = URL(filePath: first.preferences.logFilePath).standardizedFileURL
        let expectedLog = URL(filePath: paths.settings).deletingLastPathComponent().appending(path: "logs/nestworth.log").standardizedFileURL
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
        for invalid in [["decimalSeparator": ".", "groupingSeparator": "."], ["timezone": "NoSuch/Location"], ["quoteCacheTTL": "2h"]] {
            do {
                _ = try await PreferencesClient.save(paths: paths, changes: invalid)
                throw CheckFailure("Accepted invalid preferences")
            } catch LedgerFailure.backend("validation") {}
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
