import Foundation

extension AppLocalization {
    func review(_ key: String, _ arguments: String...) -> String {
        let template = catalog("catalog.tasks.review." + key)
        return arguments.isEmpty ? template : String(format: template, locale: locale, arguments: arguments)
    }

    func reviewReason(_ code: String) -> String {
        let key = "reasons." + code
        let name = review(key)
        return name == "catalog.tasks.review." + key ? review("unknownReason") : name
    }
}

struct ReviewWindow: Decodable, Sendable {
    let truth, windowStart, windowEnd: String
    let hitCount, falseCount, unknownCount: Int
}

struct ReviewAssessment: Decodable, Sendable, Identifiable {
    let on, truth: String
    let leaves: [Leaf]?
    let predicate: ReviewPredicate?
    var id: String { on }

    struct Leaf: Decodable, Sendable {
        let metric, truth: String
        let actual, threshold, currency, reason, effectiveOn, baselineOn: String?
        let fx: FX?
    }
    struct FX: Decodable, Sendable {
        let rate, date, reason: String?
        private enum CodingKeys: String, CodingKey {
            case rate = "Rate", date = "EffectiveDate", reason = "Reason"
        }
    }
}

struct ReviewAlertRule: Decodable, Sendable, Identifiable {
    let ruleId, name, severity, episodeId, triggeredOn, firstHitOn, latestClosedOn, status: String
    let episodeRevision: Int
    let actionable: Bool
    let acknowledgedAt: String?
    let window: ReviewWindow
    let triggerWindow: ReviewWindow?
    let latestResult: ReviewAssessment?
    let coverage: [String]?
    var id: String { episodeId }
}

struct ReviewCoveragePage: Decodable, Sendable {
    let items: [Group]?
    let nextCursor, publishedOn: String?
    let projectionStatus: String

    struct Group: Decodable, Identifiable, Sendable {
        let instrumentId, displayName, instrumentType, status: String
        let rules: [Rule]?
        var id: String { instrumentId }
    }

    struct Rule: Decodable, Identifiable, Sendable {
        let ruleId, name, state, latestClosedOn: String
        let window: ReviewWindow
        let missing: [String]?
        var id: String { ruleId }
    }
}

struct ReviewEvidencePage: Decodable, Sendable {
    let items: [ReviewAssessment]?
    let latestKnownResult: ReviewAssessment?
    let nextCursor: String?
    let conditionVersion: Int
}

struct ReviewEpisodeHistoryPage: Decodable, Sendable {
    let items: [Item]?
    let nextCursor: String?

    func filtered(instrumentID: String?, status: String) -> Self {
        let matching = items?.filter {
            (instrumentID == nil || instrumentID == $0.instrumentId) && (status == "all" || status == $0.status)
        }
        // Even a page with no matches can lead to matching episodes on the next page.
        return Self(items: matching, nextCursor: nextCursor)
    }

    struct Item: Decodable, Sendable, Identifiable {
        let episodeId, ruleName, instrumentId, instrumentName, firstHitOn, triggeredOn, latestClosedOn: String
        private let displayName: String?
        var instrumentDisplayName: String { displayName ?? instrumentName }
        let acknowledgedAt, resolvedAt, resolvedReason: String?
        var id: String { episodeId }
        var status: String { resolvedAt != nil ? "resolved" : (acknowledgedAt == nil ? "pending" : "acknowledged") }
    }
}

struct ReviewEventsPage: Decodable, Sendable {
    struct Event: Decodable, Sendable, Identifiable { let id, kind, createdAt: String }
    let items: [Event]?
    let nextCursor: String?
}

struct ReviewSuppression: Decodable, Sendable, Identifiable {
    let id, instrumentID, mode, untilOn: String
    let revision: Int

    private enum CodingKeys: String, CodingKey {
        case id = "ID", instrumentID = "InstrumentID", mode = "Mode", untilOn = "UntilOn", revision = "Revision"
    }
}

struct ReviewRule: Decodable, Sendable, Identifiable {
    let id, name, severity: String
    let rowRevision: Int
    let enabled: Bool
    let archivedAt: String?
    let spec: ReviewRuleSpec
}

struct ReviewRuleSpec: Codable, Sendable, Equatable {
    var specVersion: Int
    var metricPolicyVersion, evaluator: String
    var target: Target
    var predicate: ReviewPredicate
    var schedule: Schedule
    var triggerPolicy: Policy
    var dataPolicy: DataPolicy

    struct Target: Codable, Sendable, Equatable {
        var kind: String
        var instrumentIds: [String]?
    }
    struct Schedule: Codable, Sendable, Equatable { var period, timezone, cutoffVersion: String }
    struct Policy: Codable, Sendable, Equatable {
        var kind = "single"
        var count, windowDays, minHits: Int?
    }
    struct DataPolicy: Codable, Sendable, Equatable {
        let missing, calendar, quoteCarry: String
        let baselineMaxGapDays, fxReferenceMaxAgeDays, fxTimestampMaxAgeHours: Int
    }
}

