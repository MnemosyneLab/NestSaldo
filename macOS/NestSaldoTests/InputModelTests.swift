import Foundation
import XCTest
@testable import NestSaldo

final class InputModelTests: XCTestCase {
    private let english = Locale(identifier: "en_US")
    private let rules = DecimalDraftRules(allowsNegative: true, integerDigits: 24, fractionDigits: 8)

    func testOverviewMonthShortcutRequiresClosedHistoryBeforeThisMonth() {
        func month(today: String, first: String, last: String?) -> String? {
            Overview.previousReportMonth(valuationDay: today, origin: first, lastClosed: last)
                .map(LedgerCalendar(timeZone: .gmt).label)
        }
        XCTAssertNil(month(today: "2026-12-13", first: "2026-12-13", last: nil))
        XCTAssertNil(month(today: "2026-12-13", first: "2026-12-01", last: "2026-12-12"))
        XCTAssertNil(month(today: "2026-12-13", first: "2026-10-01", last: "2026-10-31"))
        XCTAssertEqual(month(today: "2026-12-13", first: "2026-11-28", last: "2026-12-12"), "2026-11-01")
        XCTAssertEqual(month(today: "2027-01-01", first: "2026-12-31", last: "2026-12-31"), "2026-12-01")
        XCTAssertEqual(month(today: "2024-03-01", first: "2024-02-29", last: "2024-02-29"), "2024-02-01")
    }

    func testUpcomingSummaryCollapsesOnlyCompleteEmptyWindows() {
        func clear(_ attention: Int, _ checks: Int, _ scheduled: Int, _ completeness: String = "complete") -> Bool {
            OverviewOperatingSummary.Upcoming(attention: attention, dataChecks: checks, scheduled: scheduled,
                                              completeness: completeness, windowStartOn: "2026-12-01",
                                              windowEndOn: "2026-12-31").isClear
        }
        XCTAssertTrue(clear(0, 0, 0))
        XCTAssertFalse(clear(1, 0, 0))
        XCTAssertFalse(clear(0, 1, 0))
        XCTAssertFalse(clear(0, 0, 1))
        XCTAssertFalse(clear(0, 0, 0, "partial"))
    }

    func testFilteredMemberShareSeparatesOwnershipFromValuationStatus() throws {
        let account = LedgerAccount(id: "shared", name: "Savings", accountType: "bank_account",
                                    balanceSheetRole: "asset", trackingMode: "balance", defaultCurrency: "CNY", iconKey: "",
                                    institutionId: nil, groupId: nil, note: nil, openedOn: nil, closedOn: nil,
                                    archivedAt: nil, includeInNetWorth: true)
        func row(total: String?, share: String?, complete: Bool) -> LedgerAccountRow {
            LedgerAccountRow(account: account, displayIconKey: "", usesTypeIcon: nil, institutionIconType: nil,
                             ownership: [.init(memberId: "a", shareBps: 5000), .init(memberId: "b", shareBps: 5000)],
                             institutionName: nil, groupName: nil, displayValue: nil,
                             baseValue: total.map { Money(amount: $0, currency: "CNY") },
                             memberBaseValue: share.map { Money(amount: $0, currency: "CNY") }, complete: complete)
        }
        let strings = AppLocalization(.simplifiedChinese)
        let name: (String) -> String? = { $0 == "a" ? "小林" : "小陈" }
        let partial = row(total: "100", share: "50", complete: false)
        let share = try XCTUnwrap(partial.memberShare(for: "a", ownerName: name, strings: strings))
        XCTAssertEqual(share.label, "小林的份额（50.00%）")
        XCTAssertEqual(share.amount?.amount, "50")
        XCTAssertEqual(partial.baseValue?.amount, "100")
        XCTAssertEqual(partial.listValuationStatus(memberFiltered: true, strings: strings), "估值不完整")
        XCTAssertEqual(partial.listValuationStatus(memberFiltered: false, strings: strings), strings.text(.partial))
        XCTAssertNil(partial.memberShare(for: nil, ownerName: name, strings: strings))
        XCTAssertNil(partial.memberShare(for: "other", ownerName: name, strings: strings))

        let missing = row(total: nil, share: nil, complete: false)
        let unavailable = try XCTUnwrap(missing.memberShare(for: "a", ownerName: name, strings: strings))
        XCTAssertEqual(unavailable.label, share.label)
        XCTAssertNil(unavailable.amount)
        XCTAssertEqual(missing.listValuationStatus(memberFiltered: true, strings: strings), strings.text(.unavailable))
        let zero = row(total: "0", share: "0", complete: true)
        let valued = try XCTUnwrap(zero.memberShare(for: "a", ownerName: name, strings: strings))
        XCTAssertEqual(valued.label, share.label)
        XCTAssertEqual(valued.amount?.amount, "0")
        XCTAssertNil(zero.listValuationStatus(memberFiltered: true, strings: strings))
    }

    func testAccountReferenceSelectionsStayLocalToTheDraft() throws {
        let options = try JSONDecoder().decode(AccountFormContext.self, from: Data("""
            {"accountTypes":[],"currencies":["USD"],"icons":[],"defaultIconsByType":{},"accountCombinations":[],
             "baseCurrency":"USD","timezone":"UTC","historyStartDate":"2026-12-01","today":"2026-12-14",
             "members":[],"institutions":[],"groups":[]}
            """.utf8))
        var draft = options
        for kind in DirectoryKind.allCases {
            let entry = try JSONDecoder().decode(DirectoryEntry.self, from: Data("""
                {"id":"\(kind.rawValue)","name":"Synthetic","iconKey":""}
                """.utf8))
            draft.include(entry, kind: kind)
            draft.include(entry, kind: kind)
        }
        XCTAssertEqual(draft.members.map(\.id), ["member"])
        XCTAssertEqual(draft.institutions.map(\.id), ["institution"])
        XCTAssertEqual(draft.groups.map(\.id), ["group"])
        XCTAssertTrue(options.members.isEmpty && options.institutions.isEmpty && options.groups.isEmpty)
    }

    @MainActor
    func testChecksFirstSidebarVisitFollowsBadgeAndPreservesExplicitDestinations() {
        func checks(reviews: Int, upcoming: Int) -> ChecksNavigation {
            let navigation = ChecksNavigation()
            navigation.reviews = .ready(.init(items: [], nextCursor: nil, publishedOn: nil, projectionStatus: "complete",
                                              summary: .init(actionableRules: reviews, matchedGroups: reviews)))
            navigation.upcoming = .ready(.init(asOf: "", localDate: "", timezone: "UTC", windowStartOn: "", windowEndOn: "",
                                               completeness: "complete", scopeWarnings: [],
                                               counts: .init(attention: upcoming, scheduled: 1, eligible: 0, dataChecks: 0),
                                               items: [], dataChecks: []))
            return navigation
        }
        let delayed = ChecksNavigation()
        delayed.prepareSidebarVisit()
        XCTAssertEqual(delayed.route.section, .reconciliation)
        delayed.reviews = .ready(.init(items: [], nextCursor: nil, publishedOn: nil, projectionStatus: "complete",
                                       summary: .init(actionableRules: 1, matchedGroups: 1)))
        delayed.upcoming = .ready(.init(asOf: "", localDate: "", timezone: "UTC", windowStartOn: "", windowEndOn: "",
                                        completeness: "complete", scopeWarnings: [],
                                        counts: .init(attention: 0, scheduled: 0, eligible: 0, dataChecks: 0),
                                        items: [], dataChecks: []))
        delayed.prepareSidebarVisit()
        XCTAssertEqual(delayed.route.section, .review)

        let empty = checks(reviews: 0, upcoming: 0)
        empty.prepareSidebarVisit()
        XCTAssertEqual(empty.route.section, .reconciliation)
        XCTAssertEqual(empty.sessionFilter, .completed)
        let attention = checks(reviews: 0, upcoming: 1)
        attention.prepareSidebarVisit()
        XCTAssertEqual(attention.route, ChecksRoute(section: .upcoming, upcomingFilter: .attention))
        let reviews = checks(reviews: 1, upcoming: 1)
        reviews.prepareSidebarVisit()
        XCTAssertEqual(reviews.route.section, .review)
        reviews.open(.init(section: .reconciliation))
        reviews.sessionFilter = .all
        reviews.prepareSidebarVisit()
        XCTAssertEqual(reviews.route.section, .reconciliation)
        XCTAssertEqual(reviews.sessionFilter, .all)
        let direct = checks(reviews: 1, upcoming: 0)
        let session = ChecksRoute(accountID: "a", sessionID: "s")
        direct.open(session)
        direct.prepareSidebarVisit()
        XCTAssertEqual(direct.route, session)
    }

