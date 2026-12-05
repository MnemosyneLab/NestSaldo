import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension AppLocalization {
    func localData(_ key: String, _ args: String...) -> String {
        let template = catalog("catalog.localData." + key)
        return args.isEmpty ? template : String(format: template, locale: locale, arguments: args)
    }

    func backupDate(_ value: String) -> String {
        guard let date = try? Date.ISO8601FormatStyle().parse(value) else { return value }
        return timestamp(date)
    }
}

struct SettingsLocalDataView: View {
    let paths: LedgerPaths
    let strings: AppLocalization

    @Environment(\.settingsInteractionBusy) private var parentBusy
    @State private var state: LocalBackupStatus?
    @State private var busy = false
    @State private var loadingFailed = false
    @State private var issue: String?
    @State private var savedFile: String?
    @State private var replacement: URL?
    @State private var preview: LocalRestorePreview?
    @State private var rebuilt: LocalRebuildResult?
    @State private var rebuilding = false
    @State private var terminalError: String?

    private var locked: Bool { busy || replacement != nil || preview != nil || terminalError != nil }
    private var fileType: UTType { LocalRestoreFile.contentType }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionPanel {
                VStack(alignment: .leading, spacing: 12) {
                    Text(strings.localData("backupTitle")).font(.headline)
                    Text(strings.localData("backupDetail")).foregroundStyle(.secondary)
                    lastBackup
                    ViewThatFits(in: .horizontal) {
                        HStack { backupButton; restoreButton }
                        VStack(alignment: .leading) { backupButton; restoreButton }
                    }
                    .disabled(locked)
                    if let savedFile {
                        StatusBadge(label: strings.localData("created", savedFile), symbol: "checkmark.circle", tone: .success)
                            .accessibilityIdentifier("settings-backup-created")
                    }
                }
            }
            SectionPanel {
                VStack(alignment: .leading, spacing: 12) {
                    Text(strings.localData("rebuildTitle")).font(.headline)
                    Text(strings.localData("rebuildDetail")).foregroundStyle(.secondary)
                    Button(strings.localData("rebuild")) { rebuild() }
                        .disabled(locked)
                        .accessibilityIdentifier("settings-data-rebuild")
                    if rebuilding {
                        ProgressView(strings.localData("rebuilding"))
                    } else if let rebuilt {
                        Text(strings.localData("rebuilt", strings.civilDate(rebuilt.from), strings.civilDate(rebuilt.to),
                                               strings.count(rebuilt.snapshotDays), strings.count(rebuilt.incompleteDays)))
                            .accessibilityIdentifier("settings-data-rebuilt")
                    }
                }
            }
            if busy && !rebuilding {
                ProgressView(strings.localData("working"))
            }
            if let issue {
                StatusBadge(label: strings.localData(issue), symbol: "exclamationmark.circle", tone: .loss)
                    .accessibilityIdentifier("settings-data-error")
            }
        }
        .task { await loadStatus() }
        .sheet(item: $preview) { candidate in
            RestoreReview(preview: candidate, strings: strings, busy: busy,
                          cancel: { discard(candidate) },
                          install: { word, ack, chrome, format in
                              confirm(candidate, word: word, ack: ack, chrome: chrome, format: format)
                          })
                .interactiveDismissDisabled()
        }
        .confirmationDialog(strings.localData("replaceTitle"), isPresented: Binding(
            get: { replacement != nil }, set: { presented in
                if !presented && replacement != nil {
                    replacement = nil
                    if !busy { finish() }
                }
            }
        ), titleVisibility: .visible, presenting: replacement) { url in
            Button(strings.localData("replace"), role: .destructive) {
                replacement = nil
                createBackup(url, replace: true)
            }
            Button(strings.catalog("catalog.cancel"), role: .cancel) {
                replacement = nil
                finish()
            }
        } message: { url in
            Text(strings.localData("replaceDetail", url.lastPathComponent))
        }
        .alert(strings.localData("quitTitle"), isPresented: Binding(
            get: { terminalError != nil }, set: { _ in }
        )) {
            Button(strings.localData("quit")) { NSApp.terminate(nil) }
        } message: {
            Text(strings.localData("quitMessage", strings.localData(terminalError ?? "failed")))
        }
    }

    @ViewBuilder private var lastBackup: some View {
        if loadingFailed {
            HStack {
                Text(strings.localData("statusError"))
                Button(strings.text(.retry)) { Task { await loadStatus() } }
            }
        } else if let last = state?.last {
            VStack(alignment: .leading, spacing: 3) {
                Text(strings.localData("last")).font(.subheadline.weight(.medium))
                if last.available, let name = last.backupFileName {
                    Text(verbatim: name).textSelection(.enabled)
                    let date = last.createdAt.map(strings.backupDate) ?? "—"
                    Text(strings.localData("statusSummary", date, last.schemaVersion.map(strings.count) ?? "—",
                                           strings.localData(last.verificationResult == "ok" ? "verified" : "unverified")))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(strings.localData("none")).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("settings-data-last-backup")
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private var backupButton: some View {
        Button(strings.localData("backup")) {
            let panel = NSSavePanel()
            panel.title = strings.localData("backup")
            panel.prompt = strings.localData("save")
            panel.allowedContentTypes = [fileType]
            panel.allowsOtherFileTypes = false
            panel.isExtensionHidden = false
            panel.nameFieldStringValue = state?.suggestedStem ?? strings.text(.appName)
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            createBackup(url, replace: false)
        }
        .accessibilityIdentifier("settings-data-backup")
    }

    private func createBackup(_ url: URL, replace: Bool) {
        begin()
        Task {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                let result = try await LocalDataClient.backup(paths, destination: url, replace: replace)
                if result.cancelled {
                    replacement = url
                    busy = false
                    return
                }
                guard let fileName = result.fileName, !fileName.isEmpty, result.verificationResult == "ok" else {
                    throw LedgerFailure.invalidResponse
                }
                savedFile = fileName
                await loadStatus()
            } catch { issue = LocalRestoreFile.errorKey(error) }
            finish()
        }
    }

    private var restoreButton: some View {
        Button(strings.localData("restore")) {
            guard let url = LocalRestoreFile.choose(strings) else { return }
            begin()
            Task {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                do {
                    preview = try await LocalDataClient.inspect(paths, source: url)
                    busy = false // Keep the parent locked while the review sheet is open.
                } catch {
                    issue = LocalRestoreFile.errorKey(error)
                    finish()
                }
            }
        }
        .accessibilityIdentifier("settings-data-restore")
    }

    private func begin() {
        busy = true
        parentBusy.wrappedValue = true
        issue = nil
        savedFile = nil
    }

    private func finish() {
        busy = false
        parentBusy.wrappedValue = false
    }

    private func loadStatus() async {
        do {
            state = try await LocalDataClient.status(paths)
            loadingFailed = false
        } catch { loadingFailed = true }
    }

    private func discard(_ candidate: LocalRestorePreview) {
        guard !busy else { return }
        busy = true
        Task {
            do { try await LocalDataClient.discard(paths, token: candidate.token) }
            catch { issue = LocalRestoreFile.errorKey(error) }
            preview = nil
            finish()
        }
    }

    private func confirm(_ candidate: LocalRestorePreview, word: String, ack: Bool, chrome: Bool, format: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            do {
                let outcome = try await LocalDataClient.restore(paths, token: candidate.token, confirmation: word,
                                                               acknowledged: ack, chrome: chrome, format: format)
                preview = nil
                if outcome.restartRequired {
                    if let code = outcome.errorCode { terminalError = LocalRestoreFile.errorKey(LedgerFailure.backend(code)) }
                    else { NSApp.terminate(nil) }
                    return
                }
            } catch {
                issue = LocalRestoreFile.errorKey(error)
                try? await LocalDataClient.discard(paths, token: candidate.token)
                preview = nil
            }
            finish()
        }
    }

    private func rebuild() {
        guard !locked else { return }
        begin()
        rebuilt = nil
        rebuilding = true
        Task {
            defer { rebuilding = false; finish() }
            do { rebuilt = try await LocalDataClient.rebuild(paths) }
            catch { issue = LocalRestoreFile.errorKey(error) }
        }
    }
}

enum LocalRestoreFile {
    static var contentType: UTType { UTType(filenameExtension: "nestworthui-backup") ?? .data }

    @MainActor static func choose(_ strings: AppLocalization) -> URL? {
        let panel = NSOpenPanel()
        panel.title = strings.localData("restore")
        panel.prompt = strings.localData("inspect")
        panel.allowedContentTypes = [contentType]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func errorKey(_ error: Error) -> String {
        if let failure = error as? LedgerFieldFailure {
            switch failure.field {
            case "backupDestination": return "destinationChanged"
            case "backupRecoveryFile": return "concurrent"
            case "destination": return "protected"
            default: return "failed"
            }
        }
        guard case LedgerFailure.backend(let code) = error else { return "failed" }
        switch code {
        case "backup_invalid_format", "backup_missing_member", "backup_schema_unsupported": return "formatError"
        case "backup_checksum_failed", "backup_integrity_failed", "backup_business_invariant_failed": return "integrityError"
        case "backup_restore_confirmation_required": return "confirmationError"
        case "not_found": return "expired"
        case "backup_restore_busy", "ledger_in_use", "conflict": return "inUse"
        case "history_origin_missing": return "missingOrigin"
        case "backup_restore_swap_failed", "backup_restore_rollback_failed": return "installError"
        default: return "failed"
        }
    }
}

struct RestoreReview: View {
    let preview: LocalRestorePreview
    let strings: AppLocalization
    let busy: Bool
    var firstRun = false
    let cancel: () -> Void
    let install: (String, Bool, Bool, Bool) -> Void

    @State private var word = ""
    @State private var acknowledged = false
    @State private var chrome = false
    @State private var format = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(strings.localData("review")).font(.title2.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: preview.fileName).font(.headline)
                    Text(strings.backupDate(preview.createdAt)).foregroundStyle(.secondary)
                    Divider()
                    if !firstRun {
                        comparison("current", preview.currentHousehold, preview.currentCurrency,
                                   preview.currentAccounts, preview.currentHoldings, preview.currentActivities)
                    }
                    comparison("candidate", preview.backupHousehold, preview.backupCurrency,
                               preview.backupAccounts, preview.backupHoldings, preview.backupActivities)
                    Divider()
                    ResponsiveFormRows {
                        VStack(alignment: .leading, spacing: 9) {
                            if preview.settingsReadable {
                                Text(strings.localData("include")).font(.headline)
                                Toggle(strings.localData("chrome"), isOn: $chrome)
                                Toggle(strings.localData("format"), isOn: $format)
                            }
                            Text(firstRun ? strings.text(.onboardingRestoreConsequence) : strings.localData("consequence"))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Toggle(firstRun ? strings.text(.onboardingRestoreAck) : strings.localData("ack"), isOn: $acknowledged)
                                .accessibilityIdentifier("settings-restore-ack")
                            LabeledContent(strings.localData("type")) {
                                TextField(strings.localData("type"), text: $word)
                                    .labelsHidden().accessibilityIdentifier("settings-restore-word")
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Button(strings.catalog("catalog.cancel"), action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("settings-restore-cancel")
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(firstRun ? strings.text(.onboardingInstallBackup) : strings.localData("install"),
                       role: firstRun ? nil : .destructive) { install(word, acknowledged, chrome, format) }
                    .disabled(!acknowledged || word.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("RESTORE") != .orderedSame)
                    .accessibilityIdentifier("settings-restore-confirm")
            }
        }
        .disabled(busy)
        .padding(20)
        .frame(minWidth: 330, idealWidth: 460, maxWidth: 510, minHeight: 330, idealHeight: 490, alignment: .topLeading)
    }

    private func comparison(_ key: String, _ household: String?, _ currency: String?,
                            _ accounts: Int, _ holdings: Int, _ activities: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(strings.localData(key)).font(.subheadline.weight(.semibold))
            Text([household ?? "—", currency].compactMap { $0 }.joined(separator: " · "))
            Text(strings.localData("counts", strings.count(accounts), strings.count(holdings), strings.count(activities)))
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
