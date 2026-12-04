import SwiftUI

/// A single-selection view switch. A native menu takes over when the full labels do not fit.
struct GlassSegmentedPicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [Value]
    let accessibilityID: String
    var unselectedLabel: String? = nil
    let label: (Value) -> String

    @Namespace private var stripSpace
    @GestureState private var pointer: DragGesture.Value?
    @State private var frames: [Value: CGRect] = [:]
    @State private var hoveredOption: Value?
    @Environment(\.colorSchemeContrast) private var contrast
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
            if let unselectedLabel, !options.contains(selection) {
                Text(unselectedLabel).tag(selection).disabled(true)
            }
            ForEach(options, id: \.self) { option in
                Text(label(option))
                    .tag(option)
                    .accessibilityIdentifier(accessibilityID + "-" + optionID(option))
            }
        }
        .labelsHidden()
        .accessibilityIdentifier(accessibilityID)
    }

    private var glassStrip: some View {
        let space = stripSpace
        return HStack(spacing: 1) {
            ForEach(options, id: \.self) { option in
                Text(label(option))
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                    .fixedSize()
                    .padding(.horizontal, 12)
                    .frame(minWidth: 40, minHeight: 28)
                    .background {
                        if isEnabled && pointer == nil && hoveredOption == option && selection != option {
                            Capsule().fill(.primary.opacity(0.08)).allowsHitTesting(false)
                        }
                    }
                    .contentShape(.capsule)
                    .onHover { hovering in
                        if hovering { hoveredOption = option }
                        else if hoveredOption == option { hoveredOption = nil }
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: {
                        frames[option] = $0
                    }
                    .accessibilityAddTraits(selection == option ? [.isButton, .isSelected] : .isButton)
                    .accessibilityIdentifier(accessibilityID + "-" + optionID(option))
                    .accessibilityAction { selection = option }
            }
        }
        .padding(3)
        .background(alignment: layoutDirection == .leftToRight ? .topLeading : .topTrailing) {
            let source = pointer.flatMap { option(at: $0.startLocation) } ?? selection
            if let frame = frames[source] {
                let left = frames.values.map(\.minX).min() ?? frame.minX
                let right = frames.values.map(\.maxX).max() ?? frame.maxX
                let x = min(right - frame.width, max(left, frame.minX + (pointer?.translation.width ?? 0)))
                Capsule()
                    .fill(.primary.opacity(isEnabled && hoveredOption == source ? 0.15 : 0.08))
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .overlay {
                        if keyboardFocused || contrast == .increased {
                            Capsule().strokeBorder(.primary.opacity(0.45))
                        }
                    }
                    .frame(width: frame.width, height: frame.height)
                    .scaleEffect(pointer != nil && !reduceMotion ? 1.07 : 1)
                    .offset(x: x, y: frame.minY)
                    .animation(reduceMotion || pointer != nil ? nil : .spring(duration: 0.24), value: x)
                    .allowsHitTesting(false)
            }
        }
        .coordinateSpace(.named(stripSpace))
        .background(.quaternary.opacity(0.5), in: .capsule)
        .opacity(isEnabled ? 1 : 0.55)
        .contentShape(.capsule)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(stripSpace))
            .updating($pointer) { value, state, _ in state = value }
            .onEnded { value in
                if let target = option(at: value.location) {
                    keyboardFocused = true
                    selection = target
                }
            })
        // The strip edits a selection. Keep it in the keyboard loop even
        // when macOS limits Tab navigation to controls that take keyboard input.
        .focusable(isEnabled, interactions: .edit)
        .focused($keyboardFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { key in
            let shortcuts: EventModifiers = [.command, .control, .option, .shift]
            guard key.modifiers.intersection(shortcuts).isEmpty else { return .ignored }
            let forward = (key.key == .rightArrow) == (layoutDirection == .leftToRight)
            guard let index = options.firstIndex(of: selection) else {
                guard let target = forward ? options.first : options.last else { return .ignored }
                selection = target
                return .handled
            }
            let next = index + (forward ? 1 : -1)
            if options.indices.contains(next) { selection = options[next] }
            return .handled
        }
        .onKeyPress(.space) { .handled }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(accessibilityID)
    }

    private func optionID(_ option: Value) -> String {
        if let option = option as? any RawRepresentable, let id = option.rawValue as? String { return id }
        return String(describing: option)
    }

    private func option(at point: CGPoint) -> Value? {
        options.first { frames[$0]?.insetBy(dx: -0.5, dy: -3).contains(point) == true }
    }
}