    func testReconciliationDistinguishesAccountsEvenWhenOnlyOneWasSelected() throws {
        let accounts = try JSONDecoder().decode([ReconciliationAccountChoice].self, from: Data("""
            [{"id":"a","name":"Savings","accountType":"bank_account","currency":"CNY","institutionName":"Bank B",
              "trackingMode":"balance","displayIconKey":"","usesTypeIcon":false},
             {"id":"b","name":"Savings","accountType":"brokerage","currency":"CNY","institutionName":"Broker A",
              "trackingMode":"balance","displayIconKey":"","usesTypeIcon":false},
             {"id":"c","name":"Reserve","accountType":"bank_account","currency":"CNY","institutionName":"Bank B",
              "trackingMode":"balance","displayIconKey":"","usesTypeIcon":false}]
            """.utf8))
        let strings = AppLocalization(.english)
        XCTAssertEqual(accounts.map { $0.displayName($0.name, among: accounts, strings: strings) },
                       ["Savings · Bank B", "Savings · Broker A", "Reserve"])
        XCTAssertEqual(accounts[0].displayName("Original", among: accounts, strings: strings), "Original · Bank B")
    }

    func testMaintenanceBlockerOffersManualEntryOnlyForMatchingActionAndDate() throws {
        let issue = try JSONDecoder().decode(MaintenanceIssue.self, from: Data("""
            {"id":"quote","kind":"missing_manual_price","severity":"blocking","groupKey":"instrument:e",
             "targetKey":"instrument:e","action":"manual_entry","instrumentId":"e",
             "rangeStart":"2026-12-13","rangeEnd":"2026-12-13","executable":false}
            """.utf8))
        let blocker = MarketBlocker(targetKey: "instrument:e", code: "manual", reason: "missing_manual_price",
                                    startDate: "2026-12-13", endDate: "2026-12-13")
        XCTAssertEqual(blocker.manualIssue(in: [issue])?.id, issue.id)
        XCTAssertNil(blocker.manualIssue(in: []))
        let other = MarketBlocker(targetKey: "instrument:d", code: "manual", reason: "missing_manual_price")
        XCTAssertNil(other.manualIssue(in: [issue]))
        var differentDay = blocker
        differentDay.startDate = "2026-12-12"
        XCTAssertNil(differentDay.manualIssue(in: [issue]))
    }

    func testReconciliationAccountProgressAndSelectionRespectServiceEvidence() throws {
        let work = try JSONDecoder().decode(ReconciliationSession.self, from: Data("""
            {"id":"session","status":"in_progress","startedAt":"","note":"","revision":4,"partial":false,
             "counts":{"pending":2,"confirmed":6,"skipped":1,"unresolved":1},
             "accounts":[
                {"accountId":"checked","name":"Checked","outcome":"confirmed","financialRevision":2,"recheckRequired":false,
                 "counts":{"pending":0,"confirmed":2,"skipped":0,"unresolved":0}},
                {"accountId":"exceptions","name":"Exceptions","outcome":"partial","financialRevision":1,"recheckRequired":false,
                 "counts":{"pending":0,"confirmed":0,"skipped":1,"unresolved":1}},
                {"accountId":"reopened","name":"Reopened","outcome":"confirmed","financialRevision":3,"recheckRequired":true,
                 "counts":{"pending":0,"confirmed":2,"skipped":0,"unresolved":0}},
                {"accountId":"gap","name":"Gap","outcome":"confirmed","financialRevision":3,"recheckRequired":false,
                 "inventoryCoverageGap":true,"counts":{"pending":0,"confirmed":2,"skipped":0,"unresolved":0}},
                {"accountId":"new","name":"New","outcome":"partial","financialRevision":1,"recheckRequired":false,
                 "counts":{"pending":2,"confirmed":0,"skipped":0,"unresolved":0}}
             ]}
            """.utf8))
        XCTAssertEqual(work.accountWork.map(\.progress), [.done, .attention, .recheck, .attention, .notStarted])
        XCTAssertFalse(work.readyToFinish)
        XCTAssertEqual(work.account("exceptions")?.counts.total, 2)
        XCTAssertEqual(work.selectedAccount(saved: nil, preferred: nil), "exceptions")
        XCTAssertEqual(work.selectedAccount(saved: "gone", preferred: "new"), "new")
        XCTAssertEqual(work.selectedAccount(saved: "checked", preferred: nil), "checked")
        XCTAssertEqual(work.nextUnfinished(after: "checked"), "exceptions")
        XCTAssertEqual(work.nextUnfinished(after: "new"), "exceptions")
    }

    func testReconciliationQuickProductNeedsCurrentLedgerDateAndServerEligibility() throws {
        let session = try JSONDecoder().decode(ReconciliationSession.self, from: Data("""
            {"id":"session","status":"in_progress","startedAt":"","note":"","revision":4,"partial":false,
             "ledgerDate":"2026-12-08","quickProductItemIds":["product:eligible"],
             "counts":{"pending":2,"confirmed":0,"skipped":0,"unresolved":0}}
            """.utf8))
        func product(_ id: String) throws -> ReconciliationItem {
            try JSONDecoder().decode(ReconciliationItem.self, from: Data("""
                {"id":"\(id)","kind":"product","label":"QA Term Deposit","outcome":"pending","note":"",
                 "financialRevision":1,"source":{"reference":"","asOfDate":""},"recheckRequired":false}
                """.utf8))
        }
        let eligible = try product("product:eligible")
        XCTAssertTrue(session.canQuickConfirm(eligible, on: "2026-12-08"))
        XCTAssertFalse(session.canQuickConfirm(eligible, on: "2026-12-09"))
        XCTAssertFalse(session.canQuickConfirm(try product("product:due"), on: "2026-12-08"))
    }

    func testReconciliationHistoryPresentsPartialFinishAndActualAccountSuccess() throws {
        let session = try JSONDecoder().decode(ReconciliationSession.self, from: Data("""
            {"id":"session","status":"completed","startedAt":"2026-12-08","completedAt":"2026-12-09",
             "note":"","revision":4,"partial":true,"counts":{"pending":1,"confirmed":2,"skipped":0,"unresolved":0},
             "accounts":[
                {"accountId":"checked","name":"Checked","outcome":"confirmed","financialRevision":1,"recheckRequired":true,
                 "priorSuccessfulAt":"2026-12-01","lastSuccessfulAt":"2026-12-09",
                 "counts":{"pending":0,"confirmed":1,"skipped":0,"unresolved":0}},
                {"accountId":"legacy","name":"Legacy","outcome":"confirmed","financialRevision":1,"recheckRequired":false,
                 "counts":{"pending":0,"confirmed":1,"skipped":0,"unresolved":0}},
                {"accountId":"unfinished","name":"Unfinished","outcome":"partial","financialRevision":1,"recheckRequired":false,
                 "priorSuccessfulAt":"2026-12-01","counts":{"pending":1,"confirmed":0,"skipped":0,"unresolved":0}}
             ]}
            """.utf8))
        XCTAssertEqual(session.displayStatusKey, "partial")
        XCTAssertEqual(session.lastSuccessfulDate(for: try XCTUnwrap(session.account("checked"))), "2026-12-09")
        XCTAssertEqual(session.lastSuccessfulDate(for: try XCTUnwrap(session.account("legacy"))), "2026-12-09")
        XCTAssertEqual(session.lastSuccessfulDate(for: try XCTUnwrap(session.account("unfinished"))), "2026-12-01")
    }

