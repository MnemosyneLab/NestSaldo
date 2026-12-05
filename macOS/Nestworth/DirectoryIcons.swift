import AppKit
import SwiftUI

extension AppLocalization {
    func directory(_ key: String) -> String { catalog("catalog.directory." + key) }
    func directory(_ key: String, _ value: String) -> String { catalog("catalog.directory." + key, value) }
}

// The image order and aliases match the source catalog. Only symbol variants
// are selectable. Other stored keys can still render their original artwork.
@MainActor
enum DirectoryIcons {
    enum Kind {
        case directory(DirectoryKind, id: String?)
        case account(type: String, institutionID: String? = nil)
        case instrument(id: String?)

        var allowsMemberAvatars: Bool {
            if case .directory(.member, _) = self { return true }
            return false
        }

        var fallback: String {
            switch self {
            case let .directory(kind, _): kind.defaultIcon
            case .account: "account"
            case .instrument: "investment"
            }
        }

        var tint: Color {
            switch self {
            case let .directory(_, id):
                // Match the stable category assignment used by the Wails directory.
                return Self.tint(for: id, colors: [.blue, .green, .red, .yellow, .purple, .orange, .pink, .teal])
            case let .account(type, institutionID):
                if let institutionID, !institutionID.isEmpty {
                    return Kind.directory(.institution, id: institutionID).tint
                }
                switch type {
                case "bank_account": return .blue
                case "cash_on_hand", "property", "pension": return .green
                case "credit_card": return .red
                case "vehicle", "receivable": return .yellow
                case "brokerage", "investment_account": return .purple
                case "crypto_exchange": return .orange
                case "loan", "collectible": return .pink
                default: return .teal
                }
            case let .instrument(id):
                // Instrument IDs keep the tint stable across views, edits, and list ordering.
                return Self.tint(for: id, colors: [.blue, .purple, .teal, .orange, .indigo, .pink, .green, .cyan])
            }
        }

        private static func tint(for id: String?, colors: [Color]) -> Color {
            guard let id else { return .accentColor }
            let hash = id.utf16.reduce(UInt32(0)) { $0 &* 31 &+ UInt32($1) }
            return colors[Int(hash % UInt32(colors.count))]
        }
    }

    struct Bank: Decodable {
        let key: String
        let kind: String
        let name: String
        let aliases: [String]
        let legacyKeys: [String]
    }

