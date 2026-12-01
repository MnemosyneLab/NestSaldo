import SwiftUI

struct AccountCatalogDemo: View {
    let strings: AppLocalization

    private struct Draft: Equatable {
        var name = ""
        var entityID: String?
        var amount = ""
        var currency = "CNY"
        var dates: LedgerDayRange?
    }

    private struct Review: Identifiable {
        let id = UUID()
        let name: String
        let entity: EntitySearchOption
        let amount: String
        let currency: String
        let dates: LedgerDayRange?
    }

    private enum Submission {
        case ready, inProgress, failed
    }

    @State private var draft = Draft()
    @State private var review: Review?
    @State private var submission = Submission.ready
    @State private var checked = false
    @State private var discard = false
    @State private var simulateFailure = true
    @State private var saved: Review?
    @FocusState private var nameFocused: Bool
    @FocusState private var amountFocused: Bool

    private let amountRules = DecimalDraftRules(allowsNegative: true, integerDigits: 24, fractionDigits: 8)
    private let dates = LedgerCalendar(timeZone: TimeZone(identifier: "Asia/Singapore") ?? .gmt)

    private var accounts: [EntitySearchOption] {
        [
            EntitySearchOption(id: "broker-a", title: "Savings", detail: "Broker A · CNY"),
            EntitySearchOption(id: "bank-b", title: "Savings", detail: "Bank B · USD"),
            EntitySearchOption(id: "international", title: "跨境储蓄口座 · International reserve 🌏", detail: "Bank C · JPY"),
            EntitySearchOption(id: "archived", title: "Savings archive", detail: "Bank D · CNY",
                               disabledReason: strings.catalog("catalog.accountArchived")),
        ]
    }

    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LabeledContent(strings.text(.previewAccountName)) {
                TextField(strings.text(.previewAccountPrompt), text: $draft.name)
                    .labelsHidden()
                    .accessibilityLabel(strings.text(.previewAccountName))
                    .accessibilityIdentifier("catalog-account-name")
                    .focused($nameFocused)
            }
            if checked, name.isEmpty {
                fieldError(id: "catalog-account-name-error")
            }

            LabeledContent(strings.catalog("catalog.accountEntity")) {
                EntitySearchPicker(title: strings.catalog("catalog.accountEntity"), options: accounts,
                                   selection: $draft.entityID, strings: strings, accessibilityID: "catalog-account-entity")
            }
            if checked, draft.entityID == nil {
                fieldError(id: "catalog-account-entity-error")
            }