    func testMoneyDraftPreservesExactDigitsWithoutFloatingPoint() throws {
        let exact = "123456789012345678901234.00000001"
        XCTAssertEqual(try rules.parse(exact, locale: english).get(), exact)
        XCTAssertEqual(try rules.parse("−００１２．３４００", locale: english).get(), "-12.3400")
        XCTAssertEqual(try rules.parse("-000.000", locale: english).get(), "0.000")
        XCTAssertTrue(rules.roundsForDisplay(exact, fractionScale: 2))
        XCTAssertFalse(rules.roundsForDisplay("12.3400", fractionScale: 2))
    }

    func testMoneyDraftRejectsAmbiguousAndOutOfRangeInput() throws {
        let german = Locale(identifier: "de_DE")
        XCTAssertEqual(try rules.parse("123,456", locale: german).get(), "123.456")
        checkError(rules.parse("1.234,56", locale: german), .invalid)
        checkError(rules.parse("1,230", locale: english), .invalid)
        checkError(rules.parse("1e3", locale: english), .invalid)
        checkError(rules.parse("1.", locale: english), .invalid)
        checkError(rules.parse(" ", locale: english), .empty)
        checkError(rules.parse("1234567890123456789012345", locale: english), .integerLimit)
        checkError(rules.parse("1.000000001", locale: english), .fractionLimit)

        let nonnegative = DecimalDraftRules(allowsNegative: false, integerDigits: 2, fractionDigits: 2)
        checkError(nonnegative.parse("-1", locale: english), .negative)
    }

    func testLedgerDaysRejectImpossibleAndInvertedRanges() throws {
        let dates = LedgerCalendar(timeZone: .gmt)
        XCTAssertNil(dates.day("2026-02-29"))
        XCTAssertNil(dates.day("2026-11-31"))
        XCTAssertNil(dates.day("2026-2-03"))
        XCTAssertNil(dates.day("2026-13-01"))
        let first = try XCTUnwrap(dates.day("2024-02-29"))
        let last = try XCTUnwrap(dates.day("2024-03-01"))
        XCTAssertNil(dates.range(start: last, end: first))
        let range = try XCTUnwrap(dates.range(start: first, end: last))
        let next = try XCTUnwrap(dates.adjacent(to: range, forward: true))
        XCTAssertEqual(dates.label(next.start), "2024-03-02")
        XCTAssertEqual(dates.label(next.end), "2024-03-03")
        XCTAssertEqual(dates.adjacent(to: next, forward: false), range)
    }

