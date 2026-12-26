import CoreGraphics
import SwiftUI
import XCTest
@testable import NestSaldo

final class LedgerPageStateTests: XCTestCase {
    func testKeyedReadKeepsOnlySameScopeValuesAndRejectsLateResults() {
        var read = KeyedRead<String, Int, String>()
        let first = read.begin("A", revision: 0, retainingValue: true)
        read.finish(first, value: "original")
        let refresh = read.begin("A", revision: 1, retainingValue: true)
        XCTAssertEqual(read.value(for: "A", revision: 1), "original")
        XCTAssertFalse(read.hasValue(for: "A", revision: 1))

        let switched = read.begin("B", revision: 1, retainingValue: true)
        read.finish(refresh, value: "late")
        XCTAssertNil(read.value(for: "B", revision: 1))
        read.finish(switched, value: nil)
        XCTAssertTrue(read.failed(for: "B", revision: 1))
        XCTAssertFalse(read.failed(for: "A", revision: 1))
    }

    @MainActor
    func testReviewPriorityBadgesAndDestructiveConfirmation() {
        let strings = AppLocalization(.english)
        let expected: [(String, String, ProductTone)] = [
            ("p0", "exclamationmark.triangle", .loss), ("p1", "flag", .warning), ("p2", "flag", .neutral)
        ]
        for (severity, symbol, tone) in expected {
            let badge = StatusBadge.reviewPriority(severity, strings: strings)
            XCTAssertEqual(badge.label, strings.review("priority." + severity))
            XCTAssertEqual(badge.symbol, symbol)
            XCTAssertEqual(badge.tone, tone)
        }

        var sheet = ReviewConfirmationSheet(strings: strings, title: "Confirm", message: "Synthetic") {}
        XCTAssertEqual(sheet.confirmationShortcut, .defaultAction)
        sheet.destructive = true
        XCTAssertNil(sheet.confirmationShortcut)
    }

    func testReviewHistoryPreservesCursorWhenOnlyEpisode26Matches() throws {
        func item(_ number: Int, instrument: String) throws -> ReviewEpisodeHistoryPage.Item {
            try JSONDecoder().decode(ReviewEpisodeHistoryPage.Item.self, from: Data("""
                {"episodeId":"\(number)","ruleName":"Synthetic","instrumentId":"\(instrument)",
                 "instrumentName":"Synthetic","firstHitOn":"2026-12-01","triggeredOn":"2026-12-01",
                 "latestClosedOn":"2026-12-02"}
                """.utf8))
        }
        let first = try ReviewEpisodeHistoryPage(items: (1...25).map { try item($0, instrument: "A") },
                                                 nextCursor: "next")
        let second = try ReviewEpisodeHistoryPage(items: [item(26, instrument: "B")], nextCursor: nil)
        let empty = first.filtered(instrumentID: "B", status: "pending")
        XCTAssertEqual(empty.items?.count, 0)
        XCTAssertEqual(empty.nextCursor, "next")
        let match = second.filtered(instrumentID: "B", status: "pending")
        XCTAssertEqual(match.items?.map(\.id), ["26"])
        XCTAssertNil(match.nextCursor)
        XCTAssertEqual(second.filtered(instrumentID: "B", status: "resolved").items?.count, 0)
        XCTAssertEqual(first.filtered(instrumentID: nil, status: "all").items?.count, 25)
    }

    @MainActor
    func testLedgerDetailIgnoresLateSuccessAndFailureAfterSelectionOrRevisionChanges() async throws {
        struct Unavailable: Error {}
        let original = LedgerScreen.DetailQuery(id: "A", revision: 0)
        let stale = try activityDetail("A", note: "old")
        for next in [LedgerScreen.DetailQuery(id: "B", revision: 0), .init(id: "A", revision: 1)] {
            let fresh = try activityDetail(XCTUnwrap(next.id), note: "new")
            for fails in [false, true] {
                let probe = LedgerDetailProbe(current: original)
                let gate = DelayedReadGate<Void>()
                let pending = Task {
                    await original.load(probe.binding, current: { probe.current }) { _ in
                        await gate.wait()
                        if fails { throw Unavailable() }
                        return stale
                    }
                }
                await gate.waitUntilStarted()
                probe.current = next
                await next.load(probe.binding, current: { probe.current }) { _ in fresh }
                gate.resolve(())
                await pending.value
                let id = fresh.activity.id
                XCTAssertEqual(probe.read.value(for: id, revision: next.revision)?.activity.note, "new")
                XCTAssertFalse(probe.read.failed(for: id, revision: next.revision))
            }
        }
    }

    @MainActor
    func testLedgerDetailChecksCurrentRevisionBeforeTheNextReadStarts() async throws {
        let first = LedgerScreen.DetailQuery(id: "A", revision: 0)
        let probe = LedgerDetailProbe(current: first)
        let next = LedgerScreen.DetailQuery(id: "A", revision: 1)
        let stale = try activityDetail("A", note: "old")
        await first.load(probe.binding, current: { probe.current }) { _ in
            probe.current = next
            return stale
        }
        XCTAssertNil(probe.read.value(for: "A", revision: 0))
        await next.load(probe.binding, current: { probe.current }) { _ in throw CocoaError(.fileReadUnknown) }
        XCTAssertTrue(probe.read.failed(for: "A", revision: 1))
        await first.load(probe.binding, current: { probe.current }) { _ in
            XCTFail("An obsolete task should not start another read")
            return stale
        }
        XCTAssertTrue(probe.read.failed(for: "A", revision: 1))
    }

    private func activityDetail(_ id: String, note: String) throws -> LedgerActivityDetail {
        try JSONDecoder().decode(LedgerActivityDetail.self, from: Data("""
            {"id":"\(id)","kind":"cash_in","reason":"","effectiveAt":"","effectiveLocalDate":"2026-12-01",
             "createdAt":"","note":"\(note)","repeatEligible":false,"repeatIneligibleReason":"",
             "effects":[],"undoEligible":false,"fixEligible":false}
            """.utf8))
    }

    @MainActor
    func testReturnCalendarArrowsUseOnlyCurrentCursorBounds() async throws {
        let read = CalendarReadProbe<ReturnAnalysisCalendarBounds>()
        let january = try calendarTask("2025-01")
        let february = try calendarTask("2025-02")
        let march = try calendarTask("2025-03")
        read.current = january
        await january.load(read.binding, current: { read.current }) {
            .init(cursor: "2025-01", firstMonth: "2025-01", lastMonth: "2026-02", month: nil, year: nil,
                  grid: nil, previousMonth: nil, nextMonth: "2025-02", previousYear: nil, nextYear: "2026-01")
        }
        XCTAssertNil(january.moveTarget(in: read.value, forward: false))
        XCTAssertEqual(january.moveTarget(in: read.value, forward: true), february.request.cursor)

        read.current = february
        let late = DelayedReadGate<ReturnAnalysisCalendarBounds>()
        let oldRead = Task {
            await february.load(read.binding, current: { read.current }, operation: late.wait)
        }
        await late.waitUntilStarted()
        XCTAssertNil(february.moveTarget(in: read.value, forward: true))
        XCTAssertNil(february.moveTarget(in: read.value, forward: false))

        read.current = march
        await march.load(read.binding, current: { read.current }) {
            .init(cursor: "2025-03", firstMonth: "2025-01", lastMonth: "2026-02", month: nil, year: nil,
                  grid: nil, previousMonth: "2025-02", nextMonth: "2025-04", previousYear: nil, nextYear: "2026-02")
        }
        late.resolve(.init(cursor: "2025-02", firstMonth: "2025-01", lastMonth: "2026-02", month: nil, year: nil,
                           grid: nil, previousMonth: "2025-01", nextMonth: "2025-03", previousYear: nil, nextYear: "2026-02"))
        await oldRead.value
        XCTAssertEqual(march.moveTarget(in: read.value, forward: false), february.request.cursor)
        XCTAssertEqual(march.moveTarget(in: read.value, forward: true), "2025-04")

        let year = try calendarTask("2025-03", yearView: true)
        let lastYear = try calendarTask("2026-02", yearView: true)
        read.current = year
        XCTAssertNil(year.moveTarget(in: read.value, forward: true))
        await year.load(read.binding, current: { read.current }) {
            .init(cursor: "2025-03", firstMonth: "2025-01", lastMonth: "2026-02", month: nil, year: nil,
                  grid: nil, previousMonth: "2025-02", nextMonth: "2025-04", previousYear: nil, nextYear: "2026-02")
        }
        XCTAssertNil(year.moveTarget(in: read.value, forward: false))
        XCTAssertEqual(year.moveTarget(in: read.value, forward: true), lastYear.request.cursor)
        read.current = lastYear
        await lastYear.load(read.binding, current: { read.current }) {
            .init(cursor: "2026-02", firstMonth: "2025-01", lastMonth: "2026-02", month: nil, year: nil,
                  grid: nil, previousMonth: "2026-01", nextMonth: nil, previousYear: "2025-02", nextYear: nil)
        }
        XCTAssertNil(lastYear.moveTarget(in: read.value, forward: true))
        XCTAssertEqual(lastYear.moveTarget(in: read.value, forward: false), "2025-02")
    }

    @MainActor
    func testReturnCalendarGridSurvivesDelayedSummaryFailureAndSummaryRetry() async throws {
        struct Unavailable: Error {}
        let initial = try calendarTask("2025-03")
        let grid = CalendarReadProbe<[String]>()
        let summary = CalendarReadProbe<String>()
        grid.current = initial
        summary.current = initial
        let gate = DelayedReadGate<Void>()
        let pendingSummary = Task {
            await initial.load(summary.binding, current: { summary.current }) {
                await gate.wait()
                throw Unavailable()
            }
        }
        await gate.waitUntilStarted()
        await initial.load(grid.binding, current: { grid.current }) { ["2025-03-10"] }
        XCTAssertEqual(initial.value(in: grid.value), ["2025-03-10"])
        XCTAssertNil(initial.value(in: summary.value))
        XCTAssertFalse(initial.failed(in: summary.value))

        gate.resolve(())
        await pendingSummary.value
        XCTAssertTrue(initial.failed(in: summary.value))
        XCTAssertEqual(initial.value(in: grid.value), ["2025-03-10"])

        let retry = try calendarTask("2025-03", retry: 1)
        summary.current = retry
        XCTAssertFalse(retry.failed(in: summary.value))
        await retry.load(summary.binding, current: { summary.current }) { "March" }
        XCTAssertEqual(retry.value(in: summary.value), "March")
        XCTAssertEqual(initial.value(in: grid.value), ["2025-03-10"])
    }

    @MainActor
    func testReturnCalendarCancelledResultIsDiscardedEvenWithSameKey() async throws {
        let task = try calendarTask("2025-03")
        let read = CalendarReadProbe<String>()
        read.current = task
        let gate = DelayedReadGate<String>()
        let cancelled = Task {
            await task.load(read.binding, current: { read.current }, operation: gate.wait)
        }
        await gate.waitUntilStarted()
        cancelled.cancel()
        gate.resolve("cancelled")
        await cancelled.value
        XCTAssertNil(task.value(in: read.value))

        await task.load(read.binding, current: { read.current }) { "current" }
        await task.load(read.binding, current: { read.current }) {
            XCTFail("Reappearing calendar should reuse the loaded revision")
            return "duplicate"
        }
        XCTAssertEqual(task.value(in: read.value), "current")
    }

    private func calendarTask(_ cursor: String, yearView: Bool = false, retry: Int = 0) throws -> ReturnCalendarTask {
        let paths = try XCTUnwrap(LedgerPaths(environment: [
            "NESTSALDO_DATABASE_PATH": "/synthetic/ledger.sqlite",
            "NESTSALDO_SETTINGS_PATH": "/synthetic/preferences.json"
        ]))
        return .init(request: .init(paths: paths, query: AssetChangesQuery(from: "", to: ""),
                                    cursor: cursor, weekStart: "monday", yearView: yearView),
                     revision: 0, retry: retry)
    }

