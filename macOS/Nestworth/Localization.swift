import Foundation
import SwiftUI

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
    case appName, qaName, navigation, activity
    case collapseSidebar, expandSidebar
    case insights, manage, overview, accounts
    case availableFunds, investmentAssets, tasks, ledgerActivity
    case wealthHistory, returnAnalysis, assetChanges, directory
    case maintenance, settings, placeholder, language
    case componentPreview, previewButtons, previewShowAlert, previewReset
    case previewGlassButton, previewDisabled, previewAlertTitle, previewDismiss
    case previewTextInput, previewAccountName, previewAccountPrompt, previewNotes
    case previewNotesPrompt, previewChoices, previewCurrency, previewDate
    case previewPeriod, previewMonthly, previewYearly, previewIncludeClosed
    case languageSystem, languageEnglish, languageSimplified, languageTraditional
    case languageJapanese, appearanceToggle, appearanceSystem, appearanceLight
    case appearanceDark, ledgerUnconfigured, ledgerUnconfiguredDetail, ledgerLoading
    case ledgerEmpty, ledgerEmptyDetail, ledgerOpenError, ledgerOpenDetail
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
    case assetOther, assetPension
    case notAvailableMark
}