    func testLedgerCivilDateUsesItsTimeZoneAndCalendarDaysAcrossDST() throws {
        let utc = LedgerCalendar(timeZone: .gmt)
        let losAngeles = LedgerCalendar(timeZone: try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles")))
        let midnight = try XCTUnwrap(utc.day("2026-11-30"))
        XCTAssertEqual(losAngeles.label(midnight), "2026-11-29")

        let end = try XCTUnwrap(losAngeles.day("2026-03-09"))
        let range = try XCTUnwrap(losAngeles.ending(on: end, days: 3))
        XCTAssertEqual(losAngeles.label(range.start), "2026-03-07")
        XCTAssertEqual(range.end.timeIntervalSince(range.start), 47 * 60 * 60)
    }


    func testLocalClockWireValuesValidateMinuteAndSecondBoundaries() throws {
        XCTAssertEqual(LedgerLocalTime(wireValue: "00:00"), .midnight)
        XCTAssertEqual(try XCTUnwrap(LedgerLocalTime(wireValue: "23:59:59")).wireValue, "23:59:59")
        XCTAssertEqual(try XCTUnwrap(LedgerLocalTime(wireValue: " 12:34 ")).wireValue, "12:34:00")
        for invalid in ["24:00", "01:60", "02:00:60", "2:00", "02:0", "02:00:", "02:00:00.5", "０２:００"] {
            XCTAssertNil(LedgerLocalTime(wireValue: invalid), invalid)
        }
        let time = try XCTUnwrap(LedgerLocalTime(hour: 23, minute: 59, second: 57))
        XCTAssertEqual(time.replacingHourAndMinute(hour: 0, minute: 1)?.wireValue, "00:01:57")
        XCTAssertNil(time.replacingHourAndMinute(hour: 12, minute: 60))
    }

    func testClockDisplayDistinguishesMidnightNoonAndEvening() throws {
        let midnight = LedgerLocalTime.midnight
        let noon = try XCTUnwrap(LedgerLocalTime(wireValue: "12:00:15"))
        let evening = try XCTUnwrap(LedgerLocalTime(wireValue: "23:59:59"))

        XCTAssertEqual(midnight.displayValue(for: .hour, usesTwelveHourClock: true), 12)
        XCTAssertEqual(noon.displayValue(for: .hour, usesTwelveHourClock: true), 12)
        XCTAssertEqual(evening.displayValue(for: .hour, usesTwelveHourClock: true), 11)
        XCTAssertEqual(evening.displayValue(for: .hour, usesTwelveHourClock: false), 23)
        XCTAssertFalse(midnight.isAfternoon)
        XCTAssertTrue(noon.isAfternoon)
        XCTAssertTrue(evening.isAfternoon)
        XCTAssertEqual(midnight.settingAfternoon(true).wireValue, "12:00:00")
        XCTAssertEqual(noon.settingAfternoon(false).wireValue, "00:00:15")
        XCTAssertEqual(evening.settingAfternoon(false).wireValue, "11:59:59")
    }

    func testClockSegmentSettingValidatesHourCycleAndPreservesOtherParts() throws {
        let initial = try XCTUnwrap(LedgerLocalTime(wireValue: "23:59:58"))
        XCTAssertEqual(initial.setting(.hour, to: 12, usesTwelveHourClock: true)?.wireValue, "12:59:58")
        XCTAssertEqual(initial.setting(.hour, to: 1, usesTwelveHourClock: true)?.wireValue, "13:59:58")
        XCTAssertEqual(initial.setting(.hour, to: 0, usesTwelveHourClock: false)?.wireValue, "00:59:58")
        XCTAssertEqual(initial.setting(.minute, to: 0, usesTwelveHourClock: false)?.wireValue, "23:00:58")
        XCTAssertEqual(initial.setting(.second, to: 0, usesTwelveHourClock: true)?.wireValue, "23:59:00")
        XCTAssertNil(initial.setting(.hour, to: 0, usesTwelveHourClock: true))
        XCTAssertNil(initial.setting(.hour, to: 13, usesTwelveHourClock: true))
        XCTAssertNil(initial.setting(.hour, to: 24, usesTwelveHourClock: false))
        XCTAssertNil(initial.setting(.minute, to: 60, usesTwelveHourClock: true))
        XCTAssertNil(initial.setting(.second, to: -1, usesTwelveHourClock: false))
    }

    func testClockSegmentSteppingWrapsOnlyTheFocusedPart() throws {
        let initial = try XCTUnwrap(LedgerLocalTime(wireValue: "23:59:58"))
        let secondsElapse = initial.stepping(.second, by: 1, usesTwelveHourClock: false)
        XCTAssertEqual(secondsElapse.wireValue, "23:59:59")
        let secondsWrap = secondsElapse.stepping(.second, by: 1, usesTwelveHourClock: false)
        XCTAssertEqual(secondsWrap.wireValue, "23:59:00")
        XCTAssertEqual(secondsWrap.stepping(.second, by: -1, usesTwelveHourClock: false), secondsElapse)
        XCTAssertEqual(initial.stepping(.minute, by: 1, usesTwelveHourClock: true).wireValue, "23:00:58")
        XCTAssertEqual(initial.stepping(.hour, by: 1, usesTwelveHourClock: false).wireValue, "00:59:58")
        let noon = initial.stepping(.hour, by: 1, usesTwelveHourClock: true)
        XCTAssertEqual(noon.wireValue, "12:59:58")
        XCTAssertEqual(noon.stepping(.hour, by: 1, usesTwelveHourClock: true).wireValue, "13:59:58")
        XCTAssertEqual(noon.stepping(.hour, by: -1, usesTwelveHourClock: true), initial)
        XCTAssertEqual(LedgerLocalTime.midnight.stepping(.hour, by: -1, usesTwelveHourClock: true).wireValue, "11:00:00")
    }

    func testStrictLocalTimeRejectsGapsAndIdentifiesRepeatedInstants() throws {
        let newYork = LedgerCalendar(timeZone: try XCTUnwrap(TimeZone(identifier: "America/New_York")))
        let gap = try XCTUnwrap(LedgerLocalTime(wireValue: "02:30:41"))
        let repeatTime = try XCTUnwrap(LedgerLocalTime(wireValue: "01:30:59"))
        let earlier = try Date.ISO8601FormatStyle().parse("2026-11-01T05:30:59Z")
        let later = try Date.ISO8601FormatStyle().parse("2026-11-01T06:30:59Z")
        XCTAssertEqual(newYork.resolve(civilDate: "2026-03-08", time: gap), .nonexistent)
        XCTAssertEqual(newYork.resolve(civilDate: "2026-11-01", time: repeatTime), .ambiguous(earlier: earlier, later: later))

        let original = later.addingTimeInterval(0.125)
        XCTAssertEqual(newYork.resolve(day: original, time: repeatTime, preserving: original), .unique(original))
        let regular = try Date.ISO8601FormatStyle().parse("2026-11-02T06:30:59Z").addingTimeInterval(0.375)
        XCTAssertEqual(newYork.resolve(day: regular, time: repeatTime, preserving: regular), .unique(regular))

        let singapore = LedgerCalendar(timeZone: try XCTUnwrap(TimeZone(identifier: "Asia/Singapore")))
        let midnight = try Date.ISO8601FormatStyle().parse("2026-11-01T16:00:00Z")
        XCTAssertEqual(singapore.resolve(civilDate: "2026-11-02", time: .midnight), .unique(midnight))
        XCTAssertEqual(singapore.label(midnight), "2026-11-02")
        XCTAssertEqual(newYork.label(midnight), "2026-11-01")
    }

    func testLocalTimeHandlesHalfHourTransitionsAndSkippedCivilDay() throws {
        let lordHowe = LedgerCalendar(timeZone: try XCTUnwrap(TimeZone(identifier: "Australia/Lord_Howe")))
        let repeated = try XCTUnwrap(LedgerLocalTime(wireValue: "01:45:15"))
        let earlier = try Date.ISO8601FormatStyle().parse("2026-04-04T14:45:15Z")
        let later = try Date.ISO8601FormatStyle().parse("2026-04-04T15:15:15Z")
        XCTAssertEqual(lordHowe.resolve(civilDate: "2026-04-05", time: repeated), .ambiguous(earlier: earlier, later: later))
        let gap = try XCTUnwrap(LedgerLocalTime(wireValue: "02:10"))
        XCTAssertEqual(lordHowe.resolve(civilDate: "2026-10-04", time: gap), .nonexistent)

        let apia = LedgerCalendar(timeZone: try XCTUnwrap(TimeZone(identifier: "Pacific/Apia")))
        XCTAssertEqual(apia.resolve(civilDate: "2011-12-30", time: .midnight), .nonexistent)
    }

    func testPickerRangeUsesInclusiveCivilDaysAndNormalizesBoundTimes() throws {
        let dates = LedgerCalendar(timeZone: try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles")))
        let first = try XCTUnwrap(dates.day("2026-03-07"))
        let last = try XCTUnwrap(dates.day("2026-03-09"))
        let bounds = first.addingTimeInterval(3600)...last.addingTimeInterval(7200)
        XCTAssertEqual(dates.dayBounds(bounds), first...last)
        XCTAssertNil(dates.dayBounds(nil))
        let reverse = dates.orderedRange(bounds.upperBound, bounds.lowerBound)
        XCTAssertEqual(reverse.start, first)
        XCTAssertEqual(reverse.end, last)
        XCTAssertEqual(dates.dayCount(in: reverse), 3)
        XCTAssertEqual(dates.dayCount(in: dates.orderedRange(bounds.lowerBound, first)), 1)
    }

    func testCalendarMonthUsesLocaleWeekStartAndKeepsSkippedDayColumn() throws {
        let dates = LedgerCalendar(timeZone: .gmt)
        let leapDay = try XCTUnwrap(dates.day("2024-02-29"))
        let us = try XCTUnwrap(dates.month(containing: leapDay, locale: Locale(identifier: "en_US")))
        let uk = try XCTUnwrap(dates.month(containing: leapDay, locale: Locale(identifier: "en_GB")))
        XCTAssertEqual(us.weekdaySymbols.count, 7)
        XCTAssertEqual(uk.weekdaySymbols.first, us.weekdaySymbols[1])
        XCTAssertEqual(us.days.firstIndex { $0 != nil }, 4)
        XCTAssertEqual(uk.days.firstIndex { $0 != nil }, 3)
        XCTAssertEqual(us.end, leapDay)

        let apia = LedgerCalendar(timeZone: try XCTUnwrap(TimeZone(identifier: "Pacific/Apia")))
        let last = try XCTUnwrap(apia.day("2011-12-31"))
        let month = try XCTUnwrap(apia.month(containing: last, locale: Locale(identifier: "en_US")))
        XCTAssertEqual(month.days.count, 35)
        XCTAssertEqual(month.days[32].map(apia.label), "2011-12-29")
        XCTAssertNil(month.days[33])
        XCTAssertEqual(month.days[34], last)
        XCTAssertEqual(apia.dayCount(in: apia.orderedRange(try XCTUnwrap(month.days[32]), last)), 3)
    }

    func testOnboardingDatesUseSelectedZoneAndKeepExplicitCivilDay() throws {
        let instant = try Date.ISO8601FormatStyle().parse("2026-12-01T16:30:00Z")
        let singapore = try XCTUnwrap(TimeZone(identifier: "Asia/Singapore"))
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let asianDefault = OnboardingDates(timeZone: singapore, selectedDay: nil, now: instant)
        XCTAssertEqual(asianDefault.startDay, "2026-12-02")
        let americanDefault = OnboardingDates(timeZone: newYork, selectedDay: nil, now: instant)
        XCTAssertEqual(americanDefault.startDay, "2026-12-01")
        XCTAssertFalse(americanDefault.isFuture)

        let explicit = OnboardingDates(timeZone: newYork, selectedDay: asianDefault.startDay, now: instant)
        XCTAssertEqual(explicit.startDay, "2026-12-02")
        XCTAssertTrue(explicit.isFuture)
        let earlier = OnboardingDates(timeZone: singapore, selectedDay: "2026-12-01", now: instant)
        XCTAssertEqual(earlier.startDay, "2026-12-01")
        XCTAssertFalse(earlier.isFuture)
        XCTAssertNotNil(OnboardingDates.pickerCalendar.day("2011-12-30"),
                        "Civil labels must reach Go even if the selected zone skipped that day")
    }

    func testMarketDateLabelAndObservedTimestampUseDifferentCalendars() throws {
        let singapore = try XCTUnwrap(TimeZone(identifier: "Asia/Singapore"))
        let strings = AppLocalization(.english).withTimeZone(singapore)
            .withFormat(decimal: ".", grouping: ",", date: "day-first", time: "24h")
        let newYorkMondayClose = "2026-08-03T20:00:00Z"
        XCTAssertEqual(MarketPresentation.displayDate("2026-08-03", quotedAt: newYorkMondayClose,
                                                       timezone: singapore.identifier, strings: strings),
                       "03/08/2026")
        XCTAssertEqual(MarketPresentation.displayDate(nil, quotedAt: newYorkMondayClose,
                                                       timezone: singapore.identifier, strings: strings),
                       "04/08/2026 04:00")
        XCTAssertEqual(strings.accountDate(newYorkMondayClose), "04/08/2026 04:00")
    }

    func testEntitySearchHighlightsOnlyAnAvailableUnambiguousChoice() {
        let tokyo = EntitySearchOption(id: "Asia/Tokyo", title: "Asia/Tokyo", detail: "Japan Standard Time")
        let osaka = EntitySearchOption(id: "other", title: "Example", detail: "Japan Standard Time")
        let archived = EntitySearchOption(id: "archived", title: "Archived", detail: "", disabledReason: "Archived")
        XCTAssertEqual(EntitySearchOption.highlight(in: [tokyo, archived], keeping: "system"), tokyo.id)
        XCTAssertEqual(EntitySearchOption.highlight(in: [tokyo, osaka], keeping: osaka.id), osaka.id)
        XCTAssertNil(EntitySearchOption.highlight(in: [tokyo, osaka], keeping: "system"))
        XCTAssertNil(EntitySearchOption.highlight(in: [archived], keeping: archived.id))
        let matches = [tokyo, archived, osaka]
        XCTAssertEqual(EntitySearchOption.movingHighlight(in: matches, from: nil, forward: true), tokyo.id)
        XCTAssertEqual(EntitySearchOption.movingHighlight(in: matches, from: tokyo.id, forward: true), osaka.id)
        XCTAssertEqual(EntitySearchOption.movingHighlight(in: matches, from: osaka.id, forward: true), osaka.id)
        XCTAssertEqual(EntitySearchOption.movingHighlight(in: matches, from: osaka.id, forward: false), tokyo.id)
        XCTAssertNil(EntitySearchOption.movingHighlight(in: [archived], from: nil, forward: true))
    }

    func testEntitySearchRefinesDuplicateNamesWithoutUsingNamesAsIDs() {
        let items = [
            EntitySearchOption(id: "broker-a", title: "Savings", detail: "Broker A · CNY"),
            EntitySearchOption(id: "bank-b", title: "Savings", detail: "Bank B · USD"),
            EntitySearchOption(id: "international", title: "跨境储蓄口座 🌏", detail: "Bank C · JPY"),
            EntitySearchOption(id: "archive", title: "Archived", detail: "Bank A · EUR", disabledReason: "Archived sample."),
        ]
        XCTAssertEqual(EntitySearchOption.matches("ＳＡＶＩＮＧＳ", in: items, locale: english).map(\.id), ["broker-a", "bank-b"])
        XCTAssertEqual(EntitySearchOption.matches("savings USD", in: items, locale: english).map(\.id), ["bank-b"])
        XCTAssertEqual(EntitySearchOption.matches("Bank B", in: items, locale: english).map(\.id), ["bank-b"])
        XCTAssertEqual(EntitySearchOption.matches("口座 JPY", in: items, locale: english).map(\.id), ["international"])
        XCTAssertEqual(EntitySearchOption.matches("EUR", in: items, locale: english).first?.disabledReason, "Archived sample.")
        XCTAssertTrue(EntitySearchOption.matches("CAD", in: items, locale: english).isEmpty)
    }

    func testEntityMultiSelectionKeepsIDsAcrossSearchesAndLimitsOnlyNewSelections() {
        let original: Set<String> = ["bank"]
        let items = [
            EntitySearchOption(id: "broker", title: "Savings", detail: "Broker A"),
            EntitySearchOption(id: "bank", title: "Savings", detail: "Bank B"),
            EntitySearchOption(id: "cash", title: "Wallet", detail: ""),
        ]
        var draft = EntitySelectionDraft(ids: original, maximum: 2)
        let broker = EntitySearchOption.matches("Broker A", in: items, locale: english)
        draft.toggle(broker[0].id)
        XCTAssertTrue(EntitySearchOption.matches("Missing", in: items.reversed(), locale: english).isEmpty)
        let cash = EntitySearchOption.matches("Wallet", in: items, locale: english)
        XCTAssertFalse(draft.canToggle(cash[0].id))
        draft.toggle(cash[0].id)
        XCTAssertEqual(draft.ids, ["bank", "broker"])

        draft.toggle("bank")
        draft.toggle(cash[0].id)
        XCTAssertEqual(draft.ids, ["cash", "broker"])
        XCTAssertEqual(original, ["bank"], "An untouched parent selection can be reused when the draft is cancelled.")
        XCTAssertEqual(EntitySelectionDraft.orderedIDs(draft.ids, preserving: ["broker", "bank"]), ["broker", "cash"])
        XCTAssertEqual(EntitySelectionDraft.orderedIDs(draft.ids, preserving: ["cash", "cash"]), ["cash", "broker"])
        draft.clear()
        XCTAssertTrue(draft.ids.isEmpty)
        XCTAssertTrue(draft.canToggle("bank"))
    }

    private func checkError(_ result: Result<String, DecimalDraftError>, _ expected: DecimalDraftError,
                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try result.get(), file: file, line: line) { error in
            XCTAssertEqual(error as? DecimalDraftError, expected, file: file, line: line)
        }
    }
}

extension InputModelTests {
    func testWidthBoundaryAndScopedScrollBookmark() {
        XCTAssertEqual(ListDetailPresentation(hasDetail: false, width: 480, splitWidth: 701), .list)
        XCTAssertEqual(ListDetailPresentation(hasDetail: true, width: 700, splitWidth: 701), .overlay)
        XCTAssertEqual(ListDetailPresentation(hasDetail: true, width: 701, splitWidth: 701), .split)
        XCTAssertEqual(ListDetailPresentation(hasDetail: true, width: 1442, splitWidth: nil), .overlay)
        let bookmark = ScrollBookmark(anchor: "row-225", scope: "checking")
        XCTAssertEqual(bookmark.anchor(for: "checking"), "row-225")
        XCTAssertNil(bookmark.anchor(for: "brokerage"))
        XCTAssertNotEqual(ScrollCommand(anchor: "row-225"), ScrollCommand(anchor: "row-225"))
    }

