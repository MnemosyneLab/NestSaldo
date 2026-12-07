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
            AccountReconciliationSheet(paths: paths, record: record, options: options, strings: strings) {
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
    let record: LedgerAccountRecord
    private var account: LedgerAccount { record.account }
    let options: AccountFormContext
    let strings: AppLocalization
    var initialSessionID: String? = nil
    let didChange: () -> Void

    private enum Editor: Equatable {
        case start, finish, item(String), adjust(String)
    }

    private enum Review {
        case session(ReconciliationPreview)
        case quickCheck(ReconciliationPreview, itemID: String)
        case adjustment(ReconciliationAdjustmentPreview)

        var isQuickCheck: Bool {
            if case .quickCheck = self { return true }
            return false
        }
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
    @State private var advanceTo: String?
    @FocusState private var focusedCheck: String?

    private struct Correction: Identifiable {
        enum Action {
            case ledger(LedgerEntryEditor.Kind), position(InvestmentEntryOperation, holdingID: String?), product(String)
        }
        let id = UUID()
        let action: Action
        let link: ReconciliationAdjustment.Link
    }

    private var checked: ReconciliationSession.CheckedAccount? { session?.account(account.id) }
    private var active: Bool { !account.archived && session?.status == "in_progress" }

    private var showsReview: Bool {
        guard let review else { return false }
        return !review.isQuickCheck || uncertain
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(strings.reconciliation("title")).font(.title2.weight(.semibold))
            HStack(spacing: 8) {
                EntityIcon(artwork: DirectoryIcons.accountArtwork(record), size: 22)
                Text(account.name).foregroundStyle(.secondary)
            }
            TimelineView(.everyMinute) { timeline in
                checklist(ledgerDate: options.calendar?.label(timeline.date))
            }
            if let issue {
                Label(issue, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("account-reconciliation-error")
            }
            Divider()
            footer
        }
        .padding(20)
        .frame(minWidth: 360, idealWidth: 535, minHeight: 390, idealHeight: 525, alignment: .topLeading)
        .interactiveDismissDisabled(busy || uncertain || review != nil)
        .task { await load() }
        .sheet(item: $correction) { target in
            switch target.action {
            case .ledger(let kind):
                if let ledgerOptions {
                    LedgerEntryEditor(paths: paths, options: ledgerOptions, accountID: account.id,
                                      accountAction: kind, strings: strings, reconciliation: target.link) { _ in updated() }
                }
            case .position(let operation, let holdingID):
                if let ledgerOptions {
                    InvestmentEntryEditor(paths: paths, options: ledgerOptions, accountID: account.id, holdingID: holdingID,
                                          accountAction: operation, strings: strings, reconciliation: target.link) { _ in updated() }
                }
            case .product(let id):
                AccountProductSheet(paths: paths, account: account, options: options, selectedID: id,
                                    strings: strings, reconciliation: target.link, didChange: updated)
            }
        }
    }

    private func checklist(ledgerDate: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if active, editor == nil, !showsReview, let ledgerDate {
                Label(strings.reconciliation("quickDate", strings.civilDate(ledgerDate), options.timezone),
                      systemImage: "calendar")
                    .font(.callout)
                    .accessibilityIdentifier("account-reconciliation-quick-date")
            }
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let review, showsReview {
                            reviewContent(review)
                        } else if let editor {
                            form(editor)
                        } else if let session {
                            sessionDetail(session, ledgerDate: ledgerDate)
                        } else if let summary {
                            sessionList(summary)
                        } else if busy {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 5)
                }
                .onChange(of: advanceTo) { _, id in
                    guard let id else { return }
                    scroll.scrollTo(id, anchor: .center)
                    focusedCheck = id
                    advanceTo = nil
                }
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

    private func sessionDetail(_ value: ReconciliationSession, ledgerDate: String?) -> some View {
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
                if checked.recheckRequired || (value.status == "completed" && checked.financialRevisionChanged == true) {
                    StatusBadge(label: strings.reconciliation("recheck"), symbol: "clock.badge.exclamationmark", tone: .warning)
                }
                if checked.inventoryCoverageGap == true {
                    StatusBadge(label: strings.reconciliation("coverage"), symbol: "exclamationmark.circle", tone: .warning)
                }
                AlternatingRows(checked.items ?? []) { item in
                    itemRow(item, ledgerDate: ledgerDate).id(item.id)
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

    private func itemRow(_ item: ReconciliationItem, ledgerDate: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack {
                Text(itemLabel(item)).font(.subheadline.weight(.semibold))
                Spacer()
                Text(strings.reconciliation(item.recheckRequired && item.outcome == "pending"
                                            ? "checkAgain" : "outcome." + item.outcome))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if item.kind == "scope" {
                Text(strings.reconciliation("scopeHelp")).font(.caption).foregroundStyle(.secondary)
            } else if item.kind != "removed" {
                LabeledContent(strings.reconciliation(ledgerValueKey(item)),
                               value: display(item.value, item: item))
                    .monospacedDigit()
            }
            if let cost = item.cost, let currency = item.currency {
                LabeledContent(strings.reconciliation("unitCost"), value: MoneyText.audit(Money(amount: cost, currency: currency), strings: strings))
                    .monospacedDigit()
            }
            if !item.note.isEmpty { Text(item.note).font(.callout) }
            if !item.source.asOfDate.isEmpty {
                Text([strings.civilDate(item.source.asOfDate), item.source.asOfTime ?? "",
                      item.source.timezone ?? "", item.source.reference].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let reference = item.referenceValue, !reference.isEmpty {
                LabeledContent(strings.reconciliation(referenceValueKey(item)), value: display(reference, item: item))
            }
            if item.archivedNonzero == true {
                Label(strings.reconciliation("coverage"), systemImage: "archivebox")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if active {
                HStack {
                    if item.canQuickConfirm, let ledgerDate {
                        Button(strings.reconciliation("quickConfirm")) { quickConfirm(item, asOfDate: ledgerDate) }
                            .buttonStyle(.borderedProminent)
                            .focused($focusedCheck, equals: item.id)
                            .accessibilityLabel(strings.reconciliation("quickConfirmFor", itemLabel(item)))
                            .accessibilityHint(strings.reconciliation("quickDate", strings.civilDate(ledgerDate), options.timezone))
                            .accessibilityIdentifier("account-reconciliation-quick-" + item.id)
                    }
                    Button(strings.reconciliation("checkDetails")) { begin(.item(item.id)) }
                        .accessibilityLabel(strings.reconciliation("checkDetailsFor", itemLabel(item)))
                        .accessibilityIdentifier("account-reconciliation-check-" + item.id)
                    differenceMenu(item)
                }
            }
            if let attempts = item.attempts, !attempts.isEmpty {
                DisclosureGroup(strings.reconciliation("attempts")) {
                    ForEach(Array(attempts.enumerated().reversed()), id: \.offset) { _, attempt in
                        let evidence = [strings.accountDate(attempt.checkedAt), strings.reconciliation("outcome." + attempt.outcome),
                                        attempt.source.asOfDate.isEmpty ? "" : strings.civilDate(attempt.source.asOfDate),
                                        attempt.source.asOfTime ?? "", attempt.source.timezone ?? "", attempt.source.reference,
                                        item.kind == "scope" ? "" : attempt.value.map { display($0, item: item) } ?? "",
                                        attempt.note]
                        Text(evidence.filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption)
                    }
                }
                .disclosureIdentifier("account-reconciliation-attempts-" + item.id)
            }
        }
    }

    private func differenceMenu(_ item: ReconciliationItem) -> some View {
        Menu(strings.reconciliation("difference")) {
            if item.canAdjust {
                Button(strings.reconciliation("directAdjustment")) { begin(.adjust(item.id)) }
                    .accessibilityIdentifier("account-reconciliation-adjust-" + item.id)
            }
            if ["cash", "balance"].contains(item.kind) && !account.liability && account.trackingMode != "manual_value" {
                Menu(strings.reconciliation("missingTransaction")) {
                    Button(strings.ledger("kind.money_added")) { openCorrection(.ledger(.moneyIn), item: item) }
                    Button(strings.ledger("kind.money_removed")) { openCorrection(.ledger(.moneyOut), item: item) }
                }
            }
            if item.kind == "balance" && account.trackingMode == "manual_value" {
                Button(strings.ledger("kind.value_update")) { openCorrection(.ledger(.value), item: item) }
            }
            if InvestmentEntryEditor.isInvestmentAccount(account) && (item.kind == "scope" || (item.kind == "holding" && item.archivedNonzero != true)) {
                Menu(strings.reconciliation("missingTransaction")) {
                    Button(strings.ledger("kind.buy")) {
                        openCorrection(.position(.buy, holdingID: item.holdingId), item: item)
                    }
                    Button(strings.ledger("kind.sell")) {
                        openCorrection(.position(.sell, holdingID: item.holdingId), item: item)
                    }
                }
                if item.kind == "scope" {
                    Button(strings.investment("entry.existing")) { openCorrection(.position(.existing, holdingID: nil), item: item) }
                }
            }
            if let id = item.productId, item.kind == "product" {
                Button(strings.product("title")) { openCorrection(.product(id), item: item) }
            }
            Divider()
            Button(strings.reconciliation("outcome.unresolved")) {
                begin(.item(item.id))
                outcome = "unresolved"
            }
        }
        .accessibilityLabel(strings.reconciliation("differenceFor", itemLabel(item)))
        .accessibilityIdentifier("account-reconciliation-difference-" + item.id)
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
                        FormPickerRow(title: strings.reconciliation("outcome"), selection: $outcome,
                                      options: ["confirmed", "unresolved", "skipped", "pending"],
                                      accessibilityID: "account-reconciliation-outcome") {
                            strings.reconciliation("outcome." + $0)
                        }
                        if outcome == "confirmed" {
                            if let calendar = options.calendar, let earliest = calendar.day("1900-01-01") {
                                let latest = calendar.singleDay(.now).start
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
                            if item.canAdjust {
                                textField(referenceValueKey(item), $referenceAmount, identifier: "referenceAmount")
                                if isLiabilityBalance(item) {
                                    Text(strings.reconciliation("owedReferenceHelp"))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                case .adjust(let id):
                    if let item = item(id) {
                        Text(itemLabel(item)).font(.headline)
                        LabeledContent(strings.reconciliation(ledgerValueKey(item)), value: display(item.value, item: item))
                            .monospacedDigit()
                        let target = item.kind == "holding" ? "targetQuantity" : "targetBalance"
                        textField(isLiabilityBalance(item) ? "targetOwed" : target, $balance, identifier: target)
                        if isLiabilityBalance(item) {
                            Text(strings.reconciliation("owedTargetHelp"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if item.kind == "holding" { textField("targetTotalCost", $cost, identifier: "cost") }
                    }
                }
                textField(noteRequired(for: action) ? "requiredNote" : "note", $note, identifier: "note")
            }
        }
        .disabled(busy)
    }

    private func noteRequired(for action: Editor) -> Bool {
        switch action {
        case .item: outcome == "skipped" || outcome == "unresolved"
        case .finish: session?.counts.incomplete == true
        default: false
        }
    }

    private func textField(_ key: String, _ binding: Binding<String>, identifier: String? = nil) -> some View {
        let label = strings.reconciliation(key)
        return LabeledContent(label) {
            TextField(label, text: binding).labelsHidden()
                .accessibilityIdentifier("account-reconciliation-" + (identifier ?? key))
        }
    }

    @ViewBuilder private func reviewContent(_ review: Review) -> some View {
        Text(strings.ledger("entry.previewTitle")).font(.headline)
            .accessibilityIdentifier("account-reconciliation-review")
        switch review {
        case .quickCheck(_, let itemID):
            if let item = item(itemID) {
                Text(itemLabel(item)).font(.subheadline.weight(.semibold))
            }
        case .session(let plan):
            Text(strings.reconciliation("status." + plan.result.status))
            if editor == .finish {
                counts(plan.result.counts)
                if plan.result.partial {
                    ForEach((plan.result.accounts ?? []).filter { $0.counts.incomplete }, id: \.accountId) { account in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(account.name).font(.subheadline.weight(.semibold))
                            counts(account.counts)
                        }
                    }
                }
            } else if let checked = plan.result.account(account.id) {
                counts(checked.counts)
                if case .item(let key) = editor,
                   let checkedItem = checked.items?.first(where: { $0.id == key }) {
                    Text(itemLabel(checkedItem))
                    Text(strings.reconciliation("outcome." + checkedItem.outcome))
                    if let comparison = plan.comparison {
                        LabeledContent(strings.reconciliation(ledgerValueKey(checkedItem)), value: display(comparison.current, item: checkedItem))
                        LabeledContent(strings.reconciliation(referenceValueKey(checkedItem)), value: display(comparison.reference, item: checkedItem))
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
            Text(strings.reconciliation("directAdjustment"))
            ForEach(Array((plan.changes ?? []).enumerated()), id: \.offset) { _, change in
                if let endpoints = change.review, !endpoints.isEmpty {
                    ForEach(Array(endpoints.enumerated()), id: \.offset) { _, endpoint in
                        let isOwed = account.liability && endpoint.target == "account_value"
                        let current = isOwed ? "ledgerOwed" : (endpoint.target == "holding_quantity" ? "quantity" : "ledgerValue")
                        let target = isOwed ? "targetOwed" : (endpoint.target == "holding_quantity" ? "targetQuantity" : "adjustmentTarget")
                        LabeledContent(strings.reconciliation(current), value: displayAdjustment(endpoint.before, endpoint, owed: isOwed))
                        LabeledContent(strings.reconciliation(target), value: displayAdjustment(endpoint.after, endpoint, owed: isOwed))
                        LabeledContent(strings.ledger("entry.delta"), value: displayAdjustment(endpoint.delta, endpoint, owed: isOwed))
                    }
                }
                ForEach(change.effects.filter { $0.target == "holding_cost" }) { effect in
                    if let money = effect.money {
                        let sign = effect.direction == "removed" ? "−" : effect.direction == "added" ? "+" : ""
                        LabeledContent(strings.reconciliation("cost"), value: sign + MoneyText.audit(money, strings: strings))
                    }
                }
            }
        }
    }

    private func displayAdjustment(_ raw: String, _ endpoint: LedgerReview, owed: Bool) -> String {
        if endpoint.target == "holding_quantity" { return MoneyText.quantity(raw, strings: strings) }
        // Ledger reviews use signed account balances. Reconciliation displays
        // liabilities on the same owed basis as its editable target and evidence.
        let value = MoneyText.signedAccountValue(raw, liability: owed)
        return endpoint.currency.map { MoneyText.audit(Money(amount: value, currency: $0), strings: strings) } ?? value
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
            if let review, showsReview {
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

    private func isLiabilityBalance(_ item: ReconciliationItem) -> Bool {
        account.liability && item.kind == "balance"
    }

    private func ledgerValueKey(_ item: ReconciliationItem) -> String {
        isLiabilityBalance(item) ? "ledgerOwed" : (item.kind == "holding" ? "quantity" : "ledgerValue")
    }

    private func referenceValueKey(_ item: ReconciliationItem) -> String {
        isLiabilityBalance(item) ? "referenceOwed" : "referenceAmount"
    }

    private func display(_ raw: String?, item: ReconciliationItem) -> String {
        guard let raw, !raw.isEmpty else { return strings.text(.unavailable) }
        if item.kind == "holding" { return MoneyText.quantity(raw, precision: 16, strings: strings) }
        return item.currency.map { MoneyText.audit(Money(amount: raw, currency: $0), strings: strings) } ?? strings.text(.unavailable)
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
            let today = options.calendar?.label(.now) ?? options.today
            let source: ReconciliationSource? = outcome == "confirmed" ? .init(
                reference: reference.trimmingCharacters(in: .whitespacesAndNewlines),
                asOfDate: date.flatMap { options.calendar?.label($0) } ?? today,
                asOfTime: includesTime ? sourceTime.wireValue : nil
            ) : nil
            let raw = referenceAmount.trimmingCharacters(in: .whitespacesAndNewlines)
            var value: String?
            if source != nil, !raw.isEmpty {
                let rules = DecimalDraftRules(allowsNegative: true, integerDigits: 18, fractionDigits: 16)
                guard case .success(let normalized) = rules.parse(raw, locale: strings.locale) else {
                    issue = strings.account("tools.error.referenceValue")
                    return
                }
                value = normalized
            }
            submit(ReconciliationAction(action: "check", sessionId: session.id, expectedRevision: session.revision,
                                        accountId: account.id, itemId: id, financialRevision: checked.financialRevision,
                                        outcome: outcome, source: source, referenceComparable: source?.asOfDate == today && value != nil,
                                        referenceValue: value,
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

    private func quickConfirm(_ item: ReconciliationItem, asOfDate: String) {
        guard active, let session, item.canQuickConfirm else { return }
        let action = ReconciliationAction(action: "check_today", sessionId: session.id, expectedRevision: session.revision,
                                          accountId: account.id, itemId: item.id, financialRevision: item.financialRevision,
                                          outcome: "confirmed", source: .init(reference: "", asOfDate: asOfDate))
        run(confirming: true) {
            let plan: ReconciliationPreview = try await AccountService.call(paths, .reconciliation, "preview", action)
            let quick = Review.quickCheck(plan, itemID: item.id)
            review = quick
            try await commit(quick)
        }
    }

    private func confirm(_ review: Review) {
        run(confirming: true) { try await commit(review) }
    }

    private func commit(_ review: Review) async throws {
        switch review {
        case .session(let plan):
            session = try await AccountService.call(paths, .reconciliation, "confirm", AccountService.ID(id: plan.planId))
        case .quickCheck(let plan, let itemID):
            let receipt: ReconciliationSession = try await AccountService.call(
                paths, .reconciliation, "confirm", AccountService.ID(id: plan.planId))
            try await verifyQuickCheck(receipt: receipt, preview: plan.result, itemID: itemID)
        case .adjustment(let plan):
            let _: [LedgerPreview] = try await AccountService.call(paths, .reconciliation, "confirm_adjustment", AccountService.ID(id: plan.planId))
            if let id = session?.id {
                session = try await AccountService.call(paths, .reconciliation, "detail", AccountService.ID(id: id))
            }
        }
        self.review = nil
        editor = nil
        uncertain = false
        if !review.isQuickCheck {
            summary = try? await AccountService.call(paths, .reconciliation, "list", AccountService.ID(id: account.id))
        }
        NotificationCenter.default.post(name: .taskChecksChanged, object: nil)
        didChange()
    }

    private enum VerificationError: Error { case unverified }

    private func verifyQuickCheck(receipt: ReconciliationSession, preview: ReconciliationSession, itemID: String) async throws {
        let refreshed: ReconciliationSession? = try? await AccountService.call(
            paths, .reconciliation, "detail", AccountService.ID(id: receipt.id))
        guard receipt.id == preview.id, receipt.revision == preview.revision,
              let refreshed, refreshed.revision >= receipt.revision,
              let expected = preview.account(account.id)?.items?.first(where: { $0.id == itemID })?.attempts?.last,
              let items = refreshed.account(account.id)?.items,
              let position = items.firstIndex(where: { $0.id == itemID }),
              items[position].attempts?.contains(where: {
                  $0.checkedAt == expected.checkedAt && $0.outcome == "confirmed" &&
                      $0.financialRevision == expected.financialRevision && $0.source == expected.source &&
                      $0.value == expected.value && $0.cost == expected.cost
              }) == true else { throw VerificationError.unverified }
        session = refreshed
        if refreshed.status == "in_progress" {
            advanceTo = items.dropFirst(position + 1).first(where: \.canQuickConfirm)?.id
                ?? items.prefix(position).first(where: \.canQuickConfirm)?.id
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
                if confirming && review != nil && !AccountService.canReviewAgain(error) {
                    uncertain = true
                } else if confirming || AccountService.canReviewAgain(error) {
                    uncertain = false
                    review = nil
                    if let id = session?.id {
                        let refreshed: ReconciliationSession? = try? await AccountService.call(
                            paths, .reconciliation, "detail", AccountService.ID(id: id))
                        if let refreshed { session = refreshed }
                    }
                }
                issue = uncertain && review?.isQuickCheck == true
                    ? strings.reconciliation("verifyCheck") : AccountService.error(error, strings: strings)
            }
        }
    }
}
