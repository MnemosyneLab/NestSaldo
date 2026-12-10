import AppKit
import SwiftUI

struct LedgerClockDialEditor: View {
    let title: String
    @Binding var time: LedgerLocalTime
    let strings: AppLocalization
    let accessibilityID: String
    let focusOnAppear: Bool
    let onSecondEdit: (() -> Void)?
    let close: () -> Void

    @Namespace private var headingSpace
    @State private var draft: LedgerClockDialDraft
    @State private var headingFrames: [LedgerClockPart: CGRect] = [:]
    @State private var hoveredPart: LedgerClockPart?
    @FocusState private var dialFocused: Bool
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(title: String, time: Binding<LedgerLocalTime>, strings: AppLocalization,
         accessibilityID: String, focusOnAppear: Bool = false, onSecondEdit: (() -> Void)? = nil,
         close: @escaping () -> Void) {
        self.title = title
        self._time = time
        self.strings = strings
        self.accessibilityID = accessibilityID
        self._draft = State(initialValue: LedgerClockDialDraft(time: time.wrappedValue,
                                                              usesTwelveHourClock: strings.usesTwelveHourClock))
        self.focusOnAppear = focusOnAppear
        self.onSecondEdit = onSecondEdit
        self.close = close
    }

    private var isTwelveHour: Bool { draft.usesTwelveHourClock }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(LedgerClockPart.allCases, id: \.self) { part in
                        if part != .hour {
                            Text(":")
                                .foregroundStyle(.secondary)
                                .baselineOffset(1)
                                .accessibilityHidden(true)
                        }
                        heading(for: part)
                    }
                }
                .font(.system(size: 24, weight: .semibold, design: .rounded).monospacedDigit())
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(alignment: .topLeading) {
                    headingGlassHighlights
                }
                .coordinateSpace(.named(headingSpace))
                .background(.quaternary.opacity(0.45), in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(palette.panelBorder, lineWidth: palette.increasedContrast ? 1 : 0.5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .onHover { inside in
                    if !inside { clearHoveredPart() }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(title)
                Spacer(minLength: 8)
                if isTwelveHour {
                    let periods = strings.clockPeriods
                    GlassSegmentedPicker(title: strings.catalog("catalog.inputClockPeriod"),
                                         selection: Binding(get: { draft.time.isAfternoon },
                                                            set: { draft.time = draft.time.settingAfternoon($0) }),
                                         options: [false, true], accessibilityID: accessibilityID + "-period") {
                        $0 ? periods.afternoon : periods.morning
                    }
                }
            }
            LedgerClockDial(draft: $draft, strings: strings, label: modeLabel(draft.mode),
                            accessibilityID: accessibilityID + "-face", focus: $dialFocused,
                            focusOnAppear: focusOnAppear)
                .frame(width: 236, height: 236)
                .frame(maxWidth: .infinity)
            Divider()
            GlassEffectContainer(spacing: 6) {
                HStack {
                    Button(strings.catalog("catalog.cancel"), role: .cancel, action: close)
                        .ledgerCalendarGlassButton()
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier(accessibilityID + "-cancel")
                    Spacer()
                    Button(strings.catalog("catalog.inputApply")) {
                        guard time == draft.original else { return }
                        time = draft.time
                        if draft.editedSecond { onSecondEdit?() }
                        close()
                    }
                    .ledgerCalendarGlassButton(prominent: true)
                    .keyboardShortcut(dialFocused ? nil : .defaultAction)
                    .accessibilityIdentifier(accessibilityID + "-apply")
                    .disabled(time != draft.original)
                }
            }
        }
        .padding(14)
        .frame(width: 292)
        .focusSection()
        .onExitCommand(perform: close)
    }

    private func heading(for part: LedgerClockPart) -> some View {
        let value = draft.time.displayValue(for: part, usesTwelveHourClock: isTwelveHour)
        let number = String(format: part == .hour && isTwelveHour ? "%d" : "%02d", value)
        let selected = draft.mode == part
        let glassOnSelected = (hoveredPart ?? draft.mode) == draft.mode
        let space = headingSpace
        return Button {
            draft.mode = part
        } label: {
            Text(number)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .contentShape(Capsule())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(selected ? (glassOnSelected ? palette.primaryText : palette.accent) : .primary)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: draft.mode)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: glassOnSelected)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { frame in
            headingFrames[part] = frame
        }
        .onHover { inside in
            if inside {
                setHoveredPart(part)
            }
        }
        .accessibilityLabel(modeLabel(part))
        .accessibilityValue(number)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(accessibilityID + "-mode-" + part.rawValue)
    }

    @ViewBuilder
    private var headingGlassHighlights: some View {
        let activePart = hoveredPart ?? draft.mode
        if let frame = headingFrames[activePart] {
            let isSelected = activePart == draft.mode
            let isHovered = hoveredPart == activePart
            Capsule()
                .fill(reduceTransparency ? (isSelected ? palette.primaryFill : Color.primary.opacity(0.08)) : .clear)
                .glassEffect(reduceTransparency
                    ? .identity
                    : (isSelected ? .regular.tint(palette.primaryFill).interactive() : .regular.interactive()),
                    in: .capsule)
                .shadow(color: reduceTransparency || !isHovered ? .clear : .black.opacity(0.08), radius: 3, y: 1)
                .frame(width: frame.width, height: frame.height)
                .scaleEffect(isHovered && !reduceMotion ? 1.05 : 1)
                .offset(x: frame.minX, y: frame.minY)
                .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.20), value: activePart)
                .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.20), value: isHovered)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func setHoveredPart(_ part: LedgerClockPart) {
        if hoveredPart != part {
            hoveredPart = part
        }
    }

    private func clearHoveredPart() {
        if hoveredPart != nil {
            hoveredPart = nil
        }
    }

    private func modeLabel(_ mode: LedgerClockPart) -> String {
        let key = switch mode {
        case .hour: "catalog.inputClockHour"
        case .minute: "catalog.inputClockMinute"
        case .second: "catalog.inputClockSecond"
        }
        return strings.catalog(key)
    }
}