    func testChartHitTestingKeepsGapsAndDeterministicTies() throws {
        let start = try XCTUnwrap(ChartCivilDay.date("2026-03-07"))
        let gap = try XCTUnwrap(ChartCivilDay.date("2026-03-08"))
        let end = try XCTUnwrap(ChartCivilDay.date("2026-03-09"))
        let index = ChartDateIndex([(end, "last"), (start, "first"), (start, "other same day")])
        XCTAssertEqual(ChartCivilDay.roundedDay(gap), gap)
        XCTAssertEqual(index.nearest(to: gap)?.value, "first")
        XCTAssertEqual(index.nearest(to: start)?.value, "first")
        XCTAssertEqual(index.nearest(to: end)?.value, "last")
        XCTAssertNil(ChartDateIndex<String>([]).nearest(to: gap))
    }

    @MainActor
    func testLedgerRevisionPollTracksMarketCommitsWithoutAnMCPListenerAndExternalWrites() async throws {
        let paths = try maintenanceTestPaths()
        let observer = ExternalMCPChanges.LedgerRevisionObserver()
        observer.select(paths)
        var revision: UInt64 = 0
        var reads = 0
        let read: @MainActor (LedgerPaths) async throws -> UInt64 = { requested in
            XCTAssertEqual(requested, paths)
            reads += 1
            return revision
        }

        let initial = await observer.poll(paths, read: read)
        XCTAssertNil(initial)
        // A market job committed a batch before cancellation while the listener was off.
        revision += 1
        let market = await observer.poll(paths, read: read)
        XCTAssertEqual(market?.paths, paths)
        XCTAssertEqual(market?.revision, 1)
        XCTAssertEqual(market?.scope, .all)
        observer.select(paths)
        let unchanged = await observer.poll(paths, read: read)
        XCTAssertNil(unchanged)

        // With MCP enabled an external write advances the same counter.
        revision += 1
        let failed = await observer.poll(paths) { _ in throw LedgerFailure.invalidResponse }
        XCTAssertNil(failed)
        let external = await observer.poll(paths, read: read)
        XCTAssertEqual(external?.revision, 2)
        XCTAssertEqual(external?.scope, .all)
        let repeated = await observer.poll(paths, read: read)
        XCTAssertNil(repeated)
        XCTAssertEqual(reads, 5)
    }

