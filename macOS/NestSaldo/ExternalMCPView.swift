import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BundledSkillPackage: Equatable, Sendable {
    static let filenamePrefix = "nestsaldo-skill-"
    static let filenameSuffix = ".zip"

    let version: String
    let url: URL

    var filename: String { Self.filenamePrefix + version + Self.filenameSuffix }

    static func bundled(in bundle: Bundle = .main) -> Self? {
        guard let resourceURL = bundle.resourceURL else { return nil }
        return locate(in: resourceURL)
    }

    static func locate(in directory: URL, fileManager: FileManager = .default) -> Self? {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        var candidates: [(parts: [Int], package: Self)] = []
        for url in entries {
            guard let version = parsedVersion(from: url.lastPathComponent),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  (values.fileSize ?? 0) > 0,
                  let parts = versionParts(version) else {
                continue
            }
            candidates.append((parts, Self(version: version, url: url)))
        }
        return candidates.max(by: { lhs, rhs in
            for (a, b) in zip(lhs.parts, rhs.parts) where a != b { return a < b }
            return lhs.package.filename < rhs.package.filename
        })?.package
    }

    func export(to destination: URL) throws {
        let data = try Data(contentsOf: url)
        try data.write(to: destination, options: [.atomic])
    }

    static func parsedVersion(from filename: String) -> String? {
        guard filename.hasPrefix(filenamePrefix), filename.hasSuffix(filenameSuffix) else { return nil }
        let start = filename.index(filename.startIndex, offsetBy: filenamePrefix.count)
        let end = filename.index(filename.endIndex, offsetBy: -filenameSuffix.count)
        guard start < end else { return nil }
        let candidate = String(filename[start..<end])
        return versionParts(candidate) == nil ? nil : candidate
    }

    private static func versionParts(_ value: String) -> [Int]? {
        let segments = value.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3 else { return nil }
        var numbers: [Int] = []
        numbers.reserveCapacity(3)
        for segment in segments {
            guard !segment.isEmpty, segment.allSatisfy(\.isASCII), segment.allSatisfy(\.isNumber) else { return nil }
            if segment.count > 1 && segment.first == "0" { return nil }
            guard let number = Int(segment) else { return nil }
            numbers.append(number)
        }
        return numbers
    }
}

enum ExternalMCPConfigFormat: String, CaseIterable, Hashable, Sendable {
    case standardJSON
    case claudeCodeJSON
    case codexTOML

    var labelKey: String {
        switch self {
        case .standardJSON: "format.standard"
        case .claudeCodeJSON: "format.claudeCode"
        case .codexTOML: "format.codex"
        }
    }
}

enum ExternalMCPConfigurationFormatter {
    private struct RawConfiguration: Decodable {
        struct Entry: Decodable {
            let url: String
            let headers: [String: String]
        }
        let mcpServers: [String: Entry]
    }

    private struct ClaudeCodeConfiguration: Encodable {
        struct Entry: Encodable {
            let type: String
            let url: String
            let headers: [String: String]
        }
        let mcpServers: [String: Entry]
    }

    static func format(_ rawJSON: String, as format: ExternalMCPConfigFormat) -> String {
        guard format != .standardJSON,
              let data = rawJSON.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(RawConfiguration.self, from: data),
              let entry = decoded.mcpServers["nestsaldo"] else {
            return rawJSON
        }
        switch format {
        case .standardJSON:
            return rawJSON
        case .claudeCodeJSON:
            let payload = ClaudeCodeConfiguration(
                mcpServers: [
                    "nestsaldo": .init(type: "http", url: entry.url, headers: entry.headers)
                ]
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            guard let encoded = try? encoder.encode(payload),
                  let text = String(data: encoded, encoding: .utf8) else {
                return rawJSON
            }
            return text
        case .codexTOML:
            let headerPairs = entry.headers.keys.sorted().map { key in
                "\(tomlKey(key)) = \"\(escapeTOMLString(entry.headers[key] ?? ""))\""
            }.joined(separator: ", ")
            return """
                [mcp_servers.nestsaldo]
                url = "\(escapeTOMLString(entry.url))"
                http_headers = { \(headerPairs) }
                """
        }
    }

    private static func tomlKey(_ key: String) -> String {
        let bare = !key.isEmpty && key.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
                || (scalar.value >= 0x30 && scalar.value <= 0x39)
                || scalar == "_" || scalar == "-"
        }
        return bare ? key : "\"\(escapeTOMLString(key))\""
    }

