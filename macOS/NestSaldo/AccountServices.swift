import Foundation

enum AccountService {
    enum Area: Sendable { case reconciliation, products, tasks }
    struct ID: Encodable, Sendable { let id: String }

    static func call<Request: Encodable, Response: Decodable & Sendable>(
        _ paths: LedgerPaths, _ area: Area, _ operation: String, _ request: Request
    ) async throws -> Response {
        let payload = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        return try await BridgeClient.withManagement(paths: paths) { session in
            try BridgeClient.withText(operation) { verb in
                try BridgeClient.withText(payload) { input in
                    switch area {
                    case .reconciliation:
                        try BridgeClient.read(endpoint: "nestsaldo_account_reconciliation") { nestsaldo_account_reconciliation(session, verb, input, $0) }
                    case .products:
                        try BridgeClient.read(endpoint: "nestsaldo_account_products") { nestsaldo_account_products(session, verb, input, $0) }
                    case .tasks:
                        try BridgeClient.read(endpoint: "nestsaldo_tasks_and_checks") { nestsaldo_tasks_and_checks(session, verb, input, $0) }
                    }
                }
            }
        }
    }

    static func code(_ error: any Error) -> String? {
        if let problem = error as? LedgerFieldFailure { return problem.code }
        if let failure = error as? LedgerFailure, case .backend(let code) = failure { return code }
        return nil
    }

    static func canReviewAgain(_ error: any Error) -> Bool {
        ["stale_preview", "conflict", "revision_conflict", "validation", "invalid_change_time", "not_found", "insufficient_funds"].contains(code(error) ?? "")
    }

    static func error(_ error: any Error, strings: AppLocalization) -> String {
        let field = (error as? LedgerFieldFailure)?.field
        let code = code(error)
        if ["conflict", "revision_conflict", "stale_preview"].contains(code ?? "") { return strings.account("tools.changed") }
        if let detail = field ?? code {
            let key = "tools.error." + detail
            let localized = strings.account(key)
            if localized != "catalog.account." + key { return localized }
        }
        return strings.account("tools.error")
    }

    static func decimalCodec(maximum: Int = 4, signed: Bool = false, strings: AppLocalization) -> DraftDecimalCodec {
        let rules = DecimalDraftRules(allowsNegative: signed, integerDigits: 18, fractionDigits: maximum)
        return DraftDecimalCodec(locale: strings.locale, rules: rules)
    }
}

struct ReconciliationAccountChoice: Decodable, Sendable, Identifiable {
    let id, name, accountType, currency, trackingMode, displayIconKey: String
    let institutionId, institutionName, institutionIconType: String?
    let usesTypeIcon: Bool
    let archived, liability: Bool?

    struct Request: Encodable, Sendable { let includeArchived: Bool }
}

struct ReconciliationSummary: Decodable, Sendable {
    let sessions: [ReconciliationSession]
    let last: ReconciliationSession?
}

struct ReconciliationCounts: Decodable, Sendable {
    let pending, confirmed, skipped, unresolved: Int
    var incomplete: Bool { pending > 0 || skipped > 0 || unresolved > 0 }
    var total: Int { pending + confirmed + skipped + unresolved }
}

struct ReconciliationSession: Decodable, Sendable, Identifiable {
    let id, status, startedAt, note: String
    let completedAt, closingNote: String?
    let accountIds: [String]?
    let accountNames: [String]?
    let accounts: [CheckedAccount]?
    let revision: Int
    let partial: Bool
    let counts: ReconciliationCounts
    let ledgerDate: String?
    let quickProductItemIds: [String]?
    let instrumentDisplayNames: [String: String]?

    struct CheckedAccount: Decodable, Sendable, Identifiable {
        let accountId: String
        var id: String { accountId }
        let name: String
        let currency, mode: String?
        let priorSuccessfulAt, lastSuccessfulAt, outcome: String?
        let financialRevision: Int
        let recheckRequired: Bool
        let inventoryCoverageGap, financialRevisionChanged: Bool?
        let counts: ReconciliationCounts
        let items: [ReconciliationItem]?

