import SwiftUI

/// A single-selection view switch. A native menu takes over when the full labels do not fit.
struct GlassSegmentedPicker<Value: Hashable & RawRepresentable>: View where Value.RawValue == String {
    let title: String
    @Binding var selection: Value
    let options: [Value]
    let accessibilityID: String
    let label: (Value) -> String

    @Environment(\.themePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @FocusState private var keyboardFocused: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if reduceTransparency {
                nativePicker.pickerStyle(.segmented).fixedSize()
            } else {
                glassStrip.fixedSize()
            }
            nativePicker.pickerStyle(.menu)
        }
        .controlSize(.regular)
    }

    private var nativePicker: some View {
        Picker(title, selection: $selection) {
            ForEach(options, id: \.self) { option in
                Text(label(option))
                    .tag(option)
                    .accessibilityIdentifier(accessibilityID + "-" + option.rawValue)
            }
        }
        .labelsHidden()
        .accessibilityIdentifier(accessibilityID)
    }

    private var glassStrip: some View {
        HStack(spacing: 1) {
            ForEach(options, id: \.self) { option in
                Button {
                    if selection != option { selection = option }
                    keyboardFocused = true
                } label: {
                    Text(label(option))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .fixedSize()
                        .padding(.horizontal, 12)
                        .frame(minWidth: 40, minHeight: 28)
                        .background {
                            if selection == option {
                                Capsule()
                                    .fill(.background)
                                    .overlay {
                                        Capsule().fill(palette.selectionFill)
                                    }
                                    .overlay {
                                        Capsule().strokeBorder(palette.selectionOutline)
                                    }
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .focusable(false)
            }
        }
        .padding(3)
        .opacity(isEnabled ? 1 : 0.55)
        .glassEffect(.regular.interactive(isEnabled && !reduceMotion), in: .capsule)
        .overlay {
            if keyboardFocused {
                Capsule().strokeBorder(palette.accent, lineWidth: 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(.capsule)
        // The strip edits a selection. Keep it in the keyboard loop even
        // when macOS limits Tab navigation to controls that take keyboard input.
        .focusable(isEnabled, interactions: .edit)
        .focused($keyboardFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { key in
            let shortcuts: EventModifiers = [.command, .control, .option, .shift]
            guard key.modifiers.intersection(shortcuts).isEmpty,
                  let index = options.firstIndex(of: selection) else { return .ignored }
            let forward = (key.key == .rightArrow) == (layoutDirection == .leftToRight)
            let next = index + (forward ? 1 : -1)
            if options.indices.contains(next) { selection = options[next] }
            return .handled
        }
        .onKeyPress(.space) { .handled }
        // Keep native selection semantics and accessibility actions on the same binding.
        .accessibilityRepresentation { nativePicker.pickerStyle(.segmented) }
    }
}
