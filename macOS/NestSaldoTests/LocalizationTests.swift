import AppKit
import Foundation
import XCTest
@testable import NestSaldo

final class LocalizationTests: XCTestCase {
    func testCoinGeckoIDIsIndependentOfTickerAndOtherProviderEdits() {
        var draft = MarketProviderDraft(ticker: "BTC")
        XCTAssertEqual(draft.symbol, "BTC")
        draft.key = "coingecko"
        XCTAssertEqual(draft.symbol, "")
        XCTAssertEqual(draft.requiredMessageKey, "market.coinGeckoIDRequired")
        draft.symbol = "bitcoin"
        draft.key = "yahoo_finance"
        XCTAssertEqual(draft.symbol, "BTC")
        draft.symbol = "BTC-USD"
        draft.key = "coingecko"
        XCTAssertEqual(draft.symbol, "bitcoin")
        draft.key = "yahoo_finance"
        XCTAssertEqual(draft.symbol, "BTC-USD")

        var saved = MarketProviderDraft(key: "coingecko", symbol: "btc", ticker: "BTC")
        saved.key = "yahoo_finance"
        saved.key = "coingecko"
        XCTAssertEqual(saved.symbol, "btc")
        XCTAssertEqual(MarketProviderDraft(key: "coingecko", ticker: "BTC").symbol, "")
    }

    func testCoinGeckoHelpNamesTheIDAndDemoKeyInEveryLanguage() {
        for language in AppLanguage.allCases where language != .system {
            let strings = AppLocalization(language)
            XCTAssertEqual(strings.maintenance("market.coinGeckoID"), "CoinGecko ID")
            let hint = strings.maintenance("market.coinGeckoHint")
            XCTAssertTrue(hint.contains("bitcoin"))
            XCTAssertTrue(hint.contains("Demo API"))
            XCTAssertTrue(strings.catalog("catalog.preferences.key").contains("Demo API"))
        }
    }

    func testReturnDayShowsMissingPaymentRateAndPreservesGenericIssues() throws {
        let issues = try JSONDecoder().decode([ReturnAnalysisIssue].self, from: Data("""
        [
          {"date":"2026-09-26","status":"partial","missingPaymentFxPair":"USD/CNY"},
          {"date":"2026-09-27","status":"partial","missingReason":"daily return is incomplete"}
        ]
        """.utf8))
        for language in AppLanguage.allCases where language != .system {
            let strings = AppLocalization(language)
            let message = strings.performanceIssue(issues[0])
            XCTAssertTrue(message.contains("USD/CNY"))
            XCTAssertFalse(message.contains("%@"))
            XCTAssertEqual(strings.performanceIssue(issues[1]),
                           strings.performanceLabel("status", "partial", fallback: strings.performance("rateUnavailable")))
        }
    }

