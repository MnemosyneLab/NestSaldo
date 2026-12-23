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

enum PreferenceSection: String, CaseIterable {
    case general, market, mcp, data, diagnostics, about
}

struct NativeSettingsScreen: View {
    let paths: LedgerPaths?
    let strings: AppLocalization
    @EnvironmentObject private var preferences: WindowPreferences
    @Environment(\.themePalette) private var palette
    @Binding var section: PreferenceSection
    @State private var snapshot: PreferencesSnapshot?
    @Binding var changes: [String: String]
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

    private var locksNavigation: Bool { busy || childBusy || resetting || removeKey }

    var body: some View {
        Group {
            if let paths {
                VStack(alignment: .leading, spacing: 12) {
                    sectionPicker
                        .disabled(busy || childBusy)
                        .frame(maxWidth: 740, alignment: .leading)
                        .padding(.horizontal, MainPageLayout.inset)
                        .padding(.top, MainPageLayout.inset)
                        .frame(maxWidth: .infinity, alignment: .center)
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
                                case .general: general(paths)
                                case .market: market(paths)
                                case .mcp: SettingsMCPView(paths: paths, strings: strings)
                                case .data: SettingsLocalDataView(paths: paths, strings: strings)
                                case .diagnostics: diagnostics
                                case .about: about
                                }
                            }
                            .frame(maxWidth: 740, alignment: .leading)
                            .padding(.horizontal, MainPageLayout.inset)
                            .padding(.vertical, 2)
                            .padding(.bottom, MainPageLayout.inset)
                            .frame(maxWidth: .infinity, alignment: .center)
                        }
                        .scrollEdgeEffectStyle(.hard, for: .top)
                        .accessibilityIdentifier("settings-scroll")
                        if notice != nil || [.general, .market, .diagnostics].contains(section) || !changes.isEmpty {
                            Divider().opacity(0.6)
                            VStack(alignment: .leading, spacing: 8) {
                                if let notice {
                                    StatusBadge(label: strings.preference(notice), symbol: problem ? "exclamationmark.circle" : "checkmark.circle",
                                                tone: problem ? .loss : .success)
                                        .accessibilityIdentifier("settings-notice")
                                }
                                if [.general, .market, .diagnostics].contains(section) || !changes.isEmpty {
                                    actions(paths)
                                }
                            }
                            .frame(maxWidth: 740, alignment: .leading)
                            .padding(.horizontal, MainPageLayout.inset)
                            .padding(.bottom, MainPageLayout.inset)
                            .frame(maxWidth: .infinity, alignment: .center)
                        }
                    }
                }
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
        GlassSegmentedPicker(title: strings.preference("sections"), selection: $section,
                             options: PreferenceSection.allCases, accessibilityID: "settings-sections") {
            strings.preference("section." + $0.rawValue)
        }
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
                        label: @escaping (String) -> String) -> some View {
        FormPickerRow(title: strings.preference(field), selection: binding(field, key), options: options,
                      accessibilityID: "settings-" + field, optionTitle: label)
    }

    private func reportToggle(_ field: String, detailKey: String, _ key: KeyPath<NativePreferences, Bool>) -> some View {
        let saved = (preferences.saved ?? snapshot?.preferences)?[keyPath: key] ?? false
        let label = strings.preference(field)
        let binding = Binding(
            get: { changes[field].flatMap(Bool.init) ?? saved },
            set: { value in
                changes[field] = value == saved ? nil : String(value)
                notice = nil
            }
        )
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                Text(strings.preference(detailKey))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Toggle(label, isOn: binding)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(label)
                .accessibilityIdentifier("settings-" + field)
        }
    }

    private var decimal: String { value("decimalSeparator", \.decimalSeparator) }
    private var grouping: String { value("groupingSeparator", \.groupingSeparator) }
    private var separatorConflict: Bool { decimal == grouping && [",", "."].contains(decimal) }
    private func general(_ paths: LedgerPaths) -> some View {
        VStack(spacing: 14) {
            SectionPanel {
                VStack(alignment: .leading, spacing: 12) {
                    let appearance = preferences.appearanceOverride ?? AppAppearance(rawValue: value("appearance", \.appearance)) ?? .system
                    AppearancePicker(selection: appearance, strings: strings) { next in
                        guard next != appearance else { return }
                        preferences.shortcut(paths: paths, field: "appearance", value: next.rawValue)
                    }
                    Divider().opacity(0.6)
                    let accent = value("accent", \.accent)
                    ThemePicker(selection: accent, strings: strings) { next in
                        guard next != accent else { return }
                        preferences.shortcut(paths: paths, field: "accent", value: next)
                    }
                }
                .disabled(preferences.savingShortcut)
            }
            SectionPanel {
                VStack(alignment: .leading, spacing: 10) {
                    subsection("group.languageCalendar")
                    ResponsiveFormRows {
                        VStack(alignment: .leading, spacing: 10) {
                            picker("language", \.language, AppLanguage.allCases.map(\.rawValue)) {
                                AppLanguage(rawValue: $0).map { strings.text($0.menuKey) } ?? $0
                            }
                            LabeledContent(strings.preference("timezone")) {
                                Text(snapshot?.historyTimezone ?? strings.text(.notAvailableMark))
                                    .accessibilityIdentifier("settings-timezone")
                            }
                            picker("dateFormat", \.dateFormat, ["iso", "day-first", "month-first", "localized"]) { strings.preference("date." + $0) }
                            picker("timeFormat", \.timeFormat, ["24h", "12h"]) { strings.preference("time." + $0) }
                        }
                    }
                }
            }
            SectionPanel {
                VStack(alignment: .leading, spacing: 8) {
                    subsection("group.numberFormat")
                    ResponsiveFormRows {
                        VStack(alignment: .leading, spacing: 10) {
                            picker("decimalSeparator", \.decimalSeparator, [".", ","]) { strings.preference(Self.separatorKey($0)) }
                            picker("groupingSeparator", \.groupingSeparator, [",", ".", "space", "'", "none"]) { strings.preference(Self.separatorKey($0)) }
                            LabeledContent(strings.preference("baseCurrency"), value: snapshot?.baseCurrency ?? strings.text(.notAvailableMark))
                            LabeledContent(strings.preference("preview")) {
                                let format = strings.withFormat(decimal: decimal, grouping: grouping, date: value("dateFormat", \.dateFormat),
                                                               time: value("timeFormat", \.timeFormat))
                                SectionPanel(style: .inset) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(MoneyText.format("12345.67", currency: snapshot?.baseCurrency ?? "CNY", strings: format))
                                            .font(.financialAmount(.body))
                                        Text(format.timestamp(Date())).font(.caption).foregroundStyle(.secondary)
                                            .monospacedDigit()
                                    }
                                }
                                .accessibilityIdentifier("settings-format-preview")
                            }
                        }
                    }
                    if separatorConflict {
                        InlineErrorBanner(message: strings.preference("separatorConflict"))
                            .accessibilityIdentifier("settings-separator-error")
                    }
                }
            }
            SectionPanel {
                VStack(alignment: .leading, spacing: 12) {
                    Text(strings.text(.wealthReports)).font(.headline).accessibilityAddTraits(.isHeader)
                    reportToggle("autoGenerateReports", detailKey: "autoGenerateReportsDetail", \.autoGenerateReports)
                    Divider().opacity(0.6)
                    reportToggle("autoUpdateReports", detailKey: "autoUpdateReportsDetail", \.autoUpdateReports)
                }
            }
        }
        .disabled(busy)
    }

    private func subsection(_ key: String) -> some View {
        Text(strings.preference(key)).font(.headline).accessibilityAddTraits(.isHeader)
    }

    private static func separatorKey(_ mark: String) -> String {
        switch mark { case ".": "mark.dot"; case ",": "mark.comma"; case "'": "mark.apostrophe"; default: "mark." + mark }
    }

    private func market(_ paths: LedgerPaths) -> some View {
        VStack(spacing: 14) {
            SectionPanel {
                VStack(alignment: .leading, spacing: 10) {
                    subsection("group.marketSources")
                    ResponsiveFormRows {
                        VStack(alignment: .leading, spacing: 10) {
                            picker("fxProvider", \.fxProvider, snapshot?.fxProviders ?? []) { $0 == "frankfurter" ? "Frankfurter" : $0 }
                            picker("quoteCacheTTL", \.quoteCacheTTL, ["1h", "3h", "12h", "24h"]) { strings.preference("ttl." + $0) }
                        }
                    }
                }
            }
            SectionPanel {
                VStack(alignment: .leading, spacing: 10) {
                    Text(strings.preference("key")).font(.headline).accessibilityAddTraits(.isHeader)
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
                            let title = strings.preference(visible ? "hide" : "show")
                            Button { visible.toggle() } label: {
                                Label(title, systemImage: visible ? "eye.slash" : "eye").labelStyle(.iconOnly)
                            }
                            .help(title)
                            .accessibilityIdentifier("settings-key-visibility")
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
            VStack(alignment: .leading, spacing: 10) {
                subsection("section.diagnostics")
                ResponsiveFormRows {
                    VStack(alignment: .leading, spacing: 10) {
                        picker("logLevel", \.logLevel, ["off", "error", "warn", "info", "debug"]) { strings.preference("log." + $0) }
                        if let path = snapshot?.preferences.logFilePath, !path.isEmpty {
                            LabeledContent(strings.preference("logPath")) { Text(path).font(.caption).textSelection(.enabled) }
                            LabeledContent {
                                Button(strings.preference(copied ? "copied" : "copyPath")) {
                                    let board = NSPasteboard.general
                                    board.clearContents()
                                    copied = board.setString(path, forType: .string)
                                }.accessibilityIdentifier("settings-copy-log-path")
                            } label: {
                                EmptyView()
                            }
                        }
                    }
                }
            }
        }.disabled(busy)
    }

    private var about: some View {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? strings.text(.notAvailableMark)
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? strings.text(.notAvailableMark)
        return SectionPanel(style: .prominent) {
            HStack(alignment: .top, spacing: 14) {
                Image(.brandAppIcon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    Text(strings.text(.appName))
                        .font(.system(.title, design: .rounded, weight: .semibold))
                        .foregroundStyle(palette.brandWordmark)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("settings-about-name")
                    Text(strings.preference("aboutDescription")).font(.body)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(strings.preference("version", version, build)).accessibilityIdentifier("settings-about-version")
                        Text(strings.preference("license"))
                        if let id = bundle.bundleIdentifier { Text(id).textSelection(.enabled) }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func actions(_ paths: LedgerPaths) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { resetButton; Spacer(); editActions(paths) }
            VStack(alignment: .leading) { editActions(paths); resetButton }
        }.disabled(busy || childBusy || preferences.savingShortcut)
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
        guard !busy && !childBusy && !preferences.savingShortcut && (reset || (!changes.isEmpty && !separatorConflict)) else { return }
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