    func testPlanRetriesOnlyTheOriginalTicketAfterAnUncertainReceipt() {
        var lifecycle = LedgerPlanLifecycle<String>()
        XCTAssertTrue(lifecycle.beginPreview())
        XCTAssertFalse(lifecycle.beginPreview())
        lifecycle.finishPreview("one")
        XCTAssertEqual(lifecycle.beginConfirmation(), "one")
        XCTAssertNil(lifecycle.beginConfirmation())
        XCTAssertFalse(lifecycle.rejectConfirmation(definitively: false))
        XCTAssertTrue(lifecycle.confirmationUncertain)
        XCTAssertNil(lifecycle.abandon())
        XCTAssertEqual(lifecycle.beginConfirmation(), "one")
        XCTAssertFalse(lifecycle.rejectConfirmation(definitively: true))
        XCTAssertEqual(lifecycle.beginConfirmation(), "one")
        lifecycle.finishConfirmation()
        XCTAssertNil(lifecycle.plan)
        XCTAssertFalse(lifecycle.confirmationUncertain)
    }

    func testDefinitivelyExpiredPlanReturnsToDraft() {
        var lifecycle = LedgerPlanLifecycle<String>()
        XCTAssertTrue(lifecycle.beginPreview())
        lifecycle.finishPreview("expired")
        XCTAssertEqual(lifecycle.beginConfirmation(), "expired")
        XCTAssertTrue(lifecycle.rejectConfirmation(definitively: true))
        XCTAssertNil(lifecycle.plan)
        XCTAssertTrue(lifecycle.beginPreview())
    }

    @MainActor
    func testResultingBalanceRowsSwitchTogetherAtTheWidestValueBoundary() throws {
        let rows = LedgerDetailValueRows {
            // Deterministic geometry for a long name, a short name, and
            // two unequal amount widths. Native QA exercises rendered text.
            ForEach(0..<3) { row in
                if row != 1 {
                    Rectangle().frame(idealWidth: row == 0 ? 240 : 70, minHeight: 20, maxHeight: 20)
                    Rectangle().frame(width: row == 0 ? 58 : 142, height: 20)
                }
            }
        }
        let renderer = ImageRenderer(content: rows)

        // Widest value (142) + gap (12) + room for a wrapping label (88).
        // A layout based on a single row or unwrapped names would switch
        // at a different width.
        renderer.proposedSize = ProposedViewSize(width: 242, height: nil)
        let columns = try XCTUnwrap(renderer.nsImage)
        XCTAssertEqual(columns.size, CGSize(width: 242, height: 52))

        renderer.proposedSize = ProposedViewSize(width: 241, height: nil)
        let stacked = try XCTUnwrap(renderer.nsImage)
        XCTAssertEqual(stacked.size, CGSize(width: 241, height: 98))
    }

    @MainActor
    func testRecordMenusShareTheFullLegalAccountMatrix() throws {
        let combinations: [(type: String, role: String, mode: String)] = [
            ("cash_on_hand", "asset", "balance"), ("cash_on_hand", "asset", "holdings"),
            ("bank_account", "asset", "balance"), ("bank_account", "asset", "holdings"),
            ("brokerage", "asset", "holdings"), ("brokerage", "asset", "manual_value"),
            ("investment_account", "asset", "holdings"), ("investment_account", "asset", "manual_value"),
            ("crypto_exchange", "asset", "holdings"), ("digital_wallet", "asset", "balance"),
            ("digital_wallet", "asset", "holdings"), ("pension", "asset", "holdings"),
            ("pension", "asset", "manual_value"), ("insurance_policy", "asset", "manual_value"),
            ("property", "asset", "manual_value"), ("vehicle", "asset", "manual_value"),
            ("collectible", "asset", "manual_value"), ("receivable", "asset", "balance"),
            ("receivable", "asset", "manual_value"), ("credit_card", "liability", "balance"),
            ("loan", "liability", "balance"), ("other", "asset", "balance"),
            ("other", "asset", "manual_value"), ("other", "asset", "holdings"),
            ("other", "liability", "balance"),
        ]
        let records = combinations.enumerated().map { index, row in
            postingAccount("account-\(index)", type: row.type, role: row.role, mode: row.mode)
        }
        let instrumentHoldings = combinations.enumerated().compactMap { index, row -> [String: Any]? in
            guard row.mode == "holdings", row.type != "cash_on_hand" else { return nil }
            return ["id": "holding-\(index)", "accountId": "account-\(index)", "instrumentId": "stock", "quantity": "2"]
        }
        let options = try postingOptions(records, holdings: instrumentHoldings)
        var globalExpected = Set<LedgerPostingAction>()

        for (index, row) in combinations.enumerated() {
            var expected: Set<LedgerPostingAction>
            if row.type == "credit_card" {
                expected = [.ledger(.cardPurchase), .ledger(.cardRefund), .ledger(.debtBalance), .ledger(.cashAdvance), .ledger(.payment), .ledger(.overpaymentReturn)]
            } else if row.role == "liability" {
                expected = [.ledger(.liabilityIncrease), .ledger(.liabilityDecrease), .ledger(.debtBalance), .ledger(.draw), .ledger(.payment)]
            } else {
                expected = [.ledger(.moneyIn), .ledger(.moneyOut), .ledger(.transfer)]
                if row.mode == "holdings" {
                    expected.formUnion([.ledger(.cashBalance), .ledger(.conversion)])
                    if row.type != "cash_on_hand" {
                        expected.formUnion(InvestmentEntryOperation.allCases.map(LedgerPostingAction.investment))
                    }
                } else {
                    expected.insert(.ledger(.value))
                }
                if row.mode != "manual_value" {
                    expected.formUnion([.ledger(.draw), .ledger(.cashAdvance), .ledger(.payment), .ledger(.overpaymentReturn)])
                }
            }
            let actual = LedgerPostingAction.available(in: options, accountID: "account-\(index)")
            XCTAssertEqual(Set(actual), expected, "\(row.type) / \(row.role) / \(row.mode)")
            XCTAssertEqual(actual.count, expected.count)
            globalExpected.formUnion(expected)
        }
        XCTAssertEqual(Set(LedgerPostingAction.available(in: options, accountID: nil)), globalExpected)
        XCTAssertEqual(Set(LedgerPostingAction.available(in: options, accountID: nil, instrumentID: "stock")),
                       Set([.buy, .sell, .dividend, .adjust, .transfer].map(LedgerPostingAction.investment)))
    }

    @MainActor
    func testPostingActionsRequireEligiblePeersAndLockTheCorrectEndpoint() throws {
        let options = try postingOptions([
            postingAccount("card", type: "credit_card", role: "liability"),
            postingAccount("cash", type: "bank_account", currency: "EUR"),
            postingAccount("pension", type: "pension", mode: "manual_value"),
            postingAccount("archived", type: "bank_account", archived: true),
            postingAccount("broker", type: "brokerage", mode: "holdings", currency: "EUR"),
        ], holdings: [
            ["id": "archived-holding", "accountId": "broker", "instrumentId": "stock", "quantity": "3", "archivedAt": "2026-12-04"],
            ["id": "managed-holding", "accountId": "broker", "instrumentId": "stock", "quantity": "2", "managedProductId": "product"],
        ])
        let cards = LedgerPostingAction.available(in: options, accountID: "card")
        XCTAssertEqual(Set(cards), Set([.ledger(.cardPurchase), .ledger(.cardRefund), .ledger(.debtBalance)]))
        XCTAssertTrue(LedgerPostingAction.available(in: options, accountID: "archived").isEmpty)
        let investments = LedgerPostingAction.available(in: options, accountID: "broker")
        XCTAssertFalse(investments.contains(.investment(.transfer)))
        XCTAssertFalse(investments.contains(.investment(.adjust)))
        XCTAssertFalse(investments.contains(.investment(.sell)))
        XCTAssertTrue(investments.contains(.investment(.buy)))
        XCTAssertTrue(investments.contains(.investment(.existing)))

        let accounts = Dictionary(uniqueKeysWithValues: options.accounts.map { ($0.id, $0.account) })
        let cash = try XCTUnwrap(accounts["cash"])
        let pension = try XCTUnwrap(accounts["pension"])
        let card = try XCTUnwrap(accounts["card"])
        typealias Kind = LedgerEntryEditor.Kind
        XCTAssertTrue(Kind.transfer.matches(cash, pension))
        XCTAssertTrue(Kind.transfer.matches(pension, cash))
        XCTAssertFalse(Kind.transfer.matches(cash, cash))
        XCTAssertFalse(Kind.transfer.matches(card, cash))
        XCTAssertFalse(Kind.cashAdvance.matches(card, cash))
        XCTAssertFalse(Kind.payment.matches(card, pension))
        XCTAssertEqual(Kind.transfer.endpoint(for: pension, direction: .incoming), .peer)
        XCTAssertEqual(Kind.transfer.endpoint(for: pension, direction: .outgoing), .primary)
        XCTAssertEqual(Kind.cashAdvance.endpoint(for: card), .primary)
        XCTAssertEqual(Kind.cashAdvance.endpoint(for: cash), .peer)
        XCTAssertEqual(Kind.payment.endpoint(for: cash), .peer)
        XCTAssertEqual(Kind.cardRefund.endpoint(for: card), .primary)

        let withCash = try postingOptions([
            postingAccount("card", type: "credit_card", role: "liability"),
            postingAccount("cash", type: "bank_account"),
            postingAccount("loan", type: "loan", role: "liability"),
            postingAccount("broker", type: "brokerage", mode: "holdings"),
        ], holdings: [
            ["id": "zero", "accountId": "broker", "instrumentId": "stock", "quantity": "0"],
        ])
        let cashActions = LedgerPostingAction.available(in: withCash, accountID: "cash")
        XCTAssertTrue(cashActions.contains(.ledger(.draw)))
        XCTAssertTrue(cashActions.contains(.ledger(.cashAdvance)))
        XCTAssertTrue(cashActions.contains(.ledger(.payment)))
        let zeroHoldingActions = LedgerPostingAction.available(in: withCash, accountID: "broker")
        XCTAssertTrue(zeroHoldingActions.contains(.investment(.adjust)))
        XCTAssertFalse(zeroHoldingActions.contains(.investment(.transfer)))
        XCTAssertFalse(zeroHoldingActions.contains(.investment(.sell)))
    }

    @MainActor
    func testPostingMenuKeepsEveryActionInOneGroupAndNamesCardOnlyPayments() throws {
        let options = try postingOptions([
            postingAccount("card", type: "credit_card", role: "liability"),
            postingAccount("cash", type: "bank_account"),
            postingAccount("loan", type: "loan", role: "liability", currency: "EUR"),
            postingAccount("archived", type: "loan", role: "liability", archived: true),
            postingAccount("broker", type: "brokerage", mode: "holdings"),
        ], holdings: [])
        let actions = LedgerPostingAction.available(in: options, accountID: nil)
        XCTAssertEqual(actions.filter { $0.group == .everyday },
                       [.ledger(.moneyIn), .ledger(.moneyOut), .ledger(.transfer), .ledger(.payment)])
        XCTAssertEqual(actions.filter { $0.group == .card }, [.ledger(.cardPurchase), .ledger(.cardRefund)])
        XCTAssertEqual(actions.filter { $0.group == .investments }, [.investment(.buy), .investment(.existing)])
        XCTAssertTrue(actions.filter { $0.group == .adjustments }.contains(.ledger(.liabilityDecrease)))
        XCTAssertTrue(LedgerPostingAction.cardPaymentOnly(in: options, accountID: nil))
        XCTAssertTrue(LedgerPostingAction.cardPaymentOnly(in: options, accountID: "cash"))
        XCTAssertTrue(LedgerPostingAction.cardPaymentOnly(in: options, accountID: "card"))
        XCTAssertFalse(LedgerPostingAction.cardPaymentOnly(in: options, accountID: "loan"))
        let mixed = try postingOptions([
            postingAccount("card", type: "credit_card", role: "liability"),
            postingAccount("cash", type: "bank_account"),
            postingAccount("loan", type: "loan", role: "liability"),
        ], holdings: [])
        XCTAssertFalse(LedgerPostingAction.cardPaymentOnly(in: mixed, accountID: nil))
        XCTAssertFalse(LedgerPostingAction.cardPaymentOnly(in: mixed, accountID: "cash"))
        let strings = AppLocalization(.simplifiedChinese)
        XCTAssertEqual(LedgerPostingAction.ledger(.payment).label(strings, cardPaymentOnly: true), "信用卡还款")
        XCTAssertEqual(LedgerPostingAction.ledger(.payment).label(strings), "还款")
        XCTAssertTrue(LedgerEntryEditor.Kind.debtBalance.adjustsDebtOnly)
        XCTAssertTrue(LedgerEntryEditor.Kind.liabilityDecrease.adjustsDebtOnly)
        XCTAssertFalse(LedgerEntryEditor.Kind.payment.adjustsDebtOnly)
    }

