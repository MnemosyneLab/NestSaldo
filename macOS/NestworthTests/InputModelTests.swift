import Foundation
import XCTest
@testable import Nestworth

final class InputModelTests: XCTestCase {
    private let english = Locale(identifier: "en_US")
    private let rules = DecimalDraftRules(allowsNegative: true, integerDigits: 24, fractionDigits: 8)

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

    private func checkError(_ result: Result<String, DecimalDraftError>, _ expected: DecimalDraftError,
                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try result.get(), file: file, line: line) { error in
            XCTAssertEqual(error as? DecimalDraftError, expected, file: file, line: line)
        }
    }
}

extension InputModelTests {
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
