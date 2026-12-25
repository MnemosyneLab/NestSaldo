import SwiftUI

extension LedgerEntryEditor {
    var footer: some View {
        ReviewFooter(strings: strings, id: "ledger-entry", reviewing: plan != nil, busy: work != nil,
                     uncertain: confirmationUncertain, canPreview: !allowedKinds.isEmpty, confirmationFocus: $confirmFocused,
                     cancel: cancel, edit: back, preview: preview, confirm: confirm)
    }

    func review(_ preview: LedgerPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionPanel(style: .inset) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        EntityIcon(artwork: DirectoryIcons.activityKindArtwork(draft.kind.artworkKind), size: 28)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(kindLabel(draft.kind)).font(.headline)
                            if let calendar = options.calendar {
                                Text(timestamp(preview.activity.effectiveAt, calendar: calendar))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("ledger-entry-review-time")
                            }
                        }
                    }
                    reviewFacts(preview)
                }
            }
            ForEach(Array((preview.review ?? []).enumerated()), id: \.offset) { _, endpoint in
                SectionPanel(style: .inset) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(endpoint.instrument ?? reviewAccountName(endpoint)).font(.subheadline.weight(.semibold))
                        fact("entry.before", exact(endpoint.before, currency: endpoint.currency))
                        fact("entry.delta", exact(endpoint.delta, currency: endpoint.currency),
                             tone: MoneyText.changeTone(for: endpoint.delta))
                        if let account = account(id: endpoint.accountId)?.account, account.accountType == "credit_card",
                           endpoint.target == "account_value" {
                            if draft.kind == .payment && MoneyText.direction(of: endpoint.before) < 0 &&
                                MoneyText.direction(of: endpoint.after) >= 0 {
                                Text(strings.ledger("card.paidOff")).font(.callout.weight(.medium))
                                    .accessibilityIdentifier("ledger-entry-card-paid-off")
                            }
                            fact(MoneyText.cardBalanceKey(endpoint.after), exact(endpoint.after, currency: endpoint.currency),
                                 identifier: "ledger-entry-card-balance")
                        } else {
                            fact("entry.after", exact(endpoint.after, currency: endpoint.currency))
                        }
                    }
                }
            }
            if let note = preview.activity.note, !note.isEmpty {
                SectionPanel(style: .inset) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(strings.ledger("entry.note")).font(.caption).foregroundStyle(.secondary)
                        Text(note).textSelection(.enabled)
                    }
                }
            }
        }
        .padding(.vertical, 3)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("ledger-entry-review")
    }

    func reviewAccountName(_ endpoint: LedgerReview) -> String {
        options.disambiguatedAccount(endpoint.accountId, fallback: endpoint.accountName)
    }

    @ViewBuilder func reviewFacts(_ preview: LedgerPreview) -> some View {
        let conversion = draft.kind == .conversion
        if let sent = preview.effects.first(where: { $0.role == "transfer_from" })?.money,
           let received = preview.effects.first(where: { $0.role == "transfer_to" })?.money {
            fact(conversion ? "entry.sold" : "entry.sent", exact(sent.amount, currency: sent.currency),
                 identifier: "ledger-entry-review-sent")
            if let fee = preview.effects.first(where: { $0.role == "fee" })?.money {
                fact("entry.reviewFee", exact(fee.amount, currency: fee.currency), identifier: "ledger-entry-review-fee")
                if !intent.isFix, let debit = preview.review?.first(where: {
                    $0.currency == sent.currency && MoneyText.direction(of: $0.delta) < 0
                })?.delta {
                    fact("entry.sentTotal", exact(String(debit.dropFirst()), currency: sent.currency))
                }
            }
            fact(conversion ? "entry.bought" : "entry.received", exact(received.amount, currency: received.currency),
                 identifier: "ledger-entry-review-received")
            if let rate = preview.derivedRate, sent.currency != received.currency {
                fact("entry.rate", MoneyText.exchangeRate(rate, base: sent.currency, quote: received.currency, strings: strings),
                     identifier: "ledger-entry-review-rate")
            }
        } else if let principal = preview.effects.first(where: { $0.role == "principal" })?.money {
            fact(primaryAmountKey, exact(principal.amount, currency: principal.currency))
            if let fee = preview.effects.first(where: { $0.role == "fee" })?.money {
                fact(feeKey, exact(fee.amount, currency: fee.currency))
            }
        } else if draft.kind.cardReason != nil, let effect = preview.effects.first,
                  let amount = LedgerActivityPresentation(activity: preview.activity, names: LedgerActivityNames(options),
                                                          strings: strings).effectAmount(effect) {
            fact("entry.amount", amount.value)
                .help(amount.exact)
        } else if draft.kind.command != Kind.value.rawValue && draft.kind != .cashBalance, let amount = preview.effects.first?.money {
            fact("entry.amount", exact(amount.amount, currency: amount.currency))
        }
        if draft.kind.hasReason { fact("entry.reason", strings.ledger("reason." + preview.activity.reason)) }
        if reconciliation == nil, let account = account(id: draft.accountID)?.account,
           let key = draft.kind.reportHintKey(reason: preview.activity.reason, account: account, options: options) {
            let muted = key == "entry.reportOutsideCashFlow" || key == "entry.reportExcludedAccount"
            StatusBadge(label: strings.ledger(key),
                        symbol: muted ? "info.circle" : "doc.text",
                        tone: .neutral,
                        style: .inline)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ledger-entry-review-cash-flow")
        }
    }

    func fact(_ key: String, _ value: String, identifier: String? = nil, tone: ProductTone? = nil) -> some View {
        LabeledContent(strings.ledger(key)) {
            Text(value)
                .font(key == "entry.reason" ? .callout : .financialAmount(.callout))
                .financialValueTone(tone)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .accessibilityIdentifier(identifier ?? "ledger-" + key)
    }

    func exact(_ value: String, currency: String?) -> String {
        currency.map { MoneyText.audit(Money(amount: value, currency: $0), strings: strings) }
            ?? MoneyText.quantity(value, strings: strings)
    }

    func kindLabel(_ kind: Kind) -> String {
        kind == .payment && (isCreditCard || context?.accountType == "credit_card")
            ? strings.ledger("action.card_payment") : kind.label(strings)
    }

    func account(id: String?) -> LedgerAccountRecord? {
        options.accounts.first { $0.account.id == id }
    }

    func effectiveCurrency(_ choice: String?, account: LedgerAccount?) -> String {
        if let account, !account.holdings { return account.defaultCurrency }
        return choice ?? account?.defaultCurrency ?? options.baseCurrency
    }

    static func localizedDraft(_ value: String?, strings: AppLocalization) -> String {
        (value ?? "").replacingOccurrences(of: ".", with: strings.locale.decimalSeparator ?? ".")
    }

    static func load(_ source: LedgerChangeRequest, into initial: inout Draft, strings: AppLocalization) {
        let raw: (amount: String?, received: String?, fee: String?)
        switch initial.kind {
        case .moneyIn, .moneyOut, .cardPurchase, .cardRefund, .liabilityIncrease, .liabilityDecrease, .cashBalance:
            initial.accountID = source.accountId
            initial.currency = source.currency
            raw = (source.amount, nil, nil)
        case .transfer:
            initial.accountID = source.fromAccountId
            initial.peerID = source.toAccountId
            initial.currency = source.sentCurrency
            initial.peerCurrency = source.receivedCurrency
            raw = (source.sent, source.received, source.fee)
        case .conversion:
            initial.accountID = source.accountId
            initial.currency = source.soldCurrency
            initial.peerCurrency = source.boughtCurrency
            raw = (source.sold, source.bought, source.fee)
        case .value, .debtBalance:
            initial.accountID = source.accountId
            initial.currency = source.newValueCurrency
            raw = (source.newValue, nil, nil)
        case .draw, .cashAdvance, .payment, .overpaymentReturn:
            initial.accountID = source.debtAccountId
            initial.peerID = source.cashAccountId
            initial.currency = source.principalCurrency
            raw = (source.principal, nil, source.interestOrFee ?? source.fee)
        }
        initial.amount = localizedDraft(raw.amount, strings: strings)
        initial.received = localizedDraft(raw.received, strings: strings)
        initial.fee = localizedDraft(raw.fee, strings: strings)
        initial.reason = source.reason ?? ""
        initial.note = source.note ?? ""
    }

    func normalizeDraft() {
        if let first = allowedKinds.first, !allowedKinds.contains(draft.kind) { changeKind(first) }
        if draft.accountID == nil && primaryAccounts.count == 1 { draft.accountID = primaryAccounts.first?.account.id }
        if draft.kind.hasPeer && draft.peerID == nil && peerAccounts.count == 1 { draft.peerID = peerAccounts.first?.account.id }
    }

    func changeKind(_ kind: Kind) {
        guard kind != draft.kind else { return }
        let previousID = draft.accountID
        var next = Draft(kind: kind, date: draft.date, time: draft.time, exactTime: draft.exactTime)
        next.note = draft.note
        if let context, !intent.isFix {
            switch kind.endpoint(for: context) {
            case .primary: next.accountID = context.id
            case .peer: next.peerID = context.id
            }
        } else if let previous = account(id: previousID)?.account, kind.accepts(previous, at: .primary) {
            next.accountID = previousID
        }
        draft = next
        normalizeDraft()
    }

    func changeTransferDirection(_ direction: TransferDirection) {
        guard direction != draft.transferDirection, let id = lockedID else { return }
        draft.transferDirection = direction
        let sourceID = draft.accountID
        let sourceCurrency = draft.currency
        draft.accountID = direction == .outgoing ? id : draft.peerID
        draft.peerID = direction == .incoming ? id : sourceID
        draft.currency = draft.peerCurrency
        draft.peerCurrency = sourceCurrency
        draft.amount = ""
        draft.received = ""
        draft.fee = ""
        normalizeDraft()
    }

    func updateCurrencies(_ update: () -> Void) {
        let priorCurrency = currency
        let priorPeerCurrency = otherCurrency
        update()
        if currency != priorCurrency {
            draft.amount = ""
            draft.fee = ""
        }
        if otherCurrency != priorPeerCurrency { draft.received = "" }
    }

    static func iso(_ date: Date) -> String {
        Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date)
    }

    static func instant(_ value: String?) -> Date? {
        guard let value else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value)) ??
            (try? Date.ISO8601FormatStyle().parse(value))
    }

    func timestamp(_ value: String, calendar: LedgerCalendar) -> String {
        guard let date = Self.instant(value) else { return value }
        return strings.withTimeZone(calendar.calendar.timeZone).timestamp(date, precision: .second)
    }

    func useNow() {
        guard let calendar = options.calendar else { return }
        let now = clock()
        draft.date = now
        draft.time = calendar.localTime(at: now)
        draft.exactTime = Self.iso(now)
    }

    func parseAmount(_ raw: String, at field: Field, allowZero: Bool = false) -> String? {
        let rules = field == .amount && allowsSignedAmount ? Self.signedRules : Self.rules
        guard case .success(let value) = rules.parse(raw, locale: strings.locale),
              allowZero || MoneyText.direction(of: value) > 0 else {
            show("entry.invalidAmount", at: field)
            return nil
        }
        return value
    }

    func command() -> LedgerChangeRequest? {
        let kind = draft.kind
        guard allowedKinds.contains(kind), let first = draft.accountID,
              primaryAccounts.contains(where: { $0.account.id == first }) else {
            show("entry.requiredAccount", at: .account)
            return nil
        }
        if kind.hasPeer && !peerAccounts.contains(where: { $0.account.id == draft.peerID }) {
            show("entry.requiredAccount", at: .peer)
            return nil
        }
        if kind == .conversion && currency == otherCurrency {
            show("entry.distinctCurrencies", at: .peerCurrency)
            return nil
        }
        guard let amount = parseAmount(draft.amount, at: .amount, allowZero: kind.command == Kind.value.rawValue || kind == .cashBalance) else { return nil }
        let received: String
        if hasReceived {
            guard let value = parseAmount(draft.received, at: .received) else { return nil }
            received = value
        } else {
            received = amount
        }
        var fee: String?
        if kind.hasFee && !draft.fee.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let value = parseAmount(draft.fee, at: .fee, allowZero: true) else { return nil }
            if MoneyText.direction(of: value) > 0 { fee = value }
        }
        var request = LedgerChangeRequest(kind: kind.command)
        switch kind {
        case .moneyIn, .moneyOut, .cardPurchase, .cardRefund, .liabilityIncrease, .liabilityDecrease, .cashBalance:
            request.accountId = first
            request.amount = amount
            request.currency = currency
        case .transfer:
            request.fromAccountId = first
            request.toAccountId = draft.peerID
            request.sent = amount
            request.sentCurrency = currency
            request.received = received
            request.receivedCurrency = otherCurrency
        case .conversion:
            request.accountId = first
            request.sold = amount
            request.soldCurrency = currency
            request.bought = received
            request.boughtCurrency = otherCurrency
        case .value, .debtBalance:
            request.accountId = first
            request.newValue = amount
            request.newValueCurrency = currency
        case .draw, .cashAdvance, .payment, .overpaymentReturn:
            request.debtAccountId = first
            request.cashAccountId = draft.peerID
            request.principal = amount
            request.principalCurrency = currency
        }
        if let fee {
            if kind == .payment {
                request.interestOrFee = fee
                request.interestOrFeeCurrency = currency
            } else {
                request.fee = fee
                request.feeCurrency = currency
            }
        }
        if kind.hasReason { request.reason = selectedReason }
        let note = draft.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty { request.note = note }
        if kind == .cashBalance { return request }
        if let exactTime = draft.exactTime {
            request.effectiveAt = exactTime
        } else if let calendar = options.calendar {
            guard case .unique = calendar.resolve(day: draft.date, time: draft.time, preserving: nil) else {
                show("entry.invalidDateTime", at: .time)
                return nil
            }
            request.effectiveLocalDate = calendar.label(draft.date)
            request.effectiveLocalTime = draft.time.wireValue
        } else {
            show("entry.invalidDateTime", at: .date)
            return nil
        }
        return request
    }

    func show(_ key: String, at field: Field? = nil) {
        issue = Issue(field: field, message: strings.ledger(key))
        if work == nil { focusIssue(field) }
    }

    func focusIssue(_ field: Field?) {
        switch field {
        case .amount: amountFocused = true
        case .received: receivedFocused = true
        case .fee: feeFocused = true
        default: focused = field
        }
        issueFocused = true
    }

    func preview() {
        guard work == nil, plan == nil else { return }
        issue = nil
        guard var command = command() else { return }
        if let reconciliation {
            command.reconciliationLink = reconciliation
            command.reason = "reconciliation"
        }
        guard lifecycle.beginPreview() else { return }
        Task { @MainActor in
            do {
                let review = try await LedgerClient.preview(paths, operation: reconciliation == nil ? intent.operation : "record_reconciliation",
                                                      activityID: intent.original?.id, command: command)
                lifecycle.finishPreview(review)
            } catch {
                lifecycle.finishPreview(nil)
                showPreviewError(error)
            }
        }
    }

    func confirm() {
        guard let plan = lifecycle.beginConfirmation() else { return }
        issue = nil
        Task { @MainActor in
            do {
                let receipt = try await LedgerClient.confirm(paths, planID: plan.planId)
                lifecycle.finishConfirmation()
                didSave(receipt.activity.id)
                dismiss()
            } catch {
                let stale = failureCode(error) == "stale_preview"
                let recovered = lifecycle.rejectConfirmation(definitively: stale || error is LedgerFieldFailure)
                if recovered {
                    discard(plan)
                    if stale { show("entry.stale") }
                    else { showPreviewError(error) }
                } else {
                    show("entry.confirmError")
                }
            }
        }
    }

    func showPreviewError(_ error: Error) {
        if let issue = LedgerFundingIssue(error) {
            show(issue.key, at: issue == .fee ? .fee : .amount)
            return
        }
        guard let failure = error as? LedgerFieldFailure else {
            show("entry.previewError")
            return
        }
        switch failure.field {
        case "accountId", "fromAccountId", "debtAccountId":
            show("entry.requiredAccount", at: .account)
        case "toAccountId", "cashAccountId":
            show("entry.requiredAccount", at: .peer)
        case "effectiveAt":
            show("entry.invalidDateTime", at: .date)
        case "effectiveLocalDate", "date":
            show("entry.invalidDateTime", at: .date)
        case "effectiveLocalTime", "time":
            show("entry.invalidDateTime", at: .time)
        case "currency", "soldCurrency", "sentCurrency", "newValueCurrency":
            show("entry.previewError", at: .currency)
        case "receivedCurrency", "boughtCurrency":
            show("entry.previewError", at: .peerCurrency)
        case "principal", "amount", "newValue", "sent", "sold":
            show("entry.invalidAmount", at: .amount)
        case "received", "bought":
            show("entry.invalidAmount", at: .received)
        case "fee", "interestOrFee":
            show("entry.invalidAmount", at: .fee)
        case "reason":
            show("entry.previewError", at: .reason)
        case "note":
            show("entry.previewError", at: .note)
        default:
            show("entry.previewError")
        }
    }

    func failureCode(_ error: Error) -> String? {
        if let failure = error as? LedgerFieldFailure { return failure.code }
        if case LedgerFailure.backend(let code) = error { return code }
        return nil
    }

    func discard(_ plan: LedgerPlan) {
        Task { try? await LedgerClient.discard(paths, planID: plan.planId) }
    }

    func back() {
        guard let plan = lifecycle.abandon() else { return }
        issue = nil
        discard(plan)
    }

    func cancel() {
        guard work == nil, !confirmationUncertain else { return }
        back()
        dismiss()
    }
}