    @MainActor
    func testLedgerRevisionPollRejectsLateAndCancelledReadsAndRetainsFirstChange() async throws {
        let paths = try maintenanceTestPaths()
        let other = try XCTUnwrap(LedgerPaths(environment: [
            "NESTSALDO_DATABASE_PATH": "/synthetic/other.sqlite", "NESTSALDO_SETTINGS_PATH": "/synthetic/other.json"
        ]))
        let observer = ExternalMCPChanges.LedgerRevisionObserver()
        observer.select(paths)
        let first = await observer.poll(paths) { _ in 1 }
        XCTAssertEqual(first?.revision, 1)
        let stale = await observer.poll(paths) { _ in
            observer.select(other)
            return 2
        }
        XCTAssertNil(stale)
        let next = await observer.poll(other) { _ in 1 }
        XCTAssertEqual(next?.paths, other)
        XCTAssertEqual(next?.revision, 1)

        var pending: CheckedContinuation<UInt64, Never>?
        let read = Task {
            await observer.poll(other) { _ in await withCheckedContinuation { pending = $0 } }
        }
        await waitForMaintenance { pending != nil }
        read.cancel()
        try XCTUnwrap(pending).resume(returning: 2)
        let cancelled = await read.value
        XCTAssertNil(cancelled)
        let resumed = await observer.poll(other) { _ in 2 }
        XCTAssertEqual(resumed?.revision, 2)
    }

    func testReportArchiveRefreshesOnFirstSuccessfulPollAndRevisionChanges() throws {
        let paths = try XCTUnwrap(LedgerPaths(environment: [
            "NESTSALDO_DATABASE_PATH": "/synthetic/a.sqlite", "NESTSALDO_SETTINGS_PATH": "/synthetic/a.json"
        ]))
        var observer = ExternalMCPChanges.ReportRevisionObserver()
        let initial = try XCTUnwrap(observer.observe(0, paths: paths))
        XCTAssertEqual(initial.paths, paths)
        XCTAssertEqual(initial.scope, .reportArchive)
        XCTAssertEqual(initial.revision, 0)
        XCTAssertNil(observer.observe(0, paths: paths))

        let changed = try XCTUnwrap(observer.observe(1, paths: paths))
        XCTAssertEqual(changed.scope, .reportArchive)
        XCTAssertEqual(changed.revision, 1)
        XCTAssertNil(observer.observe(1, paths: paths))

        observer = .init()
        XCTAssertNotNil(observer.observe(1, paths: paths))
    }

    func testExternalMCPConfigurationFormatterOutputsClientFormats() throws {
        let standard = """
            {
              "mcpServers": {
                "nestsaldo": {
                  "url": "http://127.0.0.1:41234/mcp",
                  "headers": {
                    "Authorization": "Bearer synthetic-token"
                  }
                }
              }
            }
            """
        XCTAssertEqual(ExternalMCPConfigurationFormatter.format(standard, as: .standardJSON), standard)

        let claude = ExternalMCPConfigurationFormatter.format(standard, as: .claudeCodeJSON)
        let claudeData = try XCTUnwrap(claude.data(using: .utf8))
        let claudeObj = try XCTUnwrap(JSONSerialization.jsonObject(with: claudeData) as? [String: Any])
        let servers = try XCTUnwrap(claudeObj["mcpServers"] as? [String: Any])
        let nestsaldo = try XCTUnwrap(servers["nestsaldo"] as? [String: Any])
        XCTAssertEqual(nestsaldo["type"] as? String, "http")
        XCTAssertEqual(nestsaldo["url"] as? String, "http://127.0.0.1:41234/mcp")
        XCTAssertEqual((nestsaldo["headers"] as? [String: String])?["Authorization"], "Bearer synthetic-token")

        let codex = ExternalMCPConfigurationFormatter.format(standard, as: .codexTOML)
        XCTAssertEqual(
            codex,
            """
            [mcp_servers.nestsaldo]
            url = "http://127.0.0.1:41234/mcp"
            http_headers = { Authorization = "Bearer synthetic-token" }
            """
        )

        XCTAssertEqual(ExternalMCPConfigurationFormatter.format("not-json", as: .codexTOML), "not-json")
    }

    func testInvalidationMatchesOnlyItsLedgerAndReadScope() throws {
        let first = try XCTUnwrap(LedgerPaths(environment: [
            "NESTSALDO_DATABASE_PATH": "/synthetic/a.sqlite", "NESTSALDO_SETTINGS_PATH": "/synthetic/a.json"
        ]))
        let other = try XCTUnwrap(LedgerPaths(environment: [
            "NESTSALDO_DATABASE_PATH": "/synthetic/b.sqlite", "NESTSALDO_SETTINGS_PATH": "/synthetic/b.json"
        ]))
        let event = LedgerInvalidation(paths: first, revision: 3, scope: .activity)
        XCTAssertTrue(event.affects(first, scope: [.activity, .investments]))
        XCTAssertFalse(event.affects(first, scope: .directory))
        XCTAssertFalse(event.affects(other, scope: .activity))
        XCTAssertFalse(event.affects(nil, scope: .activity))

        let publication = LedgerInvalidation(paths: first, revision: 1, scope: .reportArchive)
        XCTAssertTrue(publication.affects(first, scope: [.reports, .reportArchive]))
        XCTAssertFalse(publication.affects(first, scope: [.reports, .checks]))
        XCTAssertFalse(publication.affects(other, scope: .reportArchive))
    }

    func testDraftDecimalCodecSeparatesLocalizedDraftFromWirePrecision() throws {
        let codec = DraftDecimalCodec(locale: Locale(identifier: "fr_FR"),
                                      rules: DecimalDraftRules(allowsNegative: true, integerDigits: 18, fractionDigits: 12))
        XCTAssertEqual(codec.draft("-0.000000000127"), "-0,000000000127")
        XCTAssertEqual(try codec.parse("−０,０００００００００１２７").get(), "-0.000000000127")
        XCTAssertEqual(codec.parse("0.000000000127"), .failure(.invalid))
        XCTAssertEqual(codec.parse("12,34,56"), .failure(.invalid))
    }

    func testSearchKeepsPageMatchingPolicies() {
        let en = Locale(identifier: "en_US")
        XCTAssertTrue(SearchMatcher("cafe USD", locale: en).matches(["Café", "usd"]))
        XCTAssertTrue(SearchMatcher("ＵＳＤ", locale: en, mode: .phrase, ignoresWidth: true).matches(["USD"]))
        XCTAssertFalse(SearchMatcher("cafe USD", locale: en, mode: .phrase).matches(["Café", "usd"]))
        XCTAssertFalse(SearchMatcher("Bank B", locale: en, mode: .entityTerms, ignoresWidth: true).matches(["Bank Boston"]))
        XCTAssertTrue(SearchMatcher("Bank B", locale: en, mode: .entityTerms, ignoresWidth: true).matches(["Bank", "B"]))
        let chinese = SearchMatcher("台湾", locale: Locale(identifier: "zh_Hans"), ignoresWidth: true)
        XCTAssertFalse(chinese.matches(["臺灣"]))
    }
}

extension InputModelTests {
    @MainActor
    func testMarketHistoryRestoresDistinctDestinationsAndRejectsEditsFromAnOldVisit() async {
        let dates = WealthHistoryRange(from: "2026-11-25", to: "2026-11-29")
        let prices = MarketHistoryDestination(target: .instrument("equity"), range: dates)
        let rates = MarketHistoryDestination(target: .fx("USD", "CNY"), range: dates)
        var visits = NavigationHistory<MarketHistoryDestination>()
        visits.update(prices, then: rates, same: ==)
        XCTAssertEqual(visits.previous, prices)

        let navigation = MaintenanceNavigation()
        navigation.openMarketHistory(rates)
        let oldVisit = navigation.marketHistoryVisit
        navigation.marketTarget = .fx("EUR", "CNY")
        navigation.openMarketHistory(visits.move(-1, saving: rates))
        XCTAssertEqual(navigation.marketHistory, prices)
        XCTAssertNil(navigation.marketTarget)
        navigation.updateMarketHistory(rates, visit: oldVisit)
        XCTAssertEqual(navigation.marketHistory, prices)
        navigation.openMarketHistory(visits.move(1, saving: prices))
        XCTAssertEqual(navigation.marketHistory, rates)
    }

