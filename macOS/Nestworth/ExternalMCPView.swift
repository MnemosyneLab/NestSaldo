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
    @State private var confirmedAction: Confirmation?
    @State private var expanded = false
    @State private var configuration: String?
    @State private var copied = false
    @State private var busy = false
    @State private var generation = 0
    @State private var visible = false

    private enum Confirmation: String, Identifiable {
        case write, revoke, regenerate
        var id: Self { self }
    }
    private func t(_ key: String) -> String { strings.catalog("catalog.mcp." + key) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(title: t("title"), subtitle: t("description")) {}
            if statusFailed {
                Label(t("loadFailed"), systemImage: "exclamationmark.triangle")
                Button(strings.text(.retry)) { generation += 1 }
            } else if let status {
                authorizationPanel(status)
                servicePanel(status)
                configurationPanel(status)
                if let actionError {
                    Text(t(actionError)).foregroundStyle(.red).accessibilityIdentifier("mcp-action-error")
                }
            } else {
                ProgressView(t("loading"))
            }
            activityPanel
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { visible = true }
        .onDisappear {
            visible = false
            hideConfiguration()
            confirmedAction = nil
            if busy { parentBusy.wrappedValue = false }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { hideConfiguration() }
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
                      primaryButton: .default(Text(t("allowWrite"))) { manage(.permission(.readWrite)) },
                      secondaryButton: .cancel(Text(t("cancel"))))
            case .revoke:
                Alert(title: Text(t("revoke")), message: Text(t("revokeHelp")),
                      primaryButton: .destructive(Text(t("revoke"))) { manage(.revoke) },
                      secondaryButton: .cancel(Text(t("cancel"))))
            case .regenerate:
                Alert(title: Text(t("regenerate")), message: Text(t("regenerateHelp")),
                      primaryButton: .destructive(Text(t("regenerate"))) {
                          if let status { manage(.issue(status.mode)) }
                      }, secondaryButton: .cancel(Text(t("cancel"))))
            }
        }
    }

    private struct PollKey: Equatable {
        let generation: Int
        let foreground: Bool
    }

    private func authorizationPanel(_ status: ExternalMCPStatus) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                Text(t("authorization")).font(.headline)
                if status.authorized {
                    Picker(t("permission"), selection: Binding(get: { self.status?.mode ?? status.mode }, set: { mode in
                        guard mode != self.status?.mode else { return }
                        if mode == .readWrite { confirmedAction = .write }
                        else { manage(.permission(.readOnly)) }
                    })) {
                        Text(t("readOnly")).tag(ExternalMCPAccess.readOnly)
                        Text(t("readWrite")).tag(ExternalMCPAccess.readWrite)
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("mcp-permission")
                    Text(t(status.mode == .readOnly ? "readHelp" : "writeHelp")).foregroundStyle(.secondary)
                    Text(t("permissionKeepsToken")).font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button(t("regenerate")) { confirmedAction = .regenerate }
                            .accessibilityIdentifier("mcp-regenerate-authorization")
                        Button(t("revoke"), role: .destructive) { confirmedAction = .revoke }
                            .accessibilityIdentifier("mcp-revoke-authorization")
                    }
                } else {
                    Text(t("noAuthorization")).foregroundStyle(.secondary)
                    Button(t("createAuthorization")) { manage(.issue(.readOnly)) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("mcp-create-authorization")
                }
            }
        }
        .disabled(busy)
    }

    private func servicePanel(_ status: ExternalMCPStatus) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(t("service"), isOn: Binding(get: { self.status?.enabled ?? status.enabled },
                                                  set: { manage(.service($0)) }))
                    .toggleStyle(.switch)
                    .font(.headline)
                    .accessibilityIdentifier("mcp-service")
                StatusBadge(label: t(status.running ? "running" : "stopped"),
                            symbol: status.running ? "circle.fill" : "circle",
                            tone: status.running ? .success : .neutral)
                    .accessibilityIdentifier("mcp-status")
                if let error = status.error {
                    Text(t(errorKey(error))).foregroundStyle(.red)
                }
                if status.enabled && !status.running {
                    Button(strings.text(.retry)) { manage(.service(true)) }
                }
                if status.running {
                    Text(t(status.authorized ? "keepOpen" : "serviceWithoutAuthorization"))
                        .font(.callout).foregroundStyle(.secondary)
                } else if status.configurationAvailable {
                    Text(t("serviceKeepsToken")).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .disabled(busy)
    }

    private func configurationPanel(_ status: ExternalMCPStatus) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Button {
                        if expanded {
                            hideConfiguration()
                        } else {
                            expanded = true
                            if status.configurationAvailable { reveal() }
                        }
                    } label: {
                        Label {
                            Text(t("connectionLabel")).font(.headline)
                        } icon: {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 12)
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(t(expanded ? "configurationExpanded" : "configurationCollapsed"))
                    .accessibilityIdentifier("mcp-configuration")

                    if expanded, let configuration {
                        let title = t(copied ? "copied" : "copy")
                        Button {
                            let pasteboard = NSPasteboard.general
                            pasteboard.clearContents()
                            copied = pasteboard.setString(configuration, forType: .string)
                            actionError = copied ? nil : "copyFailed"
                        } label: {
                            Label(title, systemImage: copied ? "checkmark" : "document.on.document")
                                .labelStyle(.iconOnly)
                                .frame(minWidth: 18)
                        }
                        .buttonStyle(.bordered)
                        .help(title)
                        .accessibilityLabel(title)
                        .accessibilityIdentifier("mcp-copy")
                        .disabled(busy)
                    }
                }
                if expanded {
                    if let configuration {
                        ScrollView(.horizontal) {
                            Text(configuration)
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                                .fixedSize(horizontal: true, vertical: true)
                                .privacySensitive()
                                .accessibilityIdentifier("mcp-configuration-json")
                                .padding(12)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                        Text(t("secretHelp")).font(.callout).foregroundStyle(.secondary)
                    } else if !status.configurationAvailable {
                        Text(t(status.authorized ? "configurationNeedsStart" : "configurationNeedsAuthorization"))
                            .foregroundStyle(.secondary)
                    } else if busy {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(strings.text(.retry), action: reveal)
                    }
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
            if (status?.authorized == true && !latest.authorized) || latest.instanceId != status?.instanceId {
                hideConfiguration()
            }
            status = latest
            statusFailed = false
        } catch {
            guard !Task.isCancelled, !busy else { return }
            statusFailed = true
            hideConfiguration()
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

    private func manage(_ change: ExternalMCPClient.Change) {
        run {
            let latest = try await ExternalMCPClient.manage(paths, change)
            guard visible else { return }
            switch change {
            case .issue, .revoke: hideConfiguration()
            case .service, .permission: break
            }
            let becameAvailable = latest.configurationAvailable && status?.configurationAvailable != true
            status = latest
            statusFailed = false
            if expanded && becameAvailable {
                let value = try await ExternalMCPClient.connection(paths)
                if visible && expanded { configuration = value }
            }
        }
    }

    private func hideConfiguration() {
        expanded = false
        configuration = nil
        copied = false
    }

    private func reveal() {
        run {
            let value = try await ExternalMCPClient.connection(paths)
            if visible && expanded { configuration = value }
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        parentBusy.wrappedValue = true
        actionError = nil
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