    private struct BankCatalog: Decodable { let presentations: [Bank] }
    private static func resource(_ name: String, _ ext: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "DirectoryArtwork")
    }
    static let banks: [Bank] = {
        guard let url = resource("bank-catalog", "json"), let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(BankCatalog.self, from: data) else { return [] }
        return catalog.presentations
    }()
    private static let bankIndices: [String: Int] = {
        var result: [String: Int] = [:]
        for (index, bank) in banks.enumerated() {
            for key in [bank.key] + bank.legacyKeys { result[key] = index }
        }
        return result
    }()
    private static let atlas: CGImage? = {
        guard let url = resource("bank-atlas", "png"), let file = CGImageSourceCreateWithURL(url as CFURL, nil)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(file, 0, nil)
    }()
    private static let crypto: [String: NSImage] = {
        var result: [String: NSImage] = [:]
        for name in ["btc", "eth", "sol", "usdc"] {
            if let url = resource(name, "png") { result["crypto-logo:" + name] = NSImage(contentsOf: url) }
        }
        return result
    }()
    static func bank(_ key: String) -> Bank? { bankIndices[key].map { banks[$0] } }
    static func hasCryptoArtwork(_ key: String) -> Bool { crypto[key] != nil }

    static let memberAvatars = Dictionary(uniqueKeysWithValues: (1...24).map { number in
        let suffix = String(format: "%02d", number)
        return ("member-avatar-" + suffix, (asset: "MemberAvatar" + suffix, number: number))
    })

    static func artwork(_ key: String, kind: Kind) -> EntityIcon.Artwork {
        if kind.allowsMemberAvatars, let avatar = memberAvatars[key] {
            return .memberAvatar(avatar.asset)
        }
        if let index = bankIndices[key], let tile = atlas?.cropping(to: CGRect(
            x: (index % 16) * 64, y: (index / 16) * 64, width: 64, height: 64
        )) {
            return .brand(Image(decorative: tile, scale: 2), background: .white)
        }
        if let image = crypto[key] { return .brand(Image(nsImage: image)) }
        return .symbol(symbols[key] ?? symbols[kind.fallback] ?? "circle.dashed", tint: kind.tint)
    }

    static func institutionArtwork(_ key: String, id: String?, automaticType: String?) -> EntityIcon.Artwork {
        if let automaticType, let icon = catalogArtwork("InstitutionType-" + automaticType) {
            return icon
        }
        return artwork(key, kind: .directory(.institution, id: id))
    }

    static func directoryArtwork(_ entry: DirectoryEntry, kind: DirectoryKind) -> EntityIcon.Artwork {
        if kind == .institution {
            return institutionArtwork(entry.iconKey, id: entry.id, automaticType: entry.automaticInstitutionIconType)
        }
        return artwork(entry.iconKey, kind: .directory(kind, id: entry.id))
    }

    static func institutionOptionArtwork(_ id: String?, in entries: [DirectoryEntry]) -> EntityIcon.Artwork? {
        guard let entry = entries.first(where: { $0.id == id && $0.institutionType != nil }) else { return nil }
        return directoryArtwork(entry, kind: .institution)
    }

    static func accountArtwork(_ key: String, type: String, institutionID: String? = nil,
                               institutionIconType: String? = nil, usesTypeIcon: Bool) -> EntityIcon.Artwork {
        if let institutionIconType {
            return institutionArtwork(key, id: institutionID, automaticType: institutionIconType)
        }
        if usesTypeIcon, let icon = catalogArtwork("AccountType-" + type) {
            return icon
        }
        return artwork(key, kind: .account(type: type, institutionID: institutionID))
    }

    static let assetClassAssets = [
        "stock": "AssetType-stock",
        "etf": "AssetType-etf",
        "mutual_fund": "AssetType-mutual_fund",
        "bond": "AssetType-bond",
        "bank_investment_product": "AssetType-bank_investment_product",
        "precious_metal": "AssetType-precious_metal",
        "crypto": "AssetType-crypto",
        "cash": "AccountType-cash_on_hand",
        "pension": "AccountType-pension",
        "insurance": "AccountType-insurance_policy",
        "property": "AccountType-property",
        "vehicle": "AccountType-vehicle",
        "collectible": "AccountType-collectible",
        "receivable": "AccountType-receivable",
        "unclassified_investment": "AssetType-unclassified_investment",
        "other_asset": "AccountType-other",
        "credit_card": "AccountType-credit_card",
        "loan": "AccountType-loan",
        "other_liability": "AssetType-other_liability",
    ]

    static let instrumentTypeAssets = [
        "stock": "AssetType-stock",
        "etf": "AssetType-etf",
        "mutual_fund": "AssetType-mutual_fund",
        "bond": "AssetType-bond",
        "bank_investment_product": "AssetType-bank_investment_product",
        "precious_metal": "AssetType-precious_metal",
        "crypto": "AssetType-crypto",
        "other": "AssetType-instrument_other",
    ]

    static func assetClassArtwork(_ key: String) -> EntityIcon.Artwork {
        // Holdings of type "other" are displayed as the Other Assets category.
        catalogArtwork(assetClassAssets[key == "other" ? "other_asset" : key]) ?? .symbol("square.grid.2x2")
    }

    static func instrumentTypeArtwork(_ type: String) -> EntityIcon.Artwork {
        catalogArtwork(instrumentTypeAssets[type]) ?? .symbol("chart.bar")
    }

    static func instrumentArtwork(_ key: String, type: String, id: String, usesTypeIcon: Bool?) -> EntityIcon.Artwork {
        if usesTypeIcon == true || key.isEmpty, let icon = catalogArtwork(instrumentTypeAssets[type]) {
            return icon
        }
        return artwork(key, kind: .instrument(id: id))
    }

    static func instrumentTypeMenuImage(_ type: String, appearance: ColorScheme) -> NSImage? {
        guard !type.isEmpty else { return nil }
        return EntityIcon.menuImage(artwork: instrumentTypeArtwork(type), appearance: appearance)
    }

    private static func catalogArtwork(_ name: String?) -> EntityIcon.Artwork? {
        guard let name, NSImage(named: NSImage.Name(name)) != nil else { return nil }
        return .catalogArtwork(name)
    }

    static func currencyArtwork(_ code: String) -> EntityIcon.Artwork {
        .currency(code)
    }

    static func name(_ key: String, _ strings: AppLocalization) -> String {
        if let avatar = memberAvatars[key] { return strings.directory("avatarName", strings.count(avatar.number)) }
        if let bank = bank(key) { return bank.name }
        if symbols[key] != nil || crypto[key] != nil { return strings.directory("icon." + key) }
        return strings.directory("icon")
    }

    static let symbols = [
        "account": "person.crop.rectangle", "wallet": "wallet.bifold", "wallet-cards": "wallet.pass",
        "cash": "banknote", "coins": "centsign.circle", "money": "banknote.fill", "card": "creditcard",
        "receipt": "receipt", "banknote-up": "arrow.down.left.circle", "term-deposit": "clock.badge.checkmark",
        "bank": "building.columns", "bank-branch": "building.columns.fill", "building": "building.2",
        "vault": "lock.square", "storage": "externaldrive", "brokerage": "chart.line.uptrend.xyaxis",
        "brokerage-cash": "banknote", "investment": "chart.bar", "stock": "chart.line.uptrend.xyaxis.circle",
        "market": "chart.xyaxis.line", "chart": "chart.bar.xaxis", "trending-up": "arrow.up.right",
        "percent": "percent", "badge-percent": "seal", "circle-percent": "percent",
        "fund": "square.3.layers.3d", "bond": "doc.text", "car": "car", "gem": "diamond",
        "property": "house.fill", "home": "house", "land": "map", "commercial-property": "building",
        "collectible": "trophy", "credit-card": "creditcard.fill", "banknote-down": "arrow.up.right.circle",
        "liability": "minus.circle", "receivable": "arrow.down.left", "lending": "arrow.left.arrow.right",
        "retirement": "beach.umbrella", "pension": "clock.arrow.circlepath", "savings": "tray.and.arrow.down",
        "insurance": "umbrella", "shield": "shield", "shield-plus": "cross.case", "goal": "target",
        "armchair": "chair.lounge", "circle-check": "checkmark.circle", "bitcoin": "bitcoinsign.circle",
        "digital-asset": "square.dashed", "currency": "dollarsign.arrow.circlepath", "dollar": "dollarsign",
        "badge-dollar": "dollarsign.square", "circle-dollar": "dollarsign.circle", "euro": "eurosign",
        "badge-euro": "eurosign.square", "yen": "yensign", "badge-yen": "yensign.square",
        "badge-pound": "sterlingsign.square", "badge-rupee": "indianrupeesign.square",
        "badge-ruble": "rublesign.square", "badge-franc": "francsign.square", "calendar": "calendar",
        "calendar-clock": "calendar.badge.clock", "user": "person", "landmark": "building.columns",
        "pie-chart": "chart.pie", "folder": "folder", "document": "doc.text", "file": "doc",
        "search": "magnifyingglass", "settings": "gearshape", "warning": "exclamationmark.triangle",
        "info": "info.circle", "download": "arrow.down.to.line", "upload": "arrow.up.to.line",
        "visibility": "eye", "mail": "envelope", "camera": "camera", "computer": "desktopcomputer",
        "grid": "square.grid.2x2", "list": "list.bullet", "history": "clock.arrow.circlepath",
    ]

    static func folded(_ value: String) -> String {
        value.precomposedStringWithCompatibilityMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
    }

    static let searchAliases: [String: String] = {
        let languages = AppLanguage.allCases.filter { $0 != .system }.map { AppLocalization($0) }
        var result: [String: String] = [:]
        for id in Array(symbols.keys) + Array(crypto.keys) {
            result[id] = folded(([id] + languages.map { $0.directory("icon." + id) }).joined(separator: " "))
        }
        for bank in banks {
            result[bank.key] = folded(([bank.name, bank.key] + bank.aliases + bank.legacyKeys).joined(separator: " "))
        }
        return result
    }()
}

