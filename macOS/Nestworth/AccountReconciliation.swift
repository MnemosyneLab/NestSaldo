import SwiftUI

extension AppLocalization {
    func reconciliation(_ key: String, _ arguments: String...) -> String {
        let template = account("reconcile." + key)
        return arguments.isEmpty ? template : String(format: template, locale: locale, arguments: arguments)
    }
}

struct AccountReconciliationPanel: View {
    let paths: LedgerPaths
    let account: LedgerAccount
    let options: AccountFormContext
    let revision: Int
    let strings: AppLocalization
    let didChange: () -> Void
    let openWorkspace: (String, String?) -> Void

    @State private var summary: ReconciliationSummary?
    @State private var failed = false
    @State private var showing = false
    @State private var refresh = 0

    var body: some View {
        SectionPanel {
            VStack(alignment: .leading, spacing: 9) {
                Text(strings.reconciliation("title")).font(.headline)
                if let summary {
                    let completed = summary.last?.completedAt.map(strings.accountDate)
                        ?? strings.reconciliation("never")
                    LabeledContent(strings.reconciliation("lastSuccess"), value: completed)
                    if let current = summary.sessions.first(where: { $0.status != "completed" }), !account.archived {
                        Text(strings.reconciliation("status." + current.status)).font(.callout)
                    }
                    if summary.last?.account(account.id)?.recheckRequired == true {
                        StatusBadge(label: strings.reconciliation("recheck"), symbol: "clock.badge.exclamationmark", tone: .warning)
                    }
                    if summary.last?.account(account.id)?.inventoryCoverageGap == true {
                        StatusBadge(label: strings.reconciliation("coverage"), symbol: "exclamationmark.circle", tone: .warning)
                    }
                    if !account.archived || !summary.sessions.isEmpty {
                        Button(strings.reconciliation(account.archived ? "history" : "open"), systemImage: "checklist") { showing = true }
                            .accessibilityIdentifier("account-reconciliation-open")
                    }
                    if !summary.sessions.isEmpty {
                        Button(strings.checks("openWorkspace"), systemImage: "arrow.up.right") {
                            openWorkspace(account.id, summary.sessions.first(where: { $0.status != "completed" })?.id)
                        }
                        .buttonStyle(.link)
                        .accessibilityIdentifier("account-reconciliation-workspace")
                    }
                } else if failed {
                    Button(strings.text(.retry), systemImage: "arrow.clockwise") { refresh += 1 }
                        .help(strings.account("tools.error"))
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .accessibilityIdentifier("account-reconciliation")
        .task(id: [account.id, String(revision), String(refresh)]) { await load() }
        .sheet(isPresented: $showing) {
            AccountReconciliationSheet(paths: paths, account: account, options: options, strings: strings) {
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

struct AccountReconciliationSheet: View {
    let paths: LedgerPaths
    let account: LedgerAccount
    let options: AccountFormContext
    let strings: AppLocalization
    var initialSessionID: String? = nil
    let didChange: () -> Void

    private enum Editor: Equatable {
        case start, finish, item(String), adjust(String)
    }

    private enum Review {
        case session(ReconciliationPreview)
        case adjustment(ReconciliationAdjustmentPreview)
    }

    @Environment(\.dismiss) private var dismiss
    @State private var summary: ReconciliationSummary?
    @State private var session: ReconciliationSession?
    @State private var editor: Editor?
    @State private var review: Review?
    @State private var busy = false
    @State private var uncertain = false
    @State private var issue: String?
    @State private var note = ""
    @State private var reference = ""
    @State private var referenceAmount = ""
    @State private var date: Date?
    @State private var includesTime = false
    @State private var sourceTime = LedgerLocalTime.midnight
    @State private var outcome = "confirmed"
    @State private var allowPartial = false
    @State private var balance = ""
    @State private var cost = ""
    @State private var correction: Correction?
    @State private var ledgerOptions: LedgerFormContext?

    private struct Correction: Identifiable {
        enum Action { case ledger(LedgerEntryEditor.Kind), position, product(String) }
        let id = UUID()
        let action: Action
        let link: ReconciliationAdjustment.Link
    }

    private var checked: ReconciliationSession.CheckedAccount? { session?.account(account.id) }
    private var active: Bool { !account.archived && session?.status == "in_progress" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(strings.reconciliation("title")).font(.title2.weight(.semibold))
            Text(account.name).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let review {
                        reviewContent(review)
                    } else if let editor {
                        form(editor)
                    } else if let session {
                        sessionDetail(session)
                    } else if let summary {
                        sessionList(summary)
                    } else if busy {
                        ProgressView().controlSize(.small)
                    }
                    if let issue {
                        Label(issue, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("account-reconciliation-error")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 5)
            }
            Divider()
            footer
        }
        .padding(20)
        .frame(minWidth: 360, idealWidth: 535, minHeight: 390, idealHeight: 525)
        .interactiveDismissDisabled(busy || uncertain || review != nil)
        .task { await load() }
        .sheet(item: $correction) { target in
            switch target.action {
            case .ledger(let kind):
                if let ledgerOptions {
                    LedgerEntryEditor(paths: paths, options: ledgerOptions, accountID: account.id,
                                      accountAction: kind, strings: strings, reconciliation: target.link) { _ in updated() }
                }
            case .position:
                if let ledgerOptions {
                    InvestmentEntryEditor(paths: paths, options: ledgerOptions, accountID: account.id,
                                          accountAction: .existing, strings: strings, reconciliation: target.link) { _ in updated() }
                }
            case .product(let id):
                AccountProductSheet(paths: paths, account: account, options: options, selectedID: id,
                                    strings: strings, reconciliation: target.link, didChange: updated)
            }
        }
    }

    private func sessionList(_ summary: ReconciliationSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !account.archived && !summary.sessions.contains(where: { $0.status != "completed" }) {
                Button(strings.reconciliation("start"), systemImage: "plus") { begin(.start) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("account-reconciliation-start")
            }
            if summary.sessions.isEmpty {
                Text(strings.reconciliation("empty")).foregroundStyle(.secondary)
            }
            AlternatingRows(summary.sessions) { value in
                Button {
                    show(value.id)
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(strings.reconciliation("status." + value.status))
                            Text(strings.accountDate(value.completedAt ?? value.startedAt))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("account-reconciliation-session-" + value.id)
                Divider()
            }
        }
        .disabled(busy)
    }

    private func sessionDetail(_ value: ReconciliationSession) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(strings.reconciliation("status." + value.status)).font(.headline)
            HStack {
                if !account.archived && value.status == "paused" {
                    Button(strings.reconciliation("resume")) { request("resume", session: value) }
                        .accessibilityIdentifier("account-reconciliation-resume")
                }
                if active {
                    Button(strings.reconciliation("pause")) { request("pause", session: value) }
                        .accessibilityIdentifier("account-reconciliation-pause")
                    Button(strings.reconciliation("finish")) { begin(.finish) }
                        .accessibilityIdentifier("account-reconciliation-finish")
                }
            }
            if !value.note.isEmpty { Text(value.note).textSelection(.enabled) }
            if let note = value.closingNote, !note.isEmpty { Text(note).textSelection(.enabled) }
            if value.partial {
                StatusBadge(label: strings.reconciliation("partial"), symbol: "minus.circle", tone: .warning)
            }
            if let checked {
                counts(checked.counts)
                if checked.recheckRequired || checked.financialRevisionChanged == true {
                    StatusBadge(label: strings.reconciliation("recheck"), symbol: "clock.badge.exclamationmark", tone: .warning)
                }
                if checked.inventoryCoverageGap == true {
                    StatusBadge(label: strings.reconciliation("coverage"), symbol: "exclamationmark.circle", tone: .warning)
                }
                AlternatingRows(checked.items ?? []) { item in
                    itemRow(item)
                }
            }
        }
        .disabled(busy)
    }

    private func counts(_ value: ReconciliationCounts) -> some View {
        Text(strings.reconciliation("counts", strings.count(value.confirmed), strings.count(value.pending),
                                    strings.count(value.skipped), strings.count(value.unresolved)))
            .font(.callout).foregroundStyle(.secondary)
            .accessibilityIdentifier("account-reconciliation-counts")
    }

    private func itemRow(_ item: ReconciliationItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack {
                Text(itemLabel(item)).font(.subheadline.weight(.semibold))
                Spacer()
                Text(strings.reconciliation("outcome." + item.outcome)).font(.caption).foregroundStyle(.secondary)
            }
            if item.kind != "scope" {
                LabeledContent(strings.reconciliation("ledgerValue"), value: display(item.value, item: item))
                    .monospacedDigit()
            }
            if let cost = item.cost, let currency = item.currency {
                LabeledContent(strings.reconciliation("cost"), value: MoneyText.format(cost, currency: currency, strings: strings))
                    .monospacedDigit()
            }
            if let checkedAt = item.checkedAt {
                Text(strings.accountDate(checkedAt)).font(.caption).foregroundStyle(.secondary)
            }
            if !item.note.isEmpty { Text(item.note).font(.callout) }
            if !item.source.asOfDate.isEmpty {
                Text([strings.civilDate(item.source.asOfDate), item.source.asOfTime ?? "",
                      item.source.timezone ?? "", item.source.reference].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let reference = item.referenceValue, !reference.isEmpty {
                LabeledContent(strings.reconciliation("referenceAmount"), value: display(reference, item: item))
            }
            if item.archivedNonzero == true {
                Label(strings.reconciliation("coverage"), systemImage: "archivebox")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if active {
                HStack {
                    Button(strings.reconciliation("check")) { begin(.item(item.id)) }
                        .accessibilityIdentifier("account-reconciliation-check-" + item.id)
                    if item.canAdjust {
                        Button(strings.reconciliation("adjust")) { begin(.adjust(item.id)) }
                            .accessibilityIdentifier("account-reconciliation-adjust-" + item.id)
                    }
                    if item.kind == "balance" && account.trackingMode == "manual_value" {
                        Button(strings.ledger("kind.value_update")) { openCorrection(.ledger(.value), item: item) }
                    }
                    if ["cash", "balance"].contains(item.kind) && !account.liability && account.trackingMode != "manual_value" {
                        Menu(strings.checks("recordDifference")) {
                            Button(strings.ledger("kind.money_added")) { openCorrection(.ledger(.moneyIn), item: item) }
                            Button(strings.ledger("kind.money_removed")) { openCorrection(.ledger(.moneyOut), item: item) }
                        }
                    }
                    if item.kind == "scope" && account.holdings {
                        Button(strings.investment("entry.existing")) { openCorrection(.position, item: item) }
                    }
                    if let id = item.productId, item.kind == "product" {
                        Button(strings.product("title")) { openCorrection(.product(id), item: item) }
                    }
                }
            } else if let attempts = item.attempts, attempts.count > 1 {
                DisclosureGroup(strings.reconciliation("attempts")) {
                    ForEach(Array(attempts.enumerated()), id: \.offset) { _, attempt in
                        Text([strings.accountDate(attempt.checkedAt), strings.reconciliation("outcome." + attempt.outcome),
                              attempt.note].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption)
                    }
                }
            }
        }
    }

    @ViewBuilder private func form(_ action: Editor) -> some View {
        ResponsiveFormRows {
            VStack(alignment: .leading, spacing: 10) {
                switch action {
                case .start:
                    Text(strings.reconciliation("start")).font(.headline)
                    Text(strings.reconciliation("startHelp")).foregroundStyle(.secondary)
                case .finish:
                    Text(strings.reconciliation("finish")).font(.headline)
                    if session?.counts.incomplete == true {
                        Toggle(strings.reconciliation("allowPartial"), isOn: $allowPartial)
                            .accessibilityIdentifier("account-reconciliation-partial")
                    }
                case .item(let id):
                    if let item = item(id) {
                        Text(itemLabel(item)).font(.headline)
                        Picker(strings.reconciliation("outcome"), selection: $outcome) {
                            ForEach(["confirmed", "unresolved", "skipped", "pending"], id: \.self) { value in
                                Text(strings.reconciliation("outcome." + value)).tag(value)
                            }
                        }
                        .accessibilityIdentifier("account-reconciliation-outcome")
                        if outcome == "confirmed" {
                            if let calendar = options.calendar, let earliest = calendar.day("1900-01-01"), let latest = calendar.day(options.today) {
                                LedgerDateField(title: strings.reconciliation("sourceDate"),
                                                date: Binding(get: { date ?? latest }, set: { date = $0 }),
                                                bounds: earliest...latest, dates: calendar, strings: strings,
                                                clock: { latest }, accessibilityID: "account-reconciliation-date")
                                Toggle(strings.checks("includeSourceTime"), isOn: $includesTime)
                                    .accessibilityIdentifier("account-reconciliation-with-source-time")
                                if includesTime {
                                    LedgerLocalTimeField(title: strings.checks("sourceTime"), time: $sourceTime,
                                                         precision: .second, strings: strings,
                                                         accessibilityID: "account-reconciliation-source-time")
                                    Text(options.timezone).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            textField("reference", $reference)
                            if item.canAdjust { textField("referenceAmount", $referenceAmount) }
                        }
                    }
                case .adjust(let id):
                    if let item = item(id) {
                        Text(itemLabel(item)).font(.headline)
                        textField(item.kind == "holding" ? "quantity" : "targetBalance", $balance)
                        if item.kind == "holding" { textField("cost", $cost) }
                    }
                }
                textField("note", $note)
            }
        }
        .disabled(busy)
    }

    private func textField(_ key: String, _ binding: Binding<String>) -> some View {
        let label = strings.reconciliation(key)
        return LabeledContent(label) {
            TextField(label, text: binding).labelsHidden()
                .accessibilityIdentifier("account-reconciliation-" + key)
        }
    }

    @ViewBuilder private func reviewContent(_ review: Review) -> some View {
        Text(strings.ledger("entry.previewTitle")).font(.headline)
            .accessibilityIdentifier("account-reconciliation-review")
        switch review {
        case .session(let plan):
            Text(strings.reconciliation("status." + plan.result.status))
            if let checked = plan.result.account(account.id) {
                counts(checked.counts)
                if case .item(let key) = editor,
                   let checkedItem = checked.items?.first(where: { $0.id == key }) {
                    Text(itemLabel(checkedItem))
                    Text(strings.reconciliation("outcome." + checkedItem.outcome))
                    if let comparison = plan.comparison {
                        LabeledContent(strings.reconciliation("ledgerValue"), value: display(comparison.current, item: checkedItem))
                        LabeledContent(strings.reconciliation("referenceAmount"), value: display(comparison.reference, item: checkedItem))
                        LabeledContent(strings.ledger("entry.delta"), value: display(comparison.difference, item: checkedItem))
                    }
                    if !checkedItem.source.asOfDate.isEmpty {
                        Text([strings.civilDate(checkedItem.source.asOfDate), checkedItem.source.asOfTime ?? "",
                              checkedItem.source.timezone ?? "", checkedItem.source.reference]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !checkedItem.note.isEmpty { Text(checkedItem.note) }
                }
            }
            if let closing = plan.result.closingNote, !closing.isEmpty { Text(closing) }
        case .adjustment(let plan):
            ForEach(Array((plan.changes ?? []).enumerated()), id: \.offset) { _, change in
                ForEach(change.effects) { effect in
                    if let money = effect.money {
                        let sign = effect.direction == "removed" ? "−" : effect.direction == "added" ? "+" : ""
                        LabeledContent(strings.ledger("entry.delta"), value: sign + money.display(strings))
                    } else if let quantity = effect.quantity {
                        LabeledContent(strings.reconciliation("quantity"), value: MoneyText.quantity(quantity, strings: strings))
                    }
                }
                ForEach(Array(change.resulting.enumerated()), id: \.offset) { _, endpoint in
                    if let amount = endpoint.amount, let currency = endpoint.currency {
                        LabeledContent(endpoint.name, value: MoneyText.format(amount, currency: currency, strings: strings))
                    }
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button(strings.catalog("catalog.cancel")) {
                if review != nil { back() } else { dismiss() }
            }
                .keyboardShortcut(.cancelAction)
                .disabled(busy || uncertain)
                .accessibilityIdentifier("account-reconciliation-close")
            if !uncertain && (session != nil || editor != nil || review != nil) {
                Button(strings.reconciliation("back"), action: back).disabled(busy)
                    .accessibilityIdentifier("account-reconciliation-back")
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            if let review {
                Button(uncertain ? strings.ledger("entry.retryConfirm") :
                       (editor.map { if case .item = $0 { return true }; return false } == true
                            ? strings.checks("confirmCheck") : strings.ledger("entry.confirm"))) { confirm(review) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(busy)
                    .accessibilityIdentifier("account-reconciliation-confirm")
            } else if let editor {
                Button(strings.ledger("entry.preview")) { preview(editor) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(busy)
                    .accessibilityIdentifier("account-reconciliation-preview")
            } else if summary == nil && !busy {
                Button(strings.text(.retry)) { Task { await load() } }
            }
        }
    }

    private func item(_ id: String) -> ReconciliationItem? { checked?.items?.first { $0.id == id } }

    private func itemLabel(_ item: ReconciliationItem) -> String {
        switch item.kind {
        case "scope", "balance", "cash": strings.reconciliation("kind." + item.kind) +
            (item.kind == "cash" ? " · " + (item.currency ?? "") : "")
        default: item.label
        }
    }

    private func display(_ raw: String?, item: ReconciliationItem) -> String {
        guard let raw, !raw.isEmpty else { return strings.text(.unavailable) }
        if item.kind == "holding" { return MoneyText.quantity(raw, strings: strings) }
        return item.currency.map { MoneyText.format(raw, currency: $0, strings: strings) } ?? strings.text(.unavailable)
    }

    private func back() {
        issue = nil
        if review != nil { review = nil }
        else if editor != nil { editor = nil }
        else { session = nil }
    }

    private func begin(_ value: Editor) {
        editor = value
        issue = nil
        note = ""
        reference = ""
        referenceAmount = ""
        date = nil
        includesTime = false
        sourceTime = options.calendar?.localTime(at: .now) ?? .midnight
        outcome = "confirmed"
        allowPartial = false
        balance = ""
        cost = ""
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            summary = try await AccountService.call(paths, .reconciliation, "list", AccountService.ID(id: account.id))
            if let initialSessionID, session == nil {
                session = try await AccountService.call(paths, .reconciliation, "detail", AccountService.ID(id: initialSessionID))
            }
        } catch {
            if !Task.isCancelled { issue = AccountService.error(error, strings: strings) }
        }
    }

    private func show(_ id: String) {
        run {
            session = try await AccountService.call(paths, .reconciliation, "detail", AccountService.ID(id: id))
        }
    }

    private func openCorrection(_ action: Correction.Action, item: ReconciliationItem) {
        guard let session, let checked else { return }
        let link = ReconciliationAdjustment.Link(sessionId: session.id, accountId: account.id, itemId: item.id,
                                                  expectedRevision: session.revision, financialRevision: checked.financialRevision)
        run {
            if case .product = action {} else { ledgerOptions = try await LedgerClient.options(paths) }
            correction = Correction(action: action, link: link)
        }
    }

    private func updated() {
        if let id = session?.id { show(id) }
        NotificationCenter.default.post(name: .taskChecksChanged, object: nil)
        didChange()
    }

    private func request(_ verb: String, session: ReconciliationSession) {
        submit(ReconciliationAction(action: verb, sessionId: session.id, expectedRevision: session.revision))
    }

    private func submit(_ command: ReconciliationAction) {
        run {
            let result: ReconciliationPreview = try await AccountService.call(paths, .reconciliation, "preview", command)
            review = .session(result)
        }
    }

    private func preview(_ operation: Editor) {
        if operation == .start {
            submit(ReconciliationAction(action: "start", accountIds: [account.id], note: note))
            return
        }
        guard let session, let checked else { return }
        switch operation {
        case .start: break
        case .finish:
            submit(ReconciliationAction(action: "finish", sessionId: session.id, expectedRevision: session.revision,
                                        note: note, allowPartial: allowPartial))
        case .item(let id):
            let source: ReconciliationSource? = outcome == "confirmed" ? .init(
                reference: reference, asOfDate: date.flatMap { options.calendar?.label($0) } ?? options.today,
                asOfTime: includesTime ? sourceTime.wireValue : nil
            ) : nil
            let raw = referenceAmount.trimmingCharacters(in: .whitespaces)
            if id != "scope", outcome == "confirmed", raw.isEmpty,
               reference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issue = strings.checks("evidenceRequired")
                return
            }
            submit(ReconciliationAction(action: "check", sessionId: session.id, expectedRevision: session.revision,
                                        accountId: account.id, itemId: id, financialRevision: checked.financialRevision,
                                        outcome: outcome, source: source, referenceComparable: source != nil && !raw.isEmpty,
                                        referenceValue: source == nil ? nil : AccountService.decimal(raw, maximum: 16, signed: true, strings: strings),
                                        note: note))
        case .adjust(let id):
            guard let item = item(id), let currency = item.currency else { return }
            let quantity = item.kind == "holding"
            let link = ReconciliationAdjustment.Link(sessionId: session.id, accountId: account.id, itemId: id,
                                                      expectedRevision: session.revision, financialRevision: checked.financialRevision)
            let amount = AccountService.decimal(balance, maximum: quantity ? 8 : 4, strings: strings)
            let request = ReconciliationAdjustment(link: link, accountId: account.id, holdingId: item.holdingId,
                                                  balance: quantity ? nil : amount, currency: currency,
                                                  quantity: quantity ? amount : nil,
                                                  totalCost: quantity ? AccountService.decimal(cost, strings: strings) : nil, note: note)
            run {
                let result: ReconciliationAdjustmentPreview = try await AccountService.call(paths, .reconciliation, "preview_adjustment", request)
                review = .adjustment(result)
            }
        }
    }

    private func confirm(_ review: Review) {
        run(confirming: true) {
            switch review {
            case .session(let plan):
                session = try await AccountService.call(paths, .reconciliation, "confirm", AccountService.ID(id: plan.planId))
            case .adjustment(let plan):
                let _: [LedgerPreview] = try await AccountService.call(paths, .reconciliation, "confirm_adjustment", AccountService.ID(id: plan.planId))
                if let id = session?.id {
                    session = try? await AccountService.call(paths, .reconciliation, "detail", AccountService.ID(id: id))
                }
            }
            self.review = nil
            editor = nil
            uncertain = false
            summary = try? await AccountService.call(paths, .reconciliation, "list", AccountService.ID(id: account.id))
            NotificationCenter.default.post(name: .taskChecksChanged, object: nil)
            didChange()
        }
    }

    private func run(confirming: Bool = false, _ work: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do { try await work() }
            catch {
                if confirming && !AccountService.canReviewAgain(error) {
                    uncertain = true
                } else if confirming {
                    uncertain = false
                    review = nil
                    if let id = session?.id {
                        let refreshed: ReconciliationSession? = try? await AccountService.call(
                            paths, .reconciliation, "detail", AccountService.ID(id: id))
                        if let refreshed { session = refreshed }
                    }
                }
                issue = AccountService.error(error, strings: strings)
            }
        }
    }
}
