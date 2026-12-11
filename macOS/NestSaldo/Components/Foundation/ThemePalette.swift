import AppKit
import SwiftUI

enum AppTheme: String, CaseIterable, Identifiable {
    case system, blue, purple, pink, red, orange, yellow, green, gray
    case indigo, lavender
    case warmCopper = "warm_copper"
    case glacierBlue = "glacier_blue"
    case mint, sky, peach

    static let choices: [Self] = [.system, .blue, .purple, .pink, .red, .orange, .yellow, .green, .gray]

    var id: String { rawValue }
    var isLegacy: Bool { !Self.choices.contains(self) }

    init(saved: String?) {
        self = saved.flatMap(Self.init(rawValue:)) ?? .system
    }

    var legacyTint: Color? {
        switch self {
        case .sky: .blue
        case .peach: .orange
        default: nil
        }
    }
}

struct ThemePalette {
    let theme: AppTheme
    let scheme: ColorScheme
    let increasedContrast: Bool

    var accent: Color {
        Self.color(emphasis.resolve(dark: dark, increased: increasedContrast))
    }

    // Native controls and thin accents use a contrast-safe shade.
    var controlTint: Color? {
        theme == .system ? nil : theme.legacyTint ?? accent
    }

    var selectionFill: Color {
        (increasedContrast ? accent : series).opacity(increasedContrast ? 0.23 : 0.18)
    }

    var selectionOutline: Color {
        accent.opacity(increasedContrast ? 1 : (dark ? 0.70 : 0.56))
    }

    var primaryFill: Color {
        guard !increasedContrast, !dark else {
            return theme == .system ? Color(nsColor: .controlAccentColor) : controlTint ?? accent
        }
        switch theme {
        case .indigo: return Self.color(0xB8C0FF)
        case .lavender: return Self.color(0xE0B3FA)
        case .warmCopper: return Self.color(0xFFC39C)
        case .glacierBlue: return Self.color(0x9FE0FF)
        case .mint: return Self.color(0xA8E7B9)
        case .system: return Color(nsColor: .controlAccentColor)
        case .sky, .peach: return controlTint ?? accent
        case .blue, .purple, .pink, .red, .orange, .yellow, .green, .gray:
            return Self.color(emphasis.dark)
        }
    }

    var primaryText: Color {
        switch theme {
        case .system: Color(nsColor: .alternateSelectedControlTextColor)
        case .peach, .sky: .black
        default: increasedContrast && !dark ? .white : .black
        }
    }

    var swatch: Color { referenceColor.map(Self.color) ?? series }

    var swatchCheckmark: Color {
        let shade = referenceColor ?? seriesColor
        let red = Self.linearChannel((shade >> 16) & 0xff)
        let green = Self.linearChannel((shade >> 8) & 0xff)
        let blue = Self.linearChannel(shade & 0xff)
        let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        return luminance > 0.179 ? .black : .white
    }

    private static func linearChannel(_ value: UInt32) -> Double {
        let channel = Double(value) / 255
        return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }

    // Solid center samples from the reference, in sRGB and in picker order.
    private var referenceColor: UInt32? {
        switch theme {
        case .blue: 0x027AFF
        case .purple: 0x953E96
        case .pink: 0xF74F9F
        case .red: 0xE0383D
        case .orange: 0xF7821B
        case .yellow: 0xFFC724
        case .green: 0x62BA46
        case .gray: 0x999898
        default: nil
        }
    }

    var series: Color { Self.color(seriesColor) }

    private var seriesColor: UInt32 {
        if theme == .system, !increasedContrast { return dark ? 0x7095FF : 0x426EEC }
        let accentShade = emphasis.resolve(dark: dark, increased: increasedContrast)
        guard !increasedContrast, !dark else { return accentShade }
        switch theme {
        case .system: return accentShade
        case .indigo: return 0x787FF0
        case .lavender: return 0xB575D8
        case .warmCopper: return 0xE77C49
        case .glacierBlue: return 0x39A4D5
        case .mint: return 0x5CBF83
        case .sky: return 0x338DEF
        case .peach: return 0xDF773C
        case .blue, .purple, .red: return referenceColor ?? accentShade
        case .pink: return 0xD63782
        case .orange: return 0xC45B00
        case .yellow: return 0xAD7900
        case .green: return 0x448F2E
        case .gray: return 0x838282
        }
    }
    var chartText: Color { Color(nsColor: .labelColor) }
    var chartGrid: Color { increasedContrast ? chartText.opacity(0.48) : Color(nsColor: .separatorColor) }
    var chartNeutral: Color {
        if increasedContrast { return chartText }
        return theme == .system ? Self.color(dark ? 0xB7C7D7 : 0x536A75) : chartText.opacity(0.72)
    }