    @MainActor
    func testInvestmentsDistinguishMissingAccountFromMissingTradableInstrument() throws {
        let cash = postingAccount("cash", type: "cash_on_hand", mode: "holdings")
        let broker = postingAccount("broker", type: "brokerage", mode: "holdings")
        let inactive = postingAccount("old", type: "brokerage", mode: "holdings", archived: true)
        let noAccount = try postingOptions([cash, inactive], holdings: [])
        XCTAssertEqual(InvestmentEntryEditor.availability(noAccount, accountID: nil), .needsAccount)
        let noInstrument = try postingOptions([broker], holdings: [], instruments: [
            ["id": "archived", "quoteCurrency": "USD", "archived": true],
            ["id": "managed", "quoteCurrency": "USD", "archived": false, "managedProductId": "deposit"],
            ["id": "unsupported", "quoteCurrency": "ZZZ", "archived": false],
        ])
        XCTAssertEqual(InvestmentEntryEditor.availability(noInstrument, accountID: nil), .needsInstrument)
        let ready = try postingOptions([broker, cash], holdings: [])
        XCTAssertEqual(InvestmentEntryEditor.availability(ready, accountID: nil), .ready)
        XCTAssertEqual(InvestmentEntryEditor.availability(ready, accountID: "cash"), .needsAccount)
        XCTAssertEqual(InvestmentEntryEditor.availability(ready, accountID: "broker", instrumentID: "missing"), .needsInstrument)
    }

    @MainActor
    func testNewCashEntriesPreferHouseholdReasonsAndPreserveExplicitChoices() {
        typealias Kind = LedgerEntryEditor.Kind
        let strings = AppLocalization(.simplifiedChinese)
        XCTAssertEqual(LedgerPostingAction.ledger(.moneyIn).label(strings), "记收入")
        XCTAssertEqual(LedgerPostingAction.ledger(.moneyOut).label(strings), "记支出")
        let income = ["other", "income", "gift", "contribution", "reconciliation"]
        let spending = ["other", "expense", "fee", "interest", "reconciliation"]
        XCTAssertEqual(Kind.moneyIn.selectedReason("", choices: income, newEntry: true), "income")
        XCTAssertEqual(Kind.moneyOut.selectedReason("", choices: spending, newEntry: true), "expense")
        for (kind, choices) in [(Kind.moneyIn, income), (Kind.moneyOut, spending)] {
            for reason in choices {
                XCTAssertEqual(kind.selectedReason(reason, choices: choices, newEntry: true), reason)
                XCTAssertEqual(kind.selectedReason(reason, choices: choices, newEntry: false), reason)
            }
            XCTAssertEqual(kind.selectedReason("", choices: choices, newEntry: false), "other")
            XCTAssertEqual(kind.selectedReason("", choices: ["other"], newEntry: true), "other")
        }
        XCTAssertEqual(Kind.liabilityIncrease.selectedReason("", choices: income, newEntry: true), "other")
        XCTAssertEqual(Kind.liabilityDecrease.selectedReason("", choices: spending, newEntry: true), "other")
        XCTAssertEqual(Kind.value.selectedReason("", choices: income, newEntry: true), "reconciliation")
    }

    func testCashEntryReviewUsesReportReasonsForTheSelectedDirection() throws {
        typealias Kind = LedgerEntryEditor.Kind
        let options = try postingOptions([postingAccount("bank", type: "bank_account"),
                                          postingAccount("closed", type: "bank_account", archived: true),
                                          postingAccount("excluded", type: "bank_account", includeInNetWorth: false)], holdings: [])
        let account = options.accounts[0].account
        XCTAssertEqual(Kind.moneyIn.reportHintKey(reason: "income", account: account, options: options), "entry.reportIncome")
        XCTAssertEqual(Kind.moneyIn.reportHintKey(reason: "gift", account: account, options: options), "entry.reportIncome")
        XCTAssertEqual(Kind.moneyOut.reportHintKey(reason: "expense", account: account, options: options), "entry.reportSpending")
        XCTAssertEqual(Kind.moneyOut.reportHintKey(reason: "interest", account: account, options: options), "entry.reportSpending")
        XCTAssertEqual(Kind.moneyIn.reportHintKey(reason: "interest", account: account, options: options), "entry.reportOutsideCashFlow")
        XCTAssertEqual(Kind.moneyOut.reportHintKey(reason: "other", account: account, options: options), "entry.reportOutsideCashFlow")
        XCTAssertEqual(Kind.moneyIn.reportHintKey(reason: "income", account: options.accounts[1].account, options: options),
                       "entry.reportIncome")
        XCTAssertEqual(Kind.moneyIn.reportHintKey(reason: "income", account: options.accounts[2].account, options: options),
                       "entry.reportExcludedAccount")
        XCTAssertNil(Kind.cardPurchase.reportHintKey(reason: "card_purchase", account: account, options: options))
    }

    private func postingAccount(_ id: String, type: String, role: String = "asset", mode: String = "balance",
                                currency: String = "USD", archived: Bool = false, includeInNetWorth: Bool = true) -> [String: Any] {
        var account: [String: Any] = [
            "id": id, "name": id, "accountType": type, "balanceSheetRole": role, "trackingMode": mode,
            "defaultCurrency": currency, "iconKey": "wallet", "includeInNetWorth": includeInNetWorth,
        ]
        if archived { account["archivedAt"] = "2026-12-04" }
        return ["account": account, "displayIconKey": "wallet", "ownership": []]
    }

    private func postingOptions(_ accounts: [[String: Any]], holdings: [[String: Any]],
                                instruments: [[String: Any]]? = nil) throws -> LedgerFormContext {
        let input: [String: Any] = [
            "accounts": accounts, "holdings": holdings,
            "instruments": instruments ?? [
                ["id": "stock", "name": "Synthetic Stock", "quoteCurrency": "USD", "archived": false],
                ["id": "etf", "name": "Synthetic ETF", "quoteCurrency": "USD", "archived": false],
            ],
            "commandKinds": LedgerEntryEditor.Kind.allCases.map(\.command) + InvestmentEntryOperation.allCases.map(\.command),
            "currencies": ["USD", "EUR"], "activityKinds": [], "moneyInReasons": [], "moneyOutReasons": [],
            "recordedIncomeReasons": ["income", "gift"], "recordedSpendingReasons": ["expense", "interest"],
            "valueUpdateReasons": [], "baseCurrency": "USD", "timezone": "UTC", "historyStartDate": "2026-12-01", "today": "2026-12-07",
        ]
        return try JSONDecoder().decode(LedgerFormContext.self, from: JSONSerialization.data(withJSONObject: input))
    }

    func testLedgerDaySectionsUseCivilDatesAndKeepWithinDayOrder() throws {
        let records = try [
            activity("first", date: "2026-12-03", kind: "cash_in", effects: "[]"),
            activity("second", date: "2026-12-03", kind: "cash_in", effects: "[]"),
            activity("earlier", date: "2026-12-02", kind: "cash_in", effects: "[]"),
        ]
        let sections = LedgerActivity.days(records)
        XCTAssertEqual(sections.map(\.date), ["2026-12-03", "2026-12-02"])
        XCTAssertEqual(sections.first?.activities.map(\.id), ["first", "second"])
    }

    func testNaturalTransferUsesEffectRolesAndPreservesExactMoney() throws {
        let record = try activity("transfer", date: "2026-12-03", kind: "cash_transfer", effects: """
            [
              {"id":"fee","role":"fee","direction":"removed","target":"balance","classification":"fee",
               "accountId":"a","money":{"amount":"0.0101","currency":"USD"}},
              {"id":"to","role":"transfer_to","direction":"added","target":"balance","classification":"transfer",
               "accountId":"b","money":{"amount":"12.3456","currency":"USD"}},
              {"id":"from","role":"transfer_from","direction":"removed","target":"balance","classification":"transfer",
               "accountId":"a","money":{"amount":"12.3456","currency":"USD"}}
            ]
            """, resulting: """
            [
              {"target":"account_cash","name":"Checking","accountId":"a","amount":"100","currency":"USD"},
              {"target":"account_value","name":"Savings","accountId":"b","amount":"50.3456","currency":"USD"}
            ]
            """)
        var names = LedgerActivityNames()
        names.accounts = ["a": "Checking", "b": "Savings"]
        let english = LedgerActivityPresentation(activity: record, names: names, strings: .init(.english))
        XCTAssertEqual(english.sentence, "Transferred US$\u{00A0}12.3456 from Checking to Savings (fee US$\u{00A0}0.0101)")
        XCTAssertEqual(english.listValues.map(\.value), ["US$\u{00A0}12.3456"])
        XCTAssertNil(english.listValues.first?.tone)
        XCTAssertEqual(record.resulting?.compactMap { english.resultingBalance($0)?.amount }, ["100", "50.3456"])
        let chinese = LedgerActivityPresentation(activity: record, names: names, strings: .init(.simplifiedChinese))
        XCTAssertEqual(chinese.sentence, "将US$\u{00A0}12.3456从Checking转入Savings（手续费 US$\u{00A0}0.0101）")
    }

    func testResultingRowsDescribeCashHoldingsLiabilityAndManualValue() throws {
        let options = try postingOptions([
            postingAccount("Brokerage", type: "brokerage", mode: "holdings"),
            postingAccount("Card", type: "credit_card", role: "liability", archived: true),
            postingAccount("Property", type: "property", mode: "manual_value"),
        ], holdings: [["id": "position", "accountId": "Brokerage", "instrumentId": "stock", "quantity": "10"]])
        let record = try activity("results", date: "2026-12-07", kind: "buy", effects: """
            [{"id":"legacy","role":"cost","direction":"added","target":"holding_cost","classification":"remeasurement",
              "holdingId":"legacy-position","instrumentId":"etf"}]
            """, resulting: """
            [
              {"target":"account_cash","name":"","accountId":"Brokerage","amount":"957.1234","currency":"USD"},
              {"target":"holding_quantity","name":"","holdingId":"position","quantity":"0"},
              {"target":"account_value","name":"","accountId":"Card","amount":"24.125","currency":"USD"},
              {"target":"account_value","name":"","accountId":"Property","amount":"800","currency":"USD"},
              {"target":"holding_cost","name":"","holdingId":"legacy-position","costUnitPrice":"3.125"}
            ]
            """)
        let presentation = LedgerActivityPresentation(activity: record, names: .init(options), strings: .init(.english))
        let rows = presentation.resultingRows
        XCTAssertEqual(rows.map(\.label), ["Cash balance", "Holding quantity", "Amount owed", "Account value", "Unit Cost"])
        XCTAssertEqual(rows.map(\.account), ["Brokerage", "Brokerage", "Card", "Property", nil])
        XCTAssertEqual(rows.map(\.instrument), [nil, "Synthetic Stock", nil, nil, "Synthetic ETF"])
        XCTAssertEqual(rows.map(\.exact), ["957.1234", "0", "-24.125", "800", "3.125"])
        XCTAssertEqual(rows[0].value, "US$\u{00A0}957.1234")
        XCTAssertEqual(rows[2].value, "−US$\u{00A0}24.125")
    }