        enum Progress: String {
            case done, notStarted, working, attention, recheck
        }

        var progress: Progress {
            if recheckRequired { return .recheck }
            if inventoryCoverageGap == true || counts.skipped > 0 || counts.unresolved > 0 { return .attention }
            if !counts.incomplete && counts.confirmed > 0 { return outcome == "confirmed" ? .done : .attention }
            if counts.confirmed > 0 || items?.contains(where: { $0.checkedAt != nil }) == true { return .working }
            return .notStarted
        }
    }

    var displayStatusKey: String { partial ? "partial" : "status." + status }

    var accountWork: [CheckedAccount] { accounts ?? [] }
    var affectedAccounts: [CheckedAccount] { accountWork.filter { $0.progress != .done } }
    var readyToFinish: Bool { !accountWork.isEmpty && affectedAccounts.isEmpty && !counts.incomplete }

    func lastSuccessfulDate(for account: CheckedAccount) -> String? {
        if let lastSuccessfulAt = account.lastSuccessfulAt, !lastSuccessfulAt.isEmpty { return lastSuccessfulAt }
        if status == "completed", account.outcome == "confirmed", let completedAt { return completedAt }
        return account.priorSuccessfulAt
    }

    func selectedAccount(saved: String?, preferred: String?) -> String? {
        saved.flatMap { account($0)?.accountId } ?? preferred.flatMap { account($0)?.accountId }
            ?? affectedAccounts.first?.accountId ?? accountWork.first?.accountId
    }

    func nextUnfinished(after id: String) -> String? {
        guard let index = accountWork.firstIndex(where: { $0.accountId == id }) else { return nil }
        return accountWork.dropFirst(index + 1).first { $0.progress != .done }?.accountId
            ?? accountWork.prefix(index).first { $0.progress != .done }?.accountId
    }

    func canQuickConfirm(_ item: ReconciliationItem, on date: String) -> Bool {
        if item.kind == "product" {
            return ledgerDate == date && quickProductItemIds?.contains(item.id) == true
        }
        return item.canQuickConfirm
    }

    func account(_ id: String) -> CheckedAccount? { accounts?.first { $0.accountId == id } }
}

struct ReconciliationSource: Codable, Equatable, Sendable {
    let reference: String
    let asOfDate: String
    var asOfTime: String? = nil
    var timezone: String? = nil
}

struct ReconciliationItem: Decodable, Sendable, Identifiable {
    let id, kind, label, outcome, note: String
    let currency, holdingId, instrumentId, productId, value, cost, referenceValue, checkedAt: String?
    let archivedNonzero, referenceComparable: Bool?
    let financialRevision: Int
    let source: ReconciliationSource
    let recheckRequired: Bool
    let attempts: [Attempt]?

    struct Attempt: Decodable, Sendable {
        let outcome, note, checkedAt: String
        let financialRevision: Int
        let value, cost, referenceValue: String?
        let source: ReconciliationSource
    }

    var canAdjust: Bool { ["balance", "cash", "holding"].contains(kind) && currency != nil && archivedNonzero != true }

    var canQuickConfirm: Bool {
        outcome == "pending" && (attempts?.count ?? 0) < 100 &&
            (kind == "scope" || (canAdjust && value != nil && (kind != "holding" || cost != nil)))
    }
}

struct ReconciliationChange: Decodable, Sendable, Identifiable {
    struct Evidence: Decodable, Sendable {
        let activityId, kind, amount, currency, productName, instrumentName: String?
    }

    let factId, accountId, family, effectiveAt: String
    let afterCompletion: Bool
    let evidence: Evidence?
    var id: String { accountId + ":" + family + ":" + factId }
}

struct ReconciliationLinkRecord: Decodable, Sendable, Identifiable {
    struct Evidence: Decodable, Sendable {
        struct Committed: Decodable, Sendable {
            struct Effect: Decodable, Sendable {
                let accountId, amount, currency: String?