    @MainActor
    func testWindowRouterRestoresSamePageVisitsAndKeepsSeparateWindowState() {
        let router = WindowRouter()
        router.navigate(.accounts) { router.accountsNavigation.open("first") }
        router.accountsNavigation.firstVisibleID = "anchor"
        router.navigate(.accounts) { router.accountsNavigation.open("second", directly: true) }

        XCTAssertEqual(router.destination(backward: true), .accounts("first", LedgerAccountFilter()))
        router.move(backward: true)
        XCTAssertEqual(router.selection, .accounts)
        XCTAssertEqual(router.accountsNavigation.selectedID, "first")
        XCTAssertEqual(router.accountsNavigation.firstVisibleID, "anchor")
        router.move(backward: false)
        XCTAssertEqual(router.accountsNavigation.selectedID, "second")
        XCTAssertTrue(router.accountsNavigation.openedDirectly)

        // NestSaldoApp keys the sidebar by LedgerPaths and creates a fresh router.
        let replacement = WindowRouter()
        XCTAssertEqual(replacement.selection, .overview)
        XCTAssertNil(replacement.accountsNavigation.selectedID)
        XCTAssertNil(replacement.destination(backward: true))
    }

    func testNavigationHistoryRetainsLatestStateAndRemovesForwardBranch() {
        struct Visit: Equatable {
            let destination: String
            var scroll: String? = nil
        }
        let overview = Visit(destination: "overview")
        let accounts = Visit(destination: "accounts")
        let account = Visit(destination: "account")
        let ledger = Visit(destination: "ledger")
        let same: (Visit, Visit) -> Bool = { $0.destination == $1.destination }
        var history = NavigationHistory<Visit>()

        XCTAssertNil(history.previous)
        XCTAssertNil(history.next)
        history.update(overview, then: accounts, same: same)
        let scrolledAccounts = Visit(destination: "accounts", scroll: "last-row")
        history.update(accounts, then: scrolledAccounts, same: same)
        XCTAssertEqual(history.entries.count, 2)
        history.update(scrolledAccounts, then: account, same: same)
        history.update(account, then: ledger, same: same)
        XCTAssertEqual(history.move(-1, saving: ledger), account)
        XCTAssertEqual(history.move(-1, saving: account), scrolledAccounts)
        XCTAssertEqual(history.move(1, saving: scrolledAccounts), account)
        XCTAssertEqual(history.next, ledger)

        let investments = Visit(destination: "investments")
        history.update(account, then: investments, same: same)
        XCTAssertNil(history.next)
        XCTAssertEqual(history.entries, [overview, scrolledAccounts, account, investments])
    }
}

extension InputModelTests {
    @MainActor
    func testMarketMonitorKeepsReceiptWhenAnOlderSameJobReadReturnsNoJob() async throws {
        let paths = try maintenanceTestPaths()
        let inProgress = try marketJob(sequence: 1, outcome: "running")
        let receipt = try marketJob(sequence: 2, outcome: "cancelled")
        var pending: CheckedContinuation<MarketJob?, Never>?
        let monitor = MarketJobMonitor(read: { _ in await withCheckedContinuation { pending = $0 } })
        var refreshes = 0

        monitor.accept(inProgress, paths: paths) { refreshes += 1 }
        await waitForMaintenance { pending != nil }
        monitor.accept(receipt, paths: paths) { refreshes += 1 }
        let response = try XCTUnwrap(pending)
        response.resume(returning: nil)
        await waitForMaintenance { !monitor.readingProgress }

        XCTAssertEqual(monitor.job?.sequence, 2)
        XCTAssertEqual(monitor.job?.outcome, "cancelled")
        XCTAssertFalse(monitor.progressUnavailable)
        XCTAssertEqual(refreshes, 1)
    }

    @MainActor
    func testSnapshotRetryResumesAtFirstUnconfirmedChunk() async throws {
        let paths = try maintenanceTestPaths()
        let first = SnapshotChunk(startDate: "2026-01-01", endDate: "2026-01-01", dayCount: 1)
        let second = SnapshotChunk(startDate: "2026-01-02", endDate: "2026-01-02", dayCount: 1)
        let plan = SnapshotReview(planId: "same-ticket", startDate: first.startDate, endDate: second.endDate,
                                  dayCount: 2, chunks: [first, second])
        var chunks: [Int] = []
        enum Transport: Error { case unavailable }
        let controller = SnapshotRunController { _, ticket, index in
            XCTAssertEqual(ticket, plan.planId)
            chunks.append(index)
            if chunks == [0, 1] { throw Transport.unavailable }
            let chunk = plan.chunks[index]
            return SnapshotProgressReceipt(startDate: chunk.startDate, endDate: chunk.endDate,
                                           dayCount: 1, rebuiltCount: 1, completedDays: index + 1, done: index == 1)
        }
        var completed = 0

        controller.start(paths, plan: plan) { completed += 1 }
        await waitForMaintenance { completed == 1 }
        XCTAssertEqual(controller.run?.outcome, "partial")
        XCTAssertEqual(controller.run?.nextChunk, 1)
        XCTAssertTrue(controller.canRetry)

        controller.retry(paths) { completed += 1 }
        await waitForMaintenance { completed == 2 }
        XCTAssertEqual(chunks, [0, 1, 1])
        XCTAssertEqual(controller.run?.outcome, "succeeded")
        XCTAssertEqual(controller.run?.rebuilt, 2)
        XCTAssertFalse(controller.canRetry)
    }

    private func maintenanceTestPaths() throws -> LedgerPaths {
        try XCTUnwrap(LedgerPaths(environment: [
            "NESTSALDO_DATABASE_PATH": "/synthetic/maintenance.sqlite",
            "NESTSALDO_SETTINGS_PATH": "/synthetic/maintenance.json",
        ]))
    }

    @MainActor
    func testExpiredSnapshotRequiresAnotherReview() async throws {
        let paths = try maintenanceTestPaths()
        let chunk = SnapshotChunk(startDate: "2026-01-01", endDate: "2026-01-01", dayCount: 1)
        let plan = SnapshotReview(planId: "expired", startDate: chunk.startDate, endDate: chunk.endDate,
                                  dayCount: 1, chunks: [chunk])
        var requests = 0
        let controller = SnapshotRunController { _, _, _ in
            requests += 1
            throw LedgerFieldFailure(code: "stale_preview", field: "planId", maxLength: nil)
        }
        var finished = false
        controller.start(paths, plan: plan) { finished = true }
        await waitForMaintenance { finished }
        XCTAssertEqual(controller.run?.needsFreshReview, true)
        XCTAssertFalse(controller.canRetry)
        controller.retry(paths) { XCTFail("The stale plan should not be submitted again") }
        XCTAssertEqual(requests, 1)
    }

    @MainActor
    func testUpcomingReadUsesLedgerMidnightAndCatchesUpAfterSleep() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Singapore"))
        let lastRead = try Date("2026-12-10T15:58:00Z", strategy: .iso8601)
        let beforeMidnight = try Date("2026-12-10T15:59:00Z", strategy: .iso8601)
        let midnight = try Date("2026-12-10T16:00:00Z", strategy: .iso8601)
        let wake = try Date("2026-12-12T03:00:00Z", strategy: .iso8601)
        XCTAssertEqual(ChecksNavigation.nextUpcomingRead(after: lastRead, now: beforeMidnight, calendar: calendar), midnight)
        XCTAssertEqual(ChecksNavigation.nextUpcomingRead(after: lastRead, now: midnight, calendar: calendar), midnight)
        XCTAssertEqual(ChecksNavigation.nextUpcomingRead(after: lastRead, now: wake, calendar: calendar), wake)
        let nextMidnight = try Date("2026-12-12T16:00:00Z", strategy: .iso8601)
        XCTAssertEqual(ChecksNavigation.nextUpcomingRead(after: wake, now: wake, calendar: calendar), nextMidnight)
    }

