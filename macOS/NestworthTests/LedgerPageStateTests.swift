import XCTest
@testable import Nestworth

final class LedgerPageStateTests: XCTestCase {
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
            """)
        var names = LedgerActivityNames()
        names.accounts = ["a": "Checking", "b": "Savings"]
        let english = LedgerActivityPresentation(activity: record, names: names, strings: .init(.english))
        XCTAssertEqual(english.sentence, "Transferred US$\u{00A0}12.3456 from Checking to Savings (fee US$\u{00A0}0.0101)")
        let chinese = LedgerActivityPresentation(activity: record, names: names, strings: .init(.simplifiedChinese))
        XCTAssertEqual(chinese.sentence, "将US$\u{00A0}12.3456从Checking转入Savings（手续费 US$\u{00A0}0.0101）")
    }

    func testCardPurchaseUsesTheRecordedReason() throws {
        let record = try activity("card", date: "2026-12-04", kind: "debt_draw", reason: "card_purchase", effects: """
            [{"id":"card-effect","role":"debt","direction":"added","target":"balance","classification":"expense",
              "accountId":"card","money":{"amount":"9","currency":"USD"}}]
            """)
        var names = LedgerActivityNames()
        names.accounts["card"] = "QA Card"
        let presentation = LedgerActivityPresentation(activity: record, names: names, strings: .init(.english))
        XCTAssertEqual(presentation.sentence, "Paid US$\u{00A0}9.00 with QA Card")
        XCTAssertNil(presentation.reason)
    }

    private func activity(_ id: String, date: String, kind: String, reason: String = "", effects: String) throws -> LedgerActivity {
        let json = """
            {"id":"\(id)","kind":"\(kind)","reason":"\(reason)","effectiveLocalDate":"\(date)",
             "effectiveAt":"2026-12-03T16:30:00Z","createdAt":"2026-12-03T17:00:00Z",
             "repeatEligible":false,"repeatIneligibleReason":"","effects":\(effects)}
            """
        return try JSONDecoder().decode(LedgerActivity.self, from: Data(json.utf8))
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
