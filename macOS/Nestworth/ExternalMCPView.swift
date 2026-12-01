import AppKit
import SwiftUI

struct SettingsMCPView: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    @Environment(\.settingsInteractionBusy) private var parentBusy
    @Environment(\.scenePhase) private var scenePhase
    @State private var status: ExternalMCPStatus?
    @State private var operations: [ExternalMCPOperation]?
    @State private var statusFailed = false
    @State private var operationsFailed = false
    @State private var actionError: String?
    @State private var selected: ExternalMCPAccess?
    @State private var confirmedAction: Confirmation?
    @State private var configuration: String?
    @State private var copied = false
    @State private var busy = false
    @State private var generation = 0
    @State private var visible = false

    private enum Confirmation: String, Identifiable {
        case write, disable, replaceCredential
        var id: Self { self }
    }
    private func t(_ key: String) -> String { strings.catalog("catalog.mcp." + key) }
    private var mode: ExternalMCPAccess { selected ?? status?.mode ?? .readOnly }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(title: t("title"), subtitle: t("description")) {}
            if statusFailed {
                Label(t("loadFailed"), systemImage: "exclamationmark.triangle")
                Button(strings.text(.retry)) { generation += 1 }
            } else if let status {
                connectionPanel(status)
                permissionsPanel(status)
                if let configuration, status.running { configurationPanel(configuration) }
                if let actionError {
                    Text(t(actionError)).foregroundStyle(.red).accessibilityIdentifier("mcp-action-error")
                }
            } else {
                ProgressView(t("loading"))
            }
            activityPanel
        }
        .frame(maxWidth: 850, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { visible = true }
        .onDisappear {
            visible = false
            configuration = nil
            copied = false
            confirmedAction = nil
            if busy { parentBusy.wrappedValue = false }
        }
        .task(id: PollKey(generation: generation, foreground: scenePhase == .active)) {
            guard scenePhase == .active else { return }
            repeat {
                if !busy { await refresh() }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            } while !Task.isCancelled
        }
        .alert(item: $confirmedAction) { confirmation in
            switch confirmation {
            case .write:
                Alert(title: Text(t("allowWrite")), message: Text(t("writeConfirmation")),
                      primaryButton: .default(Text(t("allowWrite"))) { configure(.readWrite) },
                      secondaryButton: .cancel(Text(t("cancel"))))
            case .disable:
                Alert(title: Text(t("disable")), message: Text(t("disableHelp")),
                      primaryButton: .destructive(Text(t("disable"))) { configure(nil) },
                      secondaryButton: .cancel(Text(t("cancel"))))
            case .replaceCredential:
                Alert(title: Text(t("apply")), message: Text(t("permissionChangeHelp")),
                      primaryButton: .default(Text(t("apply"))) { configure(.readOnly) },
                      secondaryButton: .cancel(Text(t("cancel"))))
            }
        }
    }

    private struct PollKey: Equatable {
        let generation: Int
        let foreground: Bool
    }

    private func connectionPanel(_ status: ExternalMCPStatus) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                Text(t("localConnection")).font(.headline)
                StatusBadge(label: t(status.running ? "running" : "stopped"),
                            symbol: status.running ? "circle.fill" : "circle",
                            tone: status.running ? .success : .neutral)
                    .accessibilityIdentifier("mcp-status")
                if let error = status.error {
                    Text(t(errorKey(error))).foregroundStyle(.red)
                }
                if status.running {
                    LabeledContent(t("endpoint")) {
                        Text(status.endpoint).font(.callout.monospaced()).textSelection(.enabled)
                            .accessibilityIdentifier("mcp-endpoint")
                    }
                    DisclosureGroup(t("connectionDetails")) {
                        LabeledContent(t("instance")) {
                            Text(status.instanceId).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    if configuration == nil {
                        Button(t("showConnection"), action: reveal)
                            .accessibilityIdentifier("mcp-show")
                    }
                    Text(t("keepOpen")).font(.callout).foregroundStyle(.secondary)
                    Button(t("disable")) { confirmedAction = .disable }
                        .accessibilityIdentifier("mcp-disable")
                }
            }
        }
        .disabled(busy)
    }

    private func permissionsPanel(_ status: ExternalMCPStatus) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                Picker(t("permission"), selection: Binding(get: { mode }, set: { selected = $0 })) {
                    Text(t("readOnly")).tag(ExternalMCPAccess.readOnly)
                    Text(t("readWrite")).tag(ExternalMCPAccess.readWrite)
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("mcp-permission")
                Text(t(mode == .readOnly ? "readHelp" : "writeHelp")).foregroundStyle(.secondary)
                if !status.running || mode != status.mode {
                    if status.running { Text(t("permissionChangeHelp")).font(.callout).foregroundStyle(.secondary) }
                    Button(t(status.running ? "apply" : "enable")) {
                        if mode == .readWrite { confirmedAction = .write }
                        else if status.running { confirmedAction = .replaceCredential }
                        else { configure(.readOnly) }
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("mcp-enable-apply")
                }
            }
        }
        .disabled(busy)
    }

    private func configurationPanel(_ json: String) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                Text(t("connectionLabel")).font(.headline)
                Text(json).font(.caption.monospaced()).textSelection(.enabled)
                    .privacySensitive()
                Text(t("secretHelp")).font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button(t(copied ? "copied" : "copy")) {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        copied = pasteboard.setString(json, forType: .string)
                        actionError = copied ? nil : "copyFailed"
                    }
                    .accessibilityIdentifier("mcp-copy")
                    Button(t("hide")) { configuration = nil; copied = false }
                        .accessibilityIdentifier("mcp-hide")
                }
            }
        }
    }

    private var activityPanel: some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 9) {
                Text(t("recent")).font(.headline)
                if operationsFailed {
                    Text(t("operationsFailed")).foregroundStyle(.secondary)
                    Button(strings.text(.retry)) { generation += 1 }
                } else if let operations {
                    if operations.isEmpty {
                        Text(t("noOperations")).foregroundStyle(.secondary).accessibilityIdentifier("mcp-no-operations")
                    } else {
                        ForEach(operations) { operation in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(operation.tool).font(.callout.monospaced())
                                    Spacer()
                                    Text(t("operationStatus." + knownOperationStatus(operation.status))).font(.callout)
                                }
                                Text(receiptTime(operation.createdAt) + " · " + operation.id)
                                    .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                    }
                } else { ProgressView().controlSize(.small) }
            }
        }
    }

    private func receiptTime(_ value: String) -> String {
        let date = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
        return date.map(strings.timestamp) ?? value
    }

    private func errorKey(_ code: String) -> String {
        switch code {
        case "configuration_unavailable", "invalid_configuration", "port_unavailable", "database_unavailable", "server_stopped":
            "errors." + code
        default: "loadFailed"
        }
    }

    private func knownOperationStatus(_ value: String) -> String {
        switch value {
        case "succeeded", "failed", "pending": value
        default: "unknown"
        }
    }

    private func refresh() async {
        do {
            let latest = try await ExternalMCPClient.status(paths)
            guard !Task.isCancelled, !busy else { return }
            if !latest.running || latest.mode != status?.mode || latest.instanceId != status?.instanceId {
                configuration = nil
                copied = false
            }
            status = latest
            statusFailed = false
        } catch {
            guard !Task.isCancelled, !busy else { return }
            statusFailed = true
            configuration = nil
            copied = false
        }
        do {
            let recent = try await ExternalMCPClient.recent(paths)
            guard !Task.isCancelled, !busy else { return }
            operations = recent
            operationsFailed = false
        } catch {
            if !Task.isCancelled && !busy { operationsFailed = true }
        }
    }

    private func configure(_ access: ExternalMCPAccess?) {
        run {
            let latest = try await ExternalMCPClient.configure(paths, access: access)
            if visible {
                status = latest
                statusFailed = false
                selected = nil
            }
        }
    }

    private func reveal() {
        run {
            let value = try await ExternalMCPClient.connection(paths)
            if visible { configuration = value }
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        parentBusy.wrappedValue = true
        actionError = nil
        configuration = nil
        copied = false
        generation += 1
        Task { @MainActor in
            defer {
                busy = false
                if visible {
                    parentBusy.wrappedValue = false
                    generation += 1
                }
            }
            do { try await action() }
            catch { if visible { actionError = "actionFailed" } }
        }
    }
}

extension Notification.Name {
    static let externalMCPLedgerChanged = Notification.Name("Nestworth.ExternalMCPLedgerChanged")
}

// The observer never requests connection credentials. Hidden pages load fresh
// data on entry, so only visible ledger pages need a revision check.
struct ExternalMCPChanges: ViewModifier {
    let paths: LedgerPaths?
    let observing: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var lastRevision: UInt64 = 0

    private struct Observation: Equatable {
        let paths: LedgerPaths?
        let active: Bool
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: paths) { lastRevision = 0 }
            .task(id: Observation(paths: paths, active: observing && scenePhase == .active)) {
                guard let paths, observing, scenePhase == .active else { return }
                await refreshRevision(paths)
                guard !Task.isCancelled, let status = try? await ExternalMCPClient.status(paths),
                      status.running else { return }
                repeat {
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    await refreshRevision(paths)
                } while !Task.isCancelled
            }
    }

    private func refreshRevision(_ paths: LedgerPaths) async {
        if let revision = try? await ExternalMCPClient.revision(paths), !Task.isCancelled,
           lastRevision != revision {
            lastRevision = revision
            NotificationCenter.default.post(name: .externalMCPLedgerChanged, object: nil)
        }
    }
}
