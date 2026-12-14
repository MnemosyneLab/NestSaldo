import Foundation
import SwiftUI

func instrumentDisplayName(shortName: String?, fullName: String?, symbol: String?, providerSymbol: String? = nil) -> String? {
    let whitespace = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))
    return [shortName, fullName, symbol, providerSymbol].lazy.compactMap { value -> String? in
        guard let value = value?.trimmingCharacters(in: whitespace), !value.isEmpty else { return nil }
        return value
    }.first
}

func disambiguatedAccountName(_ name: String, institution: String?, group: String? = nil, hasDuplicateName: Bool) -> String {
    guard hasDuplicateName else { return name }
    if let institution = institution?.trimmingCharacters(in: .whitespacesAndNewlines), !institution.isEmpty {
        return name + " · " + institution
    }
    if let group = group?.trimmingCharacters(in: .whitespacesAndNewlines), !group.isEmpty {
        return name + " · " + group
    }
    return name
}

enum AppLanguage: String, CaseIterable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-CN"
    case traditionalChinese = "zh-TW"
    case japanese = "ja"

    static func resolve(_ preference: Self, systemLocale: String) -> Self {
        guard preference == .system else { return preference }
        let identifier = systemLocale.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let languageTag = identifier.split(whereSeparator: { $0 == "." || $0 == "@" }).first ?? ""
        let parts = languageTag.split(whereSeparator: { $0 == "-" || $0 == "_" })
        switch parts.first {
        case "ja": return .japanese
        case "zh":
            for part in parts.dropFirst() {
                if part == "hant" { return .traditionalChinese }
                if part == "hans" { return .simplifiedChinese }
            }
            return parts.contains { ["tw", "hk", "mo"].contains($0) } ? .traditionalChinese : .simplifiedChinese
        default: return .english
        }
    }

    var menuKey: AppText {
        switch self {
        case .system: .languageSystem
        case .english: .languageEnglish
        case .simplifiedChinese: .languageSimplified
        case .traditionalChinese: .languageTraditional
        case .japanese: .languageJapanese
        }
    }

    var resourceCode: String {
        switch self {
        case .simplifiedChinese: "zh-Hans"
        case .traditionalChinese: "zh-Hant"
        case .system, .english: "en"
        case .japanese: "ja"
        }
    }
}

enum AppAppearance: String, CaseIterable {
    case system, light, dark

