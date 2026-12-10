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
    @State private var transitionDirection = 1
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

    private var modeAnimation: Animation? {
        reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.14)
    }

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
            LedgerClockDial(draft: $draft, transitionDirection: $transitionDirection, strings: strings,
                            label: modeLabel(draft.mode), accessibilityID: accessibilityID + "-face",
                            focus: $dialFocused, focusOnAppear: focusOnAppear)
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
            selectMode(part)
        } label: {
            Text(number)
                .contentTransition(reduceMotion ? .identity : .numericText(value: Double(value)))
                .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.14), value: value)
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

    private func selectMode(_ target: LedgerClockPart) {
        guard draft.mode != target else { return }
        transitionDirection = LedgerClockDial.partOrder(target) >= LedgerClockDial.partOrder(draft.mode) ? 1 : -1
        withAnimation(modeAnimation) {
            draft.mode = target
        }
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
    @Binding var transitionDirection: Int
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
    @State private var handAngle: Double
    @State private var handRadius: CGFloat
    @State private var handRingDiameter: CGFloat
    @State private var handLineWidth: CGFloat
    @State private var handHaloOpacity: Double

    init(draft: Binding<LedgerClockDialDraft>, transitionDirection: Binding<Int>, strings: AppLocalization,
         label: String, accessibilityID: String, focus: FocusState<Bool>.Binding, focusOnAppear: Bool) {
        self._draft = draft
        self._transitionDirection = transitionDirection
        self.strings = strings
        self.label = label
        self.accessibilityID = accessibilityID
        self.focus = focus
        self.focusOnAppear = focusOnAppear
        let initial = Self.pose(for: draft.wrappedValue.selection, mode: draft.wrappedValue.mode,
                                usesTwelveHourClock: draft.wrappedValue.usesTwelveHourClock)
        self._handAngle = State(initialValue: initial.angle)
        self._handRadius = State(initialValue: initial.normalizedRadius)
        self._handRingDiameter = State(initialValue: initial.ringDiameter)
        self._handLineWidth = State(initialValue: initial.lineWidth)
        self._handHaloOpacity = State(initialValue: initial.haloOpacity)
    }

    private struct HandPose {
        let angle: Double
        let normalizedRadius: CGFloat
        let ringDiameter: CGFloat
        let lineWidth: CGFloat
        let haloOpacity: Double
    }

    private struct HandTarget: Equatable {
        let mode: LedgerClockPart
        let value: Int
        let dragging: Bool
    }

    static func partOrder(_ part: LedgerClockPart) -> Int {
        switch part {
        case .hour: 0
        case .minute: 1
        case .second: 2
        }
    }

    private static func pose(for value: Int, mode: LedgerClockPart, usesTwelveHourClock: Bool) -> HandPose {
        let scale = LedgerClockDialScale(mode: mode, usesTwelveHourClock: usesTwelveHourClock)
        let unit = scale.point(for: value)
        let selectsUnlabeledTick = mode != .hour && value % 5 != 0
        let dx = unit.x - 0.5
        let dy = unit.y - 0.5
        let baseRadius = hypot(dx, dy)
        let normalizedRadius = selectsUnlabeledTick ? baseRadius * 0.90 : baseRadius
        let angle = atan2(Double(dy), Double(dx))
        let isInnerSelection = mode == .hour && !usesTwelveHourClock && (value == 0 || value > 12)
        let indicatorSize: CGFloat = selectsUnlabeledTick ? 9 : 28
        let ringDiameter = indicatorSize + (isInnerSelection ? -2 : 0)
        return HandPose(
            angle: angle,
            normalizedRadius: normalizedRadius,
            ringDiameter: ringDiameter,
            lineWidth: mode == .second ? 1.35 : 1.9,
            haloOpacity: selectsUnlabeledTick ? 1 : 0
        )
    }

    private static func shortestAngle(from current: Double, to rawTarget: Double) -> Double {
        var delta = (rawTarget - current).truncatingRemainder(dividingBy: 2 * .pi)
        if delta > .pi { delta -= 2 * .pi }
        if delta <= -.pi { delta += 2 * .pi }
        return current + delta
    }

    private var scale: LedgerClockDialScale {
        LedgerClockDialScale(mode: draft.mode, usesTwelveHourClock: draft.usesTwelveHourClock)
    }

    private var activeSelection: Int {
        pointerValue ?? draft.selection
    }

    private var handTarget: HandTarget {
        HandTarget(mode: draft.mode, value: activeSelection, dragging: pointerValue != nil)
    }

    private var modeAnimation: Animation? {
        reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.14)
    }

    private var handAnimation: Animation? {
        reduceMotion ? nil : .spring(duration: 0.38, bounce: 0.16)
    }

    private var dialFaceTransition: AnyTransition {
        if reduceMotion { return .identity }
        let enterScale: CGFloat = transitionDirection >= 0 ? 0.84 : 1.14
        let exitScale: CGFloat = transitionDirection >= 0 ? 1.14 : 0.84
        let enterAngle: Angle = .degrees(transitionDirection >= 0 ? -10 : 10)
        let exitAngle: Angle = .degrees(transitionDirection >= 0 ? 10 : -10)
        return .asymmetric(
            insertion: .opacity
                .combined(with: .scale(scale: enterScale))
                .combined(with: .modifier(active: DialRotationModifier(angle: enterAngle),
                                          identity: DialRotationModifier(angle: .zero))),
            removal: .opacity
                .combined(with: .scale(scale: exitScale))
                .combined(with: .modifier(active: DialRotationModifier(angle: exitAngle),
                                          identity: DialRotationModifier(angle: .zero)))
        )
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
                            confirmValue(value)
                        }
                    })
        }
        .onChange(of: draft.mode) { _, _ in
            hoveredValue = nil
        }
        .onChange(of: handTarget) { _, target in
            syncHand(to: target)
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
            if key.phase == .down { confirmValue(draft.selection) }
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(spokenValue)
        .accessibilityAction { confirmValue(draft.selection) }
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: draft.step(by: 1)
            case .decrement: draft.step(by: -1)
            @unknown default: break
            }
        }
        .accessibilityIdentifier(accessibilityID)
    }

    private func confirmValue(_ value: Int) {
        transitionDirection = 1
        withAnimation(modeAnimation) {
            draft.confirm(value)
        }
    }

    private func syncHand(to target: HandTarget) {
        let next = Self.pose(for: target.value, mode: target.mode, usesTwelveHourClock: draft.usesTwelveHourClock)
        let targetAngle = Self.shortestAngle(from: handAngle, to: next.angle)
        let animation: Animation? = target.dragging ? nil : handAnimation
        withAnimation(animation) {
            handAngle = targetAngle
            handRadius = next.normalizedRadius
            handRingDiameter = next.ringDiameter
            handLineWidth = next.lineWidth
            handHaloOpacity = next.haloOpacity
        }
    }

    private func dial(diameter: CGFloat) -> some View {
        let selection = activeSelection
        let center = CGPoint(x: diameter / 2, y: diameter / 2)
        let activeHover = pointerValue == nil ? hoveredValue : nil
        let isHoveringSelection = activeHover == selection
        let handColor = palette.theme == .system && !palette.increasedContrast ? palette.primaryFill : palette.accent

        return ZStack {
            // Anchored watch bezel stays rock-solid while the inner face and hand animate.
            watchCase(handColor: handColor)

            // Inner dial markings & unit badge zoom radially when switching precision.
            ZStack {
                dialBackdrop(center: center, diameter: diameter, handColor: handColor)
                    .id(draft.mode)
                    .transition(dialFaceTransition)
            }
            .clipShape(Circle())

            if let activeHover, !isHoveringSelection {
                hoverIndicator(for: activeHover, center: center, diameter: diameter)
            }

            // Persistent polar-animated clock hand sweeps along the shortest arc.
            ClockHandView(
                center: center,
                diameter: diameter,
                angle: handAngle,
                normalizedRadius: handRadius,
                ringDiameter: handRingDiameter,
                lineWidth: handLineWidth,
                unlabeledHaloOpacity: handHaloOpacity,
                handColor: handColor,
                primaryFill: palette.primaryFill,
                panelSurface: palette.panelSurface,
                reduceTransparency: reduceTransparency,
                isActive: pointerValue != nil || isHoveringSelection,
                reduceMotion: reduceMotion
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            // Numerals sit above the tinted glass ring so the selected number stays legible.
            ZStack {
                numeralsLayer(diameter: diameter, selection: selection)
                    .id(draft.mode)
                    .transition(dialFaceTransition)
            }
            .clipShape(Circle())
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func watchCase(handColor: Color) -> some View {
        ZStack {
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
        }
    }

    private func dialBackdrop(center: CGPoint, diameter: CGFloat, handColor: Color) -> some View {
        let isSecond = draft.mode == .second
        return ZStack {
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
        }
    }

    private func hoverIndicator(for value: Int, center: CGPoint, diameter: CGFloat) -> some View {
        let hoverMark = position(for: value, diameter: diameter)
        let hoverUnlabeled = draft.mode != .hour && value % 5 != 0
        let hoverPoint = hoverUnlabeled
            ? CGPoint(x: center.x + (hoverMark.x - center.x) * 0.90,
                      y: center.y + (hoverMark.y - center.y) * 0.90)
            : hoverMark
        let hoverInner = draft.mode == .hour && !draft.usesTwelveHourClock && (value == 0 || value > 12)
        let hoverDiameter: CGFloat = hoverUnlabeled ? 14 : (hoverInner ? 26 : 28)
        return Circle()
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

    private func numeralsLayer(diameter: CGFloat, selection: Int) -> some View {
        ZStack {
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

private struct DialRotationModifier: ViewModifier {
    let angle: Angle

    func body(content: Content) -> some View {
        content.rotationEffect(angle)
    }
}

private struct ClockHandView: View, @MainActor Animatable {
    let center: CGPoint
    let diameter: CGFloat
    var angle: Double
    var normalizedRadius: CGFloat
    var ringDiameter: CGFloat
    var lineWidth: CGFloat
    var unlabeledHaloOpacity: Double
    let handColor: Color
    let primaryFill: Color
    let panelSurface: Color
    let reduceTransparency: Bool
    let isActive: Bool
    let reduceMotion: Bool

    var animatableData: AnimatablePair<
        AnimatablePair<Double, CGFloat>,
        AnimatablePair<AnimatablePair<CGFloat, CGFloat>, Double>
    > {
        get {
            AnimatablePair(
                AnimatablePair(angle, normalizedRadius),
                AnimatablePair(AnimatablePair(ringDiameter, lineWidth), unlabeledHaloOpacity)
            )
        }
        set {
            angle = newValue.first.first
            normalizedRadius = newValue.first.second
            ringDiameter = newValue.second.first.first
            lineWidth = newValue.second.first.second
            unlabeledHaloOpacity = newValue.second.second
        }
    }

    var body: some View {
        let radius = normalizedRadius * diameter
        let cosA = CGFloat(cos(angle))
        let sinA = CGFloat(sin(angle))
        let tip = CGPoint(x: center.x + cosA * radius, y: center.y + sinA * radius)
        let trim = max(0, (ringDiameter / 2 - 1) * CGFloat(1 - unlabeledHaloOpacity))
        let handEnd = radius > trim
            ? CGPoint(x: center.x + cosA * (radius - trim), y: center.y + sinA * (radius - trim))
            : center

        ZStack {
            Path { path in
                path.move(to: center)
                path.addLine(to: handEnd)
            }
            .stroke(handColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .shadow(color: handColor.opacity(0.18), radius: 2, y: 1)

            if unlabeledHaloOpacity > 0.01 {
                Circle()
                    .fill(handColor.opacity(0.20 * unlabeledHaloOpacity))
                    .frame(width: 17, height: 17)
                    .position(tip)
            }

            Circle()
                .fill(reduceTransparency ? primaryFill : .clear)
                .glassEffect(reduceTransparency ? .identity : .regular.tint(primaryFill).interactive(), in: .circle)
                .frame(width: ringDiameter, height: ringDiameter)
                .scaleEffect(isActive && !reduceMotion ? 1.1 : 1)
                .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.22), value: isActive)
                .shadow(color: handColor.opacity(0.24), radius: 4, x: 0, y: 1)
                .position(tip)

            Circle()
                .fill(handColor)
                .frame(width: 8.5, height: 8.5)
                .shadow(color: handColor.opacity(0.22), radius: 2, y: 1)
                .position(center)

            Circle()
                .fill(reduceTransparency ? Color(nsColor: .controlBackgroundColor) : panelSurface)
                .frame(width: 3.5, height: 3.5)
                .position(center)
        }
    }
}
