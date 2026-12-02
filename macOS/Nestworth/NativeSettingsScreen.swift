import AppKit
import SwiftUI

private struct SettingsInteractionKey: EnvironmentKey {
    static let defaultValue = Binding.constant(false)
}

extension EnvironmentValues {
    var settingsInteractionBusy: Binding<Bool> {
        get { self[SettingsInteractionKey.self] }
        set { self[SettingsInteractionKey.self] = newValue }
    }
}

extension AppLocalization {
    func preference(_ key: String, _ arguments: String...) -> String {
        let template = catalog("catalog.preferences." + key)
        return arguments.isEmpty ? template : String(format: template, locale: locale, arguments: arguments)
    }
}

private enum PreferenceSection: String, CaseIterable {
    case general, market, mcp, data, diagnostics, about
}

struct NativeSettingsScreen: View {
    let paths: LedgerPaths?
    let strings: AppLocalization
    @EnvironmentObject private var preferences: WindowPreferences
    @State private var section: PreferenceSection = .general
    @State private var snapshot: PreferencesSnapshot?
    @State private var changes: [String: String] = [:]
    @State private var loading = true
    @State private var failed = false
    @State private var busy = false
    @State private var childBusy = false
    @State private var notice: String?
    @State private var problem = false
    @State private var resetting = false
    @State private var configured = false
    @State private var replacing = false
    @State private var secret = ""
    @State private var visible = false
    @State private var removeKey = false
    @State private var copied = false

    init(paths: LedgerPaths?, strings: AppLocalization, initiallyShowingMarket: Bool = false) {
        self.paths = paths
        self.strings = strings
        _section = State(initialValue: initiallyShowingMarket ? .market : .general)
    }

    private var locksNavigation: Bool { busy || childBusy || resetting || removeKey }

