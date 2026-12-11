import SwiftUI

struct AppearancePicker: View {
    let selection: AppAppearance
    let strings: AppLocalization
    let select: (AppAppearance) -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(strings.preference("appearance")).font(.headline).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 123, maximum: 174), spacing: 10)],
                      alignment: .leading, spacing: 10) {
                ForEach([AppAppearance.light, .dark, .system], id: \.self) { option in
                    let title = strings.text(option.menuKey)
                    let selected = selection == option
                    Button { select(option) } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            window(option)
                                .frame(height: 69)
                                .clipShape(.rect(cornerRadius: 5))
                                .accessibilityHidden(true)
                            HStack(spacing: 4) {
                                Text(title).font(.callout.weight(selected ? .semibold : .regular))
                                Spacer(minLength: 0)
                                if selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(palette.accent)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                        .padding(7)
                        .interactiveRow(cornerRadius: 9)
                        .background(palette.panelSurface, in: .rect(cornerRadius: 9))
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(selected ? palette.selectionOutline : palette.panelBorder,
                                              lineWidth: selected ? 2 : 1)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        .contentShape(.rect(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("settings-appearance-" + option.rawValue)
                }
            }
            .frame(maxWidth: 515, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-appearance")
    }

    private func window(_ option: AppAppearance) -> some View {
        GeometryReader { geometry in
            let size = geometry.size
            if option == .system {
                HStack(spacing: 0) {
                    sample(.light).frame(width: size.width, height: size.height, alignment: .leading)
                        .frame(width: size.width / 2, alignment: .leading).clipped()
                    sample(.dark).frame(width: size.width, height: size.height, alignment: .trailing)
                        .frame(width: size.width / 2, alignment: .trailing).clipped()
                }
            } else {
                sample(option == .dark ? .dark : .light)
            }
        }
    }

    private func sample(_ scheme: ColorScheme) -> some View {
        let dark = scheme == .dark
        let accent = ThemePalette(theme: palette.theme, scheme: scheme, increasedContrast: palette.increasedContrast)
        let ink = Color(white: dark ? 0.78 : 0.28)
        return VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach([Color.red, .orange, .green], id: \.self) { color in
                    Circle().fill(color.opacity(0.85)).frame(width: 4, height: 4)
                }
                Spacer()
            }
            .padding(.horizontal, 5).frame(height: 12)
            .background(Color(white: dark ? 0.21 : 0.88))
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Capsule().fill(ink.opacity(0.7)).frame(width: 19, height: 3)
                    RoundedRectangle(cornerRadius: 2).fill(accent.selectionFill).frame(height: 8)
                        .overlay(alignment: .leading) {
                            Capsule().fill(accent.accent).frame(width: 14, height: 2).padding(.leading, 3)
                        }
                    Capsule().fill(ink.opacity(0.35)).frame(width: 16, height: 2)
                    Spacer(minLength: 0)
                }
                .padding(4).frame(width: 31)
                .background(Color(white: dark ? 0.18 : 0.92))
                VStack(alignment: .leading, spacing: 4) {
                    Capsule().fill(ink).frame(width: 32, height: 3)
                    ForEach(0..<3) { index in
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 1).fill(accent.accent.opacity(index == 0 ? 1 : 0.38))
                                .frame(width: 5, height: 5)
                            Capsule().fill(ink.opacity(0.38))
                                .frame(maxWidth: index == 1 ? 67 : 91)
                                .frame(height: 2)
                            Spacer(minLength: 8)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(5).frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .topTrailing) {
                    Capsule().fill(accent.accent).frame(width: 11, height: 4).padding(5)
                }
                .background(Color(white: dark ? 0.12 : 0.99))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(ink.opacity(0.25))
        }
    }
}

struct ThemePicker: View {
    let selection: String
    let strings: AppLocalization
    let select: (String) -> Void
    @Environment(\.themePalette) private var active

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(strings.preference("accent")).font(.headline).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 155), spacing: 8)],
                      alignment: .leading, spacing: 8) {
                ForEach(AppTheme.choices) { swatch($0) }
            }
            .frame(maxWidth: 745, alignment: .leading)
            if active.theme.isLegacy {
                Text(strings.preference("themeLegacy")).font(.caption).foregroundStyle(.secondary)
                swatch(active.theme).frame(width: 155)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-theme-picker")
    }

    private func swatch(_ theme: AppTheme) -> some View {
        let selected = selection == theme.rawValue
        let title = strings.preference("accent." + theme.rawValue)
        let palette = ThemePalette(theme: theme, scheme: active.scheme, increasedContrast: active.increasedContrast)
        return Button { select(theme.rawValue) } label: {
            HStack(spacing: 9) {
                Circle().fill(palette.swatch).frame(width: 21, height: 21)
                    .padding(3)
                    .overlay {
                        Circle().strokeBorder(selected ? palette.accent : .clear, lineWidth: 2)
                    }
                    .overlay {
                        if selected {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                                .foregroundStyle(palette.swatchCheckmark)
                        }
                    }
                    .accessibilityHidden(true)
                Text(title).font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(6)
            .frame(minHeight: 30)
            .interactiveRow(cornerRadius: 6)
            .themedSelection(selected)
            .contentShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings-theme-" + theme.rawValue)
    }
}