    var brandWordmark: Color { Self.color(dark ? 0xE8F3F5 : 0x152D36) }

    var pageSurface: Color {
        Color(nsColor: .windowBackgroundColor).mix(with: .black, by: 0.035)
    }

    var panelSurface: Color {
        if theme == .system, !dark, !increasedContrast { return Self.color(0xFFFFFF) }
        return dark ? Color(nsColor: .controlBackgroundColor).mix(with: .white, by: 0.035)
            : Color(nsColor: .textBackgroundColor)
    }

    var panelBorder: Color {
        increasedContrast ? Color(nsColor: .separatorColor).opacity(0.9) : Color.primary.opacity(dark ? 0.09 : 0.065)
    }

    var panelShadow: Color {
        dark || increasedContrast ? .clear : Color.black.opacity(0.045)
    }

    var insetSurface: Color {
        Color.primary.opacity(dark ? 0.055 : 0.032)
    }

    var rowHover: Color {
        Color.primary.opacity(dark ? 0.065 : 0.042)
    }

    static func zebraFill(scheme: ColorScheme, increasedContrast: Bool) -> Color {
        if increasedContrast { return Color.primary.opacity(scheme == .dark ? 0.06 : 0.04) }
        return Color.primary.opacity(scheme == .dark ? 0.032 : 0.022)
    }

    static func rowDivider(scheme: ColorScheme, increasedContrast: Bool) -> Color {
        if increasedContrast { return Color.primary.opacity(0.24) }
        return Color.primary.opacity(scheme == .dark ? 0.06 : 0.045)
    }

    var chartGridSubtle: Color {
        increasedContrast ? chartGrid : chartGrid.opacity(dark ? 0.55 : 0.45)
    }

    func pillBackground(_ tone: ProductTone) -> Color {
        if tone == .neutral { return insetSurface }
        return textTone(tone).opacity(dark ? 0.18 : 0.11)
    }

    func pillBorder(_ tone: ProductTone) -> Color {
        if tone == .neutral {
            return Color.primary.opacity(increasedContrast ? 0.45 : (dark ? 0.14 : 0.09))
        }
        return textTone(tone).opacity(increasedContrast ? 0.65 : (dark ? 0.28 : 0.20))
    }

    var accentPillBackground: Color {
        accent.opacity(dark ? 0.20 : 0.12)
    }

    func textTone(_ tone: ProductTone) -> Color {
        // Follow the Wails semantic hues, with stronger contrast for small native labels.
        let shades: Shades
        switch tone {
        case .success: shades = Shades(light: 0x007C46, dark: 0x52CD86, highLight: 0x00572F, highDark: 0x8DF0AD)
        case .warning: shades = Shades(light: 0xA05C14, dark: 0xF2C36A, highLight: 0x743C03, highDark: 0xFFDB96)
        case .loss: shades = Shades(light: 0xCC3238, dark: 0xFF777C, highLight: 0x9D2229, highDark: 0xFFAAA9)
        case .neutral: return .secondary
        }
        return Self.color(shades.resolve(dark: dark, increased: increasedContrast))
    }

    func chartTone(_ tone: ProductTone) -> Color {
        switch tone {
        case .neutral: return chartNeutral
        default: return textTone(tone)
        }
    }

    func categorySeries(_ index: Int) -> Color {
        if index == 0 { return series }
        let ordinal = (max(1, index) - 1) % Self.secondarySeries.count
        return Self.color(Self.secondarySeries[ordinal].resolve(dark: dark, increased: increasedContrast))
    }

    func donutSeries(_ index: Int) -> Color {
        if index == 0 { return series }
        let shade = Self.donutShades[(index - 1) % Self.donutShades.count]
        return Self.color(shade.resolve(dark: dark, increased: increasedContrast))
    }

    private var dark: Bool { scheme == .dark }

    private struct Shades {
        let light, dark, highLight, highDark: UInt32

        func resolve(dark: Bool, increased: Bool) -> UInt32 {
            if increased { return dark ? highDark : highLight }
            return dark ? self.dark : light
        }
    }

