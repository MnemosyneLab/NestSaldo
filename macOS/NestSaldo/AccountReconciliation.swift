import SwiftUI

extension AppLocalization {
    func reconciliation(_ key: String, _ arguments: String...) -> String {
        let template = account("reconcile." + key)
        return arguments.isEmpty ? template : String(format: template, locale: locale, arguments: arguments)
    }
}

struct AccountReconciliationPanel: View {
    let paths: LedgerPaths
    let record: LedgerAccountRecord
    private var account: LedgerAccount { record.account }
    let options: AccountFormContext
    let revision: Int
    let strings: AppLocalization
    let didChange: () -> Void
    let openWorkspace: (String, String?) -> Void
    var fillHeight = false

    @State private var summary: ReconciliationSummary?
    @State private var failed = false
    @State private var showing = false
    @State private var refresh = 0
    @State private var selections: [String: String] = [:]

    var body: some View {
        SectionPanel(style: .prominent, fillHeight: fillHeight) {
            VStack(alignment: .leading, spacing: 10) {
                Text(strings.reconciliation("title"))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                if let summary {
                    VStack(alignment: .leading, spacing: 6) {
                        let completed = summary.last?.completedAt.map(strings.accountDate)
                            ?? strings.reconciliation("never")
                        LabeledContent(strings.reconciliation("lastSuccess"), value: completed)
                            .font(.callout)
                        if let current = summary.sessions.first(where: { $0.status != "completed" }), !account.archived {
                            StatusBadge(label: strings.reconciliation("status." + current.status),
                                        symbol: "arrow.trianglehead.2.clockwise",
                                        tone: current.status == "paused" ? .warning : .neutral)
                                .font(.caption.weight(.medium))
                        }
                        if summary.last?.account(account.id)?.recheckRequired == true {
                            StatusBadge(label: strings.reconciliation("recheck"), symbol: "clock.badge.exclamationmark", tone: .warning)
                                .font(.caption.weight(.medium))
                        }
                        if summary.last?.account(account.id)?.inventoryCoverageGap == true {
                            StatusBadge(label: strings.reconciliation("coverage"), symbol: "exclamationmark.circle", tone: .warning)
                                .font(.caption.weight(.medium))
                        }
                    }
                    HStack(spacing: 10) {
                        if !account.archived || !summary.sessions.isEmpty {
                            let hasActive = summary.sessions.contains(where: { $0.status != "completed" }) && !account.archived
                            Button(strings.reconciliation(account.archived ? "history" : (hasActive ? "resume" : "open")),
                                   systemImage: "checklist") { showing = true }
                                .accessibilityIdentifier("account-reconciliation-open")
                        }
                        if !summary.sessions.isEmpty {
                            Button(strings.checks("openWorkspace"), systemImage: "arrow.up.right") {
                                openWorkspace(account.id, summary.sessions.first(where: { $0.status != "completed" })?.id)
                            }
                            .buttonStyle(.link)
                            .controlSize(.small)
                            .accessibilityIdentifier("account-reconciliation-workspace")
                        }
                    }
                } else if failed {
                    InlineErrorBanner(message: strings.account("tools.error"), retryTitle: strings.text(.retry)) {
                        refresh += 1
                    }
                } else {
                    PanelLoadingState(title: strings.text(.ledgerLoading), minHeight: 48)
                }
            }
        }
        .accessibilityIdentifier("account-reconciliation")
        .task(id: [account.id, String(revision), String(refresh)]) { await load() }
        .sheet(isPresented: $showing) {
            ReconciliationWorkbench(paths: paths, options: options, strings: strings,
                                    scopedRecord: record, preferredAccount: account.id, selections: $selections) {
                refresh += 1
                didChange()
            }
        }
    }

    private func load() async {
        failed = false
        do {
            let result: ReconciliationSummary = try await AccountService.call(paths, .reconciliation, "list",
                                                                              AccountService.ID(id: account.id))
            guard !Task.isCancelled else { return }
            summary = result
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
        }
    }
}