struct AccountTypeIcon: View {
    let type: String
    var size: CGFloat = 20

    var body: some View {
        EntityIcon(artwork: DirectoryIcons.accountArtwork("", type: type, usesTypeIcon: true), size: size)
    }

    static func menuImage(_ type: String, appearance: ColorScheme) -> NSImage? {
        EntityIcon.menuImage(artwork: DirectoryIcons.accountArtwork("", type: type, usesTypeIcon: true), appearance: appearance)
    }
}

private enum DirectoryIconCategory: String {
    case symbols = "genericIcons"
    case banks = "bankLogos"
    case avatars = "memberAvatars"
}

struct DirectoryIconPicker: View {
    let available: [String]
    let allowBanks: Bool
    let kind: DirectoryIcons.Kind
    var inheritedKey: String? = nil
    var inheritedArtwork: EntityIcon.Artwork? = nil
    let strings: AppLocalization
    @Binding var key: String
    @Environment(\.fillsFormControlColumn) private var fillsColumn
    @State private var presentation: Presentation?

    private struct Presentation: Identifiable {
        let id = UUID()
        let category: DirectoryIconCategory
    }

    private var categories: [DirectoryIconCategory] {
        if allowBanks { return [.symbols, .banks] }
        if kind.allowsMemberAvatars, available.contains(where: { DirectoryIcons.memberAvatars[$0] != nil }) {
            return [.symbols, .avatars]
        }
        return [.symbols]
    }
    private var displayKey: String { key.isEmpty ? inheritedKey ?? kind.fallback : key }
    private var automaticArtwork: EntityIcon.Artwork? {
        inheritedArtwork ?? inheritedKey.map { DirectoryIcons.artwork($0, kind: kind) }
    }
    private var displayName: String {
        if key.isEmpty, automaticArtwork != nil { return strings.directory("automaticIcon") }
        return DirectoryIcons.name(displayKey, strings)
    }

