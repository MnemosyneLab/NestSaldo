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
    @Environment(\.themePalette) private var palette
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
        let activeTarget = activeOption
        return HStack(spacing: 1) {
            ForEach(options, id: \.self) { option in
                let selected = selection == option
                Text(label(option))
                    .font(.callout.weight(selected ? .semibold : .medium))
                    .foregroundStyle(selected ? palette.accent : Color.primary)
                    .fixedSize()
                    .padding(.horizontal, 12)
                    .frame(minWidth: 40, minHeight: 28)
                    .contentShape(.capsule)
                    .onHover { hovering in
                        if hovering { setHoveredOption(option) }
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: {
                        frames[option] = $0
                    }
                    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                    .accessibilityIdentifier(accessibilityID + "-" + optionID(option))
                    .accessibilityAction { selection = option }
            }
        }
        .padding(3)
        .background(alignment: layoutDirection == .leftToRight ? .topLeading : .topTrailing) {
            if let target = activeTarget, let frame = frames[target] {
                let left = frames.values.map(\.minX).min() ?? frame.minX
                let right = frames.values.map(\.maxX).max() ?? frame.maxX
                let x = min(right - frame.width, max(left, frame.minX + (pointer?.translation.width ?? 0)))
                let lifted = pointer != nil
                let hovering = isEnabled && !lifted && hoveredOption == target
                let settle: Animation? = reduceMotion || lifted ? nil : .spring(duration: 0.24, bounce: 0.20)
                Capsule()
                    .fill(.primary.opacity(hovering ? 0.12 : 0.08))
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .overlay {
                        if keyboardFocused || contrast == .increased {
                            Capsule().strokeBorder(contrast == .increased ? Color.primary.opacity(0.45) : palette.selectionOutline,
                                                   lineWidth: contrast == .increased ? 1.25 : 1)
                        }
                    }
                    .shadow(color: hovering ? .black.opacity(0.08) : .clear, radius: 3, y: 1)
                    .frame(width: frame.width, height: frame.height)
                    .scaleEffect(x: reduceMotion ? 1 : lifted ? 1.07 : (hovering ? 1.04 : 1),
                                 y: reduceMotion ? 1 : lifted ? 1.07 : (hovering ? 1.06 : 1))
                    .offset(x: x, y: frame.minY)
                    .animation(settle, value: target)
                    .animation(settle, value: hovering)
                    .animation(settle, value: lifted)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .coordinateSpace(.named(stripSpace))
        .onHover { inside in
            if !inside { clearHoveredOption() }
        }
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

    private var activeOption: Value? {
        if let pointer { return option(at: pointer.startLocation) ?? (options.contains(selection) ? selection : nil) }
        if isEnabled, let hoveredOption, options.contains(hoveredOption) { return hoveredOption }
        return options.contains(selection) ? selection : nil
    }

    private func setHoveredOption(_ option: Value) {
        guard hoveredOption != option else { return }
        if hoveredOption == nil && !options.contains(selection) {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                hoveredOption = option
            }
        } else {
            hoveredOption = option
        }
    }

    private func clearHoveredOption() {
        guard hoveredOption != nil else { return }
        if !options.contains(selection) {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                hoveredOption = nil
            }
        } else {
            hoveredOption = nil
        }
    }

    private func optionID(_ option: Value) -> String {
        if let option = option as? any RawRepresentable, let id = option.rawValue as? String { return id }
        return String(describing: option)
    }

    private func option(at point: CGPoint) -> Value? {
        options.first { frames[$0]?.insetBy(dx: -0.5, dy: -3).contains(point) == true }
    }
}