struct ReviewPredicate: Codable, Sendable, Equatable {
    var all, any: [Self]?
    var leaf: Leaf?

    struct Leaf: Codable, Sendable, Equatable {
        var metric: String
        var comparison, value, currency, fxMode: String?
        var lookbackDays: Int?
        var instrumentIds, types: [String]?

        private enum CodingKeys: String, CodingKey {
            case metric, comparison = "operator", value, currency, fxMode, lookbackDays, instrumentIds, types
        }

        static func make(_ metric: String, currency: String) -> Self {
            switch metric {
            case "instrument": Self(metric: metric, comparison: "in", instrumentIds: [])
            case "type": Self(metric: metric, comparison: "in", types: [])
            case "price_change", "annualized": Self(metric: metric, comparison: "<", value: "0", lookbackDays: 30)
            default: Self(metric: metric, comparison: ">", value: "1000", currency: currency, fxMode: "native")
            }
        }
    }

    var children: [Self] { all ?? any ?? [] }
    var group: String { any == nil ? "all" : "any" }
    func replacing(_ children: [Self], mode: String? = nil) -> Self {
        (mode ?? group) == "any" ? .init(any: children) : .init(all: children)
    }
}

struct ReviewRuleTrial: Decodable, Sendable {
    let sourceToken, latestClosedOn: String
    let window: ReviewWindow
    let days: [Day]?
    struct Day: Decodable, Sendable, Identifiable {
        let on: String
        let result: ReviewAssessment
        let coverage: Coverage
        var id: String { on }
    }
    struct Coverage: Decodable, Sendable { let missing: [String]? }
}

enum ReviewClient {
    struct Page: Encodable, Sendable {
        var cursor = ""
        let pageSize = 25
        var ruleId, episodeId: String?
    }

    struct Revision: Encodable, Sendable {
        var ruleId, episodeId, suppressionId: String?
        let expectedRevision: Int
        var mutationId = UUID().uuidString.lowercased()
    }

    struct Ignore: Encodable, Sendable {
        let instrumentId, mode: String
        let days: Int?
        let untilOn: String?
        let expectedRevision = 0
        var suppressionId = UUID().uuidString.lowercased()
        var mutationId = UUID().uuidString.lowercased()
    }

    struct RuleSave: Encodable, Sendable {
        let ruleId, name, severity: String
        let expectedRevision: Int
        let enabled: Bool
        let spec: ReviewRuleSpec
        var mutationId = UUID().uuidString.lowercased()
    }

    struct RuleMerge {
        let original: ReviewRule
        let latest: ReviewRule
        let draft: RuleSave

        /// A choice is needed only when both writers changed the same field differently.
        func applying(_ useDraft: [String: Bool]) -> (save: RuleSave, conflicts: [String]) {
            var conflicts: [String] = []
            func merge<T: Equatable>(_ field: String, _ old: T, _ edited: T, _ saved: T) -> T {
                if edited == old { return saved }
                if saved == old || saved == edited { return edited }
                conflicts.append(field)
                return useDraft[field] == false ? saved : edited
            }
            let name = merge("name", original.name, draft.name, latest.name)
            let severity = merge("severity", original.severity, draft.severity, latest.severity)
            let enabled = merge("enabled", original.enabled, draft.enabled, latest.enabled)
            var spec = latest.spec
            spec.target = merge("target", original.spec.target, draft.spec.target, latest.spec.target)
            spec.schedule = merge("timezone", original.spec.schedule, draft.spec.schedule, latest.spec.schedule)
            spec.triggerPolicy = merge("trigger", original.spec.triggerPolicy, draft.spec.triggerPolicy, latest.spec.triggerPolicy)
            spec.predicate = merge("dailyConditions", original.spec.predicate, draft.spec.predicate, latest.spec.predicate)
            return (RuleSave(ruleId: latest.id, name: name, severity: severity,
                             expectedRevision: latest.rowRevision, enabled: enabled, spec: spec), conflicts)
        }
    }

    static func latestRule(_ paths: LedgerPaths, id: String) async throws -> ReviewRule? {
        var page = Page()
        while true {
            let rules: [ReviewRule] = try await send(paths, "rules", page)
            if let match = rules.first(where: { $0.id == id }) { return match }
            guard rules.count == page.pageSize, let last = rules.last, last.id < id else { return nil }
            page.cursor = last.id
        }
    }

    struct Trial: Encodable, Sendable {
        let spec: ReviewRuleSpec
        let instrumentId: String
        var latestClosedOn = ""
        var expectedSourceToken = ""
    }

    struct Result: Decodable, Sendable {}
    static func send<Request: Encodable & Sendable, Response: Decodable & Sendable>(
        _ paths: LedgerPaths, _ operation: String, _ request: Request
    ) async throws -> Response {
        try await AccountService.call(paths, .tasks, "review_" + operation, request)
    }
}
