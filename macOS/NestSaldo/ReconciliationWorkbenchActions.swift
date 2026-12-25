import SwiftUI

extension ReconciliationWorkbench {
    @ViewBuilder func form(_ action: Editor) -> some View {
        ResponsiveFormRows {
            VStack(alignment: .leading, spacing: 10) {
                switch action {
                case .start:
                    Text(strings.reconciliation("start")).font(.headline)
                        .help(strings.reconciliation("startHelp"))
                case .finish:
                    Text(strings.reconciliation("finish")).font(.headline)
                    if let session {
                        if session.readyToFinish {
                            Label(strings.reconciliation("readyToFinish"), systemImage: "checkmark.circle.fill")
                                .foregroundStyle(palette.textTone(.success))
                        } else {
                            Text(strings.reconciliation("finishIncomplete")).foregroundStyle(.secondary)
                            finishIssues(session)
                            Toggle(strings.reconciliation("allowPartial"), isOn: $allowPartial)
                                .accessibilityIdentifier("account-reconciliation-partial")
                        }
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
                                    .help(isCardBalance(item) ? strings.reconciliation("cardDebtHelp") :
                                          isLiabilityBalance(item) ? strings.reconciliation("owedReferenceHelp") : "")
                            }
                        }
                    }
                case .adjust(let id):
                    if let item = item(id) {
                        Text(itemLabel(item)).font(.headline)
                        LabeledContent(strings.reconciliation(ledgerValueKey(item)), value: display(item.value, item: item))
                            .monospacedDigit()
                        let target = item.kind == "holding" ? "targetQuantity" : "targetBalance"
                        let targetLabel = isCardBalance(item) ? "targetCardDebt" : isLiabilityBalance(item) ? "targetOwed" : target
                        textField(targetLabel, $balance, identifier: target)
                            .help(isCardBalance(item) ? strings.reconciliation("cardDebtHelp") :
                                  isLiabilityBalance(item) ? strings.reconciliation("owedTargetHelp") : "")
                        if item.kind == "holding" { textField("targetTotalCost", $cost, identifier: "cost") }
                    }
                }
                textField(noteRequired(for: action) ? "requiredNote" : "note", $note, identifier: "note")
            }
        }
        .disabled(busy)
    }

    func noteRequired(for action: Editor) -> Bool {
        switch action {
        case .item: outcome == "skipped" || outcome == "unresolved"
        case .finish: session?.readyToFinish == false
        default: false
        }
    }

    func textField(_ key: String, _ binding: Binding<String>, identifier: String? = nil) -> some View {
        let label = strings.reconciliation(key)
        return LabeledContent(label) {
            TextField(label, text: binding).labelsHidden()
                .accessibilityIdentifier("account-reconciliation-" + (identifier ?? key))
        }
    }

    @ViewBuilder func reviewContent(_ review: Review) -> some View {
        Text(editor == .finish ? strings.reconciliation("finishReview") : strings.ledger("entry.previewTitle"))
            .font(.headline).accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("account-reconciliation-review")
        switch review {
        case .quickCheck(_, let itemID):
            if let item = item(itemID) {
                Text(itemLabel(item)).font(.subheadline.weight(.semibold))
            }
        case .session(let plan):
            Text(strings.reconciliation(plan.result.displayStatusKey))
                .accessibilityIdentifier("account-reconciliation-review-status")
            if editor == .finish {
                counts(plan.result.counts)
                finishResults(plan.result)
                if plan.result.partial { finishIssues(plan.result) }
            } else if let checked, let checked = plan.result.account(checked.accountId) {
                counts(checked.counts)
                if case .item(let key) = editor,
                   let checkedItem = checked.items?.first(where: { $0.id == key }) {
                    Text(itemLabel(checkedItem))
                    Text(strings.reconciliation("outcome." + checkedItem.outcome))
                    if let comparison = plan.comparison {
                        LabeledContent(strings.reconciliation(ledgerValueKey(checkedItem))) {
                            FinancialValueText(display(comparison.current, item: checkedItem), help: comparison.current)
                        }
                        LabeledContent(strings.reconciliation(referenceValueKey(checkedItem))) {
                            FinancialValueText(display(comparison.reference, item: checkedItem), help: comparison.reference)
                        }
                        LabeledContent(strings.ledger("entry.delta")) {
                            FinancialValueText(display(comparison.difference, item: checkedItem),
                                               tone: MoneyText.changeTone(for: comparison.difference),
                                               help: comparison.difference)
                        }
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
            Text(strings.reconciliation("directAdjustment")).font(.headline)
            SectionPanel(style: .inset) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array((plan.changes ?? []).enumerated()), id: \.offset) { _, change in
                        if let endpoints = change.review, !endpoints.isEmpty {
                            ForEach(Array(endpoints.enumerated()), id: \.offset) { _, endpoint in
                                let isOwed = liability && endpoint.target == "account_value"
                                let current = isOwed ? "ledgerOwed" : (endpoint.target == "holding_quantity" ? "quantity" : "ledgerValue")
                                let target = isOwed ? "targetOwed" : (endpoint.target == "holding_quantity" ? "targetQuantity" : "adjustmentTarget")
                                LabeledContent(strings.reconciliation(current)) {
                                    FinancialValueText(displayAdjustment(endpoint.before, endpoint, owed: isOwed), help: endpoint.before)
                                }
                                LabeledContent(strings.reconciliation(target)) {
                                    FinancialValueText(displayAdjustment(endpoint.after, endpoint, owed: isOwed), help: endpoint.after)
                                }
                                LabeledContent(strings.ledger("entry.delta")) {
                                    FinancialValueText(displayAdjustment(endpoint.delta, endpoint, owed: isOwed),
                                                       tone: MoneyText.changeTone(for: endpoint.delta), help: endpoint.delta)
                                }
                            }
                        }
                        ForEach(change.effects.filter { $0.target == "holding_cost" }) { effect in
                            if let money = effect.money {
                                let sign = effect.direction == "removed" ? "−" : effect.direction == "added" ? "+" : ""
                                LabeledContent(strings.reconciliation("cost")) {
                                    FinancialValueText(sign + MoneyText.audit(money, strings: strings), help: money.exactDescription)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    func finishResults(_ value: ReconciliationSession) -> some View {
        SectionPanel {
            AlternatingRows(value.accountWork) { account in
                let progress = strings.reconciliation("itemProgress", strings.count(account.counts.confirmed),
                                                      strings.count(account.counts.total))
                LabeledContent {
                    VStack(alignment: .trailing, spacing: 2) {
                        accountStatus(account)
                        Text(progress).font(.caption).foregroundStyle(.secondary)
                    }
                } label: {
                    Text(accountTitle(account)).fontWeight(.medium)
                }
                .padding(.vertical, 3)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accountTitle(account))
                .accessibilityValue([statusLabel(account), progress].joined(separator: ", "))
                .accessibilityIdentifier("account-reconciliation-review-account-" + account.accountId)
            }
        }
    }

    func finishIssues(_ value: ReconciliationSession) -> some View {
        ForEach(value.affectedAccounts, id: \.accountId) { account in
            SectionPanel {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(accountTitle(account)).font(.subheadline.weight(.semibold))
                        Spacer(minLength: 6)
                        Button(strings.reconciliation("reviewAccount")) { returnTo(account.accountId) }
                            .disabled(uncertain)
                    }
                    accountStatus(account).font(.caption)
                    ForEach((account.items ?? []).filter { $0.outcome != "confirmed" || $0.recheckRequired }) { item in
                        Button {
                            returnTo(account.accountId, itemID: item.id)
                        } label: {
                            HStack(spacing: 8) {
                                LabeledContent(itemLabel(item),
                                               value: strings.reconciliation(item.recheckRequired ? "checkAgain" : "outcome." + item.outcome))
                                Image(systemName: "chevron.forward")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .interactiveRow(cornerRadius: 6)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .disabled(uncertain)
                    }
                    if account.inventoryCoverageGap == true || session?.account(account.accountId)?.inventoryCoverageGap == true {
                        Text(strings.reconciliation("coverage")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    func returnTo(_ accountID: String, itemID: String? = nil) {
        selectAccount(accountID)
        review = nil
        editor = nil
        issue = nil
        reveal = itemID.map { .item($0) } ?? .account
    }

    func displayAdjustment(_ raw: String, _ endpoint: LedgerReview, owed: Bool) -> String {
        if endpoint.target == "holding_quantity" { return MoneyText.quantity(raw, strings: strings) }
        // Ledger reviews use signed account balances. Reconciliation displays
        // liabilities on the same owed basis as its editable target and evidence.
        let value = MoneyText.signedAccountValue(raw, liability: owed)
        return endpoint.currency.map { MoneyText.audit(Money(amount: value, currency: $0), strings: strings) } ?? value
    }

    var footer: some View {
        HStack {
            if isEditing && !uncertain {
                Button(strings.reconciliation("back"), action: back)
                    .keyboardShortcut(.cancelAction).disabled(busy)
                    .accessibilityIdentifier("account-reconciliation-back")
            } else if isSheet {
                Button(strings.reconciliation("close")) { dismiss() }
                    .keyboardShortcut(accountPickerOpen ? nil : .cancelAction).disabled(busy || uncertain)
                    .accessibilityIdentifier("account-reconciliation-close")
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            if let review, showsReview {
                Button(confirmationTitle) { confirm(review) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(busy)
                    .accessibilityIdentifier("account-reconciliation-confirm")
            } else if let editor {
                Button(strings.ledger("entry.preview")) { preview(editor) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(busy || stale)
                    .accessibilityIdentifier("account-reconciliation-preview")
            }
            if stale || (session == nil && summary == nil && issue != nil) {
                Button(strings.text(.retry)) { Task { await load() } }.disabled(busy || uncertain)
            }
        }
    }

    var confirmationTitle: String {
        if uncertain { return strings.ledger("entry.retryConfirm") }
        switch editor {
        case .start: return strings.reconciliation("start")
        case .finish: return strings.reconciliation("finishConfirm")
        case .item: return strings.checks("confirmCheck")
        default: return strings.ledger("entry.confirm")
        }
    }

    func item(_ id: String) -> ReconciliationItem? { checked?.items?.first { $0.id == id } }

    func itemLabel(_ item: ReconciliationItem) -> String {
        switch item.kind {
        case "scope", "balance", "cash": strings.reconciliation("kind." + item.kind) +
            (item.kind == "cash" ? " · " + (item.currency ?? "") : "")
        default: item.instrumentId.flatMap { session?.instrumentDisplayNames?[$0] } ?? item.label
        }
    }

    func isLiabilityBalance(_ item: ReconciliationItem) -> Bool {
        liability && item.kind == "balance"
    }

    func isCardBalance(_ item: ReconciliationItem) -> Bool {
        item.kind == "balance" && choice?.accountType == "credit_card"
    }

    func ledgerValueKey(_ item: ReconciliationItem) -> String {
        if isCardBalance(item) { return "ledgerCardDebt" }
        if isLiabilityBalance(item) { return "ledgerOwed" }
        switch item.kind {
        case "holding": return "quantity"
        case "product": return "productPrincipal"
        default: return "ledgerValue"
        }
    }

    func referenceValueKey(_ item: ReconciliationItem) -> String {
        if isCardBalance(item) { return "referenceCardDebt" }
        return isLiabilityBalance(item) ? "referenceOwed" : "referenceAmount"
    }

    func display(_ raw: String?, item: ReconciliationItem) -> String {
        guard let raw, !raw.isEmpty else { return strings.text(.unavailable) }
        if item.kind == "holding" { return MoneyText.quantity(raw, precision: 16, strings: strings) }
        return item.currency.map { MoneyText.audit(Money(amount: raw, currency: $0), strings: strings) } ?? strings.text(.unavailable)
    }

    func back() {
        issue = nil
        if review != nil { review = nil }
        else { editor = nil }
    }

    func begin(_ value: Editor) {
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

    func load() async {
        guard !busy else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            let choices: [ReconciliationAccountChoice] = try await AccountService.call(
                paths, .reconciliation, "account_choices", ReconciliationAccountChoice.Request(includeArchived: true))
            guard !Task.isCancelled else { return }
            accountChoices = Dictionary(uniqueKeysWithValues: choices.map { ($0.id, $0) })
            if let scopedRecord {
                summary = try await AccountService.call(paths, .reconciliation, "list", AccountService.ID(id: scopedRecord.id))
            }
            if let id = session?.id ?? initialSessionID ?? summary?.sessions.first(where: { $0.status != "completed" })?.id {
                try await readSession(id)
            }
        } catch {
            if !Task.isCancelled {
                stale = true
                issue = AccountService.error(error, strings: strings)
            }
        }
    }

    func selectAccount(_ id: String) {
        guard let session, session.account(id) != nil else { return }
        selections[session.id] = id
    }

    func fetchSession(_ id: String) async throws -> ReconciliationSession {
        try await AccountService.call(paths, .reconciliation, "workbench", AccountService.ID(id: id))
    }

    func readSession(_ id: String) async throws {
        let result = try await fetchSession(id)
        try Task.checkCancellation()
        session = result
        stale = false
        if let id = result.selectedAccount(saved: selections[result.id], preferred: preferredAccount) {
            selectAccount(id)
        }
    }

    func show(_ id: String) {
        run {
            do { try await readSession(id) }
            catch {
                stale = session?.id == id
                throw error
            }
        }
    }

    func openCorrection(_ action: Correction.Action, item: ReconciliationItem) {
        guard let session, let checked else { return }
        let link = ReconciliationAdjustment.Link(sessionId: session.id, accountId: checked.accountId, itemId: item.id,
                                                  expectedRevision: session.revision, financialRevision: checked.financialRevision)
        run {
            let account = try await AccountClient.detail(paths, id: checked.accountId).record.account
            if case .product = action {} else { ledgerOptions = try await LedgerClient.options(paths) }
            correction = Correction(action: action, account: account, link: link)
        }
    }

    func updated() {
        if let id = session?.id { show(id) }
        NotificationCenter.default.post(name: .taskChecksChanged, object: nil)
        didChange()
    }

    func request(_ verb: String, session: ReconciliationSession) {
        submit(ReconciliationAction(action: verb, sessionId: session.id, expectedRevision: session.revision))
    }

    func submit(_ command: ReconciliationAction) {
        run {
            let result: ReconciliationPreview = try await AccountService.call(paths, .reconciliation, "preview", command)
            review = .session(result)
        }
    }

    func preview(_ operation: Editor) {
        if operation == .start, let scopedRecord {
            submit(ReconciliationAction(action: "start", accountIds: [scopedRecord.id], note: note))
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
                let codec = AccountService.decimalCodec(maximum: 16, signed: true, strings: strings)
                guard case .success(let normalized) = codec.parse(raw) else {
                    issue = strings.account("tools.error.referenceValue")
                    return
                }
                value = normalized
            }
            submit(ReconciliationAction(action: "check", sessionId: session.id, expectedRevision: session.revision,
                                        accountId: checked.accountId, itemId: id, financialRevision: checked.financialRevision,
                                        outcome: outcome, source: source, referenceComparable: source?.asOfDate == today && value != nil,
                                        referenceValue: value,
                                        note: note))
        case .adjust(let id):
            guard let item = item(id), let currency = item.currency else { return }
            let quantity = item.kind == "holding"
            let link = ReconciliationAdjustment.Link(sessionId: session.id, accountId: checked.accountId, itemId: id,
                                                      expectedRevision: session.revision, financialRevision: checked.financialRevision)
            let codec = AccountService.decimalCodec(maximum: quantity ? 8 : 4, signed: isCardBalance(item), strings: strings)
            guard case .success(let amount) = codec.parse(balance) else {
                issue = strings.account("tools.error.amount")
                return
            }
            var totalCost: String?
            if quantity {
                guard case .success(let exact) = AccountService.decimalCodec(strings: strings).parse(cost) else {
                    issue = strings.account("tools.error.amount")
                    return
                }
                totalCost = exact
            }
            let request = ReconciliationAdjustment(link: link, accountId: checked.accountId, holdingId: item.holdingId,
                                                  balance: quantity ? nil : amount, currency: currency,
                                                  quantity: quantity ? amount : nil,
                                                  totalCost: totalCost, note: note)
            run {
                let result: ReconciliationAdjustmentPreview = try await AccountService.call(paths, .reconciliation, "preview_adjustment", request)
                review = .adjustment(result)
            }
        }
    }

    func quickConfirm(_ item: ReconciliationItem, asOfDate: String) {
        guard active, let session, let checked, session.canQuickConfirm(item, on: asOfDate) else { return }
        let action = ReconciliationAction(action: "check_today", sessionId: session.id, expectedRevision: session.revision,
                                          accountId: checked.accountId, itemId: item.id, financialRevision: item.financialRevision,
                                          outcome: "confirmed", source: .init(reference: "", asOfDate: asOfDate))
        run(confirming: true) {
            let plan: ReconciliationPreview = try await AccountService.call(paths, .reconciliation, "preview", action)
            let quick = Review.quickCheck(plan, itemID: item.id)
            review = quick
            try await commit(quick)
        }
    }

    func confirm(_ review: Review) {
        run(confirming: true) { try await commit(review) }
    }

    func commit(_ review: Review) async throws {
        let previousAccount = checked?.accountId
        let previousEditor = editor
        switch review {
        case .session(let plan):
            let receipt: ReconciliationSession = try await AccountService.call(
                paths, .reconciliation, "confirm", AccountService.ID(id: plan.planId))
            let refreshed = try await fetchVerifiedSession(receipt.id)
            try ReconciliationReceiptVerifier.verify(receipt: receipt, preview: plan.result, refreshed: refreshed,
                                                      closing: previousEditor == .finish)
            session = refreshed
        case .quickCheck(let plan, let itemID):
            let receipt: ReconciliationSession = try await AccountService.call(
                paths, .reconciliation, "confirm", AccountService.ID(id: plan.planId))
            guard let previousAccount else { throw ReconciliationReceiptVerifier.Failure.unverified }
            try await verifyQuickCheck(receipt: receipt, preview: plan.result, accountID: previousAccount, itemID: itemID)
        case .adjustment(let plan):
            let _: [LedgerPreview] = try await AccountService.call(paths, .reconciliation, "confirm_adjustment", AccountService.ID(id: plan.planId))
            if let id = session?.id { try await readSession(id) }
        }
        stale = false
        self.review = nil
        editor = nil
        uncertain = false
        if !review.isQuickCheck, let scopedRecord {
            if let latest: ReconciliationSummary = try? await AccountService.call(
                paths, .reconciliation, "list", AccountService.ID(id: scopedRecord.id)) {
                summary = latest
            }
        }
        if case .item(let itemID) = previousEditor, let previousAccount {
            advanceAfterCheck(accountID: previousAccount, itemID: itemID)
        }
        NotificationCenter.default.post(name: .taskChecksChanged, object: nil)
        didChange()
    }

    func fetchVerifiedSession(_ id: String) async throws -> ReconciliationSession {
        do { return try await fetchSession(id) }
        catch { throw ReconciliationReceiptVerifier.Failure.unverified }
    }

    func verifyQuickCheck(receipt: ReconciliationSession, preview: ReconciliationSession,
                                  accountID: String, itemID: String) async throws {
        let refreshed = try await fetchVerifiedSession(receipt.id)
        try ReconciliationReceiptVerifier.verifyQuickCheck(receipt: receipt, preview: preview, refreshed: refreshed,
                                                            accountID: accountID, itemID: itemID)
        session = refreshed
        advanceAfterCheck(accountID: accountID, itemID: itemID)
    }

    func advanceAfterCheck(accountID: String, itemID: String) {
        guard let session, session.status == "in_progress", let account = session.account(accountID) else { return }
        if account.progress == .done {
            reveal = .completion
        } else {
            let items = orderedChecks(account)
            guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
            let remaining = Array(items.dropFirst(index + 1)) + items.prefix(index)
            let next = firstOutstandingCheck(in: remaining)
            reveal = .item(next?.id ?? itemID)
        }
    }

    func orderedChecks(_ account: ReconciliationSession.CheckedAccount) -> [ReconciliationItem] {
        CheckGroup.allCases.flatMap { group in (account.items ?? []).filter(group.includes) }
    }

    func firstOutstandingCheck(in items: [ReconciliationItem]) -> ReconciliationItem? {
        items.first { $0.outcome == "pending" } ?? items.first { $0.recheckRequired || $0.outcome != "confirmed" }
    }

    func run(confirming: Bool = false, _ work: @escaping () async throws -> Void) {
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
                        do { try await readSession(id) }
                        catch { stale = true }
                    }
                }
                if uncertain, editor == .finish {
                    issue = strings.reconciliation("verifyFinish")
                } else if uncertain && review?.isQuickCheck == true {
                    issue = strings.reconciliation("verifyCheck")
                } else {
                    issue = AccountService.error(error, strings: strings)
                }
            }
        }
    }
}