    func testLedgerListShowsSeparateCurrencyLegsAndNonMoneyValues() throws {
        var brokerage = postingAccount("Brokerage", type: "brokerage", mode: "holdings")
        brokerage["institutionName"] = "Synthetic Institution"
        let options = try postingOptions([brokerage], holdings: [
            ["id": "position", "accountId": "Brokerage", "instrumentId": "stock", "quantity": "10"],
        ])
        let names = LedgerActivityNames(options)
        let strings = AppLocalization(.english)
        let exchange = try activity("fx", date: "2026-12-07", kind: "fx_conversion", effects: """
            [
              {"id":"fee","role":"fee","direction":"removed","target":"account_cash","classification":"fee",
               "accountId":"Brokerage","money":{"amount":"0.01","currency":"USD"}},
              {"id":"from","role":"transfer_from","direction":"removed","target":"account_cash","classification":"internal_transfer",
               "accountId":"Brokerage","money":{"amount":"10.1234","currency":"USD"}},
              {"id":"to","role":"transfer_to","direction":"added","target":"account_cash","classification":"internal_transfer",
               "accountId":"Brokerage","money":{"amount":"9","currency":"EUR"}}
            ]
            """)
        let row = LedgerActivityPresentation(activity: exchange, names: names, strings: strings)
        XCTAssertEqual(row.listInformation, "Brokerage")
        XCTAssertEqual(row.listValues.map(\.value), ["−US$\u{00A0}10.1234", "+€\u{00A0}9.00"])
        XCTAssertEqual(row.listValues.map(\.tone), [.loss, .success])
        XCTAssertEqual(row.listFee, "Fee US$\u{00A0}0.01")
        XCTAssertFalse(row.sentence.contains("Synthetic Institution"))

        let transfer = try activity("transfer", date: "2026-12-07", kind: "cash_transfer", effects: """
            [
              {"id":"from","role":"transfer_from","direction":"removed","target":"account_cash","classification":"internal_transfer",
               "accountId":"Brokerage","money":{"amount":"10.1234","currency":"USD"}},
              {"id":"to","role":"transfer_to","direction":"added","target":"account_cash","classification":"internal_transfer",
               "accountId":"Savings","money":{"amount":"9","currency":"EUR"}}
            ]
            """)
        let transferRow = LedgerActivityPresentation(activity: transfer, names: names, strings: strings)
        XCTAssertEqual(transferRow.listValues.map(\.value), row.listValues.map(\.value))
        XCTAssertEqual(transferRow.listValues.map(\.tone), [nil, nil])

        let position = try activity("position", date: "2026-12-07", kind: "position_transfer", effects: """
            [{"id":"qty","role":"quantity","direction":"added","target":"holding_quantity","classification":"remeasurement",
              "holdingId":"position","quantity":"0.125"}]
            """)
        let positionRow = LedgerActivityPresentation(activity: position, names: names, strings: strings)
        XCTAssertEqual(positionRow.listInformation, "Brokerage · Synthetic Stock")
        XCTAssertEqual(positionRow.listValues.map(\.value), ["Quantity +0.125"])
        XCTAssertNil(positionRow.listValues.first?.tone)
    }

    func testCardPurchaseAndRefundKeepTheirNarrativesAndSignTheirChangesAndBalances() throws {
        var names = LedgerActivityNames()
        names.accounts["card"] = "QA Card"
        names.liabilities = ["card"]
        names.creditCards = ["card"]
        for (kind, reason, direction, classification, amount, balance) in [
            ("cash_in", "card_purchase", "added", "external_outflow", "20", "143.4567"),
            ("cash_out", "card_refund", "removed", "external_inflow", "10", "133.4567"),
        ] {
            let purchase = reason == "card_purchase"
            let record = try activity("card", date: "2026-12-04", kind: kind, reason: reason, effects: """
                [{"id":"card-effect","role":"amount","direction":"\(direction)","target":"account_value",
                  "classification":"\(classification)","accountId":"card","money":{"amount":"\(amount)","currency":"USD"}}]
                """, resulting: """
                [{"target":"account_value","name":"QA Card","accountId":"card","amount":"\(balance)","currency":"USD"}]
                """)
            let presentation = LedgerActivityPresentation(activity: record, names: names, strings: .init(.english))
            XCTAssertEqual(presentation.sentence, purchase ? "Paid US$\u{00A0}20.00 with QA Card" : "Received a refund of US$\u{00A0}10.00 on QA Card")
            XCTAssertEqual(presentation.title, purchase ? "Credit card purchase" : "Credit card refund")
            XCTAssertEqual(presentation.artwork, purchase ? "LedgerAction-debt_draw" : "LedgerAction-debt_payment")
            XCTAssertNil(presentation.reason)
            XCTAssertEqual(presentation.effectAmount(record.effects[0])?.exact, purchase ? "-20 USD" : "+10 USD")
            XCTAssertEqual(presentation.effectAmount(record.effects[0])?.value, purchase ? "−US$\u{00A0}20.00" : "+US$\u{00A0}10.00")
            XCTAssertEqual(presentation.listValues.first?.tone, purchase ? .loss : .success)
            XCTAssertEqual(presentation.accountChangeAmount("card"), presentation.listValues.first?.value)
            XCTAssertEqual(record.effects[0].money?.amount, amount)
            XCTAssertEqual(record.resulting?.first.flatMap(presentation.resultingBalance)?.amount, "-" + balance)
            XCTAssertEqual(record.kind, kind)
            for (language, title) in [
                (AppLanguage.simplifiedChinese, purchase ? "信用卡消费" : "信用卡退款"),
                (.traditionalChinese, purchase ? "信用卡消費" : "信用卡退款"),
                (.japanese, purchase ? "クレジットカード利用" : "クレジットカード返金"),
            ] {
                let localized = LedgerActivityPresentation(activity: record, names: names, strings: .init(language))
                XCTAssertEqual(localized.title, title)
            }
        }
    }

    func testLegacyCardReconciliationUsesArchivedAccountContextAndSignedAmounts() throws {
        let record = try activity("opening", date: "2026-12-03", kind: "cash_in", reason: "reconciliation", effects: """
            [{"id":"amount","role":"amount","direction":"added","target":"account_value","classification":"remeasurement",
              "accountId":"archived-card","money":{"amount":"123.4567","currency":"CNY"}}]
            """, resulting: """
            [{"target":"account_value","name":"QA Account","accountId":"archived-card","amount":"123.4567","currency":"CNY"}]
            """)
        let formJSON = """
            {"accounts":[{"account":{"id":"archived-card","name":"QA Account","accountType":"credit_card",
              "balanceSheetRole":"liability","trackingMode":"balance","defaultCurrency":"CNY",
              "iconKey":"credit-card","archivedAt":"2026-12-04","includeInNetWorth":true},
              "displayIconKey":"credit-card","ownership":[]}],
             "currencies":[],"activityKinds":[],"commandKinds":[],"moneyInReasons":[],"moneyOutReasons":[],
             "valueUpdateReasons":[],"baseCurrency":"CNY","timezone":"UTC","historyStartDate":"2026-12-01","today":"2026-12-07"}
            """
        let context = try JSONDecoder().decode(LedgerFormContext.self, from: Data(formJSON.utf8))
        let presentation = LedgerActivityPresentation(activity: record, names: LedgerActivityNames(context),
                                                       strings: .init(.simplifiedChinese))
        XCTAssertEqual(presentation.title, "信用卡欠款增加")
        XCTAssertEqual(presentation.sentence, "QA Account · 信用卡欠款增加（账户变动 −CN¥\u{00A0}123.4567）")
        XCTAssertEqual(presentation.reason, "对账")
        XCTAssertEqual(presentation.artwork, "LedgerAction-debt_draw")
        XCTAssertEqual(presentation.effectAmount(record.effects[0])?.exact, "-123.4567 CNY")
        XCTAssertEqual(record.resulting?.first.flatMap(presentation.resultingBalance)?.amount, "-123.4567")
        XCTAssertEqual(record.kind, "cash_in")
    }

    func testLiabilityValueUpdateDistinguishesDecreaseOverpaymentAndZero() throws {
        var names = LedgerActivityNames()
        names.liabilities = ["loan"]
        for (direction, delta, balance, title, exact, result, artwork) in [
            ("removed", "30.125", "-10.125", "Debt decreased", "+30.125 USD", "10.125", "debt_payment"),
            ("removed", "20", "0", "Debt decreased", "+20 USD", "0", "debt_payment"),
            ("added", "0.00", "0", "Debt unchanged", "0.00 USD", "0", "value_update"),
        ] {
            let record = try activity("reconciled", date: "2026-12-03", kind: "value_update", reason: "reconciliation", effects: """
                [{"id":"amount","role":"amount","direction":"\(direction)","target":"account_value",
                  "classification":"remeasurement","accountId":"loan","money":{"amount":"\(delta)","currency":"USD"}}]
                """, resulting: """
                [{"target":"account_value","name":"QA Loan","accountId":"loan","amount":"\(balance)","currency":"USD"}]
                """)
            let presentation = LedgerActivityPresentation(activity: record, names: names, strings: .init(.english))
            XCTAssertEqual(presentation.title, title)
            XCTAssertEqual(presentation.artwork, "LedgerAction-" + artwork)
            XCTAssertEqual(presentation.effectAmount(record.effects[0])?.exact, exact)
            XCTAssertEqual(record.resulting?.first.flatMap(presentation.resultingBalance)?.amount, result)
        }
    }

    func testBankDepositKeepsCashPresentationEvenWithReconciliationReason() throws {
        let record = try activity("deposit", date: "2026-12-03", kind: "cash_in", reason: "reconciliation", effects: """
            [{"id":"amount","role":"amount","direction":"added","target":"account_value","classification":"remeasurement",
              "accountId":"bank","money":{"amount":"12","currency":"USD"}}]
            """, resulting: """
            [{"target":"account_value","name":"Checking","accountId":"bank","amount":"32","currency":"USD"}]
            """)
        let presentation = LedgerActivityPresentation(activity: record, names: LedgerActivityNames(), strings: .init(.english))
        XCTAssertEqual(presentation.sentence, "Added US$\u{00A0}12.00 to Checking")
        XCTAssertEqual(presentation.artwork, "LedgerAction-cash_in")
        XCTAssertEqual(presentation.effectAmount(record.effects[0])?.exact, "12 USD")
        XCTAssertEqual(record.resulting?.first.flatMap(presentation.resultingBalance)?.amount, "32")
    }

    func testDirectLiabilityChangeShowsDebtDirectionAndExactSign() throws {
        let loan = try activity("expense", date: "2026-12-05", kind: "cash_in", reason: "fee", effects: """
            [{"id":"loan-fee","role":"amount","direction":"added","target":"account_value","classification":"fee",
              "accountId":"loan","money":{"amount":"2.0012","currency":"USD"}}]
            """, resulting: """
            [{"target":"account_value","name":"Synthetic Loan","accountId":"loan","amount":"23.0012","currency":"USD"}]
            """)
        var names = LedgerActivityNames()
        names.accounts = ["loan": "Synthetic Loan"]
        names.liabilities = ["loan"]
        let presentation = LedgerActivityPresentation(activity: loan, names: names, strings: .init(.english))
        XCTAssertEqual(presentation.title, "Debt increased")
        XCTAssertEqual(presentation.effectAmount(loan.effects[0])?.exact, "-2.0012 USD")
        XCTAssertEqual(loan.resulting?.first.flatMap(presentation.resultingBalance)?.amount, "-23.0012")
    }

    @MainActor
    func testCardOverpaymentFundingErrorsUseDistinctMessagesAndFields() throws {
        let overLimit = try XCTUnwrap(LedgerFundingIssue(LedgerFieldFailure(
            code: "card_overpayment_exceeded", field: "principal", maxLength: nil)))
        XCTAssertEqual(overLimit, .overpaymentLimit)
        let messages: [(AppLanguage, String)] = [
            (.english, "The return amount exceeds the available overpayment."),
            (.simplifiedChinese, "转回金额超过可用溢缴款。"),
            (.traditionalChinese, "轉回金額超過可用溢繳款。"),
            (.japanese, "返金額が利用可能な過払い金を超えています。"),
        ]
        for (language, expected) in messages {
            let strings = AppLocalization(language)
            XCTAssertEqual(strings.ledger(overLimit.key), expected)
            let fields: [(String, LedgerFundingIssue)] = [
                ("amount", .amount), ("principal", .amount), ("fee", .fee), ("interestOrFee", .fee),
            ]
            for (field, expectedIssue) in fields {
                let issue = try XCTUnwrap(LedgerFundingIssue(LedgerFieldFailure(
                    code: "insufficient_balance", field: field, maxLength: nil)))
                XCTAssertEqual(strings.ledger(issue.key), strings.ledger("entry.insufficientFunds"))
                XCTAssertNotEqual(strings.ledger(issue.key), expected)
                XCTAssertEqual(issue, expectedIssue)
            }
        }
        XCTAssertEqual(LedgerFundingIssue(LedgerFailure.backend("insufficient_balance")), .amount)
        XCTAssertNil(LedgerFundingIssue(LedgerFieldFailure(code: "validation", field: "principal", maxLength: nil)))
    }

