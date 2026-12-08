import SwiftUI

struct UpcomingItems: Decodable, Sendable {
    let asOf, localDate, timezone, windowStartOn, windowEndOn, completeness: String
    let scopeWarnings: [String]
    let counts: Counts
    let items: [Item]
    let dataChecks: [DataCheck]

    struct Counts: Decodable, Sendable {
        let attention, scheduled, eligible, dataChecks: Int
    }

    struct Target: Decodable, Sendable, Hashable {
        let kind: String
        let productId: String?
    }

    struct Item: Decodable, Sendable, Identifiable {
        let id, occurrenceKey, displayName, accountId, kind, phase, group, receiptBasis, amountRole, amountStatus: String
        let accountName, productId, maturityOn, eligibilityOn, estimatedReceiptOn, sortOn: String?
        let daysFromToday: Int?
        let amount: Money?
        let reasonCodes, assumptions: [String]
        let primaryTarget: Target
        let targets: [Target]
    }

    struct DataCheck: Decodable, Sendable, Identifiable {
        let id, displayName, category: String
        let productId, anchorOn, relatedActionId: String?
        let reasonCodes: [String]
        let target: Target
        let targets: [Target]
    }
}

struct ReviewAlertPage: Decodable, Sendable {
    let items: [Item]?
    let nextCursor, publishedOn: String?
    let projectionStatus: String
    let summary: Summary

    struct Summary: Decodable, Sendable {
        let actionableRules, matchedGroups: Int
    }

    struct Item: Decodable, Sendable, Identifiable {
        let instrumentId, displayName, instrumentType, currency, status: String
        let rules: [ReviewAlertRule]?
        var id: String { instrumentId }
    }
}

enum ChecksClient {
    struct Empty: Encodable, Sendable {}
    struct AlertRequest: Encodable, Sendable {
        struct Filter: Encodable, Equatable, Sendable {
            var status = "unignored"
            var instrumentType = ""
            var query = ""
        }
        var filter = Filter()
        var cursor = ""
        var pageSize = 25
    }

    static func sessions(_ paths: LedgerPaths) async throws -> [ReconciliationSession] {
        try await AccountService.call(paths, .reconciliation, "list_all", Empty())
    }

    static func upcoming(_ paths: LedgerPaths) async throws -> UpcomingItems {
        try await AccountService.call(paths, .tasks, "upcoming", Empty())
    }

    static func reviewAlerts(_ paths: LedgerPaths, _ request: AlertRequest = .init()) async throws -> ReviewAlertPage {
        try await AccountService.call(paths, .tasks, "review_alerts", request)
    }
}
