import AppKit
import SwiftUI

enum MainPageLayout {
    static func gutter(for workspaceWidth: CGFloat) -> CGFloat {
        max(0, workspaceWidth - maximumWidth) / 2
    }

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
    var showsHover = true
    @ViewBuilder let label: () -> Label
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack(spacing: FullWidthDisclosureStyle.indicatorSpacing) {
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: FullWidthDisclosureStyle.indicatorWidth)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0), value: isExpanded)
                    .accessibilityHidden(true)
                label()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .interactiveRow(cornerRadius: 7, enabled: showsHover)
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

struct SemanticBanner: View {
    let message: String
    var detail: String? = nil
    let tone: ProductTone
    let symbol: String
    var actionTitle: String? = nil
    var actionSymbol: String? = "arrow.clockwise"
    var actionID: String? = nil
    var action: (() -> Void)? = nil
    @Environment(\.themePalette) private var palette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ViewThatFits(in: .horizontal) {
            HStack(alignment: detail == nil ? .firstTextBaseline : .center, spacing: 12) {
                heading
                    .frame(maxWidth: .infinity, alignment: .leading)
                button
            }
            VStack(alignment: .leading, spacing: 8) {
                heading
                button
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(palette.pillBackground(tone), in: shape)
        .overlay {
            shape.strokeBorder(palette.pillBorder(tone), lineWidth: palette.increasedContrast ? 1 : 0.75)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(message, systemImage: symbol)
                .font(.callout.weight(.medium))
                .foregroundStyle(palette.textTone(tone))
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var button: some View {
        if let actionTitle, let action {
            Group {
                if let actionSymbol {
                    Button(actionTitle, systemImage: actionSymbol, action: action)
                } else {
                    Button(actionTitle, action: action)
                }
            }
            .fixedSize()
            .accessibilityIdentifier(actionID ?? "", isEnabled: actionID != nil)
        }
    }
}

struct InlineErrorBanner: View {
    let message: String
    var detail: String? = nil
    var retryTitle: String? = nil
    var retryID: String? = nil
    var retry: (() -> Void)? = nil

    var body: some View {
        SemanticBanner(message: message, detail: detail, tone: .loss, symbol: "exclamationmark.circle",
                       actionTitle: retryTitle, actionID: retryID, action: retry)
    }
}

struct PanelEmptyState: View {
    let title: String
    let symbol: String
    var detail: String? = nil
    var minHeight: CGFloat = 96

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: symbol).font(.title3).accessibilityHidden(true)
            Text(title).font(.callout.weight(.medium))
            if let detail { Text(detail).font(.caption) }
        }
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: minHeight)
    }
}

struct PanelLoadingState: View {
    let title: String
    var minHeight: CGFloat = 120

    var body: some View {
        ProgressView(title)
            .controlSize(.small)
            .frame(maxWidth: .infinity, minHeight: minHeight)
    }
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
        VStack(alignment: .leading, spacing: 2) {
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

enum SectionPanelStyle {
    case standard, prominent, inset
}

struct SectionPanel<Content: View>: View {
    var style: SectionPanelStyle = .standard
    var fillHeight = false
    @Environment(\.themePalette) private var palette
    @ViewBuilder var content: () -> Content

    var body: some View {
        let radius: CGFloat = switch style {
        case .standard: 14
        case .prominent: 16
        case .inset: 10
        }
        let padding: CGFloat = switch style {
        case .standard: 16
        case .prominent: 18
        case .inset: 12
        }
        let shadowRadius: CGFloat = switch style {
        case .standard: 6
        case .prominent: 10
        case .inset: 0
        }
        let shadowY: CGFloat = switch style {
        case .standard: 2
        case .prominent: 3
        case .inset: 0
        }
        let fill = style == .inset ? palette.insetSurface : palette.panelSurface
        let panel = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
            .background(fill, in: panel)
            .shadow(color: style == .inset ? .clear : palette.panelShadow, radius: shadowRadius, x: 0, y: shadowY)
            .accessibilityElement(children: .contain)
            .overlay {
                panel.strokeBorder(palette.increasedContrast ? Color.secondary : palette.panelBorder,
                                   lineWidth: palette.increasedContrast ? 1 : 0.5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

/// Card container with a tinted header band and crisp divider for grouped lists.
struct GroupedSectionCard<Header: View, Content: View>: View {
    @Environment(\.themePalette) private var palette
    @ViewBuilder var header: () -> Header
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            header()
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.insetSurface)
            Rectangle()
                .fill(palette.panelBorder)
                .frame(height: palette.increasedContrast ? 1 : 0.5)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(palette.panelSurface, in: shape)
        .clipShape(shape)
        .shadow(color: palette.panelShadow, radius: 5, x: 0, y: 2)
        .overlay {
            shape.strokeBorder(palette.increasedContrast ? Color.secondary : palette.panelBorder,
                               lineWidth: palette.increasedContrast ? 1 : 0.5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
    }
}

struct StatusBadge: View {
    enum Style { case pill, inline }

    let label: String
    let symbol: String
    let tone: ProductTone
    var style: Style = .pill
    @Environment(\.themePalette) private var palette

    var body: some View {
        let content = Label(label, systemImage: symbol)
            .foregroundStyle(palette.textTone(tone))
        Group {
            switch style {
            case .pill:
                let badge = RoundedRectangle(cornerRadius: 7, style: .continuous)
                content
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(palette.pillBackground(tone), in: badge)
                    .overlay {
                        badge.strokeBorder(palette.pillBorder(tone), lineWidth: palette.increasedContrast ? 1 : 0.5)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
            case .inline:
                content
            }
        }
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
        .frame(maxWidth: .infinity)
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

extension Notification.Name {
    static let nestsaldoFocusSearch = Notification.Name("com.mnemosynelab.nestsaldo.focusSearch")
}

struct InlineSearchField: View {
    let placeholder: String
    @Binding var text: String
    var clearLabel: String
    var accessibilityID: String
    @Environment(\.themePalette) private var palette
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .accessibilityIdentifier(accessibilityID)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(clearLabel)
                .accessibilityIdentifier(accessibilityID + "-clear")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6.5)
        .background(palette.insetSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(palette.panelBorder, lineWidth: palette.increasedContrast ? 1 : 0.5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .nestsaldoFocusSearch)) { _ in
            isFocused = true
        }
    }
}