    func testCardOverpaymentPaymentAndReturnUseSignedBalancesAndDistinctActions() throws {
        var names = LedgerActivityNames()
        names.accounts = ["card": "QA Card", "bank": "QA Bank"]
        names.liabilities = ["card"]
        names.creditCards = ["card"]
        let strings = AppLocalization(.english)
        let payment = try activity("payment", date: "2026-12-04", kind: "debt_payment", reason: "principal", effects: """
            [
              {"id":"debt","role":"debt","direction":"removed","target":"account_value","classification":"debt_principal",
               "accountId":"card","money":{"amount":"1000","currency":"USD"}},
              {"id":"principal","role":"principal","direction":"removed","target":"account_value","classification":"debt_principal",
               "accountId":"bank","money":{"amount":"1000","currency":"USD"}}
            ]
            """, resulting: """
            [{"target":"account_value","name":"QA Card","accountId":"card","amount":"-200","currency":"USD"}]
            """)
        let paid = LedgerActivityPresentation(activity: payment, names: names, strings: strings)
        XCTAssertEqual(paid.title, "Credit Card Payment")
        XCTAssertTrue(paid.sentence.contains("Debt paid off"))
        XCTAssertEqual(paid.listInformation, "QA Bank → QA Card")
        XCTAssertEqual(paid.resultingRows.map(\.label), ["Overpayment"])
        XCTAssertEqual(paid.resultingRows.map(\.exact), ["200"])

        let returned = try activity("return", date: "2026-12-05", kind: "debt_draw", reason: "principal", effects: """
            [
              {"id":"debt","role":"debt","direction":"added","target":"account_value","classification":"internal_transfer",
               "accountId":"card","money":{"amount":"200","currency":"USD"}},
              {"id":"principal","role":"principal","direction":"added","target":"account_value","classification":"internal_transfer",
               "accountId":"bank","money":{"amount":"200","currency":"USD"}},
              {"id":"fee","role":"fee","direction":"removed","target":"account_value","classification":"fee",
               "accountId":"bank","money":{"amount":"2","currency":"USD"}}
            ]
            """, resulting: """
            [{"target":"account_value","name":"QA Card","accountId":"card","amount":"0","currency":"USD"}]
            """)
        let result = LedgerActivityPresentation(activity: returned, names: names, strings: strings)
        XCTAssertEqual(result.title, "Return Card Overpayment")
        XCTAssertEqual(result.listInformation, "QA Card → QA Bank")
        XCTAssertEqual(result.resultingRows.map(\.label), ["Settled"])
        XCTAssertEqual(result.effectAmount(returned.effects[0])?.exact, "-200 USD")
        XCTAssertEqual(result.effectAmount(returned.effects[2])?.exact, "-2 USD")

        let zhHans = AppLocalization(.simplifiedChinese)
        let zhResult = LedgerActivityPresentation(activity: returned, names: names, strings: zhHans)
        XCTAssertTrue(zhResult.sentence.hasPrefix("转回 "), zhResult.sentence)
        XCTAssertTrue(zhResult.sentence.contains("溢缴款：QA Card → QA Bank"), zhResult.sentence)

        XCTAssertEqual(AssetComposition.classLabel("credit_card"), .assetCreditCard)
        let category = OverviewCategory(key: "credit_card", amount: "200", shareRatio: "0.2", missingCount: 0, provisionalCount: 0)
        XCTAssertEqual(category.row(side: .assets, currency: "USD", strings: strings).label, "Credit card")
        XCTAssertEqual(category.row(side: .assets, currency: "USD", strings: zhHans).label, "信用卡")
    }

    func testDebtDrawNamesLoanAndReceivingAccountByRole() throws {
        let record = try activity("draw", date: "2026-12-03", kind: "debt_draw", reason: "principal", effects: """
            [
              {"id":"cash","role":"principal","direction":"added","target":"account_cash","classification":"debt_principal",
               "accountId":"cash","money":{"amount":"2500.125","currency":"USD"}},
              {"id":"loan","role":"debt","direction":"added","target":"account_value","classification":"debt_principal",
               "accountId":"loan","money":{"amount":"2500.125","currency":"USD"}}
            ]
            """)
        var names = LedgerActivityNames()
        names.accounts = ["loan": "QA Loan", "cash": "Broker cash"]
        let english = LedgerActivityPresentation(activity: record, names: names, strings: .init(.english))
        XCTAssertEqual(english.sentence, "Borrowed US$\u{00A0}2,500.125 from QA Loan into Broker cash")
        let chinese = LedgerActivityPresentation(activity: record, names: names, strings: .init(.simplifiedChinese))
        XCTAssertEqual(chinese.sentence, "从QA Loan借入US$\u{00A0}2,500.125，款项进入Broker cash")
    }

    func testDebtPaymentNamesBothAccountsAndKeepsExactFee() throws {
        let record = try activity("payment", date: "2026-12-04", kind: "debt_payment", reason: "principal", effects: """
            [
              {"id":"fee","role":"fee","direction":"removed","target":"account_value","classification":"fee",
               "accountId":"cash","money":{"amount":"0.0101","currency":"USD"}},
              {"id":"cash","role":"principal","direction":"removed","target":"account_value","classification":"debt_principal",
               "accountId":"cash","money":{"amount":"125.4321","currency":"USD"}},
              {"id":"loan","role":"debt","direction":"removed","target":"account_value","classification":"debt_principal",
               "accountId":"loan","money":{"amount":"125.4321","currency":"USD"}}
            ]
            """, resulting: """
            [
              {"target":"account_value","name":"Checking","accountId":"cash","amount":"300","currency":"USD"},
              {"target":"account_value","name":"QA Loan","accountId":"loan","amount":"200.5679","currency":"USD"}
            ]
            """)
        var names = LedgerActivityNames()
        names.accounts = ["loan": "QA Loan", "cash": "Checking"]
        names.liabilities = ["loan"]
        let english = LedgerActivityPresentation(activity: record, names: names, strings: .init(.english))
        XCTAssertEqual(english.sentence, "Repaid US$\u{00A0}125.4321 from Checking to QA Loan (interest or fee US$\u{00A0}0.0101)")
        XCTAssertEqual(record.effects.compactMap { english.effectAmount($0)?.exact },
                       ["0.0101 USD", "125.4321 USD", "125.4321 USD"])
        XCTAssertEqual(record.resulting?.compactMap { english.resultingBalance($0)?.amount }, ["300", "-200.5679"])
        XCTAssertEqual(english.accountChangeAmount("loan"), "+US$\u{00A0}125.4321")
        XCTAssertNil(english.accountChangeAmount("cash"))
        let chinese = LedgerActivityPresentation(activity: record, names: names, strings: .init(.traditionalChinese))
        XCTAssertEqual(chinese.sentence, "從Checking扣款US$\u{00A0}125.4321，償還至QA Loan（利息或手續費 US$\u{00A0}0.0101）")
    }

    func testMoneyReversalDescribesEachAccountAndReturnedFee() throws {
        let record = try activity("undo", date: "2026-12-04", kind: "reversal", reverses: "transfer", effects: """
            [
              {"id":"fee","role":"fee","direction":"added","target":"account_value","classification":"fee",
               "accountId":"checking","money":{"amount":"0.0123","currency":"USD"}},
              {"id":"to","role":"transfer_to","direction":"removed","target":"account_value","classification":"transfer",
               "accountId":"savings","money":{"amount":"14.0987","currency":"USD"}},
              {"id":"from","role":"transfer_from","direction":"added","target":"account_value","classification":"transfer",
               "accountId":"checking","money":{"amount":"14.0987","currency":"USD"}}
            ]
            """)
        var names = LedgerActivityNames()
        names.accounts = ["checking": "Checking", "savings": "Savings"]
        let english = LedgerActivityPresentation(activity: record, names: names, strings: .init(.english))
        XCTAssertEqual(english.sentence,
                       "Reversed an earlier entry · Refunded US$\u{00A0}0.0123 in fees to Checking · Took US$\u{00A0}14.0987 out of Savings · Added US$\u{00A0}14.0987 to Checking")
    }

    func testRelatedProductActivityAndReversalUseLedgerLabelsAndCashDirections() throws {
        let strings = AppLocalization(.english)
        for (kind, purpose, direction, expectedTitle, sign) in [
            ("buy", "acquisition", "removed", "Term Deposit Opened", "−"),
            ("reversal", "reversal", "added", "Product Entry Reversed", "+"),
        ] {
            let record = try activity("product", date: "2026-12-05", kind: kind, effects: """
                [{"id":"cash","role":"principal","direction":"\(direction)","target":"account_cash","classification":"internal_transfer",
                  "accountId":"deposit","money":{"amount":"7000.1234","currency":"USD"}}]
                """, product: """
                {"purpose":"\(purpose)","instrumentId":"term-deposit","productKind":"term_deposit"}
                """)
            let presentation = LedgerActivityPresentation(activity: record, names: .init(), strings: strings)
            XCTAssertEqual(presentation.title, expectedTitle)
            XCTAssertEqual(presentation.accountChangeAmount("deposit"), sign + "US$\u{00A0}7,000.1234")
            XCTAssertEqual(record.effects.first?.money?.exactDescription, "7000.1234 USD")
        }
    }

    func testQuantityAdjustmentDetailKeepsTheStoredTransferKind() throws {
        let adjustment = try activity("adjust", date: "2026-12-05", kind: "position_transfer", reason: "reconciliation", effects: """
            [{"id":"quantity","role":"quantity","direction":"added","target":"holding_quantity","classification":"remeasurement",
              "holdingId":"reserve-position","instrumentId":"equity","quantity":"0.1","costUnitPrice":"8.125"}]
            """)
        let transfer = try activity("transfer", date: "2026-12-05", kind: "position_transfer", effects: """
            [{"id":"from","role":"transfer_from","direction":"removed","target":"holding_quantity","classification":"internal_transfer",
              "holdingId":"original-position","instrumentId":"equity","quantity":"0.25"},
             {"id":"to","role":"transfer_to","direction":"added","target":"holding_quantity","classification":"internal_transfer",
              "holdingId":"reserve-position","instrumentId":"equity","quantity":"0.25"}]
            """)
        let strings = AppLocalization(.english)
        XCTAssertEqual(adjustment.kind, transfer.kind)
        XCTAssertEqual(LedgerActivityPresentation(activity: adjustment, names: .init(), strings: strings).title, "Adjust Quantity")
        XCTAssertEqual(LedgerActivityPresentation(activity: transfer, names: .init(), strings: strings).title, "Position Transfer")
    }

    func testPositionReversalDescribesInstrumentAndQuantityUsingHoldingIdentity() throws {
        let record = try activity("undo", date: "2026-12-04", kind: "reversal", reverses: "position", effects: """
            [
              {"id":"position","role":"quantity","direction":"removed","target":"holding_quantity","classification":"transfer",
               "holdingId":"holding","quantity":"1.23456789"}
            ]
            """)
        var names = LedgerActivityNames()
        names.accounts = ["broker": "QA Brokerage"]
        names.holdingAccounts = ["holding": "broker"]
        names.holdingInstruments = ["holding": "fund"]
        names.instruments = ["fund": "QA Fund"]
        let english = LedgerActivityPresentation(activity: record, names: names, strings: .init(.english))
        XCTAssertEqual(english.sentence, "Reversed an earlier entry · Removed 1.23456789 units of QA Fund from QA Brokerage")
        let japanese = LedgerActivityPresentation(activity: record, names: names, strings: .init(.japanese))
        XCTAssertEqual(japanese.sentence, "以前の取引を取り消し · QA BrokerageのQA Fundを1.23456789口減少")
    }