    private var emphasis: Shades {
        switch theme {
        case .system: Shades(light: 0x315ACC, dark: 0x95AFFF, highLight: 0x23458F, highDark: 0xBDCEFF)
        case .blue: Shades(light: 0x005DC1, dark: 0x8ABFFF, highLight: 0x003C82, highDark: 0xC6E0FF)
        case .purple: Shades(light: 0x833084, dark: 0xDA9BDC, highLight: 0x5F1F60, highDark: 0xF3C7F5)
        case .pink: Shades(light: 0xAC2866, dark: 0xFFA2CF, highLight: 0x7D1647, highDark: 0xFFC9E5)
        case .red: Shades(light: 0xB7272C, dark: 0xFF9B9D, highLight: 0x84181C, highDark: 0xFFCACC)
        case .orange: Shades(light: 0xA74800, dark: 0xFFBC80, highLight: 0x773000, highDark: 0xFFD9B7)
        case .yellow: Shades(light: 0x805800, dark: 0xFFDA73, highLight: 0x5C3F00, highDark: 0xFFECAC)
        case .green: Shades(light: 0x337624, dark: 0xA8DF94, highLight: 0x22531A, highDark: 0xD2F2C4)
        case .gray: Shades(light: 0x606060, dark: 0xC5C4C4, highLight: 0x404040, highDark: 0xEAE9E9)
        case .indigo: Shades(light: 0x545FD0, dark: 0xB8C0FF, highLight: 0x2D206A, highDark: 0xCBCCFF)
        case .lavender: Shades(light: 0x8E50AB, dark: 0xE0B3FA, highLight: 0x522E68, highDark: 0xEECFF9)
        case .warmCopper: Shades(light: 0xAD501F, dark: 0xFFC39C, highLight: 0x6D3217, highDark: 0xFFD2BA)
        case .glacierBlue: Shades(light: 0x08729F, dark: 0x9FE0FF, highLight: 0x0A405F, highDark: 0xC1EBFF)
        case .mint: Shades(light: 0x277846, dark: 0xA8E7B9, highLight: 0x14502D, highDark: 0xCEF8D9)
        case .sky: Shades(light: 0x1C5D9E, dark: 0x79B7FA, highLight: 0x124A80, highDark: 0xB4D8FF)
        case .peach: Shades(light: 0x93521F, dark: 0xF0B17E, highLight: 0x6F3910, highDark: 0xFFD5AB)
        }
    }

    private static let secondarySeries: [Shades] = [
        Shades(light: 0x259887, dark: 0x71C7B1, highLight: 0x124C42, highDark: 0xA3EBD9),
        Shades(light: 0xD28B3A, dark: 0xD8B381, highLight: 0x533717, highDark: 0xF7DDB4),
        Shades(light: 0xCD669B, dark: 0xD497BF, highLight: 0x59254F, highDark: 0xF8C4EA),
        Shades(light: 0x4F8BE3, dark: 0x8FB6E0, highLight: 0x23466E, highDark: 0xB9DCFF),
        Shades(light: 0x7C9A39, dark: 0xC2C28A, highLight: 0x45451C, highDark: 0xE6E6B0),
        Shades(light: 0x9480CF, dark: 0xC0B4E8, highLight: 0x4C3C6D, highDark: 0xDDCFF9),
        Shades(light: 0xD77E6F, dark: 0xDEACA1, highLight: 0x632F26, highDark: 0xF7D2C9),
    ]

    private static let donutShades: [Shades] = [
        Shades(light: 0xEB826F, dark: 0xF0977D, highLight: 0x823F2D, highDark: 0xF4B6A4),
        Shades(light: 0xAC85E4, dark: 0xB69AE8, highLight: 0x593E83, highDark: 0xCBB8EE),
        Shades(light: 0x39AEAF, dark: 0x68C4CE, highLight: 0x1B5D66, highDark: 0x95D5DC),
        Shades(light: 0xE5AD43, dark: 0xEDBA55, highLight: 0x815916, highDark: 0xF2CE88),
        Shades(light: 0xD973AC, dark: 0xEB97BD, highLight: 0x7A3B5A, highDark: 0xF1B6D0),
        Shades(light: 0x65A2DF, dark: 0x8EABDC, highLight: 0x3D5174, highDark: 0xAFC4E6),
        Shades(light: 0xC0957A, dark: 0xCDA284, highLight: 0x604539, highDark: 0xDCBDA8),
        Shades(light: 0x89B85E, dark: 0xB1C578, highLight: 0x45522D, highDark: 0xC8D6A0),
        Shades(light: 0xC389CD, dark: 0xCE96D9, highLight: 0x603F6D, highDark: 0xDCB5E4),
        Shades(light: 0x66A6BB, dark: 0x84ACB7, highLight: 0x284F58, highDark: 0xA8C4CC),
        Shades(light: 0xEE9C63, dark: 0xDBA261, highLight: 0x814724, highDark: 0xE5BD90),
        Shades(light: 0xBF879E, dark: 0xBA95A4, highLight: 0x5A414B, highDark: 0xCEB4BF),
        Shades(light: 0x8195CF, dark: 0xA6A7D5, highLight: 0x3F4463, highDark: 0xC0C1E1),
        Shades(light: 0xE36F85, dark: 0xE78B94, highLight: 0x743237, highDark: 0xEEADB4),
        Shades(light: 0xB29E54, dark: 0xCBC182, highLight: 0x4B4319, highDark: 0xDAD3A7),
        Shades(light: 0xA97BBD, dark: 0xC98DB4, highLight: 0x5D3D53, highDark: 0xD9AFCA),
    ]