    var body: some View {
        Button {
            let category: DirectoryIconCategory
            if categories.contains(.avatars), DirectoryIcons.memberAvatars[displayKey] != nil {
                category = .avatars
            } else if allowBanks, DirectoryIcons.bank(displayKey) != nil {
                category = .banks
            } else {
                category = .symbols
            }
            presentation = Presentation(category: category)
        } label: {
            HStack {
                EntityIcon(artwork: (key.isEmpty ? automaticArtwork : nil) ?? DirectoryIcons.artwork(displayKey, kind: kind))
                Text(displayName).lineLimit(1)
                if fillsColumn { Spacer(minLength: 0) }
                Image(systemName: "chevron.up.chevron.down").font(.caption).accessibilityHidden(true)
            }
        }
        .accessibilityLabel(strings.directory("icon"))
        .accessibilityValue(displayName)
        .accessibilityIdentifier("directory-icon")
        .popover(item: $presentation, arrowEdge: .bottom) { item in
            DirectoryIconChoices(available: available, categories: categories, kind: kind, inheritedArtwork: automaticArtwork,
                                 strings: strings, key: key, category: item.category,
                                 cancel: { presentation = nil }) { choice in
                key = choice
                presentation = nil
            }
        }
    }
}

private struct DirectoryIconChoices: View {
    let available: [String]
    let categories: [DirectoryIconCategory]
    let kind: DirectoryIcons.Kind
    let inheritedArtwork: EntityIcon.Artwork?
    let strings: AppLocalization
    let key: String
    @State var category: DirectoryIconCategory
    let cancel: () -> Void
    let choose: (String) -> Void
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var selectedKey: String { DirectoryIcons.bank(key)?.key ?? key }
    private var choices: [String] {
        let needle = DirectoryIcons.folded(query)
        let ids: [String]
        switch category {
        case .banks:
            let allowed = Set(available)
            ids = DirectoryIcons.banks.filter { $0.kind == "symbol" && allowed.contains($0.key) }.map(\.key)
        case .symbols:
            ids = available.filter { DirectoryIcons.symbols[$0] != nil || DirectoryIcons.hasCryptoArtwork($0) }
        case .avatars:
            return available.filter { id in
                guard DirectoryIcons.memberAvatars[id] != nil else { return false }
                return needle.isEmpty || DirectoryIcons.folded(id).contains(needle)
                    || DirectoryIcons.folded(DirectoryIcons.name(id, strings)).contains(needle)
            }
        }
        return ids.filter { needle.isEmpty || DirectoryIcons.searchAliases[$0]?.contains(needle) == true }
    }

    var body: some View {
        let visibleChoices = choices
        VStack(alignment: .leading, spacing: 10) {
            if categories.count > 1 {
                GlassSegmentedPicker(title: strings.directory("iconCategory"), selection: $category,
                                     options: categories, accessibilityID: "directory-icon-category") {
                    strings.directory($0.rawValue)
                }
            }
            TextField(strings.directory("searchIcons"), text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .accessibilityIdentifier("directory-icon-search")
            if let inheritedArtwork {
                Button {
                    choose("")
                } label: {
                    HStack {
                        EntityIcon(artwork: inheritedArtwork)
                        Text(strings.directory("automaticIcon"))
                        Spacer()
                        if key.isEmpty { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }
                }
                .accessibilityAddTraits(key.isEmpty ? .isSelected : [])
                .accessibilityIdentifier("directory-icon-automatic")
            }
            if visibleChoices.isEmpty {
                Text(strings.directory("noIcons")).foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 90))], alignment: .leading, spacing: 5) {
                        ForEach(visibleChoices, id: \.self) { id in
                            Button {
                                choose(id)
                            } label: {
                                VStack(spacing: 4) {
                                    EntityIcon(artwork: DirectoryIcons.artwork(id, kind: kind))
                                    Text(DirectoryIcons.name(id, strings)).font(.caption).lineLimit(2)
                                }
                                .frame(maxWidth: .infinity, minHeight: 54)
                                .background(id == selectedKey ? Color.accentColor.opacity(0.16) : .clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(.rect)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityAddTraits(id == selectedKey ? .isSelected : [])
                            .accessibilityIdentifier("directory-icon-" + id)
                        }
                    }
                }
                .id(category)
            }
        }
        .padding(12)
        .frame(width: 320, height: 330)
        .defaultFocus($searchFocused, true)
        .onExitCommand(perform: cancel)
    }
}