    func testReviewRuleConflictRetainsIndependentEditsAndResolvesOverlappingFields() {
        let spec = ReviewRuleSpec(specVersion: 1, metricPolicyVersion: "v1", evaluator: "daily",
                                  target: .init(kind: "all_current"), predicate: .init(all: [.init(leaf: .make("cost", currency: "USD"))]),
                                  schedule: .init(period: "daily", timezone: "UTC", cutoffVersion: "v1"),
                                  triggerPolicy: .init(), dataPolicy: .init(missing: "unknown", calendar: "all_civil_days",
                                     quoteCarry: "forbid_for_daily_signal", baselineMaxGapDays: 7,
                                     fxReferenceMaxAgeDays: 7, fxTimestampMaxAgeHours: 12))
        let original = ReviewRule(id: "rule", name: "Original", severity: "p2", rowRevision: 3,
                                  enabled: true, archivedAt: nil, spec: spec)
        var savedSpec = spec
        savedSpec.schedule.timezone = "Asia/Singapore"
        let latest = ReviewRule(id: original.id, name: "Remote", severity: "p2", rowRevision: 4,
                                enabled: false, archivedAt: nil, spec: savedSpec)
        let draft = ReviewClient.RuleSave(ruleId: original.id, name: "Local", severity: "p0",
                                          expectedRevision: 3, enabled: true, spec: spec)
        let merge = ReviewClient.RuleMerge(original: original, latest: latest, draft: draft)
        let local = merge.applying(["name": true])
        let saved = merge.applying(["name": false])
        XCTAssertEqual(local.conflicts, ["name"])
        XCTAssertEqual(local.save.name, "Local")
        XCTAssertEqual(saved.save.name, "Remote")
        for command in [local.save, saved.save] {
            XCTAssertEqual(command.severity, "p0")
            XCTAssertFalse(command.enabled)
            XCTAssertEqual(command.spec.schedule.timezone, "Asia/Singapore")
            XCTAssertEqual(command.expectedRevision, 4)
            XCTAssertNotEqual(command.mutationId, draft.mutationId)
        }
    }

    @MainActor
    func testAttributionGapThresholdUsesPOSIXDecimal() {
        XCTAssertFalse(AssetChangesScreen.shouldShowAttributionGap(Money(amount: "0", currency: "CNY")))
        XCTAssertFalse(AssetChangesScreen.shouldShowAttributionGap(Money(amount: "0.00", currency: "CNY")))
        XCTAssertFalse(AssetChangesScreen.shouldShowAttributionGap(Money(amount: "0.009", currency: "CNY")))
        XCTAssertFalse(AssetChangesScreen.shouldShowAttributionGap(Money(amount: "-0.009", currency: "CNY")))
        XCTAssertTrue(AssetChangesScreen.shouldShowAttributionGap(Money(amount: "0.01", currency: "CNY")))
        XCTAssertTrue(AssetChangesScreen.shouldShowAttributionGap(Money(amount: "-0.01", currency: "CNY")))
        XCTAssertTrue(AssetChangesScreen.shouldShowAttributionGap(Money(amount: "12.34", currency: "CNY")))
    }

    @MainActor
    func testCancelledReviewCannotClearNewReviewAfterReturningToSameLedger() async throws {
        let a = try maintenanceTestPaths()
        let b = try XCTUnwrap(LedgerPaths(environment: [
            "NESTSALDO_DATABASE_PATH": "/synthetic/b.sqlite", "NESTSALDO_SETTINGS_PATH": "/synthetic/b.json"
        ]))
        let navigation = ChecksNavigation()
        defer { navigation.activate(nil) }
        let strings = AppLocalization(.english)
        navigation.activate(a)
        let pending = await withCheckedContinuation { started in
            navigation.evaluateReviews(strings: strings) { _ in
                await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
                    started.resume(returning: resume)
                }
            }
        }
        let old = try XCTUnwrap(navigation.reviewTask)
        navigation.activate(b)
        navigation.activate(a)
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        navigation.evaluateReviews(strings: strings) { _ in
            for await _ in gate.stream {}
        }
        let current = try XCTUnwrap(navigation.reviewTask)
        let revision = navigation.reviewRevision
        pending.resume()
        await old.value

        XCTAssertTrue(old.isCancelled)
        XCTAssertTrue(navigation.reviewing)
        XCTAssertEqual(navigation.reviewTask, current)
        XCTAssertEqual(navigation.reviewRevision, revision)
        gate.continuation.finish()
        await current.value
        XCTAssertFalse(navigation.reviewing)
        XCTAssertNil(navigation.reviewTask)
        XCTAssertEqual(navigation.reviewRevision, revision + 1)
    }

    @MainActor
    func testWindowRouterIgnoresUnrelatedChecksMutations() {
        let router = WindowRouter()
        var notifications = 0
        let cancellable = router.objectWillChange.sink { notifications += 1 }
        defer { cancellable.cancel() }

        router.checksNavigation.sessionScrollID = "session-1"
        router.checksNavigation.upcomingScrollID = "upcoming-1"
        router.checksNavigation.reviewSelection = "alert-1"
        router.checksNavigation.sessionPage = 2
        XCTAssertEqual(notifications, 0)
    }

    func testBundledSkillPackageLocateAndExport() throws {
        XCTAssertEqual(BundledSkillPackage.parsedVersion(from: "nestsaldo-skill-3.0.29.zip"), "3.0.29")
        XCTAssertNil(BundledSkillPackage.parsedVersion(from: "nestsaldo-skill-03.0.29.zip"))
        XCTAssertNil(BundledSkillPackage.parsedVersion(from: "nestsaldo-skill-3.0.zip"))
        XCTAssertNil(BundledSkillPackage.parsedVersion(from: "other-3.0.29.zip"))

        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("nestsaldo-skill-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }

        XCTAssertNil(BundledSkillPackage.locate(in: temp))

        let older = temp.appendingPathComponent("nestsaldo-skill-3.0.28.zip")
        let newer = temp.appendingPathComponent("nestsaldo-skill-3.0.29.zip")
        let empty = temp.appendingPathComponent("nestsaldo-skill-9.9.9.zip")
        try Data("old-zip".utf8).write(to: older)
        try Data("new-zip-bytes".utf8).write(to: newer)
        try Data().write(to: empty)

        let located = try XCTUnwrap(BundledSkillPackage.locate(in: temp))
        XCTAssertEqual(located.version, "3.0.29")
        XCTAssertEqual(located.filename, "nestsaldo-skill-3.0.29.zip")

        let destination = temp.appendingPathComponent("exported.zip")
        try Data("stale".utf8).write(to: destination)
        try located.export(to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), Data("new-zip-bytes".utf8))
    }

    @MainActor
    func testWindowCommandControllerTracksRouterHistoryAndCommands() {
        let router = WindowRouter()
        let controller = WindowCommandController()

        controller.sync(router: router, sidebarCollapsed: false)
        XCTAssertFalse(controller.canGoBack)
        XCTAssertFalse(controller.canGoForward)
        XCTAssertEqual(controller.activePage, .overview)
        XCTAssertFalse(controller.sidebarCollapsed)

        let initialRevision = router.navigationRevision
        router.navigate(.accounts) {}
        XCTAssertEqual(router.navigationRevision, initialRevision + 1)

        controller.sync(router: router, sidebarCollapsed: true)
        XCTAssertTrue(controller.canGoBack)
        XCTAssertFalse(controller.canGoForward)
        XCTAssertEqual(controller.activePage, .accounts)
        XCTAssertTrue(controller.sidebarCollapsed)

        router.move(backward: true)
        controller.sync(router: router, sidebarCollapsed: true)
        XCTAssertFalse(controller.canGoBack)
        XCTAssertTrue(controller.canGoForward)
        XCTAssertEqual(controller.activePage, .overview)

        controller.send(.newTransaction)
        let first = controller.request
        controller.send(.newTransaction)
        let second = controller.request
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(second?.command, .newTransaction)
        XCTAssertTrue(WindowCommand.focusSearch.allowsAttachedSheet)
        XCTAssertFalse(WindowCommand.navigate(.overview).allowsAttachedSheet)
    }

    private func marketJob(sequence: Int, outcome: String) throws -> MarketJob {
        try JSONDecoder().decode(MarketJob.self, from: Data("""
            {"jobId":"market","phase":"done","outcome":"\(outcome)","sequence":\(sequence),
             "scope":{"scope":"repair_all"},"estimatedRequests":1,"completedRequests":0,"targetCount":1,
             "completedTargets":0,"snapshotDaysPlanned":0,"snapshotDaysRebuilt":0,"committedBatches":0}
            """.utf8))
    }

    @MainActor
    private func waitForMaintenance(_ complete: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while !complete(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(complete(), "Maintenance operation did not finish", file: file, line: line)
    }
}
