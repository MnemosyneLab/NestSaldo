import SwiftUI

struct LedgerReversalReview: View {
    let paths: LedgerPaths
    let activityID: String
    let strings: AppLocalization
    let options: LedgerFormContext?
    let completed: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @AccessibilityFocusState private var errorFocused: Bool
    @State private var plan: LedgerPlan?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        EditorSheet(title: strings.ledger("undo.title"), issueField: error != nil ? "error" : nil,
                    busy: busy, dismissLocked: true, preferredWidth: 480, scrollHeight: 360) {
            VStack(alignment: .leading, spacing: 12) {
                Label(strings.ledger("undo.detail"), systemImage: "arrow.uturn.backward.circle")
                    .foregroundStyle(.secondary)
                if let plan {
                    SectionPanel(style: .inset) {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array((plan.preview.review ?? []).enumerated()), id: \.offset) { _, change in
                                let label = options?.disambiguatedAccount(change.accountId, fallback: change.accountName) ?? change.accountName
                                let beforeText = change.currency.map { MoneyText.audit(Money(amount: change.before, currency: $0), strings: strings) }
                                    ?? MoneyText.quantity(change.before, strings: strings)
                                let afterText = change.currency.map { MoneyText.audit(Money(amount: change.after, currency: $0), strings: strings) }
                                    ?? MoneyText.quantity(change.after, strings: strings)
                                LabeledContent(label) {
                                    Text(strings.ledger("change", beforeText, afterText))
                                        .font(.financialAmount(.body))
                                }
                            }
                        }
                    }
                } else if busy {
                    PanelLoadingState(title: strings.text(.ledgerLoading))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } banner: {
            if let error {
                FormIssueBanner(message: error, id: "ledger-undo-error", focus: $errorFocused)
            }
        } footer: {
            HStack {
                Button(strings.catalog("catalog.cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if let plan {
                    Button(strings.ledger("undo.confirm"), role: .destructive) { confirm(plan) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("ledger-undo-confirm")
                } else if error != nil {
                    Button(strings.text(.retry)) { Task { await load() } }
                }
            }
            .disabled(busy)
        }
        .task { await load() }
    }

    private func load() async {
        busy = true
        defer { busy = false }
        error = nil
        do { plan = try await LedgerClient.preview(paths, operation: "undo", activityID: activityID) }
        catch { self.error = strings.ledger("entry.previewError") }
    }

    private func confirm(_ plan: LedgerPlan) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let result = try await LedgerClient.confirm(paths, planID: plan.planId)
                completed(result.activity.id)
            } catch LedgerFailure.backend("stale_preview") {
                self.plan = nil
                error = strings.ledger("entry.stale")
            } catch let failure as LedgerFieldFailure where failure.code == "not_found" && failure.field == "planId" {
                self.plan = nil
                error = strings.ledger("entry.stale")
            } catch {
                self.error = strings.ledger("entry.confirmError")
            }
        }
    }

    private func cancel() {
        guard !busy else { return }
        busy = true
        Task {
            if let plan { try? await LedgerClient.discard(paths, planID: plan.planId) }
            dismiss()
        }
    }
}