    private static func escapeTOMLString(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.count)
        for ch in value {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.append(ch)
            }
        }
        return out
    }
}

struct SettingsMCPView: View {
    let paths: LedgerPaths
    let strings: AppLocalization
    @Environment(\.settingsInteractionBusy) private var parentBusy
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.themePalette) private var palette
    @State private var status: ExternalMCPStatus?
    @State private var operations: [ExternalMCPOperation]?
    @State private var statusFailed = false
    @State private var operationsFailed = false
    @State private var actionError: String?
    @State private var confirmedAction: Confirmation?
    @State private var expanded = false
    @State private var configuration: String?
    @State private var configFormat: ExternalMCPConfigFormat = .standardJSON
    @State private var copied = false
    @State private var exportedSkillFile: String?
    @State private var skillExportError = false
    @State private var busy = false
    @State private var generation = 0
    @State private var visible = false

    private let bundledSkill = BundledSkillPackage.bundled()

    private enum Confirmation: String, Identifiable {
        case write, revoke, regenerate
        var id: Self { self }
    }
    private func t(_ key: String) -> String { strings.catalog("catalog.mcp." + key) }
    private func tf(_ key: String, _ arg: String) -> String { strings.catalog("catalog.mcp." + key, arg) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(t("description"))
                .font(.callout)
                .foregroundStyle(.secondary)
            if statusFailed {
                InlineErrorBanner(message: t("loadFailed"), retryTitle: strings.text(.retry)) { generation += 1 }
            } else if let status {
                serviceAndAuthorizationPanel(status)
                configurationPanel(status)
                if let actionError {
                    InlineErrorBanner(message: t(actionError)).accessibilityIdentifier("mcp-action-error")
                }
            } else {
                ProgressView(t("loading"))
            }
            skillPanel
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
        .alert(alertTitle, isPresented: Binding(get: { confirmedAction != nil }, set: { if !$0 { confirmedAction = nil } }),
               presenting: confirmedAction) { confirmation in
            Button(t("cancel"), role: .cancel) { confirmedAction = nil }
            switch confirmation {
            case .write:
                Button(t("allowWrite")) { manage(.permission(.readWrite)) }
            case .revoke:
                Button(t("revoke"), role: .destructive) { manage(.revoke) }
            case .regenerate:
                Button(t("regenerate"), role: .destructive) {
                    if let status { manage(.issue(status.mode)) }
                }
            }
        } message: { confirmation in
            switch confirmation {
            case .write: Text(t("writeConfirmation"))
            case .revoke: Text(t("revokeHelp"))
            case .regenerate: Text(t("regenerateHelp"))
            }
        }
    }

    private var alertTitle: String {
        switch confirmedAction {
        case .write: t("allowWrite")
        case .revoke: t("revoke")
        case .regenerate: t("regenerate")
        case nil: ""
        }
    }

    private func serviceAndAuthorizationPanel(_ status: ExternalMCPStatus) -> some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    Toggle(t("service"), isOn: Binding(get: { self.status?.enabled ?? status.enabled },
                                                      set: { manage(.service($0)) }))
                        .toggleStyle(.switch)
                        .font(.headline)
                        .accessibilityIdentifier("mcp-service")
                    Spacer(minLength: 8)
                    StatusBadge(label: t(status.running ? "running" : "stopped"),
                                symbol: status.running ? "circle.fill" : "circle",
                                tone: status.running ? .success : .neutral)
                        .accessibilityIdentifier("mcp-status")
                }
                if let error = status.error {
                    InlineErrorBanner(message: t(errorKey(error)))
                }
                if status.enabled && !status.running {
                    Button(strings.text(.retry)) { manage(.service(true)) }
                }
                Divider().opacity(0.6)
                Text(t("authorization")).font(.headline)
                if status.authorized {
                    ResponsiveFormRows {
                        FormPickerRow(title: t("permission"),
                                      selection: Binding(get: { self.status?.mode ?? status.mode }, set: { mode in
                                          guard mode != self.status?.mode else { return }
                                          if mode == .readWrite { confirmedAction = .write }
                                          else { manage(.permission(.readOnly)) }
                                      }),
                                      options: [ExternalMCPAccess.readOnly, .readWrite],
                                      accessibilityID: "mcp-permission") {
                            t($0 == .readOnly ? "readOnly" : "readWrite")
                        }
                    }
                    Text(t(status.mode == .readOnly ? "readHelp" : "writeHelp"))
                        .font(.callout).foregroundStyle(.secondary)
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

    private func configurationPanel(_ status: ExternalMCPStatus) -> some View {
        let rendered = configuration.map { ExternalMCPConfigurationFormatter.format($0, as: configFormat) }
        return SectionPanel {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    FullWidthDisclosureHeader(isExpanded: Binding(
                        get: { expanded },
                        set: { next in
                            if next {
                                expanded = true
                                if status.configurationAvailable { reveal() }
                            } else {
                                hideConfiguration()
                            }
                        }
                    ), accessibilityID: "mcp-configuration") {
                        Text(t("connectionLabel")).font(.headline)
                    }

                    if expanded, let rendered {
                        let title = t(copied ? "copied" : "copy")
                        Button {
                            let pasteboard = NSPasteboard.general
                            pasteboard.clearContents()
                            copied = pasteboard.setString(rendered, forType: .string)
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
                    if let rendered {
                        ResponsiveFormRows {
                            FormPickerRow(title: t("configurationFormat"),
                                          selection: $configFormat,
                                          options: ExternalMCPConfigFormat.allCases,
                                          accessibilityID: "mcp-configuration-format") {
                                t($0.labelKey)
                            }
                        }
                        .onChange(of: configFormat) { _, _ in
                            copied = false
                        }
                        ScrollView(.horizontal) {
                            Text(rendered)
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                                .fixedSize(horizontal: true, vertical: true)
                                .privacySensitive()
                                .accessibilityIdentifier("mcp-configuration-json")
                                .padding(12)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.insetSurface, in: .rect(cornerRadius: 8))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(palette.panelBorder, lineWidth: palette.increasedContrast ? 1 : 0.5)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        .help(t("secretHelp"))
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

    private struct PollKey: Equatable {
        let generation: Int
        let foreground: Bool
    }

    private var skillPanel: some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Text(t("skillTitle")).font(.headline)
                    Spacer(minLength: 8)
                    if let bundledSkill {
                        StatusBadge(label: "v" + bundledSkill.version, symbol: "shippingbox", tone: .neutral)
                            .accessibilityIdentifier("mcp-skill-version")
                    }
                }
                Text(t("skillDescription"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let bundledSkill {
                    HStack(spacing: 10) {
                        Button(t("exportSkill")) { exportSkill(bundledSkill) }
                            .accessibilityIdentifier("mcp-export-skill")
                            .disabled(busy)
                        if let exportedSkillFile {
                            StatusBadge(label: tf("skillExported", exportedSkillFile),
                                        symbol: "checkmark.circle", tone: .success)
                                .accessibilityIdentifier("mcp-skill-exported")
                        }
                    }
                } else {
                    Text(t("skillUnavailable"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("mcp-skill-unavailable")
                }
                if skillExportError {
                    InlineErrorBanner(message: t("skillExportFailed"))
                        .accessibilityIdentifier("mcp-skill-export-error")
                }
            }
        }
    }

    private func exportSkill(_ package: BundledSkillPackage) {
        skillExportError = false
        exportedSkillFile = nil
        let panel = NSSavePanel()
        panel.title = t("exportSkill")
        panel.prompt = t("exportSkillSave")
        panel.allowedContentTypes = [.zip]
        panel.allowsOtherFileTypes = false
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = package.filename
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let accessed = destination.startAccessingSecurityScopedResource()
        defer { if accessed { destination.stopAccessingSecurityScopedResource() } }
        do {
            try package.export(to: destination)
            exportedSkillFile = destination.lastPathComponent
        } catch {
            skillExportError = true
        }
    }

    private var activityPanel: some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 9) {
                Text(t("recent")).font(.headline)
                if operationsFailed {
                    InlineErrorBanner(message: t("operationsFailed"), retryTitle: strings.text(.retry)) {
                        generation += 1
                    }
                } else if let operations {
                    if operations.isEmpty {
                        PanelEmptyState(title: t("noOperations"), symbol: "terminal", minHeight: 68)
                            .accessibilityIdentifier("mcp-no-operations")
                    } else {
                        VStack(spacing: 0) {
                            AlternatingRows(operations) { operation in
                                let statusKey = knownOperationStatus(operation.status)
                                let tone: ProductTone = switch statusKey {
                                case "succeeded": .success
                                case "failed": .loss
                                case "pending": .warning
                                default: .neutral
                                }
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(operation.tool).font(.callout.monospaced())
                                        Text(receiptTime(operation.createdAt))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 8)
                                    StatusBadge(label: t("operationStatus." + statusKey),
                                                symbol: statusKey == "succeeded" ? "checkmark.circle" : statusKey == "failed" ? "exclamationmark.circle" : "clock",
                                                tone: tone)
                                        .font(.caption)
                                }
                                .padding(.vertical, 3)
                                .help(operation.id)
                                .contextMenu {
                                    Button(t("copy")) {
                                        let board = NSPasteboard.general
                                        board.clearContents()
                                        board.setString(operation.id, forType: .string)
                                    }
                                }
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

// The observer never requests connection credentials. Hidden pages load fresh
// data on entry, so only visible ledger pages need a revision check.
struct ExternalMCPChanges: ViewModifier {
    let paths: LedgerPaths?
    let observing: Bool
    let observingReports: Bool
    let center: LedgerInvalidationCenter
    @Environment(\.scenePhase) private var scenePhase
    @State private var ledgerObserver = LedgerRevisionObserver()
    @State private var reportObserver = ReportRevisionObserver()

    @MainActor
    final class LedgerRevisionObserver {
        private(set) var paths: LedgerPaths?
        private var lastRevision: UInt64 = 0

        func select(_ paths: LedgerPaths?) {
            guard self.paths != paths else { return }
            self.paths = paths
            lastRevision = 0
        }

        // The session counter also advances for committed market data, even with MCP off.
        func poll(_ paths: LedgerPaths,
                  read: @MainActor (LedgerPaths) async throws -> UInt64 = ExternalMCPClient.revision) async -> LedgerInvalidation? {
            guard !Task.isCancelled, self.paths == paths,
                  let revision = try? await read(paths),
                  !Task.isCancelled, self.paths == paths, revision != lastRevision else { return nil }
            lastRevision = revision
            return LedgerInvalidation(paths: paths, revision: revision, scope: .all)
        }
    }

    struct ReportRevisionObserver {
        private var lastRevision: UInt64?

        mutating func observe(_ revision: UInt64, paths: LedgerPaths) -> LedgerInvalidation? {
            // Publication can fall between the initial list read and the first successful poll.
            guard lastRevision != revision else { return nil }
            lastRevision = revision
            return LedgerInvalidation(paths: paths, revision: revision, scope: .reportArchive)
        }
    }

    private struct Observation: Equatable {
        let paths: LedgerPaths?
        let active: Bool
        let reports: Bool
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: paths) { reportObserver = ReportRevisionObserver() }
            .onChange(of: observingReports) { _, active in
                if !active { reportObserver = ReportRevisionObserver() }
            }
            .task(id: Observation(paths: paths, active: observing && scenePhase == .active, reports: observingReports)) {
                guard !Task.isCancelled else { return }
                ledgerObserver.select(paths)
                guard let paths, observing, scenePhase == .active else { return }
                while !Task.isCancelled {
                    if let event = await ledgerObserver.poll(paths) { center.send(event) }
                    if observingReports { await refreshReportRevision(paths) }
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                }
            }
    }

    private func refreshReportRevision(_ paths: LedgerPaths) async {
        guard !Task.isCancelled, let revision = try? await WealthReportsClient.revision(paths),
              !Task.isCancelled, ledgerObserver.paths == paths else { return }
        if let event = reportObserver.observe(revision, paths: paths) {
            center.send(event)
        }
    }
}