    private static func color(_ value: UInt32) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 0xFF) / 255,
              green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}

private struct ThemePaletteKey: EnvironmentKey {
    static let defaultValue = ThemePalette(theme: .system, scheme: .light, increasedContrast: false)
}

extension EnvironmentValues {
    var themePalette: ThemePalette {
        get { self[ThemePaletteKey.self] }
        set { self[ThemePaletteKey.self] = newValue }
    }
}

struct ThemeScope<Content: View>: View {
    let theme: AppTheme
    let forceIncreasedContrast: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let palette = ThemePalette(theme: theme, scheme: scheme,
                                   increasedContrast: forceIncreasedContrast || contrast == .increased)
        content()
            .environment(\.themePalette, palette)
            .tint(palette.controlTint)
    }
}

private struct ThemedSelection: ViewModifier {
    let selected: Bool
    let cornerRadius: CGFloat
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        let outline = RoundedRectangle(cornerRadius: cornerRadius)
        content
            .background(selected ? palette.selectionFill : .clear, in: outline)
            .overlay {
                if selected && palette.increasedContrast {
                    outline.strokeBorder(palette.selectionOutline)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

extension View {
    func themedSelection(_ selected: Bool, cornerRadius: CGFloat = 6) -> some View {
        modifier(ThemedSelection(selected: selected, cornerRadius: cornerRadius))
    }

    func interactiveRow(cornerRadius: CGFloat = 8, enabled: Bool = true) -> some View {
        modifier(InteractiveRowHover(cornerRadius: cornerRadius, enabled: enabled))
    }
}

private struct InteractiveRowHover: ViewModifier {
    let cornerRadius: CGFloat
    let enabled: Bool
    @State private var hovering = false
    @Environment(\.themePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            content
                .background {
                    shape.fill(hovering && isEnabled ? palette.rowHover : .clear)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .contentShape(shape)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
                .onHover { hovering = $0 }
        } else {
            content
        }
    }
}

/// Keep custom data lists in step with the alternating rows of a native macOS table.
struct AlternatingRows<Data: RandomAccessCollection, Row: View>: View where Data.Element: Identifiable {
    let data: Data
    let isSelected: (Data.Element) -> Bool
    let isInteractive: (Data.Element) -> Bool
    let row: (Data.Element) -> Row

    init(_ data: Data, isSelected: @escaping (Data.Element) -> Bool = { _ in false },
         interactive: Bool = false,
         @ViewBuilder row: @escaping (Data.Element) -> Row) {
        self.data = data
        self.isSelected = isSelected
        self.isInteractive = { _ in interactive }
        self.row = row
    }

    init(_ data: Data, isSelected: @escaping (Data.Element) -> Bool = { _ in false },
         isInteractive: @escaping (Data.Element) -> Bool,
         @ViewBuilder row: @escaping (Data.Element) -> Row) {
        self.data = data
        self.isSelected = isSelected
        self.isInteractive = isInteractive
        self.row = row
    }

    var body: some View {
        ForEach(data.enumerated(), id: \.element.id) { index, element in
            VStack(alignment: .leading, spacing: 2) { row(element) }
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .themedSelection(isSelected(element), cornerRadius: 6)
                .interactiveRow(cornerRadius: 6, enabled: isInteractive(element))
                .alternatingDataRow(index, showsDivider: index < data.count - 1)
        }
    }
}

extension View {
    func alternatingDataRow(_ index: Int, showsDivider: Bool = false) -> some View {
        modifier(AlternatingDataRow(index: index, showsDivider: showsDivider))
    }
}

private struct AlternatingDataRow: ViewModifier {
    let index: Int
    let showsDivider: Bool
    @Environment(\.themePalette) private var palette
    @Environment(\.displayScale) private var scale

    func body(content: Content) -> some View {
        content
            .background {
                if index.isMultiple(of: 2) == false {
                    ThemePalette.zebraFill(scheme: palette.scheme, increasedContrast: palette.increasedContrast)
                }
            }
            .overlay(alignment: .bottom) {
                if showsDivider {
                    ThemePalette.rowDivider(scheme: palette.scheme, increasedContrast: palette.increasedContrast)
                        .frame(height: 1 / scale)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}