    func testEveryBundledLocaleHasExactlyTheTypedKeysAndFormatArguments() throws {
        let expected = Set(AppText.allCases.map(\.rawValue))
        let resources = try XCTUnwrap(Bundle.main.resourceURL)
        let argumentPattern = try NSRegularExpression(pattern: #"%([1-9][0-9]*)\$@"#)
        let catalogArgumentPattern = try NSRegularExpression(pattern: #"%(?:([1-9][0-9]*)\$)?@"#)
        let arity: [AppText: Int] = [
            .placeholder: 1, .missingValues: 1, .dateRange: 2, .labeledValue: 2,
            .trendCurrency: 1, .trendDaily: 1, .zeroValues: 1, .missingAssetValues: 1,
            .joinedDetails: 2, .priceMissing: 1, .fxMissing: 2, .balanceMissing: 1,
            .valuationMissing: 1, .tinyAmount: 3,
            .onboardingAdditionalMember: 1, .onboardingRemoveMember: 1,
            .onboardingHistoryFuture: 1, .onboardingNameTooLong: 1,
        ]
        var catalogSignature: [String: [Int]]?
        for language in AppLanguage.allCases where language != .system {
            let folder = resources.appendingPathComponent(language.resourceCode + ".lproj")
            let file = folder.appendingPathComponent("Localizable.strings")
            let data = try Data(contentsOf: file)
            let sourceFile = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("NestSaldo")
                .appendingPathComponent(language.resourceCode + ".lproj")
                .appendingPathComponent("Localizable.strings")
            let rawText = try String(contentsOf: sourceFile, encoding: .utf8)
            let keyLinePattern = try NSRegularExpression(pattern: #"^\s*"((?:[^"\\]|\\.)+)"\s*="#, options: [.anchorsMatchLines])
            var seenKeys = Set<String>()
            var duplicateKeys: [String] = []
            for match in keyLinePattern.matches(in: rawText, range: NSRange(rawText.startIndex..., in: rawText)) {
                if let range = Range(match.range(at: 1), in: rawText) {
                    let key = String(rawText[range])
                    if !seenKeys.insert(key).inserted { duplicateKeys.append(key) }
                }
            }
            XCTAssertTrue(duplicateKeys.isEmpty, "\(language.rawValue) duplicate keys: \(duplicateKeys)")
            let values = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
            let catalog = values.filter {
                $0.key.hasPrefix("catalog.") || $0.key.hasPrefix("navigation.") || $0.key.hasPrefix("onboarding.group.")
            }
            XCTAssertEqual(Set(values.keys).subtracting(catalog.keys), expected, language.rawValue)
            let localization = AppLocalization(language)
            var signature: [String: [Int]] = [:]
            for (key, value) in catalog {
                let matches = catalogArgumentPattern.matches(in: value, range: NSRange(value.startIndex..., in: value))
                let positions = matches.enumerated().map { index, match in
                    Range(match.range(at: 1), in: value).flatMap { Int(value[$0]) } ?? (index + 1)
                }.sorted()
                signature[key] = positions
                XCTAssertEqual(Set(positions), Set((0..<(positions.last ?? 0)).map { $0 + 1 }), key)
                if !matches.isEmpty {
                    XCTAssertEqual(value.filter { $0 == "%" }.count, matches.count, key)
                }
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                XCTAssertNotEqual(value, key)
                XCTAssertEqual(localization.catalog(key), value)
            }
            if let catalogSignature { XCTAssertEqual(signature, catalogSignature, language.rawValue) }
            else { catalogSignature = signature }
            XCTAssertFalse(catalog.isEmpty)
            for key in AppText.allCases {
                let value = try XCTUnwrap(values[key.rawValue], "\(language.rawValue) / \(key.rawValue)")
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                XCTAssertNotEqual(value, key.rawValue)
                XCTAssertEqual(localization.text(key), value, "Runtime lookup for \(language.rawValue) / \(key.rawValue)")
                let matches = argumentPattern.matches(in: value, range: NSRange(value.startIndex..., in: value))
                let positions = matches.compactMap { match -> Int? in
                    guard let range = Range(match.range(at: 1), in: value) else { return nil }
                    return Int(value[range])
                }
                let count = arity[key, default: 0]
                XCTAssertEqual(Set(positions), Set((0..<count).map { $0 + 1 }), "\(language.rawValue) / \(key.rawValue)")
                XCTAssertEqual(value.filter { $0 == "%" }.count, matches.count, "Only positional string arguments are supported.")
            }
        }
    }

    @MainActor
    func testBundleIncludesImportedBrandAssets() throws {
        let iconName = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconName") as? String
        let iconFile = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String
        XCTAssertEqual(iconName ?? iconFile.map { ($0 as NSString).deletingPathExtension }, "AppIcon")
        XCTAssertNotNil(Bundle.main.url(forResource: "Assets", withExtension: "car"))
        XCTAssertNotNil(NSImage(named: "BrandMark"))
        XCTAssertNotNil(NSImage(named: "BrandAppIcon"))
    }

    func testBundleIncludesMatchingSkillPackage() throws {
        let package = try XCTUnwrap(BundledSkillPackage.bundled(in: .main))
        let versionFile = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("skills/nestsaldo/VERSION")
        let expectedVersion = try String(contentsOf: versionFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(package.version, expectedVersion)
        XCTAssertEqual(package.filename, "nestsaldo-skill-\(expectedVersion).zip")
        let data = try Data(contentsOf: package.url)
        XCTAssertTrue(data.starts(with: Data([0x50, 0x4B, 0x03, 0x04])), "Bundled skill archive should be a valid ZIP")
    }

    @MainActor
    func testInstitutionLogosRenderAndSearchAcrossLanguages() {
        let english = AppLocalization(.english)
        let chinese = AppLocalization(.simplifiedChinese)
        let traditional = AppLocalization(.traditionalChinese)
        let logos = DirectoryIcons.institutionLogos
        XCTAssertEqual(Set(logos.map(\.key)).count, 39)
        XCTAssertEqual(Set(logos.map(\.group)), Set(DirectoryIcons.InstitutionLogoGroup.allCases))
        for logo in logos {
            guard case .institutionTile = DirectoryIcons.artwork(logo.key, kind: .directory(.institution, id: nil)) else {
                XCTFail("Missing atlas tile for \(logo.key)")
                continue
            }
            XCTAssertEqual(DirectoryIcons.name(logo.key, english), logo.englishName)
            XCTAssertEqual(DirectoryIcons.name(logo.key, chinese), logo.name)
            XCTAssertEqual(DirectoryIcons.name(logo.key, traditional), logo.traditionalName ?? logo.name)
            let searchable = DirectoryIcons.searchAliases[logo.key] ?? ""
            for term in [logo.englishName, logo.name] + logo.aliases {
                XCTAssertTrue(searchable.contains(DirectoryIcons.folded(term)), "\(logo.key): \(term)")
            }
        }
        XCTAssertEqual(DirectoryIcons.bank("bank-logo:boc")?.key, "bank-logo:boc-rect")
        guard case .brand = DirectoryIcons.artwork("bank-logo:boc", kind: .directory(.institution, id: nil)) else {
            return XCTFail("The legacy bank key no longer renders with the bank atlas")
        }
    }

    @MainActor
    func testReconciliationAccountArtworkUsesSelectedAndFallbackIcons() throws {
        let decoder = JSONDecoder()
        let brokerage = try decoder.decode(ReconciliationAccountChoice.self, from: Data("""
            {"id":"synthetic-broker","name":"Synthetic brokerage","accountType":"brokerage",
             "currency":"USD","trackingMode":"holdings","displayIconKey":"wallet-cards","usesTypeIcon":false}
            """.utf8))
        guard case .symbol("wallet.pass", _) = brokerage.artwork else {
            return XCTFail("The brokerage's explicit icon was replaced")
        }
        let bank = try decoder.decode(ReconciliationAccountChoice.self, from: Data("""
            {"id":"synthetic-bank","name":"Synthetic bank","accountType":"bank_account",
             "currency":"JPY","trackingMode":"balance","displayIconKey":"bank","usesTypeIcon":true}
            """.utf8))
        guard case .catalogArtwork("AccountType-bank_account") = bank.artwork else {
            return XCTFail("The default account artwork did not resolve")
        }
        let unknown = try decoder.decode(ReconciliationAccountChoice.self, from: Data("""
            {"id":"synthetic-fallback","name":"Synthetic fallback","accountType":"brokerage",
             "currency":"USD","trackingMode":"holdings","displayIconKey":"unavailable-icon","usesTypeIcon":false}
            """.utf8))
        guard case .symbol("person.crop.rectangle", _) = unknown.artwork else {
            return XCTFail("The shared fallback was bypassed")
        }
    }

    func testCivilDateFormatFollowsEachWindowIndependentOfLedgerZone() throws {
        for language in AppLanguage.allCases where language != .system {
            let base = AppLocalization(language).withTimeZone(try XCTUnwrap(TimeZone(identifier: "Pacific/Honolulu")))
            let dayFirst = base.withFormat(decimal: ".", grouping: ",", date: "day-first", time: "24h")
            let monthFirst = dayFirst.withFormat(decimal: ".", grouping: ",", date: "month-first", time: "24h")
            let iso = monthFirst.withFormat(decimal: ".", grouping: ",", date: "iso", time: "24h")
            XCTAssertEqual(dayFirst.civilDate("2024-02-29"), "29/02/2024")
            XCTAssertEqual(monthFirst.civilDate("2024-02-29"), "02/29/2024")
            XCTAssertEqual(iso.civilDate("2024-02-29"), "2024-02-29")
            XCTAssertEqual(monthFirst.civilDate("unavailable"), "unavailable")
        }
    }

    func testPickerTimestampUsesLedgerZoneAndExplicitClockPrecision() throws {
        let instant = try Date.ISO8601FormatStyle().parse("2026-03-10T06:30:45Z")
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        for language in AppLanguage.allCases where language != .system {
            let base = AppLocalization(language).withTimeZone(zone)
            let dayFirst = base.withFormat(decimal: ".", grouping: ",", date: "day-first", time: "24h")
            XCTAssertFalse(dayFirst.usesTwelveHourClock, language.rawValue)
            XCTAssertEqual(dayFirst.timestamp(instant), "09/03/2026 23:30", language.rawValue)
            XCTAssertEqual(dayFirst.timestamp(instant, precision: .second), "09/03/2026 23:30:45", language.rawValue)
            let twelveHour = base.withFormat(decimal: ".", grouping: ",", date: "day-first", time: "12h")
            XCTAssertTrue(twelveHour.usesTwelveHourClock, language.rawValue)
            XCTAssertTrue(twelveHour.timestamp(instant, precision: .second).hasPrefix("09/03/2026 11:30:45 "),
                          language.rawValue)
        }
    }

    func testEditorUsesTheAppLanguageForClockPeriods() {
        let expectations: [(AppLanguage, String, String)] = [
            (.english, "AM", "PM"),
            (.simplifiedChinese, "上午", "下午"),
            (.traditionalChinese, "上午", "下午"),
            (.japanese, "午前", "午後"),
        ]
        for (language, morning, afternoon) in expectations {
            let clock = AppLocalization(language)
                .withFormat(decimal: ".", grouping: ",", date: "iso", time: "12h")
            XCTAssertTrue(clock.usesTwelveHourClock)
            XCTAssertEqual(clock.clockPeriods.morning, morning)
            XCTAssertEqual(clock.clockPeriods.afternoon, afternoon)
        }
    }

    func testSystemLanguageMatchesDesktopResolution() {
        let examples: [(String, AppLanguage)] = [
            ("en-GB", .english), ("fr-CA", .english), ("ja-JP", .japanese),
            ("zh", .simplifiedChinese), ("zh_Hans_TW", .simplifiedChinese),
            ("zh-CN", .simplifiedChinese), ("zh-Hant-CN", .traditionalChinese),
            ("zh-HK", .traditionalChinese), ("zh_MO", .traditionalChinese),
            ("zh_TW.UTF-8", .traditionalChinese),
        ]
        for (identifier, language) in examples {
            XCTAssertEqual(AppLanguage.resolve(.system, systemLocale: identifier), language)
        }
        XCTAssertEqual(AppLanguage.resolve(.japanese, systemLocale: "en-US"), .japanese)
    }

    func testParameterizedCopyAndAppearanceCycle() {
        let english = AppLocalization(.english)
        let traditional = AppLocalization(.traditionalChinese)
        let japanese = AppLocalization(.japanese)
        XCTAssertEqual(english.text(.placeholder, english.text(.overview)), "Overview is not implemented yet.")
        XCTAssertEqual(traditional.text(.placeholder, traditional.text(.overview)), "總覽頁面待實作")
        XCTAssertEqual(japanese.text(.fxMissing, "Savings", "USD/JPY"), "Savings・USD/JPY の為替レートを取得できません")
        XCTAssertEqual(AppAppearance.system.next, .light)
        XCTAssertEqual(AppAppearance.light.next, .dark)
        XCTAssertEqual(AppAppearance.dark.next, .system)
        XCTAssertNil(AppAppearance.system.colorScheme)
        XCTAssertEqual(AppAppearance.light.colorScheme, .light)
        XCTAssertEqual(AppAppearance.dark.colorScheme, .dark)
    }

    func testDisambiguatedAccountNameAndInstrumentPreferredName() throws {
        XCTAssertEqual(disambiguatedAccountName("招行储蓄 · Walt", institution: "招商银行股份有限公司", hasDuplicateName: false), "招行储蓄 · Walt")
        XCTAssertEqual(disambiguatedAccountName("Savings", institution: "Bank B", hasDuplicateName: true), "Savings · Bank B")
        XCTAssertEqual(disambiguatedAccountName("Wallet", institution: nil, group: "Cash", hasDuplicateName: true), "Wallet · Cash")

        let json = """
            {
              "accounts": [
                {"account":{"id":"a1","name":"招行储蓄 · Walt","accountType":"bank_account","balanceSheetRole":"asset","trackingMode":"balance","defaultCurrency":"CNY","iconKey":"bank","includeInNetWorth":true},"displayIconKey":"bank","ownership":[],"institutionName":"招商银行股份有限公司","groupName":null},
                {"account":{"id":"a2","name":"Savings","accountType":"bank_account","balanceSheetRole":"asset","trackingMode":"balance","defaultCurrency":"USD","iconKey":"bank","includeInNetWorth":true},"displayIconKey":"bank","ownership":[],"institutionName":"Bank B","groupName":null},
                {"account":{"id":"a3","name":"Savings","accountType":"brokerage","balanceSheetRole":"asset","trackingMode":"holdings","defaultCurrency":"USD","iconKey":"broker","includeInNetWorth":true},"displayIconKey":"broker","ownership":[],"institutionName":"Broker A","groupName":null}
              ],
              "instruments": [
                {"id":"i1","searchLabel":"朝朝盈2号 · 000001 · 朝朝盈2号 (整体估值) · CNY","fullName":"朝朝盈2号 (整体估值)","shortName":"朝朝盈2号","symbol":"000001","quoteCurrency":"CNY"},
                {"id":"i2","searchLabel":"朝朝盈2号 · 000002 · 朝朝盈2号 (分份额) · CNY","fullName":"朝朝盈2号 (分份额)","shortName":"朝朝盈2号","symbol":"000002","quoteCurrency":"CNY"}
              ],
              "currencies":["CNY"],"activityKinds":[],"commandKinds":[],"moneyInReasons":[],"moneyOutReasons":[],"valueUpdateReasons":[],
              "baseCurrency":"CNY","timezone":"Asia/Shanghai","historyStartDate":"2026-01-01","today":"2026-12-09"
            }
            """
        let context = try JSONDecoder().decode(LedgerFormContext.self, from: Data(json.utf8))
        XCTAssertEqual(context.disambiguatedAccount("a1", fallback: "—"), "招行储蓄 · Walt")
        XCTAssertEqual(context.disambiguatedAccount("a2", fallback: "—"), "Savings · Bank B")
        XCTAssertEqual(context.disambiguatedAccount("a3", fallback: "—"), "Savings · Broker A")
        let options = LedgerFormContext.Instrument.searchOptions(context.instruments ?? [], fallback: "—")
        XCTAssertEqual(options.map(\.title), ["朝朝盈2号", "朝朝盈2号"])
        XCTAssertEqual(options.map(\.detail), ["000001 · 朝朝盈2号 (整体估值)", "000002 · 朝朝盈2号 (分份额)"])
        let locale = Locale(identifier: "zh-CN")
        XCTAssertEqual(EntitySearchOption.matches("整体估值", in: options, locale: locale).map(\.id), ["i1"])
        XCTAssertEqual(EntitySearchOption.matches("000002", in: options, locale: locale).map(\.id), ["i2"])
    }

    func testAnalysisInstrumentDisplayNamesAndSearch() throws {
        let json = """
            {
              "timezone":"UTC","originDate":"2026-12-01","today":"2026-12-10","lastClosedDate":"2026-12-09",
              "baseCurrency":"USD","maxDays":90,"scopeKinds":["instrument"],"accounts":[],"members":[],
              "currencies":["USD"],"assetClasses":["etf"],
              "instruments":[
                {"id":"a","shortName":"World","fullName":"World Fund A","symbol":"001","currency":"USD"},
                {"id":"b","shortName":"World","fullName":"World Fund B","symbol":"002","currency":"USD"},
                {"id":"c","shortName":"Global","fullName":"Global Equity ETF","symbol":"GLB","providerSymbol":"GLB.EX"},
                {"id":"d","shortName":" ","fullName":"Long Fund","symbol":"LONG"},
                {"id":"e","symbol":"TRD","providerSymbol":"TRD.EX"},
                {"id":"f","providerSymbol":"PX.EX"},
                {"id":"g","name":"Legacy full name"}
              ]
            }
            """
        let catalog = try JSONDecoder().decode(AssetChangesContext.self, from: Data(json.utf8))
        let options = AssetChangesContext.Option.instrumentSearchOptions(catalog.instruments, fallback: "—", archivedLabel: "Archived")
        let titles = ["World", "World", "Global", "Long Fund", "TRD", "PX.EX", "Legacy full name"]
        XCTAssertEqual(catalog.instruments.compactMap { catalog.displayName(forInstrument: $0.id) }, titles)
        XCTAssertEqual(options.map(\.title), titles)
        XCTAssertEqual(options.prefix(3).map(\.detail), ["001 · USD · World Fund A", "002 · USD · World Fund B", "GLB"])
        XCTAssertTrue(options[4].detail.isEmpty)
        XCTAssertTrue(options[5].detail.isEmpty)

        let locale = Locale(identifier: "en-US")
        XCTAssertEqual(EntitySearchOption.matches("Global Equity ETF", in: options, locale: locale).map(\.id), ["c"])
        XCTAssertEqual(EntitySearchOption.matches("GLB.EX", in: options, locale: locale).map(\.id), ["c"])
        XCTAssertEqual(EntitySearchOption.matches("002", in: options, locale: locale).map(\.id), ["b"])
    }

    func testAccountHistoryRowMappingForNonHoldingsAndCreditCard() throws {
        let strings = AppLocalization(.simplifiedChinese)
        let cardAccount = try JSONDecoder().decode(LedgerAccount.self, from: Data("""
            {"id":"cc1","name":"招行信用卡","accountType":"credit_card","balanceSheetRole":"liability","trackingMode":"balance","defaultCurrency":"CNY","iconKey":"card","includeInNetWorth":true}
            """.utf8))
        let activity = try JSONDecoder().decode(LedgerActivity.self, from: Data("""
            {
              "id":"act1","kind":"debt_draw","reason":"card_purchase","effectiveAt":"2026-12-09T10:00:00+08:00",
              "effectiveLocalDate":"2026-12-09","createdAt":"2026-12-09T10:00:00+08:00","note":"午餐",
              "repeatEligible":true,"repeatIneligibleReason":"",
              "accountChange":{"amount":"-35.00","currency":"CNY"},
              "effects":[{"id":"e1","role":"debt","direction":"added","target":"account_value","classification":"principal","accountId":"cc1","money":{"amount":"35.00","currency":"CNY"}}],
              "resulting":[{"target":"account_value","name":"招行信用卡","accountId":"cc1","amount":"535.00","currency":"CNY"}]
            }
            """.utf8))
        var names = LedgerActivityNames()
        names.accounts = ["cc1": "招行信用卡"]
        names.accountDetails = ["cc1": cardAccount]
        names.liabilities = ["cc1"]
        names.creditCards = ["cc1"]
        let row = AccountHistoryRow(activity: activity, account: cardAccount, names: names, strings: strings)
        XCTAssertEqual(row.change, Money(amount: "-35.00", currency: "CNY"))
        XCTAssertEqual(row.balance, Money(amount: "-535.00", currency: "CNY"))
        XCTAssertEqual(row.note, "午餐")
    }

    func testDailyChartConnectionConnectsVerifiedToPartialAndProvisionalWithDashedEdge() {
        let d1 = ChartCivilDay.date("2026-12-07")!
        let d2 = ChartCivilDay.date("2026-12-08")!
        let d3 = ChartCivilDay.date("2026-12-09")!
        let p1 = DailyChartPoint(date: d1, row: FinancialChartRow(id: "2026-12-07", label: "2026-12-07", amount: Money(amount: "100", currency: "CNY"), state: .verified), segment: 0)
        let p2 = DailyChartPoint(date: d2, row: FinancialChartRow(id: "2026-12-08", label: "2026-12-08", amount: Money(amount: "110", currency: "CNY"), state: .partial), segment: 0)
        let p3 = DailyChartPoint(date: d3, row: FinancialChartRow(id: "2026-12-09", label: "2026-12-09", amount: Money(amount: "120", currency: "CNY"), state: .provisional), segment: 0)

        let edges = DailyChartConnection.make(daily: [p1, p2, p3], shown: [p1, p2, p3])
        XCTAssertEqual(edges.count, 2)
        XCTAssertTrue(edges[0].provisional)
        XCTAssertTrue(edges[1].provisional)
    }

    @MainActor
    func testCanonicalEntityPickerArtworkCoversAllEntityKinds() throws {
        let decoder = JSONDecoder()
        let customInstrument = try decoder.decode(LedgerFormContext.Instrument.self, from: Data("""
            {"id":"i-btc","fullName":"Bitcoin","type":"crypto","quoteCurrency":"USD","iconKey":"crypto-logo:btc","usesTypeIcon":false}
            """.utf8))
        guard case .brand = DirectoryIcons.instrumentArtwork(customInstrument) else {
            return XCTFail("Custom instrument icon should resolve to its brand artwork")
        }
        let defaultInstrument = try decoder.decode(LedgerFormContext.Instrument.self, from: Data("""
            {"id":"i-stock","fullName":"Synthetic Equity","type":"stock","quoteCurrency":"USD","iconKey":"stock","usesTypeIcon":true}
            """.utf8))
        guard case .catalogArtwork("AssetType-stock") = DirectoryIcons.instrumentArtwork(defaultInstrument) else {
            return XCTFail("Default instrument icon should resolve to its asset type artwork")
        }
        let analysisMember = try decoder.decode(AssetChangesContext.Option.self, from: Data("""
            {"id":"m1","name":"Alex","displayIconKey":"member-avatar-01"}
            """.utf8))
        guard case .memberAvatar("MemberAvatar01") = DirectoryIcons.analysisMemberArtwork(analysisMember) else {
            return XCTFail("Analysis member choice should resolve its member avatar")
        }
        let analysisAccount = try decoder.decode(AssetChangesContext.Option.self, from: Data("""
            {"id":"a1","name":"Main Bank","type":"bank_account","displayIconKey":"bank","usesTypeIcon":true}
            """.utf8))
        guard case .catalogArtwork("AccountType-bank_account") = DirectoryIcons.analysisAccountArtwork(analysisAccount) else {
            return XCTFail("Analysis account choice should resolve its account type artwork")
        }
        XCTAssertNotNil(DirectoryIcons.assetClassMenuImage("stock", appearance: .light))
        XCTAssertNotNil(DirectoryIcons.activityKindMenuImage("buy", appearance: .light))
        XCTAssertNotNil(DirectoryIcons.institutionTypeMenuImage("bank", appearance: .light))
    }
}