            Picker(strings.text(.previewCurrency), selection: $draft.currency) {
                ForEach(["CNY", "USD", "JPY"], id: \.self) { currency in
                    Text(currency).tag(currency)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("catalog-account-currency")

            ExactAmountField(title: strings.catalog("catalog.accountBalance"), draft: $draft.amount, currency: draft.currency,
                             rules: amountRules, displayFractionDigits: draft.currency == "JPY" ? 0 : 2,
                             showError: checked, focus: $amountFocused, strings: strings, accessibilityID: "catalog-account-amount")

            LabeledContent(strings.catalog("catalog.accountDateRange")) {
                LedgerDateRangePicker(title: strings.catalog("catalog.accountDateRange"), selection: $draft.dates,
                                      dates: dates, referenceDay: dates.day("2026-11-30") ?? Date(timeIntervalSince1970: 0),
                                      strings: strings, accessibilityID: "catalog-account-date-range")
            }

            Divider()

            Toggle(strings.catalog("catalog.accountSimulateFailure"), isOn: $simulateFailure)
                .accessibilityIdentifier("catalog-account-simulate-failure")

            HStack {
                Button(strings.catalog("catalog.accountCancel")) { discard = true }
                    .disabled(draft == Draft())
                    .accessibilityIdentifier("catalog-account-cancel-draft")
                Spacer()
                Button(strings.catalog("catalog.accountReview"), action: beginReview)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("catalog-account-preview")
            }

            if let saved {
                Label(strings.catalog("catalog.accountSuccess", saved.name), systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
                    .accessibilityIdentifier("catalog-account-success")
            }
        }
        .alert(strings.catalog("catalog.accountDiscardTitle"), isPresented: $discard) {
            Button(strings.catalog("catalog.accountKeepEditing"), role: .cancel) {}
            Button(strings.catalog("catalog.accountDiscard"), role: .destructive, action: resetDraft)
        } message: {
            Text(strings.catalog("catalog.accountDiscardMessage"))
        }
        .sheet(item: $review, onDismiss: { submission = .ready }) { item in
            reviewSheet(item)
        }
    }

    private func fieldError(id: String) -> some View {
        Label(strings.catalog("catalog.inputRequired"), systemImage: "exclamationmark.circle")
            .font(.caption)
            .foregroundStyle(.red)
            .accessibilityIdentifier(id)
    }

    private func beginReview() {
        checked = true
        guard !name.isEmpty else { nameFocused = true; return }
        guard let entity = accounts.first(where: { $0.id == draft.entityID && $0.disabledReason == nil }) else { return }
        guard case .success(let amount) = amountRules.parse(draft.amount, locale: strings.locale) else {
            amountFocused = true
            return
        }

        submission = .ready
        saved = nil
        review = Review(name: name, entity: entity, amount: amount, currency: draft.currency, dates: draft.dates)
    }

    private func reviewSheet(_ item: Review) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(strings.catalog("catalog.accountReviewTitle")).font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Text(strings.catalog("catalog.accountReviewDescription")).foregroundStyle(.secondary)
            Divider()
            LabeledContent(strings.text(.previewAccountName), value: item.name)
            LabeledContent(strings.catalog("catalog.accountEntity"), value: "\(item.entity.title) · \(item.entity.detail)")
            LabeledContent(strings.catalog("catalog.accountBalance")) {
                Text(MoneyText.format(item.amount, currency: item.currency, strings: strings))
                    .monospacedDigit()
            }
            LabeledContent(strings.catalog("catalog.accountExactAmount")) {
                Text("\(item.amount) \(item.currency)")
                    .monospacedDigit()
                    .textSelection(.enabled)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(item.amount) \(item.currency)")
                    .accessibilityIdentifier("catalog-account-exact")
            }
            if let range = item.dates {
                LabeledContent(strings.catalog("catalog.accountDateRange"),
                               value: strings.text(.dateRange, dates.label(range.start), dates.label(range.end)))
            }
            if submission == .failed {
                Label(strings.catalog("catalog.accountFailed"), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(strings.catalog("catalog.accountFailed"))
                    .accessibilityIdentifier("catalog-account-failed")
            }

            Divider()
            HStack {
                Button(strings.catalog("catalog.accountKeepEditing"), role: .cancel) { review = nil }
                    .keyboardShortcut(.cancelAction)
                    .disabled(submission == .inProgress)
                    .accessibilityIdentifier("catalog-account-cancel")
                Spacer()
                switch submission {
                case .inProgress:
                    ProgressView(strings.catalog("catalog.accountSaving"))
                        .controlSize(.small)
                        .accessibilityIdentifier("catalog-account-progress")
                case .ready, .failed:
                    Button(strings.catalog(submission == .failed ? "catalog.accountRetry" : "catalog.accountConfirm")) {
                        submit(item)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier(submission == .failed ? "catalog-account-retry" : "catalog-account-confirm")
                }
            }
        }
        .padding(24)
        .frame(idealWidth: 390, maxWidth: 440)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(submission == .inProgress)
    }

    private func submit(_ item: Review) {
        guard submission != .inProgress else { return }
        let shouldFail = simulateFailure && submission == .ready
        submission = .inProgress
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard review?.id == item.id, submission == .inProgress else { return }
            if shouldFail {
                submission = .failed
            } else {
                saved = item
                review = nil
                resetDraft()
            }
        }
    }

    private func resetDraft() {
        draft = Draft()
        checked = false
    }
}
