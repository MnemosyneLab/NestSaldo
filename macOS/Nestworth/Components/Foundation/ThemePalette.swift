import AppKit
import SwiftUI

enum AppTheme: String, CaseIterable, Identifiable {
    case system, indigo, lavender
    case warmCopper = "warm_copper"
    case glacierBlue = "glacier_blue"
    case mint, sky, peach

    static let choices: [Self] = [.system, .indigo, .lavender, .warmCopper, .glacierBlue]

    var id: String { rawValue }
    var isLegacy: Bool { !Self.choices.contains(self) }

    init(saved: String?) {
        self = saved.flatMap(Self.init(rawValue:)) ?? .system
    }

    var legacyTint: Color? {
        switch self {
        case .mint: .mint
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
        guard let shades = emphasis else { return Color(nsColor: .controlAccentColor) }
        return Self.color(shades.resolve(dark: dark, increased: increasedContrast))
    }

    // Preserve the three legacy native tint colors. Thin accents and plot
    // marks have separate contrast-safe shades selected for the active surface.
    var controlTint: Color? {
        theme == .system ? nil : theme.legacyTint ?? accent
    }

    var selectionFill: Color {
        accent.opacity(increasedContrast ? (dark ? 0.23 : 0.20) : (dark ? 0.19 : 0.13))
    }

    var selectionOutline: Color {
        accent.opacity(increasedContrast ? 1 : (dark ? 0.70 : 0.56))
    }

    var primaryFill: Color {
        controlTint ?? Color(nsColor: .controlAccentColor)
    }

    var primaryText: Color {
        switch theme {
        case .system: Color(nsColor: .alternateSelectedControlTextColor)
        case .mint, .peach, .sky: .black
        default: dark ? .black : .white
        }
    }

    var series: Color { accent }
    var chartText: Color { Color(nsColor: .labelColor) }
    var chartGrid: Color { increasedContrast ? chartText.opacity(0.48) : Color(nsColor: .separatorColor) }
    var chartNeutral: Color { increasedContrast ? chartText : chartText.opacity(0.72) }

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

    private var emphasis: Shades? {
        switch theme {
        case .system: nil
        case .indigo: Shades(light: 0x44368F, dark: 0xAAA9F8, highLight: 0x2D206A, highDark: 0xCBCCFF)
        case .lavender: Shades(light: 0x705184, dark: 0xD5B4E3, highLight: 0x522E68, highDark: 0xEECFF9)
        case .warmCopper: Shades(light: 0x924C2A, dark: 0xEDAA87, highLight: 0x6D3217, highDark: 0xFFD2BA)
        case .glacierBlue: Shades(light: 0x1C5A82, dark: 0x8ACBE9, highLight: 0x0A405F, highDark: 0xC1EBFF)
        case .mint: Shades(light: 0x246F62, dark: 0x72CBBB, highLight: 0x145349, highDark: 0xA7EFDE)
        case .sky: Shades(light: 0x1C5D9E, dark: 0x79B7FA, highLight: 0x124A80, highDark: 0xB4D8FF)
        case .peach: Shades(light: 0x93521F, dark: 0xF0B17E, highLight: 0x6F3910, highDark: 0xFFD5AB)
        }
    }

    private static let secondarySeries: [Shades] = [
        Shades(light: 0x287064, dark: 0x71C7B1, highLight: 0x124C42, highDark: 0xA3EBD9),
        Shades(light: 0x745331, dark: 0xD8B381, highLight: 0x533717, highDark: 0xF7DDB4),
        Shades(light: 0x7A4770, dark: 0xD497BF, highLight: 0x59254F, highDark: 0xF8C4EA),
        Shades(light: 0x3B6490, dark: 0x8FB6E0, highLight: 0x23466E, highDark: 0xB9DCFF),
        Shades(light: 0x626234, dark: 0xC2C28A, highLight: 0x45451C, highDark: 0xE6E6B0),
        Shades(light: 0x6D5E92, dark: 0xC0B4E8, highLight: 0x4C3C6D, highDark: 0xDDCFF9),
        Shades(light: 0x8A5148, dark: 0xDEACA1, highLight: 0x632F26, highDark: 0xF7D2C9),
    ]

    private static let donutShades: [Shades] = [
        Shades(light: 0xAE543D, dark: 0xF0977D, highLight: 0x823F2D, highDark: 0xF4B6A4),
        Shades(light: 0x7753AF, dark: 0xB69AE8, highLight: 0x593E83, highDark: 0xCBB8EE),
        Shades(light: 0x247C88, dark: 0x68C4CE, highLight: 0x1B5D66, highDark: 0x95D5DC),
        Shades(light: 0xAD771E, dark: 0xEDBA55, highLight: 0x815916, highDark: 0xF2CE88),
        Shades(light: 0xA34F78, dark: 0xEB97BD, highLight: 0x7A3B5A, highDark: 0xF1B6D0),
        Shades(light: 0x526D9B, dark: 0x8EABDC, highLight: 0x3D5174, highDark: 0xAFC4E6),
        Shades(light: 0x805D4D, dark: 0xCDA284, highLight: 0x604539, highDark: 0xDCBDA8),
        Shades(light: 0x5D6E3D, dark: 0xB1C578, highLight: 0x45522D, highDark: 0xC8D6A0),
        Shades(light: 0x805492, dark: 0xCE96D9, highLight: 0x603F6D, highDark: 0xDCB5E4),
        Shades(light: 0x366A76, dark: 0x84ACB7, highLight: 0x284F58, highDark: 0xA8C4CC),
        Shades(light: 0xAC5F31, dark: 0xDBA261, highLight: 0x814724, highDark: 0xE5BD90),
        Shades(light: 0x785765, dark: 0xBA95A4, highLight: 0x5A414B, highDark: 0xCEB4BF),
        Shades(light: 0x545B84, dark: 0xA6A7D5, highLight: 0x3F4463, highDark: 0xC0C1E1),
        Shades(light: 0x9B434A, dark: 0xE78B94, highLight: 0x743237, highDark: 0xEEADB4),
        Shades(light: 0x655A22, dark: 0xCBC182, highLight: 0x4B4319, highDark: 0xDAD3A7),
        Shades(light: 0x7C526F, dark: 0xC98DB4, highLight: 0x5D3D53, highDark: 0xD9AFCA),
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
}

/// Keep custom data lists in step with the alternating rows of a native macOS table.
struct AlternatingRows<Data: RandomAccessCollection, Row: View>: View where Data.Element: Identifiable {
    let data: Data
    let row: (Data.Element) -> Row

    init(_ data: Data, @ViewBuilder row: @escaping (Data.Element) -> Row) {
        self.data = data
        self.row = row
    }

    var body: some View {
        ForEach(data.enumerated(), id: \.element.id) { index, element in
            VStack(alignment: .leading, spacing: 2) { row(element) }
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .alternatingDataRow(index)
        }
    }
}

extension View {
    func alternatingDataRow(_ index: Int) -> some View {
        let colors = NSColor.alternatingContentBackgroundColors
        return background(Color(nsColor: colors[index % colors.count]), in: .rect(cornerRadius: 6))
    }
}