    var next: Self {
        switch self {
        case .system: .light
        case .light: .dark
        case .dark: .system
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var symbol: String {
        switch self {
        case .system: "display"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }

    var menuKey: AppText {
        switch self {
        case .system: .appearanceSystem
        case .light: .appearanceLight
        case .dark: .appearanceDark
        }
    }
}

// Each window resolves its preferred language without changing global Bundle state.
struct AppLocalization {
    let locale: Locale
    private let bundle: Bundle?
    private(set) var decimalSeparator = "."
    private(set) var groupingSeparator = ","
    private var dateFormat = "iso"
    private static let civilDayParser = civilFormatter(locale: Locale(identifier: "en_US_POSIX"), pattern: "yyyy-MM-dd")
    private var civilDayDisplay: DateFormatter?
    private var timeFormat = "24h"
    private var timeZone = TimeZone.gmt

    func withFormat(decimal: String, grouping: String, date: String, time: String) -> Self {
        var result = self
        result.decimalSeparator = decimal
        result.groupingSeparator = grouping == "space" ? " " : grouping == "none" ? "" : grouping
        if date != result.dateFormat {
            result.dateFormat = date
            result.civilDayDisplay = date == "iso" ? nil : Self.civilFormatter(locale: locale, pattern: result.datePattern)
        }
        result.timeFormat = time
        return result
    }

    private var datePattern: String {
        switch dateFormat {
        case "day-first": "dd/MM/yyyy"
        case "month-first": "MM/dd/yyyy"
        case "localized": locale.language.languageCode?.identifier == "en" ? "MMM d, yyyy" : "yyyy年M月d日"
        default: "yyyy-MM-dd"
        }
    }

    func civilDate(_ iso: String) -> String {
        guard let civilDayDisplay, let day = Self.civilDayParser.date(from: iso) else { return iso }
        return civilDayDisplay.string(from: day)
    }

    // Civil labels are independent of the ledger time zone. Configure each formatter
    // once and never mutate it while other views can be using the same instance.
    private static func civilFormatter(locale: Locale, pattern: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .gmt
        formatter.dateFormat = pattern
        return formatter
    }

    func civilDateInputLabel(_ input: String) -> String? {
        LedgerCalendar.civilInputLabel(input, locale: locale, pattern: datePattern)
    }

    func accountDate(_ value: String) -> String {
        accountInstant(value).map(self.timestamp) ?? civilDate(value)
    }

    func accountTime(_ value: String) -> String {
        guard let date = accountInstant(value) else { return "" }
        return timestampFormatter(pattern: clockPattern(.minute)).string(from: date)
    }

    private func accountInstant(_ value: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }

    func withTimeZone(_ zone: TimeZone) -> Self {
        var result = self
        result.timeZone = zone
        return result
    }

    func historyTime(_ instant: String, timezone zone: String) -> String {
        guard let timeZone = TimeZone(identifier: zone) else { return instant }
        return withTimeZone(timeZone).accountDate(instant)
    }

    var usesTwelveHourClock: Bool { timeFormat == "12h" }

    var clockPeriods: (morning: String, afternoon: String) {
        let formatter = DateFormatter()
        formatter.locale = locale
        return (formatter.amSymbol, formatter.pmSymbol)
    }

    func timestamp(_ value: Date) -> String {
        timestamp(value, precision: .minute)
    }

    func timestamp(_ value: Date, precision: LedgerTimePrecision) -> String {
        timestampFormatter(pattern: datePattern + " " + clockPattern(precision)).string(from: value)
    }

    private func clockPattern(_ precision: LedgerTimePrecision) -> String {
        let seconds = precision == .second ? ":ss" : ""
        return usesTwelveHourClock ? "h:mm\(seconds) a" : "HH:mm\(seconds)"
    }

    private func timestampFormatter(pattern: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = pattern
        return formatter
    }


    init(_ language: AppLanguage, resources: Bundle = .main) {
        let code = language.resourceCode
        locale = Locale(identifier: code)
        bundle = resources.resourceURL.flatMap {
            Bundle(url: $0.appendingPathComponent("\(code).lproj", isDirectory: true))
        }
    }

    func text(_ key: AppText, _ arguments: String...) -> String {
        localized(key.rawValue, arguments)
    }

    func catalog(_ key: String, _ arguments: String...) -> String {
        localized(key, arguments)
    }

    func account(_ key: String, _ arguments: String...) -> String {
        localized("catalog.account." + key, arguments)
    }

    private func localized(_ key: String, _ arguments: [String]) -> String {
        let template = bundle?.localizedString(forKey: key, value: nil, table: nil) ?? key
        guard !arguments.isEmpty else { return template }
        return String(format: template, locale: locale, arguments: arguments)
    }

    func count(_ count: Int) -> String {
        count.formatted(.number.locale(locale))
    }
}


enum AppText: String, CaseIterable {
    case appName, aboutApp, navigation, activity
    case collapseSidebar, expandSidebar
    case insights, analysis, manage, overview, accounts
    case investmentAssets, tasks, ledgerActivity
    case wealthReports, wealthHistory, returnAnalysis, assetChanges, directory
    case maintenance, settings, placeholder, language
    case previewDismiss
    case previewAccountName, previewAccountPrompt
    case previewCurrency, previewDate
    case previewPeriod
    case languageSystem, languageEnglish, languageSimplified, languageTraditional
    case languageJapanese, appearanceToggle, appearanceSystem, appearanceLight
    case appearanceDark, ledgerUnconfigured, ledgerUnconfiguredDetail, ledgerLoading
    case ledgerEmpty, ledgerEmptyDetail, ledgerOpenError, ledgerOpenDetail
    case ledgerInUse, ledgerInUseDetail, ledgerCloseError, ledgerCloseDetail
    case onboardingWelcome, onboardingWelcomeDetail, onboardingCreate
    case onboardingRestore, onboardingCreateDetail, onboardingHousehold
    case onboardingFirstMember, onboardingCurrency, onboardingSearchCurrency
    case onboardingChooseCurrency, onboardingBack, onboardingCreating
    case onboardingOptions, onboardingAdditionalMember, onboardingAddMember
    case onboardingRemoveMember, onboardingHistoryDate, onboardingChooseStartDate, onboardingUseToday
    case onboardingHistoryHelp, onboardingHistoryFuture, onboardingHouseholdRequired, onboardingMemberRequired
    case onboardingNameTooLong, onboardingInvalidDate, onboardingCreateError
    case onboardingRestoreConsequence, onboardingRestoreAck, onboardingInstallBackup
    case onboardingReopenTitle, onboardingReopen
    case onboardingFeaturePrivate, onboardingFeatureMultiCurrency, onboardingFeatureExact
    case onboardingSetup, onboardingHouseholdExample, onboardingMemberExample
    case preferencesError, preferencesErrorDetail, abiError, abiErrorDetail
    case overviewError, overviewErrorDetail, retry, netWorth
    case assets, liabilities, knownAmount, unavailable
    case provisional, complete, partial, completeness
    case needsVerification, missingValue, missingValues, valuationDate
    case priceDate, fxDate, dateRange, labeledValue
    case trend, trendWindow, chartDate, chartSegment
    case trendCurrency, trendGaps, trendDaily, trendEmpty
    case composition, compositionEmpty, zeroValue, zeroValues
    case missingAssetValue, missingAssetValues, joinedDetails, genericAccount
    case unassignedInstitution, priceMissing, fxMissing, balanceMissing
    case valuationMissing, tinyAmount, assetCash, assetStock
    case assetETF, assetFund, assetBond, assetBankProduct
    case assetMetal, assetCrypto, assetProperty, assetVehicle
    case assetReceivable, assetUnclassified, assetInsurance, assetCollectible
    case assetOther, assetPension, assetCreditCard
    case notAvailableMark
}


extension AppLocalization {
    enum ReviewAction: String {
        case title, preview, edit, confirm, retryConfirm
    }

    func reviewAction(_ action: ReviewAction) -> String {
        catalog("catalog.shared.review." + action.rawValue)
    }
}
