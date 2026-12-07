import AppKit
import SwiftUI

enum MainPageLayout {
    static let maximumWidth: CGFloat = 1320
    static let inset: CGFloat = 20
    static let compactWidth: CGFloat = 690
    static let factsWidth: CGFloat = 410
}

struct FullWidthDisclosureStyle: DisclosureGroupStyle {
    static let indicatorWidth: CGFloat = 13
    static let indicatorSpacing: CGFloat = 8
    static var labelInset: CGFloat { indicatorWidth + indicatorSpacing }

    var accessibilityID = ""

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            FullWidthDisclosureHeader(isExpanded: configuration.$isExpanded, accessibilityID: accessibilityID) {
                configuration.label
            }
            if configuration.isExpanded {
                VStack(alignment: .leading, spacing: 8) { configuration.content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .disclosureGroupStyle(FullWidthDisclosureStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    func disclosureIdentifier(_ id: String) -> some View {
        disclosureGroupStyle(FullWidthDisclosureStyle(accessibilityID: id))
    }
}

struct FullWidthDisclosureHeader<Label: View>: View {
    @Binding var isExpanded: Bool
    var accessibilityID = ""
    @ViewBuilder let label: () -> Label
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack(spacing: FullWidthDisclosureStyle.indicatorSpacing) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: FullWidthDisclosureStyle.indicatorWidth)
                    .accessibilityHidden(true)
                label()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // The visible button supplies one hit area. Expose the system
        // disclosure role and expanded state for assistive technologies.
        .accessibilityRepresentation {
            DisclosureGroup(isExpanded: $isExpanded) {
                EmptyView()
            } label: {
                label()
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(accessibilityID, isEnabled: !accessibilityID.isEmpty)
            }
            .disclosureGroupStyle(.automatic)
            .disabled(!isEnabled)
        }
    }
}

enum ProductTone {
    case success, warning, loss, neutral
}

struct PageHeader<Actions: View>: View {
    let title: String
    var subtitle: String? = nil
    var artwork: EntityIcon.Artwork? = nil
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                heading.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                actions()
            }
            VStack(alignment: .leading, spacing: 8) {
                heading
                actions()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                if let artwork {
                    EntityIcon(artwork: artwork)
                }
                Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            }
            if let subtitle {
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

struct DetailFactRow<Value: View>: View {
    let label: String
    @ViewBuilder var value: () -> Value

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label).fixedSize()
                Spacer(minLength: 0)
                value().fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(label).foregroundStyle(.secondary)
                value()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SectionPanel<Content: View>: View {
    @Environment(\.themePalette) private var palette
    @ViewBuilder var content: () -> Content

    var body: some View {
        let panel = RoundedRectangle(cornerRadius: 15)
        content()
            .padding(19)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.panelSurface, in: panel)
            .accessibilityElement(children: .contain)
            .overlay {
                if palette.increasedContrast {
                    panel.strokeBorder(.secondary)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

struct StatusBadge: View {
    let label: String
    let symbol: String
    let tone: ProductTone
    @Environment(\.themePalette) private var palette

    var body: some View {
        Label(label, systemImage: symbol)
            .foregroundStyle(palette.textTone(tone))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
    }
}

struct ProductStateView<Actions: View>: View {
    let title: String
    let symbol: String
    let detail: String
    var titleID: String? = nil
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityIdentifier(titleID ?? "")
        } description: {
            Text(detail)
        } actions: {
            actions()
        }
    }
}

struct CurrencyBadge: View {
    let code: String
    var size: CGFloat = 20

    private static let artworkCodes: Set<String> = ["AUD", "CHF", "CNY", "EUR", "GBP", "HKD", "JPY", "KRW", "SGD", "TWD", "USD"]
    private static let generic = "CurrencyGeneric"

    static func spokenLabel(_ code: String, locale: Locale) -> String {
        guard let name = locale.localizedString(forCurrencyCode: code), name != code else { return code }
        return "\(name), \(code)"
    }

    fileprivate static func artworkName(for code: String) -> String {
        let artworkCode = code.uppercased()
        let assetName = Self.artworkCodes.contains(artworkCode) ? "Currency" + artworkCode : Self.generic
        return NSImage(named: NSImage.Name(assetName)) == nil ? Self.generic : assetName
    }

    var body: some View {
        EntityIcon(artwork: .currency(code), size: size)
    }
}

struct CurrencyCodeLabel: View {
    let code: String
    let locale: Locale

    var body: some View {
        HStack(spacing: 5) {
            CurrencyBadge(code: code)
            Text(verbatim: code).fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CurrencyBadge.spokenLabel(code, locale: locale))
    }
}

struct EntityIcon: View {
    enum Artwork {
        case brand(Image, background: Color = .clear)
        case institutionTile(Image)
        case symbol(String, tint: Color = .secondary)
        case emoji(String)
        case initials(String)
        case currency(String)
        case memberAvatar(String)
        case catalogArtwork(String)
    }

    let artwork: Artwork
    var size: CGFloat = 26
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            switch artwork {
            case let .brand(image, background):
                background
                image.resizable().scaledToFit().padding(size * 0.10)
            case let .institutionTile(image):
                image.resizable().scaledToFill()
            case let .symbol(name, tint):
                tint.opacity(scheme == .dark ? 0.24 : 0.16)
                Image(systemName: name)
                    .font(.system(size: size * 0.53, weight: .medium))
                    .foregroundStyle(contrast == .increased ? Color.primary : tint)
            case let .emoji(value):
                Rectangle().fill(.quaternary)
                Text(value)
            case let .initials(value):
                Rectangle().fill(.quaternary)
                Text(String(value.prefix(2))).font(.caption.weight(.semibold))
            case let .currency(code):
                Image(CurrencyBadge.artworkName(for: code)).resizable().scaledToFill()
            case let .memberAvatar(name), let .catalogArtwork(name):
                Image(name).renderingMode(.original).resizable().scaledToFill()
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size / 3))
        .accessibilityHidden(true)
    }

    static func menuImage(artwork: Artwork, appearance: ColorScheme) -> NSImage? {
        let renderer = ImageRenderer(content: EntityIcon(artwork: artwork, size: 16).environment(\.colorScheme, appearance))
        renderer.scale = 2
        let image = renderer.nsImage
        image?.isTemplate = false
        return image
    }
}