                var money: Money? {
                    guard let amount, let currency else { return nil }
                    return Money(amount: amount, currency: currency)
                }
            }

            let kind, effectiveAt: String?
            let effects: [Effect]?
        }

        let committed: Committed?
    }

    let accountId, itemId, operationId, family: String
    let evidence: Evidence?
    var id: String { accountId + ":" + itemId + ":" + operationId }
}

struct ReconciliationAction: Encodable, Sendable {
    let action: String
    var sessionId: String?
    var expectedRevision: Int?
    var accountIds: [String]?
    var accountId, itemId: String?
    var financialRevision: Int?
    var outcome: String?
    var source: ReconciliationSource?
    var referenceComparable: Bool?
    var referenceValue: String?
    var note: String?
    var allowPartial: Bool?
}

struct ReconciliationPreview: Decodable, Sendable {
    let planId: String
    let result: ReconciliationSession
    let comparison: Comparison?

    struct Comparison: Decodable, Sendable {
        let current, reference, difference: String
    }
}

struct ReconciliationAdjustment: Encodable, Sendable {
    struct Link: Codable, Sendable {
        let sessionId, accountId, itemId: String
        let expectedRevision, financialRevision: Int
    }

    let link: Link
    let accountId: String
    var holdingId, balance, currency, quantity, totalCost: String?
    let note: String
}

struct ReconciliationAdjustmentPreview: Decodable, Sendable {
    let planId: String
    let changes: [LedgerPreview]?
}

struct AccountProduct: Decodable, Sendable, Identifiable {
    let id, accountId, currency, kind, name, startOn, interestMode, state, displayState: String
    let shortName, note, maturityOn, annualRate, interestPaidThroughOn: String?
    let principal: Money
    let currentValue, maturityInterest: Money?
    let policy: Policy
    let revision: Int

    struct Policy: Decodable, Sendable {
        let accessKind, earlyKind: String
        let unlockOn, dayBasis, receiptOnOverride, earlyDayBasis, earlyAmountMode, note: String?
        let settlementDays, earlySettlementDays: Int?
        let normalExitFee, earlyFee, earlyGrossAmount: Money?

        var input: ProductPolicy {
            ProductPolicy(accessKind: accessKind, earlyKind: earlyKind,
                          unlockOn: unlockOn, dayBasis: dayBasis, receiptOnOverride: receiptOnOverride,
                          earlyDayBasis: earlyDayBasis, earlyAmountMode: earlyAmountMode, note: note,
                          settlementDays: settlementDays, earlySettlementDays: earlySettlementDays,
                          normalExitFee: normalExitFee?.amount,
                          earlyFee: earlyFee?.amount, earlyGrossAmount: earlyGrossAmount?.amount)
        }
    }
}

struct AccountProductDetail: Decodable, Sendable, Identifiable {
    let product: AccountProduct
    let permittedActions: [String]
    var id: String { product.id }
}

struct AccountProductOperation: Decodable, Sendable, Identifiable {
    let id, kind, effectiveAt, createdAt: String
    let reversedByOperationId: String?
}

struct AccountProductOperations: Decodable, Sendable {
    struct Undo: Decodable, Sendable {
        let allowed: Bool
        let operation: AccountProductOperation?
    }

    let operations: [AccountProductOperation]
    let next: String?
    let undo: Undo
}

struct ProductTerms: Encodable, Sendable {
    let kind, name, startOn, interestMode: String
    var shortName, note, maturityOn, annualRate, annualRatePercent, maturityInterest, interestPaidThroughOn: String?
}

struct ProductPolicy: Encodable, Sendable {
    var accessKind = "on_request"
    var earlyKind = "not_allowed"
    var unlockOn: String?
    var dayBasis: String? = "calendar"
    var receiptOnOverride, earlyDayBasis, earlyAmountMode, note: String?
    var settlementDays: Int? = 0
    var earlySettlementDays: Int?
    var normalExitFee: String? = "0"
    var earlyFee, earlyGrossAmount: String?
}