    @MainActor
    func testAssetStructureQueryKeepsBaseValuationWithoutAlteringPageFilters() {
        let navigation = AssetChangesNavigation()
        let context = AssetChangesContext(timezone: "UTC", originDate: "2026-12-01", today: "2026-12-08",
                                          lastClosedDate: "2026-12-07", baseCurrency: "CNY",
                                          defaultFrom: "2026-12-02", defaultTo: "2026-12-07", maxDays: 31,
                                          scopeKinds: ["household"], accounts: [], instruments: [], members: [],
                                          currencies: ["CNY", "USD"], assetClasses: ["stock"], presets: nil)
        navigation.setContext(context)
        navigation.query.valuation = "native"
        navigation.query.currency = "USD"
        navigation.query.includeCash = false
        let strings = AppLocalization(.english)
        let query = Binding(get: { navigation.query }, set: { navigation.query = $0 })

        XCTAssertEqual(analysisPageFilters(query, context: context, strings: strings).map(\.id),
                       ["valuation", "cash", "currency"])

        XCTAssertEqual(navigation.readyQuery?.valuation, "native")
        XCTAssertEqual(navigation.structureQuery()?.valuation, "base")
        XCTAssertEqual(navigation.structureQuery()?.currency, "USD")
        XCTAssertEqual(navigation.structureQuery()?.includeCash, false)
        XCTAssertEqual(analysisPageFilters(query, context: context, strings: strings).map(\.id),
                       ["valuation", "cash", "currency"])

        navigation.setRange(.init(from: "2026-12-04", to: "2026-12-05"))
        navigation.clearFilters()
        XCTAssertEqual(navigation.query.range, .init(from: "2026-12-04", to: "2026-12-05"))
        XCTAssertEqual(navigation.query.valuation, "base")
        XCTAssertNil(navigation.query.currency)
        XCTAssertTrue(navigation.query.includeCash)
        XCTAssertTrue(analysisPageFilters(query, context: context, strings: strings).isEmpty)

        navigation.query.valuation = "native"
        navigation.query.currency = "USD"
        navigation.query.includeCash = false
        navigation.reset()
        XCTAssertEqual(navigation.query.range, context.defaultRange)
        XCTAssertEqual(navigation.query.valuation, "base")
        XCTAssertTrue(analysisPageFilters(query, context: context, strings: strings).isEmpty)
    }

    @MainActor
    func testTreemapLabelsChoosePercentOnlyWhenRenderedTextFits() throws {
        func pixels(_ name: String, share: String?, width: CGFloat, height: CGFloat) throws -> Data {
            let metrics = try XCTUnwrap(AssetTreemapLabelMetrics(tile: .init(width: width, height: height)))
            let renderer = ImageRenderer(content: AssetTreemapTileLabel(name: name, share: share, metrics: metrics)
                .foregroundStyle(.black).background(.white).environment(\.colorScheme, .light))
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
            let rowLength = image.width * image.bitsPerPixel / 8
            return Data((0..<image.height).flatMap { row in
                let start = row * image.bytesPerRow
                return bytes[start..<(start + rowLength)]
            })
        }

        let title = "Synthetic Diversified International Income Fund"
        let cjk = "合成全球多元資產配置長期指數基金定期持倉測試"
        let digitalAsset = "Synthetic Digital Asset"
        XCTAssertNotEqual(try pixels(digitalAsset, share: "12.16%", width: 71, height: 137),
                          try pixels(digitalAsset, share: nil, width: 71, height: 137))
        // Use a wide, short tile with room for both rendered lines across system font metrics.
        XCTAssertNotEqual(try pixels(digitalAsset, share: "12.16%", width: 175, height: 58),
                          try pixels(digitalAsset, share: nil, width: 175, height: 58))
        XCTAssertEqual(try pixels("Gold", share: "5.53%", width: 48, height: 22),
                       try pixels("Gold", share: nil, width: 48, height: 22))
        XCTAssertNotEqual(try pixels(title, share: "42.01%", width: 220, height: 130),
                          try pixels(title, share: nil, width: 220, height: 130))
        XCTAssertNotEqual(try pixels(cjk, share: "42.01%", width: 220, height: 130),
                          try pixels(cjk, share: nil, width: 220, height: 130))
        XCTAssertEqual(try pixels(cjk, share: "42.01%", width: 85, height: 52),
                       try pixels(cjk, share: nil, width: 85, height: 52))
        XCTAssertEqual(try pixels(title, share: "42.01%", width: 300, height: 28),
                       try pixels(title, share: nil, width: 300, height: 28))
        XCTAssertEqual(try pixels("Cash", share: String(repeating: "9", count: 32) + "%", width: 130, height: 110),
                       try pixels("Cash", share: nil, width: 130, height: 110))
    }

    @MainActor
    func testAssetStructureRequestsDailyClosesWithoutChangingSavedTrendInterval() throws {
        let navigation = AssetChangesNavigation()
        navigation.granularity = "month"
        navigation.query = AssetChangesQuery(from: "2026-12-01", to: "2026-12-07", valuation: "native",
                                             includeCash: false, currency: "USD")
        let structureQuery = try XCTUnwrap(navigation.structureQuery(from: navigation.query))
        let request = AssetStructureRequest(query: structureQuery)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        let query = try XCTUnwrap(payload["query"] as? [String: Any])
        XCTAssertEqual(payload["granularity"] as? String, "day")
        XCTAssertEqual(query["valuation"] as? String, "base")
        XCTAssertEqual(query["currency"] as? String, "USD")
        XCTAssertEqual(query["includeCash"] as? Bool, false)
        XCTAssertEqual(navigation.granularity, "month")
        XCTAssertEqual(navigation.query.valuation, "native")
    }

    @MainActor
    func testReturnCalendarBrowsingKeepsPeriodAndOnlyExplicitAnalysisAppliesDates() {
        let navigation = ReturnAnalysisNavigation()
        let query = AssetChangesQuery(scopeKind: "account", scopeId: "broker", from: "2026-11-24",
                                      to: "2026-11-30", includeCash: false, currency: "USD")
        navigation.query = query
        navigation.shortcut = "1m"
        navigation.selectedDay = query.to
        navigation.showCalendarMonth("2026-12")
        XCTAssertEqual(navigation.query, query)
        XCTAssertEqual(navigation.shortcut, "1m")
        XCTAssertNil(navigation.selectedDay)
        XCTAssertEqual(navigation.calendarQuery.from, "")
        XCTAssertEqual(navigation.calendarQuery.to, "")
        XCTAssertEqual(navigation.calendarQuery.scopeId, "broker")
        XCTAssertFalse(navigation.calendarQuery.includeCash)
        let range = WealthHistoryRange(from: "2026-12-01", to: "2026-12-08")
        navigation.analyzeCalendarPeriod(range)
        XCTAssertEqual(navigation.calendarQuery, query.calendarScope)
        XCTAssertEqual(navigation.query.range, range)
        XCTAssertNil(navigation.shortcut)
        XCTAssertTrue(navigation.hasAppliedRange)
        XCTAssertEqual(navigation.scrollID, "return-heading")
    }

    private func activity(_ id: String, date: String, kind: String, reason: String = "",
                          reverses: String? = nil, effects: String, resulting: String = "null", product: String = "null") throws -> LedgerActivity {
        let json = """
            {"id":"\(id)","kind":"\(kind)","reason":"\(reason)","effectiveLocalDate":"\(date)",
             "effectiveAt":"2026-12-03T16:30:00Z","createdAt":"2026-12-03T17:00:00Z",
             "reversesActivityId":\(reverses.map { "\"\($0)\"" } ?? "null"),
             "repeatEligible":false,"repeatIneligibleReason":"","effects":\(effects),"resulting":\(resulting),"productContext":\(product)}
            """
        return try JSONDecoder().decode(LedgerActivity.self, from: Data(json.utf8))
    }

    func testInvestmentHoldingsHideOtherQueriesDuringFailureAndRetry() {
        var state = InvestmentHoldingsRead<String>()
        let a = InvestmentHoldingsQuery(accountID: "a", includeClosed: false, revision: 0)
        let b = InvestmentHoldingsQuery(accountID: "b", includeClosed: false, revision: 0)
        let closed = InvestmentHoldingsQuery(accountID: "b", includeClosed: true, revision: 0)
        let first = state.begin(a)
        state.finish(first, value: "A")
        XCTAssertEqual(state.value(for: a), "A")
        XCTAssertNil(state.value(for: b))
        let second = state.begin(b)
        state.finish(second, value: nil)
        state.finish(first, value: "late A")
        XCTAssertTrue(state.failed(for: b))
        XCTAssertNil(state.value(for: b))
        let third = state.begin(closed)
        XCTAssertFalse(state.failed(for: closed))
        let retry = state.begin(b)
        state.finish(third, value: "late closed B")
        state.finish(second, value: nil)
        XCTAssertNil(state.value(for: b))
        XCTAssertFalse(state.failed(for: b))
        state.finish(retry, value: "B")
        XCTAssertEqual(state.value(for: b), "B")
        XCTAssertNil(state.value(for: closed))
    }

    func testFilterChangeHidesOldRowsAndCursorThroughFailureAndRetry() throws {
        var state = LedgerPageState()
        let buys = query("buy")
        let sells = query("sell")
        let (first, _) = state.begin(buys)
        state.finish(first, page: page(["buy-1"], next: "buy-cursor"))
        let (olderBuy, _) = try XCTUnwrap(state.beginAppend(buys))
        XCTAssertTrue(try rows(state, buys).appending)
        XCTAssertEqual(try rows(state, buys).activities.map(\.id), ["buy-1"])

        guard case .loading = state.phase(for: sells) else { return XCTFail("Old rows must be hidden immediately") }
        XCTAssertNil(state.beginAppend(sells))
        let (rejectedSell, _) = state.begin(sells)
        state.finish(rejectedSell, page: nil)
        state.finishAppend(olderBuy, page: page(["buy-2"], next: nil))
        guard case .failed = state.phase(for: sells) else { return XCTFail("Old append changed the new error") }
        XCTAssertNil(state.beginAppend(sells))

        let retried = query("sell", revision: 1)
        let (firstSell, _) = state.begin(retried)
        state.finish(firstSell, page: page(["sell-1"], next: "sell-cursor"))
        let (olderSell, request) = try XCTUnwrap(state.beginAppend(retried))
        XCTAssertEqual(request.kinds, ["sell"])
        XCTAssertEqual(request.afterId, "sell-cursor")
        state.finishAppend(olderSell, page: nil)
        XCTAssertTrue(try rows(state, retried).appendFailed)
        XCTAssertEqual(try rows(state, retried).activities.map(\.id), ["sell-1"])
        let (retriedAppend, retryFilter) = try XCTUnwrap(state.beginAppend(retried))
        XCTAssertEqual(retryFilter, request)
        state.finishAppend(retriedAppend, page: page(["sell-1", "sell-2", "sell-2"], next: nil))
        XCTAssertEqual(try rows(state, retried).activities.map(\.id), ["sell-1", "sell-2"])
        XCTAssertNil(state.beginAppend(retried))
    }

    func testRapidSwitchCannotPublishAnEarlierRequestEvenWithSameFilter() throws {
        var state = LedgerPageState()
        let buys = query("buy")
        let sells = query("sell")
        let (originalBuy, _) = state.begin(buys)
        let (sell, _) = state.begin(sells)
        let (newBuy, _) = state.begin(buys)
        state.finish(originalBuy, page: page(["old-buy"], next: "old-cursor"))
        state.finish(sell, page: nil)
        guard case .loading = state.phase(for: buys) else { return XCTFail("A stale request became visible") }
        state.finish(newBuy, page: page(["new-buy"], next: nil))
        state.finish(originalBuy, page: nil)
        XCTAssertEqual(try rows(state, buys).activities.map(\.id), ["new-buy"])
    }

    func testRefreshKeepsPageSizeButDoesNotPublishOldRowsOrCursor() throws {
        var state = LedgerPageState()
        let original = query("buy")
        let (first, filter) = state.begin(original)
        XCTAssertEqual(filter.limit, 60)
        state.finish(first, page: page((1...65).map(String.init), next: "before-refresh"))
        let (oldAppend, _) = try XCTUnwrap(state.beginAppend(original))

        let refreshed = query("buy", revision: 1)
        guard case .loading = state.phase(for: refreshed) else { return XCTFail("Refresh retained old rows") }
        let (refresh, filterAfterRefresh) = state.begin(refreshed)
        XCTAssertEqual(filterAfterRefresh.limit, 65)
        XCTAssertNil(filterAfterRefresh.afterId)
        state.finish(refresh, page: page(["refreshed"], next: "new-cursor"))
        let (newAppend, request) = try XCTUnwrap(state.beginAppend(refreshed))
        XCTAssertEqual(request.afterId, "new-cursor")
        state.finishAppend(oldAppend, page: nil)
        XCTAssertTrue(try rows(state, refreshed).appending)
        state.finishAppend(newAppend, page: page(["older"], next: nil))
        XCTAssertEqual(try rows(state, refreshed).activities.map(\.id), ["refreshed", "older"])
    }