private struct LedgerClockDial: View {
    @Binding var draft: LedgerClockDialDraft
    let strings: AppLocalization
    let label: String
    let accessibilityID: String
    let focus: FocusState<Bool>.Binding
    let focusOnAppear: Bool

    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var pointerValue: Int?
    @State private var hoveredValue: Int?

    private var scale: LedgerClockDialScale {
        LedgerClockDialScale(mode: draft.mode, usesTwelveHourClock: draft.usesTwelveHourClock)
    }

    private var spokenValue: String {
        let number = numberLabel(draft.selection)
        if draft.mode == .hour && draft.usesTwelveHourClock {
            let periods = strings.clockPeriods
            return number + " " + (draft.time.isAfternoon ? periods.afternoon : periods.morning)
        }
        return number
    }

    var body: some View {
        GeometryReader { geometry in
            let diameter = geometry.size.width
            dial(diameter: diameter)
                .id(draft.mode)
                .transition(.opacity)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: draft.mode)
                .contentShape(Circle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case .active(let location):
                        let point = CGPoint(x: location.x / diameter, y: location.y / diameter)
                        if scale.acceptsPointerStart(at: point), let value = scale.value(at: point) {
                            setHoveredValue(value)
                        } else {
                            clearHoveredValue()
                        }
                    case .ended:
                        clearHoveredValue()
                    }
                }
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($pointerValue) { gesture, value, _ in
                        value = pointedValue(gesture, diameter: diameter)
                    }
                    .onEnded { gesture in
                        if let value = pointedValue(gesture, diameter: diameter) {
                            focus.wrappedValue = true
                            draft.confirm(value)
                        }
                    })
        }
        .onChange(of: draft.mode) { _, _ in
            hoveredValue = nil
        }
        .focusable(interactions: .edit)
        .focused(focus)
        .onAppear { if focusOnAppear { focus.wrappedValue = true } }
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow], phases: [.down, .repeat]) { key in
            let modifiers: EventModifiers = [.command, .option, .control, .shift]
            guard key.modifiers.intersection(modifiers).isEmpty else { return .ignored }
            draft.step(by: key.key == .upArrow || key.key == .rightArrow ? 1 : -1)
            return .handled
        }
        .onKeyPress(keys: [.return, .space], phases: [.down, .repeat]) { key in
            guard key.modifiers.isEmpty else { return .ignored }
            if key.phase == .down { draft.confirm(draft.selection) }
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(spokenValue)
        .accessibilityAction { draft.confirm(draft.selection) }
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: draft.step(by: 1)
            case .decrement: draft.step(by: -1)
            @unknown default: break
            }
        }
        .accessibilityIdentifier(accessibilityID)
    }

    private func dial(diameter: CGFloat) -> some View {
        let selection = pointerValue ?? draft.selection
        let center = CGPoint(x: diameter / 2, y: diameter / 2)
        let mark = position(for: selection, diameter: diameter)
        let selectsUnlabeledTick = draft.mode != .hour && selection % 5 != 0
        let tip = selectsUnlabeledTick
            ? CGPoint(x: center.x + (mark.x - center.x) * 0.90, y: center.y + (mark.y - center.y) * 0.90)
            : mark
        let indicatorSize: CGFloat = selectsUnlabeledTick ? 9 : 28
        let isSecond = draft.mode == .second
        let isInnerSelection = draft.mode == .hour && !draft.usesTwelveHourClock && (selection == 0 || selection > 12)
        let ringDiameter = indicatorSize + (isInnerSelection ? -2 : 0)
        let activeHover = pointerValue == nil ? hoveredValue : nil
        let isHoveringSelection = activeHover == selection
        let handColor = palette.theme == .system && !palette.increasedContrast ? palette.primaryFill : palette.accent
        let dx = tip.x - center.x
        let dy = tip.y - center.y
        let distance = hypot(dx, dy)
        let trim = selectsUnlabeledTick ? 0 : (ringDiameter / 2 - 1)
        let handEnd = distance > trim
            ? CGPoint(x: center.x + dx * (distance - trim) / distance,
                      y: center.y + dy * (distance - trim) / distance)
            : center
        return ZStack {
            Circle()
                .fill(reduceTransparency ? Color(nsColor: .controlBackgroundColor) : palette.insetSurface.opacity(0.45))
                .glassEffect(reduceTransparency ? .identity : .regular, in: .circle)
                .shadow(color: palette.panelShadow.opacity(0.6), radius: 8, x: 0, y: 3)
            Circle()
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.primary.opacity(palette.increasedContrast ? 0.36 : 0.12),
                            Color.primary.opacity(palette.increasedContrast ? 0.22 : 0.05)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: palette.increasedContrast ? 1.25 : 0.75
                )
            Circle()
                .strokeBorder(Color.primary.opacity(palette.increasedContrast ? 0.12 : 0.035), lineWidth: 0.5)
                .padding(2.5)
            if focus.wrappedValue {
                Circle()
                    .strokeBorder(
                        palette.increasedContrast ? palette.selectionOutline : palette.selectionOutline.opacity(0.24),
                        lineWidth: palette.increasedContrast ? 1.5 : 0.85
                    )
                    .shadow(color: palette.increasedContrast ? .clear : handColor.opacity(0.14), radius: 4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            if draft.mode == .hour && !draft.usesTwelveHourClock {
                Circle()
                    .fill(Color.primary.opacity(reduceTransparency ? 0.035 : 0.026))
                    .overlay {
                        Circle()
                            .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.6)
                    }
                    .frame(width: diameter * 0.665, height: diameter * 0.665)
            } else if isSecond {
                Circle()
                    .strokeBorder(Color.secondary.opacity(0.16), style: StrokeStyle(lineWidth: 0.75, dash: [2, 3]))
                    .frame(width: diameter * 0.70, height: diameter * 0.70)
            }
            bezelTicks(center: center, diameter: diameter)
            if draft.mode != .hour {
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isSecond ? handColor : Color.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(reduceTransparency ? palette.panelSurface.opacity(0.92) : .clear, in: Capsule())
                    .glassEffect(reduceTransparency ? .identity : .regular, in: .capsule)
                    .overlay {
                        Capsule()
                            .strokeBorder(isSecond ? handColor.opacity(0.28) : palette.panelBorder, lineWidth: 0.5)
                    }
                    .position(x: center.x, y: center.y + diameter * 0.16)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            if let activeHover, !isHoveringSelection {
                let hoverMark = position(for: activeHover, diameter: diameter)
                let hoverUnlabeled = draft.mode != .hour && activeHover % 5 != 0
                let hoverPoint = hoverUnlabeled
                    ? CGPoint(x: center.x + (hoverMark.x - center.x) * 0.90,
                              y: center.y + (hoverMark.y - center.y) * 0.90)
                    : hoverMark
                let hoverInner = draft.mode == .hour && !draft.usesTwelveHourClock && (activeHover == 0 || activeHover > 12)
                let hoverDiameter: CGFloat = hoverUnlabeled ? 14 : (hoverInner ? 26 : 28)
                Circle()
                    .fill(reduceTransparency ? Color.primary.opacity(0.08) : .clear)
                    .glassEffect(reduceTransparency ? .identity : .regular.interactive(), in: .circle)
                    .shadow(color: reduceTransparency ? .clear : .black.opacity(0.08), radius: 3, y: 1)
                    .frame(width: hoverDiameter, height: hoverDiameter)
                    .scaleEffect(reduceMotion ? 1 : 1.08)
                    .position(hoverPoint)
                    .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.2), value: hoverPoint)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            Path { path in
                path.move(to: center)
                path.addLine(to: handEnd)
            }
            .stroke(handColor, style: StrokeStyle(lineWidth: isSecond ? 1.35 : 1.9, lineCap: .round))
            .shadow(color: handColor.opacity(0.18), radius: 2, y: 1)
            if selectsUnlabeledTick {
                Circle()
                    .fill(handColor.opacity(0.20))
                    .frame(width: 17, height: 17)
                    .position(tip)
            }
            Circle()
                .fill(reduceTransparency ? palette.primaryFill : .clear)
                .glassEffect(reduceTransparency ? .identity : .regular.tint(palette.primaryFill).interactive(), in: .circle)
                .frame(width: ringDiameter, height: ringDiameter)
                .scaleEffect((pointerValue != nil || isHoveringSelection) && !reduceMotion ? 1.1 : 1)
                .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.22), value: pointerValue != nil || isHoveringSelection)
                .shadow(color: handColor.opacity(0.24), radius: 4, x: 0, y: 1)
                .position(tip)
            Circle()
                .fill(handColor)
                .frame(width: 8.5, height: 8.5)
                .shadow(color: handColor.opacity(0.22), radius: 2, y: 1)
                .position(center)
            Circle()
                .fill(reduceTransparency ? Color(nsColor: .controlBackgroundColor) : palette.panelSurface)
                .frame(width: 3.5, height: 3.5)
                .position(center)
            ForEach(scale.labels, id: \.self) { value in
                let isInner = draft.mode == .hour && !draft.usesTwelveHourClock && (value == 0 || value > 12)
                let isSelected = value == selection
                Text(numberLabel(value))
                    .font(.system(size: isInner ? 11 : 13,
                                  weight: isSelected ? .bold : (isInner ? .regular : .medium),
                                  design: .rounded).monospacedDigit())
                    .foregroundStyle(isSelected ? palette.primaryText : (isInner ? Color.secondary : Color.primary))
                    .position(position(for: value, diameter: diameter))
            }
        }
    }

    private func bezelTicks(center: CGPoint, diameter: CGFloat) -> some View {
        let count = draft.mode == .hour ? 12 : 60
        let cardinalStep = draft.mode == .hour ? 3 : 15
        let majorStep = draft.mode == .hour ? 1 : 5
        let outer = diameter * 0.478
        let cardinalInner = diameter * 0.448
        let majorInner = diameter * 0.458
        let minorInner = diameter * 0.467
        return ZStack {
            Path { path in
                for index in 0..<count where index % cardinalStep == 0 {
                    let angle = CGFloat(index) * 2 * .pi / CGFloat(count)
                    let sinA = sin(angle)
                    let cosA = cos(angle)
                    path.move(to: CGPoint(x: center.x + cardinalInner * sinA, y: center.y - cardinalInner * cosA))
                    path.addLine(to: CGPoint(x: center.x + outer * sinA, y: center.y - outer * cosA))
                }
            }
            .stroke(Color.primary.opacity(0.36), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            Path { path in
                for index in 0..<count where index % majorStep == 0 && index % cardinalStep != 0 {
                    let angle = CGFloat(index) * 2 * .pi / CGFloat(count)
                    let sinA = sin(angle)
                    let cosA = cos(angle)
                    path.move(to: CGPoint(x: center.x + majorInner * sinA, y: center.y - majorInner * cosA))
                    path.addLine(to: CGPoint(x: center.x + outer * sinA, y: center.y - outer * cosA))
                }
            }
            .stroke(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
            if draft.mode != .hour {
                Path { path in
                    for index in 0..<count where index % majorStep != 0 {
                        let angle = CGFloat(index) * 2 * .pi / CGFloat(count)
                        let sinA = sin(angle)
                        let cosA = cos(angle)
                        path.move(to: CGPoint(x: center.x + minorInner * sinA, y: center.y - minorInner * cosA))
                        path.addLine(to: CGPoint(x: center.x + outer * sinA, y: center.y - outer * cosA))
                    }
                }
                .stroke(Color.secondary.opacity(0.18), style: StrokeStyle(lineWidth: 0.85, lineCap: .round))
            }
        }
    }

    private func numberLabel(_ value: Int) -> String {
        String(format: draft.mode == .hour && draft.usesTwelveHourClock ? "%d" : "%02d", value)
    }

    private func position(for value: Int, diameter: CGFloat) -> CGPoint {
        let point = scale.point(for: value)
        return CGPoint(x: point.x * diameter, y: point.y * diameter)
    }

    private func pointedValue(_ gesture: DragGesture.Value, diameter: CGFloat) -> Int? {
        let start = CGPoint(x: gesture.startLocation.x / diameter, y: gesture.startLocation.y / diameter)
        let point = CGPoint(x: gesture.location.x / diameter, y: gesture.location.y / diameter)
        return scale.acceptsPointerStart(at: start) ? scale.value(at: point) : nil
    }

    private func setHoveredValue(_ value: Int) {
        if hoveredValue == nil {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                hoveredValue = value
            }
        } else if hoveredValue != value {
            hoveredValue = value
        }
    }

    private func clearHoveredValue() {
        guard hoveredValue != nil else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
            hoveredValue = nil
        }
    }
}
