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

    static func artwork(_ key: String) -> EntityIcon.Artwork {
        if let index = bankIndices[key], let tile = atlas?.cropping(to: CGRect(
            x: (index % 16) * 64, y: (index / 16) * 64, width: 64, height: 64
        )) {
            return .brand(Image(decorative: tile, scale: 2))
        }
        if let image = crypto[key] { return .brand(Image(nsImage: image)) }
        return .symbol(symbols[key] ?? "circle.dashed")
    }

    static func name(_ key: String, _ strings: AppLocalization) -> String {
        if let bank = bank(key) { return bank.name }
        if symbols[key] != nil || key.hasPrefix("crypto-logo:") { return strings.directory("icon." + key) }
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
        for id in Array(symbols.keys) + ["crypto-logo:btc", "crypto-logo:eth", "crypto-logo:sol", "crypto-logo:usdc"] {
            result[id] = folded(([id] + languages.map { $0.directory("icon." + id) }).joined(separator: " "))
        }
        for bank in banks {
            result[bank.key] = folded(([bank.name, bank.key] + bank.aliases).joined(separator: " "))
        }
        return result
    }()
}

struct DirectoryIconPicker: View {
    let available: [String]
    let allowBanks: Bool
    let strings: AppLocalization
    @Binding var key: String
    @State private var presented = false
    @State private var banks = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var choices: [String] {
        let needle = DirectoryIcons.folded(query)
        let ids: [String]
        if banks && allowBanks {
            let allowed = Set(available)
            ids = DirectoryIcons.banks.filter { $0.kind == "symbol" && allowed.contains($0.key) }.map(\.key)
        } else {
            ids = available.filter { DirectoryIcons.symbols[$0] != nil || $0.hasPrefix("crypto-logo:") }
        }
        return ids.filter { needle.isEmpty || DirectoryIcons.searchAliases[$0]?.contains(needle) == true }
    }

    var body: some View {
        Button {
            query = ""
            banks = allowBanks && DirectoryIcons.bank(key) != nil
            presented = true
        } label: {
            HStack {
                EntityIcon(artwork: DirectoryIcons.artwork(key))
                Text(DirectoryIcons.name(key, strings))
                Image(systemName: "chevron.up.chevron.down").font(.caption).accessibilityHidden(true)
            }
        }
        .accessibilityLabel(strings.directory("icon"))
        .accessibilityValue(DirectoryIcons.name(key, strings))
        .accessibilityIdentifier("directory-icon")
        .popover(isPresented: $presented) {
            VStack(alignment: .leading, spacing: 10) {
                if allowBanks {
                    GlassSegmentedPicker(title: strings.directory("iconCategory"), selection: $banks,
                                         options: [false, true], accessibilityID: "directory-icon-category") {
                        strings.directory($0 ? "bankLogos" : "genericIcons")
                    }
                    .onChange(of: banks) { query = "" }
                }
                TextField(strings.directory("searchIcons"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($searchFocused)
                    .accessibilityIdentifier("directory-icon-search")
                if choices.isEmpty {
                    Text(strings.directory("noIcons")).foregroundStyle(.secondary)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 90))], alignment: .leading, spacing: 5) {
                            ForEach(choices, id: \.self) { id in
                                Button {
                                    key = id
                                    presented = false
                                } label: {
                                    VStack(spacing: 4) {
                                        EntityIcon(artwork: DirectoryIcons.artwork(id))
                                        Text(DirectoryIcons.name(id, strings)).font(.caption).lineLimit(2)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 54)
                                    .background(id == (DirectoryIcons.bank(key)?.key ?? key) ? Color.accentColor.opacity(0.16) : .clear,
                                                in: RoundedRectangle(cornerRadius: 6))
                                }
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("directory-icon-" + id)
                            }
                        }
                    }
                }
            }
            .padding(12)
            .frame(width: 320, height: 330)
            .onAppear { searchFocused = true }
            .onExitCommand { presented = false }
        }
    }
}