    @MainActor
    func testDeepAnchorRestoresOnReturnAndRefreshAndFallsBackWhenUnavailable() async throws {
        let filter = LedgerFilter(accountId: "synthetic")
        var records = (1...4000).map { String($0) }
        var requests: [LedgerFilter] = []
        let read: (LedgerFilter) async throws -> LedgerPage = { request in
            requests.append(request)
            if request.newer == true, let id = request.afterId, let edge = records.firstIndex(of: id) {
                let start = max(0, edge - request.limit)
                return self.page(Array(records[start..<edge]), next: start > 0 ? records[start] : nil)
            }
            let start: Int
            if let anchor = request.anchorId {
                guard let index = records.firstIndex(of: anchor) else { return self.page([], next: nil) }
                start = index
            } else {
                start = request.afterId.flatMap { records.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            }
            let end = min(records.count, start + request.limit)
            return self.page(Array(records[start..<end]), next: end < records.count ? records[end - 1] : nil)
        }
        let navigation = LedgerNavigation()
        navigation.requestScroll(to: "3500", filter: filter)
        var state = LedgerPageState()
        for revision in 0...1 {
            if revision == 1 { records.insert("new-entry", at: 0) }
            let query = LedgerPageState.Query(filter: filter, revision: revision)
            let (request, firstFilter) = state.begin(query, restoringCount: 3600)
            requests.removeAll()
            let restored = try await LedgerClient.pageRestoring(firstFilter, anchor: navigation.anchor(for: filter), read: read)
            state.finish(request, page: restored)
            let restoredRows = try rows(state, query)
            XCTAssertEqual(restoredRows.activities.first?.id, "3500")
            XCTAssertEqual(restoredRows.activities.count, 100)
            XCTAssertEqual(restoredRows.next?.id, "3599")
            XCTAssertEqual(requests.map(\.anchorId), [nil, "3500"])
            XCTAssertTrue(requests.allSatisfy { $0.accountId == filter.accountId })
            let (olderRequest, olderFilter) = try XCTUnwrap(state.beginAppend(query))
            state.finishAppend(olderRequest, page: try await read(olderFilter))
            let (newerRequest, newerFilter) = try XCTUnwrap(state.beginAppend(query, newer: true))
            XCTAssertEqual(newerFilter.afterId, "3500")
            state.finishAppend(newerRequest, page: try await read(newerFilter))
            let combined = try rows(state, query)
            XCTAssertEqual(combined.activities.map(\.id), (3440...3659).map { String($0) })
            XCTAssertEqual(combined.previous?.id, "3440")
            XCTAssertEqual(combined.next?.id, "3659")
        }
        requests.removeAll()
        let fallback = try await LedgerClient.pageRestoring(filter, anchor: "missing", read: read)
        XCTAssertEqual(requests.map(\.anchorId), [nil, "missing"])
        XCTAssertEqual(fallback.activities.count, 60)
        XCTAssertEqual(fallback.activities.first?.id, "new-entry")
        XCTAssertNil(fallback.previous)
        requests.removeAll()
        let changedFilter = LedgerFilter(accountId: "other")
        XCTAssertNil(navigation.anchor(for: changedFilter))
        _ = try await LedgerClient.pageRestoring(changedFilter, anchor: navigation.anchor(for: changedFilter), read: read)
        XCTAssertEqual(requests, [changedFilter])
    }

    @MainActor
    func testHistoryHandoffKeepsAllActivityKindsWithAccountInstrumentAndCivilDates() async throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Singapore"))
        let calendar = LedgerCalendar(timeZone: zone)
        let from = try XCTUnwrap(calendar.day("2026-11-23"))
        let to = try XCTUnwrap(calendar.day("2026-11-25"))
        let range = try XCTUnwrap(calendar.range(start: from, end: to))
        let navigation = LedgerNavigation()
        navigation.openHistory(account: "brokerage", instrument: "equity", range: range, kinds: ["sell", "buy", "sell"])
        XCTAssertEqual(navigation.filter(in: zone),
                       LedgerFilter(accountId: "brokerage", instrumentId: "equity", kinds: ["buy", "sell"],
                                    fromLocalDate: "2026-11-23", toLocalDate: "2026-11-25"))
        navigation.activityKinds.remove("buy")
        XCTAssertEqual(navigation.filter(in: zone).kinds, ["sell"])
        navigation.showAll()
        XCTAssertEqual(navigation.filter(in: zone), LedgerFilter())
    }

    func testChartExportQuotesBoundaryCharactersAndKeepsTheSelectedRecord() {
        struct Row: Identifiable {
            let id: String
            let cells: [String]
        }
        let rows = [
            Row(id: "first", cells: ["普通", "1234.5678 CNY", ""]),
            Row(id: "second", cells: ["A\tB\nC\r\n\"D\"", "", "-0.0001 USD"]),
        ]
        let heading = ["Name", "Value", "Original"]
        let all = ChartDataExport.selectedOrAll(rows, selectedID: nil)
        XCTAssertEqual(ChartDataExport.tabSeparated([heading] + all.map(\.cells)),
                       "Name\tValue\tOriginal\n普通\t1234.5678 CNY\t\n\"A\tB\nC\r\n\"\"D\"\"\"\t\t-0.0001 USD")
        let selected = ChartDataExport.selectedOrAll(rows, selectedID: "second")
        XCTAssertEqual(selected.map(\.id), ["second"])
        XCTAssertEqual(ChartDataExport.tabSeparated([heading] + selected.map(\.cells)),
                       "Name\tValue\tOriginal\n\"A\tB\nC\r\n\"\"D\"\"\"\t\t-0.0001 USD")
        XCTAssertEqual(ChartDataExport.selectedOrAll(rows, selectedID: "stale").map(\.id), ["first", "second"])
    }

    @MainActor
    func testProgressPollingRecoversAndResetsItsBackoff() async {
        enum Failure: Error { case transient }
        var reads = 0
        var sleeps: [Duration] = []
        var statuses: [String] = []
        await MarketProgressPolling.run(read: {
            reads += 1
            if [1, 2, 4].contains(reads) { throw Failure.transient }
            return reads == 3 ? "running" : "cancelled"
        }, pause: { sleeps.append($0) }) { result in
            switch result {
            case .failure: statuses.append("read error")
            case let .success(status): statuses.append(status)
            }
            return statuses.last != "cancelled"
        }
        XCTAssertEqual(statuses, ["read error", "read error", "running", "read error", "cancelled"])
        XCTAssertEqual(sleeps, [.milliseconds(450), .milliseconds(900), .milliseconds(450), .milliseconds(450)])
    }

    @MainActor
    func testPersistentProgressErrorsStopAndManualRetryCanReadTheJob() async {
        enum Failure: Error { case unavailable }
        var attempts = 0
        var delays: [Duration] = []
        await MarketProgressPolling.run(read: { () throws -> Bool in throw Failure.unavailable },
                                        pause: { delays.append($0) }) { _ in
            attempts += 1
            return true
        }
        XCTAssertEqual(attempts, 4)
        XCTAssertEqual(delays, [.milliseconds(450), .milliseconds(900), .milliseconds(1800)])
        await MarketProgressPolling.run(read: { "failed" }, pause: { _ in XCTFail("Completed job kept polling") }) { result in
            XCTAssertEqual(try? result.get(), "failed")
            return false
        }
    }

    @MainActor
    func testCancelledProgressPollDoesNotReportAReadError() async {
        let poll = Task {
            await MarketProgressPolling.run(read: {
                try await Task.sleep(for: .seconds(10))
                return false
            }) { _ in
                XCTFail("Cancellation produced a progress update")
                return false
            }
        }
        await Task.yield()
        poll.cancel()
        await poll.value
    }

    func testInvestmentColumnSortPreservesExactQuantitiesAndAmounts() {
        XCTAssertLessThan(InvestmentSortAmount("9007199254740992"), InvestmentSortAmount("9007199254740993"))
        XCTAssertLessThan(InvestmentSortAmount("999999999999.9997"), InvestmentSortAmount("999999999999.9998"))
        XCTAssertLessThan(InvestmentSortAmount(nil), InvestmentSortAmount("-999999999999.9999"))
        XCTAssertEqual(InvestmentSortAmount("1.00"), InvestmentSortAmount("1"))
    }

    func testInvestmentMarketValueSortUsesBaseCurrencyAndKeepsUnknownDistinctFromZero() throws {
        func row(_ id: String, native: Money, base: String?) throws -> InvestmentRow {
            var data: [String: Any] = [
                "instrumentId": id, "name": id, "type": "stock", "symbol": id, "quoteCurrency": native.currency,
                "quantityUnit": "share", "archived": false, "holdings": [],
                "amounts": ["quantity": "1", "currentValue": ["amount": native.amount, "currency": native.currency]],
            ]
            if let base { data["baseValue"] = ["amount": base, "currency": "CNY"] }
            return try JSONDecoder().decode(InvestmentRow.self, from: JSONSerialization.data(withJSONObject: data))
        }
        let yen = try row("JPY", native: Money(amount: "10000", currency: "JPY"), base: "450")
        let dollars = try row("USD", native: Money(amount: "100", currency: "USD"), base: "700")
        let same = try row("CAD", native: Money(amount: "140", currency: "CAD"), base: "700.0")
        let unknown = try row("EUR", native: Money(amount: "900", currency: "EUR"), base: nil)
        let zero = try row("Zero", native: Money(amount: "0", currency: "USD"), base: "0")
        XCTAssertEqual(InvestmentSort.value.ordered([unknown, yen, dollars, same, zero]).map(\.id),
                       ["CAD", "USD", "JPY", "Zero", "EUR"])
        XCTAssertGreaterThan(dollars.sortValue, yen.sortValue)
        XCTAssertEqual(dollars.sortValue, same.sortValue)
        XCTAssertGreaterThan(zero.sortValue, unknown.sortValue)
    }

    @MainActor
    func testInstrumentNavigationUsesTheRequestedAccountScope() {
        let navigation = InvestmentNavigation()
        navigation.open(accountID: "A")
        navigation.open(instrumentID: "shared", accountID: navigation.accountID)
        XCTAssertEqual(navigation.accountID, "A")

        navigation.viewTab = .instruments
        navigation.open(instrumentID: "shared", accountID: "B", fromAccount: true)
        XCTAssertEqual(navigation.selectedID, "shared")
        XCTAssertEqual(navigation.accountID, "B")
        XCTAssertEqual(navigation.viewTab, .holdings)

        navigation.open(instrumentID: "shared", accountID: nil)
        XCTAssertNil(navigation.accountID)
    }

    @MainActor
    func testExplicitInvestmentOperationDoesNotFallBackWhenIneligible() throws {
        let source = postingAccount("source", type: "brokerage", mode: "holdings")
        let destination = postingAccount("destination", type: "brokerage", mode: "holdings")
        let holding = ["id": "holding", "accountId": "source", "instrumentId": "stock", "quantity": "3"]
        let zero = holding.merging(["quantity": "0"]) { _, new in new }
        let single = try postingOptions([source], holdings: [holding])
        let two = try postingOptions([source, destination], holdings: [holding])
        let empty = try postingOptions([source, destination], holdings: [zero])
        func actions(_ options: LedgerFormContext) -> [InvestmentEntryOperation] {
            InvestmentEntryEditor.availableOperations(options, accountID: "source", instrumentID: "stock", holdingID: "holding")
        }
        XCTAssertFalse(actions(single).contains(.transfer))
        XCTAssertTrue(actions(two).contains(.transfer))
        XCTAssertFalse(actions(empty).contains(.sell))
        XCTAssertFalse(actions(empty).contains(.transfer))
        XCTAssertEqual(InvestmentEntryEditor.initialOperation(.transfer, options: single, accountID: "source",
                                                              instrumentID: "stock", holdingID: "holding"), .transfer)
    }