    var body: some View {
        Group {
            if let paths {
                VStack(alignment: .leading, spacing: 12) {
                    PageHeader(title: strings.text(.settings)) {}
                    ViewThatFits(in: .horizontal) {
                        sectionPicker.pickerStyle(.segmented).fixedSize()
                        sectionPicker.pickerStyle(.menu)
                    }
                    .disabled(busy || childBusy)
                    if loading {
                        ProgressView(strings.text(.ledgerLoading)).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if failed || snapshot == nil {
                        ProductStateView(title: strings.preference("loadError"), symbol: "exclamationmark.triangle",
                                         detail: strings.preference("loadHint"), titleID: "settings-load-error") {
                            Button(strings.text(.retry)) { Task { await load(paths) } }
                        }
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                switch section {
                                case .general: general
                                case .market: market(paths)
                                case .mcp: SettingsMCPView(paths: paths, strings: strings)
                                case .data: SettingsLocalDataView(paths: paths, strings: strings)
                                case .diagnostics: diagnostics
                                case .about: about
                                }
                                if let notice {
                                    StatusBadge(label: strings.preference(notice), symbol: problem ? "exclamationmark.circle" : "checkmark.circle",
                                                tone: problem ? .loss : .success)
                                        .accessibilityIdentifier("settings-notice")
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(1)
                        }
                        if [.general, .market, .diagnostics].contains(section) || !changes.isEmpty {
                            Divider()
                            actions(paths)
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: 960)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .environment(\.settingsInteractionBusy, $childBusy)
                .task(id: paths) { await load(paths) }
                .alert(strings.preference("resetTitle"), isPresented: $resetting) {
                    Button(strings.preference("cancel"), role: .cancel) {}
                    Button(strings.preference("reset"), role: .destructive) { apply(paths, reset: true) }
                        .accessibilityIdentifier("settings-confirm-reset")
                } message: { Text(strings.preference("resetDetail")) }
                .alert(strings.preference("removeKey"), isPresented: $removeKey) {
                    Button(strings.preference("cancel"), role: .cancel) {}
                    Button(strings.preference("removeKey"), role: .destructive) { saveKey(paths, value: nil) }
                        .accessibilityIdentifier("settings-confirm-remove-key")
                } message: { Text(strings.preference("removeDetail")) }
                .onChange(of: section) { clearSecret(); notice = nil; copied = false }
                .onChange(of: locksNavigation) { _, locked in preferences.interactionBusy = locked }
                .onDisappear { clearSecret(); preferences.interactionBusy = false }
            } else {
                ProductStateView(title: strings.text(.ledgerUnconfigured), symbol: "folder",
                                 detail: strings.text(.ledgerUnconfiguredDetail), titleID: "settings-unconfigured") {}
            }
        }
    }

    private var sectionPicker: some View {
        Picker(strings.preference("sections"), selection: $section) {
            ForEach(PreferenceSection.allCases, id: \.self) { Text(strings.preference("section." + $0.rawValue)).tag($0) }
        }
        .labelsHidden().accessibilityIdentifier("settings-sections")
    }

    private func value(_ field: String, _ key: KeyPath<NativePreferences, String>) -> String {
        changes[field] ?? (preferences.saved ?? snapshot?.preferences)?[keyPath: key] ?? ""
    }

    private func binding(_ field: String, _ key: KeyPath<NativePreferences, String>) -> Binding<String> {
        Binding(get: { value(field, key) }, set: { newValue in
            changes[field] = newValue == (preferences.saved ?? snapshot?.preferences)?[keyPath: key] ? nil : newValue
            notice = nil
        })
    }

    private func picker(_ field: String, _ key: KeyPath<NativePreferences, String>, _ options: [String],
                        label: (String) -> String) -> some View {
        Picker(strings.preference(field), selection: binding(field, key)) {
            ForEach(options.map { ($0, label($0)) }, id: \.0) { value, title in Text(title).tag(value) }
        }
        .accessibilityIdentifier("settings-" + field)
    }

    private var decimal: String { value("decimalSeparator", \.decimalSeparator) }
    private var grouping: String { value("groupingSeparator", \.groupingSeparator) }
    private var separatorConflict: Bool { decimal == grouping && [",", "."].contains(decimal) }
    private var zoneName: String { value("timezone", \.timezone) }
    private var resolvedZone: String { zoneName == "system" ? TimeZone.autoupdatingCurrent.identifier : zoneName }

    private var general: some View {
        VStack(spacing: 14) {
            SectionPanel {
                Form {
                    picker("appearance", \.appearance, AppAppearance.allCases.map(\.rawValue)) {
                        AppAppearance(rawValue: $0).map { strings.text($0.menuKey) } ?? $0
                    }
                    picker("accent", \.accent, ["indigo", "lavender", "mint", "sky", "peach"]) { strings.preference("accent." + $0) }
                    picker("language", \.language, AppLanguage.allCases.map(\.rawValue)) {
                        AppLanguage(rawValue: $0).map { strings.text($0.menuKey) } ?? $0
                    }
                }
            }
            SectionPanel {
                VStack(alignment: .leading, spacing: 8) {
                    Form {
                        LabeledContent(strings.preference("timezone")) {
                            EntitySearchPicker(title: strings.preference("timezone"), options: zones,
                                               selection: Binding(get: { zoneName }, set: { binding("timezone", \.timezone).wrappedValue = $0 ?? "system" }),
                                               strings: strings, accessibilityID: "settings-timezone",
                                               searchPrompt: strings.preference("searchTimezones"),
                                               resultsLabel: strings.preference("timezoneResults"),
                                               emptySelectionTitle: strings.preference("chooseTimezone"))
                        }
                        picker("dateFormat", \.dateFormat, ["iso", "day-first", "month-first", "localized"]) { strings.preference("date." + $0) }
                        picker("timeFormat", \.timeFormat, ["24h", "12h"]) { strings.preference("time." + $0) }
                    }
                    if let origin = snapshot?.historyTimezone, !origin.isEmpty && origin != resolvedZone {
                        Text(strings.preference("historyZone", origin, resolvedZone)).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            SectionPanel {
                VStack(alignment: .leading, spacing: 8) {
                    Form {
                        picker("decimalSeparator", \.decimalSeparator, [".", ","]) { strings.preference(Self.separatorKey($0)) }
                        picker("groupingSeparator", \.groupingSeparator, [",", ".", "space", "'", "none"]) { strings.preference(Self.separatorKey($0)) }
                        LabeledContent(strings.preference("baseCurrency"), value: snapshot?.baseCurrency ?? strings.text(.notAvailableMark))
                        LabeledContent(strings.preference("preview")) {
                            let format = strings.withFormat(decimal: decimal, grouping: grouping, date: value("dateFormat", \.dateFormat),
                                                           time: value("timeFormat", \.timeFormat), timezone: zoneName)
                            VStack(alignment: .trailing) {
                                Text(MoneyText.format("12345.67", currency: snapshot?.baseCurrency ?? "CNY", strings: format))
                                Text(format.timestamp(Date())).font(.caption).foregroundStyle(.secondary)
                            }.monospacedDigit().accessibilityIdentifier("settings-format-preview")
                        }
                    }
                    if separatorConflict {
                        Label(strings.preference("separatorConflict"), systemImage: "exclamationmark.circle").foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("settings-separator-error")
                    }
                }
            }
        }
        .disabled(busy)
    }

    private var zones: [EntitySearchOption] {
        let ids = Set(TimeZone.knownTimeZoneIdentifiers + [zoneName]).subtracting(["system", ""])
        return [EntitySearchOption(id: "system", title: strings.preference("systemTimezone"), detail: TimeZone.autoupdatingCurrent.identifier)] + ids.sorted().map {
            EntitySearchOption(id: $0, title: $0, detail: TimeZone(identifier: $0)?.localizedName(for: .generic, locale: strings.locale) ?? $0)
        }
    }

    private static func separatorKey(_ mark: String) -> String {
        switch mark { case ".": "mark.dot"; case ",": "mark.comma"; case "'": "mark.apostrophe"; default: "mark." + mark }
    }

    private func market(_ paths: LedgerPaths) -> some View {
        VStack(spacing: 14) {
            SectionPanel {
                Form {
                    picker("fxProvider", \.fxProvider, snapshot?.fxProviders ?? []) { $0 == "frankfurter" ? "Frankfurter" : $0 }
                    picker("quoteCacheTTL", \.quoteCacheTTL, ["1h", "3h", "12h", "24h"]) { strings.preference("ttl." + $0) }
                }
            }
            SectionPanel {
                VStack(alignment: .leading, spacing: 10) {
                    Text(strings.preference("key")).font(.headline)
                    StatusBadge(label: strings.preference(configured ? "keyPresent" : "keyMissing"),
                                symbol: configured ? "checkmark.circle" : "minus.circle", tone: configured ? .success : .neutral)
                        .accessibilityIdentifier("settings-key-status")
                    if configured && !replacing {
                        HStack {
                            Button(strings.preference("replace")) { replacing = true; notice = nil }
                                .accessibilityIdentifier("settings-replace-key")
                            Button(strings.preference("removeKey"), role: .destructive) { removeKey = true }
                                .accessibilityIdentifier("settings-remove-key")
                        }
                    } else {
                        HStack {
                            Group {
                                if visible { TextField(strings.preference("key"), text: $secret) }
                                else { SecureField(strings.preference("key"), text: $secret) }
                            }.textFieldStyle(.roundedBorder).accessibilityIdentifier("settings-key-input")
                            Button(strings.preference(visible ? "hide" : "show")) { visible.toggle() }
                        }
                        HStack {
                            Button(strings.preference("saveKey")) { saveKey(paths, value: secret) }
                                .disabled(secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                .accessibilityIdentifier("settings-save-key")
                            if replacing { Button(strings.preference("cancel")) { clearSecret() } }
                        }
                    }
                }
            }
        }.disabled(busy)
    }

    private var diagnostics: some View {
        SectionPanel {
            Form {
                picker("logLevel", \.logLevel, ["off", "error", "warn", "info", "debug"]) { strings.preference("log." + $0) }
                if let path = snapshot?.preferences.logFilePath, !path.isEmpty {
                    LabeledContent(strings.preference("logPath")) { Text(path).font(.caption).textSelection(.enabled) }
                    Button(strings.preference(copied ? "copied" : "copyPath")) {
                        let board = NSPasteboard.general
                        board.clearContents()
                        copied = board.setString(path, forType: .string)
                    }.accessibilityIdentifier("settings-copy-log-path")
                }
            }
        }.disabled(busy)
    }

    private var about: some View {
        let bundle = Bundle.main
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? strings.text(.appName)
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? strings.text(.notAvailableMark)
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? strings.text(.notAvailableMark)
        return SectionPanel {
            VStack(alignment: .leading, spacing: 8) {
                Text(name).font(.headline)
                Text(strings.preference("aboutDescription"))
                Text(strings.preference("version", version, build)).accessibilityIdentifier("settings-about-version")
                Text(strings.preference("license"))
                if let id = bundle.bundleIdentifier { Text(id).font(.caption).textSelection(.enabled) }
            }
        }
    }

    private func actions(_ paths: LedgerPaths) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { resetButton; Spacer(); editActions(paths) }
            VStack(alignment: .leading) { editActions(paths); resetButton }
        }.disabled(busy || childBusy)
    }

    private var resetButton: some View {
        Button(strings.preference("reset")) { resetting = true }.accessibilityIdentifier("settings-reset")
    }

    @ViewBuilder private func editActions(_ paths: LedgerPaths) -> some View {
        if busy { ProgressView().controlSize(.small) }
        if !changes.isEmpty {
            Button(strings.preference("discard")) { changes.removeAll(); feedback("discarded") }
                .accessibilityIdentifier("settings-discard")
        }
        Button(strings.preference("save")) { apply(paths, reset: false) }
            .buttonStyle(.borderedProminent).disabled(changes.isEmpty || separatorConflict)
            .accessibilityIdentifier("settings-save")
    }

    private func clearSecret() { secret = ""; visible = false; replacing = false }
    private func feedback(_ key: String, isError: Bool = false) { notice = key; problem = isError }

    @MainActor private func load(_ paths: LedgerPaths) async {
        loading = true
        failed = false
        defer { loading = false }
        do {
            let result = try await PreferencesClient.load(paths: paths)
            guard !Task.isCancelled else { return }
            snapshot = result
            configured = result.keyConfigured
        } catch { if !Task.isCancelled { failed = true } }
    }

    private func apply(_ paths: LedgerPaths, reset: Bool) {
        guard !busy && !childBusy && (reset || (!changes.isEmpty && !separatorConflict)) else { return }
        busy = true
        let patch = changes
        Task { @MainActor in
            defer { busy = false }
            do {
                let result = reset ? try await PreferencesClient.reset(paths: paths) : try await PreferencesClient.save(paths: paths, changes: patch)
                snapshot = result
                configured = result.keyConfigured
                preferences.apply(result.preferences)
                changes.removeAll()
                feedback(reset ? "restored" : "saved")
            } catch { feedback("saveError", isError: true) }
        }
    }

    private func saveKey(_ paths: LedgerPaths, value: String?) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                configured = try await PreferencesClient.setKey(paths: paths, value: value)
                clearSecret()
                feedback(value == nil ? "keyRemoved" : "keySaved")
            } catch { feedback("keyError", isError: true) }
        }
    }
}