struct ProductCommand: Encodable, Sendable {
    let kind: String
    var reconciliationLink: ReconciliationAdjustment.Link?
    var open: Opening?
    var recordExisting: Existing?
    var receiveInterest: Interest?
    var settle: Settlement?
    var undo: Undo?

    struct Opening: Encodable, Sendable {
        let accountId, currency, principal: String
        var openingFee, effectiveLocalDate, effectiveLocalTime: String?
        let terms: ProductTerms
        let policy: ProductPolicy
    }
    struct Existing: Encodable, Sendable {
        let accountId, currency, principal, totalCostBasis, currentValue: String
        let cashExcludesProduct: Bool
        let terms: ProductTerms
        let policy: ProductPolicy
    }
    struct Interest: Encodable, Sendable {
        let productId, amount: String
        var interestPaidThroughOn, remainingInterest, effectiveLocalDate, effectiveLocalTime: String?
    }
    struct Settlement: Encodable, Sendable {
        let productId: String
        var returnedPrincipal, interest, grossProceeds, fee: String?
        var effectiveLocalDate, effectiveLocalTime: String?
    }
    struct Undo: Encodable, Sendable { let operationId: String }
}

struct ProductOperationPreview: Decodable, Sendable {
    let reviewedStateHash, localDate: String
    let cashBefore, cashAfter: [Money]
    let productBefore, productAfter, netWorthDelta: Money?
    let warnings, assumptions, missingFields: [String]?
}

struct ProductOperationConfirmation: Encodable, Sendable {
    let command: ProductCommand
    let mutationId, reviewedStateHash: String
}

struct ProductOperationReceipt: Decodable, Sendable {
    let operationId: String
}

struct ProductValuationCommand: Encodable, Sendable {
    let productId, amount: String
    let observedAt: String
    var reconciliationLink: ReconciliationAdjustment.Link?
}

struct ProductValuationReview: Decodable, Sendable {
    struct Preview: Decodable, Sendable {
        let currentValueBefore, currentValueAfter, netWorthDelta: Money?
        let reviewedStateHash: String
    }

    let preview: Preview
    let token: String
}

struct ProductValuationConfirmation: Encodable, Sendable {
    let command: ProductValuationCommand
    let mutationId, reviewedStateHash, token: String
}

struct ProductTermsUpdate: Encodable, Sendable {
    var reconciliationLink: ReconciliationAdjustment.Link?
    let productId: String
    let expectedRevision: Int
    let terms: ProductTerms
    let policy: ProductPolicy
}


enum ReconciliationReceiptVerifier {
    enum Failure: Error { case unverified }

    static func verify(receipt: ReconciliationSession, preview: ReconciliationSession,
                       refreshed: ReconciliationSession, closing: Bool = false) throws {
        guard receipt.id == preview.id, refreshed.id == receipt.id, receipt.revision == preview.revision,
              refreshed.revision >= receipt.revision else { throw Failure.unverified }
        if closing {
            guard refreshed.status == "completed", refreshed.revision == receipt.revision,
                  refreshed.completedAt == preview.completedAt, refreshed.partial == preview.partial,
                  refreshed.closingNote == preview.closingNote else { throw Failure.unverified }
        }
    }

    static func verifyQuickCheck(receipt: ReconciliationSession, preview: ReconciliationSession,
                                 refreshed: ReconciliationSession, accountID: String, itemID: String) throws {
        try verify(receipt: receipt, preview: preview, refreshed: refreshed)
        guard let expected = preview.account(accountID)?.items?.first(where: { $0.id == itemID })?.attempts?.last,
              let item = refreshed.account(accountID)?.items?.first(where: { $0.id == itemID }),
              item.attempts?.contains(where: {
                  $0.checkedAt == expected.checkedAt && $0.outcome == "confirmed" &&
                      $0.financialRevision == expected.financialRevision && $0.source == expected.source &&
                      $0.value == expected.value && $0.cost == expected.cost
              }) == true else { throw Failure.unverified }
    }
}