    func testBridgeDiagnosticShowsSchemaFieldsAndRedactsDynamicKeys() {
        struct Row: Decodable { let amount: String }
        struct Report: Decodable { let rows: [String: [Row]] }
        let data = Data(#"{"rows":{"987654321":[{"amount":false}]}}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(Report.self, from: data)) { error in
            XCTAssertEqual(BridgeClient.decodingPath(error), "$.rows.*.*.amount")
        }
        XCTAssertEqual(LedgerFailure.backend("ledger_in_use").detail, .ledgerInUseDetail)
        XCTAssertEqual(LedgerFailure.closeFailed.detail, .ledgerCloseDetail)
    }

    func testCancelledQueuedReadsLeaveTheStartedReadAndWritesInOrder() async throws {
        let queue = DispatchQueue(label: "synthetic-ledger")
        let started = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let firstRead = Task {
            try await QueuedLedgerRead.perform(on: queue) {
                started.continuation.yield(())
                started.continuation.finish()
                release.wait()
                return "already started"
            }
        }
        for await _ in started.stream { break }
        firstRead.cancel()
        let queued = (0..<240).map { _ in
            Task {
                try await QueuedLedgerRead.perform(on: queue) {
                    XCTFail("A cancelled read entered the ledger")
                }
            }
        }
        let writes = AsyncStream<Int>.makeStream()
        queue.async { writes.continuation.yield(1) }
        queue.async {
            writes.continuation.yield(2)
            writes.continuation.finish()
        }
        for read in queued { read.cancel() }
        release.signal()
        let value = try await firstRead.value
        XCTAssertEqual(value, "already started")
        var order: [Int] = []
        for await result in writes.stream { order.append(result) }
        XCTAssertEqual(order, [1, 2])
        for read in queued {
            do {
                try await read.value
                XCTFail("Expected CancellationError")
            } catch {
                XCTAssertTrue(error is CancellationError)
            }
        }
    }

    @MainActor
    func testLoanRepeatKeepsTheSourceActionForEachDirection() throws {
        let options = try postingOptions([postingAccount("loan", type: "loan", role: "liability")], holdings: [])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let paths = try XCTUnwrap(LedgerPaths(environment: ["NESTSALDO_DATABASE_PATH": folder.appendingPathComponent("ledger.sqlite").path,
                                                            "NESTSALDO_SETTINGS_PATH": folder.appendingPathComponent("settings.json").path]))
        for kind in [LedgerEntryEditor.Kind.liabilityIncrease, .liabilityDecrease] {
            let adding = kind == .liabilityIncrease
            let original = try activity("loan-change", date: "2026-12-03", kind: adding ? "cash_in" : "cash_out",
                                        reason: adding ? "interest" : "other", effects: "[]")
            var source = LedgerChangeRequest(kind: kind.command)
            source.accountId = "loan"
            source.reason = original.reason
            source.amount = "12.3456"
            source.currency = "USD"
            let editor = LedgerEntryEditor(paths: paths, options: options, accountID: source.accountId,
                                          intent: .repeatEntry(original: original, draft: source),
                                          strings: AppLocalization(.english)) { _ in }
            XCTAssertEqual(editor.allowedKinds, [kind])
        }
    }

    func testDepositPaidThroughDateFollowsEntryMethodAndInterestMode() {
        var draft = ProductDraft(currency: "USD", startOn: "2026-01-01")
        draft.method = "record_existing"
        draft.interestMode = "simple_act_365"
        XCTAssertEqual(draft.interestPaidThroughOn(editingTerms: false), "2026-01-01")
        draft.paidThroughOn = "2026-04-01"
        XCTAssertEqual(draft.interestPaidThroughOn(editingTerms: false), "2026-04-01")
        draft.method = "open"
        XCTAssertEqual(draft.interestPaidThroughOn(editingTerms: false), "2026-01-01")
        XCTAssertEqual(draft.interestPaidThroughOn(editingTerms: true), "2026-04-01")
        for mode in ["none", "manual_maturity_amount"] {
            draft.interestMode = mode
            XCTAssertNil(draft.interestPaidThroughOn(editingTerms: true))
        }
    }

    func testLedgerDataSortUsesRawChronologicalKeysAndExactDecimals() {
        struct MonthRow: Identifiable {
            let id: String
            let label: String
            let rawAmount: String?
            let displayAmount: String
        }
        let rows = [
            MonthRow(id: "2026-04", label: "April", rawAmount: "1000.05", displayAmount: "+CN¥ 1.00K"),
            MonthRow(id: "2026-02", label: "February", rawAmount: nil, displayAmount: "—"),
            MonthRow(id: "2026-12", label: "December", rawAmount: "-250.50", displayAmount: "-CN¥ 250.50"),
            MonthRow(id: "2026-01", label: "January", rawAmount: "1000.01", displayAmount: "+CN¥ 1.00K"),
        ]
        let dateColumn = LedgerDataColumn<MonthRow>("Date", text: { $0.label }, sortValue: { .key($0.id) })
        let ascDates = LedgerDataSort.sorted(rows, by: dateColumn, ascending: true).map(\.label)
        XCTAssertEqual(ascDates, ["January", "February", "April", "December"])
        let descDates = LedgerDataSort.sorted(rows, by: dateColumn, ascending: false).map(\.label)
        XCTAssertEqual(descDates, ["December", "April", "February", "January"])

        let amountColumn = LedgerDataColumn<MonthRow>("Amount", numeric: true, financial: true) { row in
            LedgerDataCell(row.displayAmount, rawSortValue: .decimal(row.rawAmount))
        }
        let descAmounts = LedgerDataSort.sorted(rows, by: amountColumn, ascending: false).map(\.id)
        XCTAssertEqual(descAmounts, ["2026-04", "2026-01", "2026-12", "2026-02"])
        let ascAmounts = LedgerDataSort.sorted(rows, by: amountColumn, ascending: true).map(\.id)
        XCTAssertEqual(ascAmounts, ["2026-12", "2026-01", "2026-04", "2026-02"])
    }

    func testLedgerDataKeyboardNavigationMovesAndClampsSelection() {
        let ids = ["r1", "r2", "r3"]
        XCTAssertEqual(LedgerDataKeyboardNavigation.nextSelection(in: ids, current: nil, action: .down), "r1")
        XCTAssertEqual(LedgerDataKeyboardNavigation.nextSelection(in: ids, current: "r1", action: .down), "r2")
        XCTAssertEqual(LedgerDataKeyboardNavigation.nextSelection(in: ids, current: "r3", action: .down), "r3")
        XCTAssertEqual(LedgerDataKeyboardNavigation.nextSelection(in: ids, current: nil, action: .up), "r3")
        XCTAssertEqual(LedgerDataKeyboardNavigation.nextSelection(in: ids, current: "r3", action: .up), "r2")
        XCTAssertEqual(LedgerDataKeyboardNavigation.nextSelection(in: ids, current: "r1", action: .up), "r1")
        XCTAssertEqual(LedgerDataKeyboardNavigation.nextSelection(in: ids, current: "r2", action: .home), "r1")
        XCTAssertEqual(LedgerDataKeyboardNavigation.nextSelection(in: ids, current: "r2", action: .end), "r3")
        XCTAssertNil(LedgerDataKeyboardNavigation.nextSelection(in: [String](), current: nil, action: .down))
    }

    func testReturnAnalysisPeriodSourcesRequireMatchingQueryAndSummaryRevision() throws {
        let queryA = AssetChangesQuery(from: "2026-11-01", to: "2026-11-30")
        let queryB = AssetChangesQuery(from: "2026-10-01", to: "2026-10-31")
        let sourceJSON = """
            [{"key":"price","label":"Price","amount":{"amount":"10","currency":"CNY"},"share":"1"}]
            """
        let items = try JSONDecoder().decode([ReturnAnalysisSource].self, from: Data(sourceJSON.utf8))
        let sourcesRev1 = ReturnAnalysisPeriodSources(query: queryA, revision: 1, items: items)

        XCTAssertEqual(sourcesRev1.items(for: queryA, summaryRevision: 1)?.count, 1)
        XCTAssertNil(sourcesRev1.items(for: queryA, summaryRevision: 2))
        XCTAssertNil(sourcesRev1.items(for: queryB, summaryRevision: 1))

        let sourcesRev2 = ReturnAnalysisPeriodSources(query: queryA, revision: 2, items: items)
        XCTAssertEqual(sourcesRev2.items(for: queryA, summaryRevision: 2)?.count, 1)
        XCTAssertNil(sourcesRev2.items(for: queryA, summaryRevision: 1))
    }

    func testLedgerDataTableLayoutDistributesWidthsResponsively() {
        let specs: [LedgerDataTableLayout.ColumnSpec] = [
            .init(minWidth: 90, idealWidth: 160, weight: 3.0),
            .init(minWidth: 110, idealWidth: 140, weight: 0.3),
        ]
        // Generous width: fills available space, giving leading column most surplus
        let wide = LedgerDataTableLayout.distribute(specs: specs, availableWidth: 800)
        XCTAssertFalse(wide.needsHorizontalScroll)
        XCTAssertEqual(wide.widths.reduce(0, +), 800, accuracy: 1)
        XCTAssertGreaterThan(wide.widths[0], wide.widths[1] * 2)

        // Tight width between min and ideal: compresses cleanly without horizontal scroll
        let medium = LedgerDataTableLayout.distribute(specs: specs, availableWidth: 250)
        XCTAssertFalse(medium.needsHorizontalScroll)
        XCTAssertGreaterThanOrEqual(medium.widths[0], 90)
        XCTAssertGreaterThanOrEqual(medium.widths[1], 110)

        // Narrower than total min: keeps readable min widths and enables horizontal scroll
        let narrow = LedgerDataTableLayout.distribute(specs: specs, availableWidth: 150)
        XCTAssertTrue(narrow.needsHorizontalScroll)
        XCTAssertEqual(narrow.widths, [90, 110])
    }

    private func query(_ kind: String, revision: Int = 0) -> LedgerPageState.Query {
        .init(filter: LedgerFilter(kinds: [kind]), revision: revision)
    }

    private func page(_ ids: [String], next: String?) -> LedgerPage {
        LedgerPage(activities: ids.map {
            LedgerActivity(id: $0, kind: "buy", reason: "", effectiveAt: "", effectiveLocalDate: "", createdAt: "",
                           note: nil, reversesActivityId: nil, correctionGroupId: nil, transactionFxRate: nil,
                           repeatEligible: false, repeatIneligibleReason: "", effects: [], resulting: nil,
                           tradeDetail: nil, dividendDetail: nil, productContext: nil)
        }, next: next.map { LedgerCursor(effectiveAt: "", createdAt: "", id: $0) }, hasMore: next != nil)
    }

    private func rows(_ state: LedgerPageState, _ query: LedgerPageState.Query) throws -> LedgerPageState.Rows {
        try XCTUnwrap({
            if case let .ready(rows) = state.phase(for: query) { return rows }
            return nil
        }())
    }
}

@MainActor
private final class LedgerDetailProbe {
    var current: LedgerScreen.DetailQuery
    var read = LedgerScreen.DetailQuery.Read()

    init(current: LedgerScreen.DetailQuery) { self.current = current }

    var binding: Binding<LedgerScreen.DetailQuery.Read> {
        Binding(get: { self.read }, set: { self.read = $0 })
    }
}

@MainActor
private final class CalendarReadProbe<Value> {
    var current: ReturnCalendarTask?
    var value = ReturnCalendarTask.Read<Value>()

    var binding: Binding<ReturnCalendarTask.Read<Value>> {
        Binding(get: { self.value }, set: { self.value = $0 })
    }
}

@MainActor
private final class DelayedReadGate<Value> {
    private let started = AsyncStream<Void>.makeStream()
    private var continuation: CheckedContinuation<Value, Never>?

    func waitUntilStarted() async {
        for await _ in started.stream { return }
    }

    func wait() async -> Value {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            started.continuation.yield(())
            started.continuation.finish()
        }
    }

    func resolve(_ value: sending Value) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
