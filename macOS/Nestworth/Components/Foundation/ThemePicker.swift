import SwiftUI

private extension AppTheme {
    func title(_ strings: AppLocalization) -> String {
        strings.preference("accent." + rawValue)
    }
}

struct ThemePicker: View {
    @Binding var selection: String
    let strings: AppLocalization
    @Environment(\.themePalette) private var active

    private let columns = [GridItem(.adaptive(minimum: 120), spacing: 8, alignment: .top)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(strings.preference("accent"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                ForEach(AppTheme.choices) { card($0) }
            }

            if active.theme.isLegacy {
                VStack(alignment: .leading, spacing: 5) {
                    Text(strings.preference("themeLegacy")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    card(active.theme).frame(maxWidth: 180)
                }
            }

            if selection != active.theme.rawValue {
                Text(strings.preference("themeSaveHint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings-theme-pending")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-theme-picker")
    }

    private func card(_ theme: AppTheme) -> some View {
        let selected = selection == theme.rawValue
        let palette = ThemePalette(theme: theme, scheme: active.scheme, increasedContrast: active.increasedContrast)
        let shape = RoundedRectangle(cornerRadius: 8)
        return Button {
            selection = theme.rawValue
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text(theme.title(strings))
                        .font(.caption.weight(selected ? .semibold : .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if selected {
                        Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(palette.accent)
                            .accessibilityHidden(true)
                    }
                }
                .foregroundStyle(.primary)
                ThemeSample(palette: palette, primaryTitle: strings.preference("save"))
                    .accessibilityHidden(true)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay {
                shape.strokeBorder(selected ? palette.selectionOutline : palette.chartGrid,
                                   lineWidth: selected ? 2 : 1)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.title(strings))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings-theme-" + theme.rawValue)
    }
}

private struct ThemeSample: View {
    let palette: ThemePalette
    let primaryTitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                HStack(spacing: 3) {
                    Image(systemName: "checkmark").font(.system(size: 7, weight: .semibold))
                    Capsule().frame(width: 11, height: 2)
                }
                .foregroundStyle(palette.accent)
                .padding(.horizontal, 5)
                .frame(height: 17)
                .background(palette.selectionFill, in: .capsule)
                .overlay {
                    if palette.increasedContrast { Capsule().strokeBorder(palette.selectionOutline) }
                }

                Text(primaryTitle)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 6)
                    .frame(height: 17)
                    .background(palette.primaryFill, in: .capsule)
            }

            Canvas { context, size in
                let plot = [CGPoint(x: 1, y: size.height * 0.75),
                            CGPoint(x: size.width * 0.31, y: size.height * 0.49),
                            CGPoint(x: size.width * 0.55, y: size.height * 0.64),
                            CGPoint(x: size.width - 3, y: 3)]
                var axes = Path()
                axes.move(to: CGPoint(x: 1, y: 1))
                axes.addLine(to: CGPoint(x: 1, y: size.height - 1))
                axes.addLine(to: CGPoint(x: size.width - 1, y: size.height - 1))
                context.stroke(axes, with: .color(palette.chartGrid))
                var line = Path()
                line.addLines(plot)
                context.stroke(line, with: .color(palette.series),
                               style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                if let last = plot.last {
                    let endpoint = CGRect(x: last.x - 2, y: last.y - 2, width: 4, height: 4)
                    context.fill(Path(ellipseIn: endpoint), with: .color(palette.series))
                }
            }
            .frame(height: 17)
        }
    }
}
