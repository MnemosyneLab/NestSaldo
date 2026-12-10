import Foundation

private struct MaintenanceCheckFailure: Error, CustomStringConvertible {
    let description: String
}

@main
enum MaintenanceBridgeChecks {
    static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard CommandLine.arguments.count == 2,
              environment["NESTSALDO_DATABASE_PATH"] != nil, environment["NESTSALDO_SETTINGS_PATH"] != nil,
              let paths = LedgerPaths(environment: environment) else {
            throw MaintenanceCheckFailure(description: "Use scripts/tests/test-native-maintenance with isolated synthetic ledgers.")
        }
        defer { ManagementConnection.shared.close() }
        switch CommandLine.arguments[1] {
        case "maintenance-manual": try await manual(paths)
        case "reopen": try await complete(paths)
        case "maintenance-blocked": try await blocked(paths)
        case "maintenance-snapshot": try await snapshot(paths)
        default: throw MaintenanceCheckFailure(description: "Unknown maintenance check.")
        }
    }

    private static func require(_ condition: Bool, _ description: String) throws {
        if !condition { throw MaintenanceCheckFailure(description: description) }
    }

    private static func rejected<T>(_ expected: String, _ call: () async throws -> T) async throws {
        do { _ = try await call() }
        catch let LedgerFailure.backend(code) {
            try require(code == expected, "expected \(expected), got \(code)")
            return
        } catch let failure as LedgerFieldFailure {
            try require(failure.code == expected, "expected \(expected), got \(failure)")
            return
        }
        throw MaintenanceCheckFailure(description: "invalid request unexpectedly succeeded")
    }

    private static func manual(_ paths: LedgerPaths) async throws {
        let before = try await MaintenanceClient.health(paths)
        let catalog = try await MaintenanceClient.catalog(paths)
        guard let priceIssue = before.issues?.first(where: { $0.kind == "missing_manual_price" }),
              let fxIssue = before.issues?.first(where: { $0.kind == "missing_manual_fx" }),
              let instrument = priceIssue.instrumentId, let priceDate = priceIssue.rangeStart, let fxDate = fxIssue.rangeStart else {
            throw MaintenanceCheckFailure(description: "expected one instrument and one FX manual gap")
        }
        try require(!before.healthy && before.executableCount == 0 && priceIssue.action == "manual_entry" &&
                    fxIssue.action == "manual_entry" && fxIssue.currencyA == "CNY" && fxIssue.currencyB == "EUR" &&
                    catalog.instruments.contains { $0.id == instrument && $0.quoteSource == "manual" && $0.currentQuote == nil } &&
                    catalog.fxPairs.contains { $0.currencyA == "CNY" && $0.currencyB == "EUR" && $0.sourceKind == "manual" },
                    "manual prerequisites or target identity")

        let request = MarketSyncRequest(scope: "repair_all")
        let unconfirmed = try await MaintenanceClient.review(paths, request)
        let waiting = try await MaintenanceClient.job(paths)
        let afterPreview = try await MaintenanceClient.health(paths)
        try require(unconfirmed.estimatedRequestCount == 0 && waiting == nil &&
                    afterPreview.issues?.map(\.id) == before.issues?.map(\.id),
                    "preview attempted provider work, launched a job, or changed health")
        try await rejected("validation") {
            try await MaintenanceClient.saveManual(paths, .instrument(instrument), value: "-1", quotedAt: priceDate, delayed: false)
        }

        let priceWarning = try await MaintenanceClient.saveManual(paths, .instrument(instrument), value: "7.1256",
                                                                 quotedAt: priceDate, delayed: false)
        try require(priceWarning == nil, "manual instrument quote reported repricing issue")
        if unconfirmed.reviewId != nil {
            try await rejected("stale_preview") { try await MaintenanceClient.confirm(paths, unconfirmed) }
        }
        let afterPrice = try await MaintenanceClient.health(paths)
        let mid = try await BridgeClient.load(paths: paths)
        try require(afterPrice.issues?.contains { $0.kind == "missing_manual_price" } != true &&
                    afterPrice.issues?.contains { $0.kind == "missing_manual_fx" } == true && !afterPrice.healthy &&
                    mid.overview.displayValuation.netWorth.amount == Money(amount: "122.1256", currency: "CNY"),
                    "fresh scan or known subtotal after only the price repair")

        // All selected targets use manually supplied observations. The
        // reviewed repair may rebuild local snapshots, but must not contact providers.
        let partial = try await MaintenanceClient.review(paths, request)
        try require(partial.estimatedRequestCount == 0 && partial.snapshotWorkEstimate > 0,
                    "partial repair was not local-only snapshot work")
        let partialJob = try await finish(paths, plan: partial)
        try require(partialJob.outcome == "partial" && partialJob.waitingForValuation &&
                    partialJob.completedRequests == 0 &&
                    partialJob.blockers?.contains { $0.reason == "snapshot_incomplete" && $0.startDate == priceDate && $0.endDate == priceDate } == true,
                    "job lost the date of the remaining valuation gap or accessed a provider")
        let stillMissing = try await MaintenanceClient.health(paths)
        try require(!stillMissing.healthy && stillMissing.issues?.contains { $0.kind == "missing_manual_fx" } == true,
                    "local rebuild invented FX coverage")

        let fxWarning = try await MaintenanceClient.saveManual(paths, .fx("EUR", "CNY"), value: "8.1234", quotedAt: fxDate, delayed: false)
        try require(fxWarning == nil, "manual FX save reported repricing issue")
        let remaining = try await MaintenanceClient.health(paths)
        try require(remaining.issues?.contains { $0.kind == "missing_manual_fx" || $0.kind == "missing_manual_price" } != true,
                    "fresh scan did not use the saved exact observations")
        let reviewed = try await MaintenanceClient.review(paths, request)
        try require(reviewed.estimatedRequestCount == 0 && reviewed.snapshotWorkEstimate > 0,
                    "final preview is limited to local history")
        let finalJob = try await finish(paths, plan: reviewed)
        try require(finalJob.outcome == "succeeded" && finalJob.completedRequests == 0,
                    "final local repair did not complete or attempted provider requests")
        try await checkComplete(paths)
        print("Manual repair: reviewed without writes, invalid input rejected, price alone yielded local partial repair, EUR FX completed local coverage.")
    }

    private static func finish(_ paths: LedgerPaths, plan: MarketReview) async throws -> MarketJob {
        let submitted = try await MaintenanceClient.confirm(paths, plan)
        try require(!submitted.attached && !submitted.conflict, "new approved repair was attached or conflicted")
        var job = submitted.job
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(15))
        while job.running && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(40))
            guard let latest = try await MaintenanceClient.polledJob(paths, id: job.jobId) else {
                throw MaintenanceCheckFailure(description: "admitted job could not be polled")
            }
            try require(latest.sequence >= job.sequence, "job progress moved backwards")
            job = latest
        }
        try require(!job.running, "local repair did not reach a terminal state")
        let exact = try await MaintenanceClient.jobProgress(paths, id: job.jobId)
        let current = try await MaintenanceClient.jobProgress(paths)
        try require(!job.progressOnly && exact?.progressOnly == true && exact?.jobId == job.jobId &&
                    current?.jobId == job.jobId && exact?.sequence == job.sequence && exact?.outcome == job.outcome &&
                    exact?.items == nil && exact?.blockers == nil && exact?.prerequisites == nil &&
                    exact?.itemCount == (job.items?.count ?? 0) && exact?.blockerCount == (job.blockers?.count ?? 0) &&
                    exact?.prerequisiteCount == (job.prerequisites?.count ?? 0),
                    "progress did not preserve job identity and counts independently of detailed evidence")
        return job
    }

    private static func checkComplete(_ paths: LedgerPaths) async throws {
        let final = try await MaintenanceClient.health(paths)
        let page = try await BridgeClient.load(paths: paths)
        let catalog = try await MaintenanceClient.catalog(paths)
        guard let instrument = catalog.instruments.first(where: { $0.name == "Synthetic equity without a quote" }) else {
            throw MaintenanceCheckFailure(description: "instrument identity did not persist")
        }
        let series = try await MaintenanceClient.detail(paths, .instrument(instrument.id), range: "30d", source: "manual")
        let fx = try await MaintenanceClient.detail(paths, .fx("EUR", "CNY"), range: "30d", source: "manual")
        try require(final.healthy && final.issueCount == 0 && page.overview.complete &&
                    page.overview.displayValuation.netWorth.total == Money(amount: "284.5936", currency: "CNY") &&
                    instrument.quoteSource == "manual" && instrument.currentQuote?.unitPrice == "7.1256" &&
                    series.series.observations.contains { $0.value == "7.1256" && $0.sourceKind == "manual" } &&
                    fx.series.observations.contains { $0.value == "8.1234" && $0.sourceKind == "manual" },
                    "expected exact quotes, provenance and healthy CNY 284.5936 net worth")
    }

    private static func complete(_ paths: LedgerPaths) async throws {
        try await checkComplete(paths)
        print("Fresh process: exact price and directional EUR FX persisted, CNY 284.5936 complete net worth and clean scan.")
    }

    private static func blocked(_ paths: LedgerPaths) async throws {
        let report = try await MaintenanceClient.health(paths)
        guard let gap = report.issues?.first(where: { $0.kind == "missing_agent_price" }),
              let id = gap.instrumentId else { throw MaintenanceCheckFailure(description: "agent-only gap absent") }
        let plan = try await MaintenanceClient.review(paths, MarketSyncRequest(scope: "repair_all"))
        let job = try await MaintenanceClient.job(paths)
        let detail = try await MaintenanceClient.detail(paths, .instrument(id), range: "30d", source: "")
        try require(!report.healthy && report.executableCount == 0 && gap.action == "none" && !gap.executable &&
                    plan.estimatedRequestCount == 0 && plan.snapshotWorkEstimate == 0 && job == nil &&
                    detail.instrumentQuote == nil && detail.series.observations.isEmpty,
                    "agent-only gap was presented as auto-repairable or showed an invented quote")
        print("Agent-only gap: no provider work, no manual action, no snapshot job or invented observation.")
    }

    private static func snapshot(_ paths: LedgerPaths) async throws {
        let before = try await MaintenanceClient.health(paths)
        guard let issue = before.issues?.first(where: { $0.kind == "snapshot_outdated" && $0.executable }),
              let start = issue.rangeStart, let end = issue.rangeEnd else {
            throw MaintenanceCheckFailure(description: "missing one local outdated day")
        }
        let pending = try await MaintenanceClient.reviewSnapshot(paths, start: start, end: end)
        try require(pending.dayCount == 1 && pending.chunks.count == 1 && pending.chunks[0].startDate == start &&
                    pending.chunks[0].endDate == end && pending.chunks[0].dayCount == 1,
                    "review expanded the requested closed date")
        try await MaintenanceClient.discardSnapshot(paths, planId: pending.planId)
        try await rejected("stale_preview") { try await MaintenanceClient.confirmSnapshot(paths, planId: pending.planId, chunk: 0) }
        let cancelled = try await MaintenanceClient.health(paths)
        try require(cancelled.issues?.map(\.id) == before.issues?.map(\.id), "discarded snapshot preview rebuilt the day")

        let fresh = try await MaintenanceClient.reviewSnapshot(paths, start: start, end: end)
        let rebuilt = try await MaintenanceClient.confirmSnapshot(paths, planId: fresh.planId, chunk: 0)
        let after = try await MaintenanceClient.health(paths)
        let page = try await BridgeClient.load(paths: paths)
        let corrected = page.trend?.points.first { $0.localDate == start }
        try require(rebuilt.done && rebuilt.rebuiltCount == 1 && rebuilt.completedDays == 1 &&
                    rebuilt.startDate == start && rebuilt.endDate == end && after.healthy &&
                    corrected?.netWorth == Money(amount: "115.25", currency: "CNY"),
                    "confirmed closed day did not rebuild at the corrected quote and clear its gap")
        print("Snapshots: local closed-day review and discard left the gap, stale confirm rejected, fresh confirm rebuilt one day.")
    }
}
