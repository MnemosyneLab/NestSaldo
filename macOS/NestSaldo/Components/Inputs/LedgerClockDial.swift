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

    @State private var draft: LedgerClockDialDraft
    @FocusState private var dialFocused: Bool
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                .background(palette.insetSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.panelBorder, lineWidth: palette.increasedContrast ? 1 : 0.5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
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
            HStack {
                Button(strings.catalog("catalog.cancel"), role: .cancel, action: close)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier(accessibilityID + "-cancel")
                Spacer()
                Button(strings.catalog("catalog.inputApply")) {
                    guard time == draft.original else { return }
                    time = draft.time
                    if draft.editedSecond { onSecondEdit?() }
                    close()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(dialFocused ? nil : .defaultAction)
                .accessibilityIdentifier(accessibilityID + "-apply")
                .disabled(time != draft.original)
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
        return Button {
            draft.mode = part
        } label: {
            Text(number)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(selected ? palette.accent : .primary)
        .background(selected ? palette.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: draft.mode)
        .accessibilityLabel(modeLabel(part))
        .accessibilityValue(number)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(accessibilityID + "-mode-" + part.rawValue)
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
        return ZStack {
            Circle()
                .fill(reduceTransparency ? Color(nsColor: .controlBackgroundColor) : palette.insetSurface)
                .shadow(color: palette.panelShadow.opacity(0.6), radius: 6, x: 0, y: 2)
            Circle()
                .strokeBorder(focus.wrappedValue ? palette.accent : palette.panelBorder,
                              lineWidth: focus.wrappedValue ? 1.75 : (palette.increasedContrast ? 1 : 0.75))
            if draft.mode == .hour && !draft.usesTwelveHourClock {
                Circle()
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.75)
                    .frame(width: diameter * 0.678, height: diameter * 0.678)
            } else if isSecond {
                Circle()
                    .strokeBorder(Color.secondary.opacity(0.18), style: StrokeStyle(lineWidth: 0.75, dash: [2, 3]))
                    .frame(width: diameter * 0.70, height: diameter * 0.70)
            }
            bezelTicks(center: center, diameter: diameter)
            if draft.mode != .hour {
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isSecond ? palette.accent : Color.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(palette.panelSurface.opacity(0.92), in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(isSecond ? palette.accent.opacity(0.3) : palette.panelBorder, lineWidth: 0.5)
                    }
                    .position(x: center.x, y: center.y + diameter * 0.16)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            Path { path in
                path.move(to: center)
                path.addLine(to: tip)
            }
            .stroke(palette.accent, style: StrokeStyle(lineWidth: isSecond ? 1.4 : 2.1, lineCap: .round))
            if selectsUnlabeledTick {
                Circle()
                    .fill(palette.accent.opacity(0.20))
                    .frame(width: 17, height: 17)
                    .position(tip)
            }
            Circle()
                .fill(palette.primaryFill)
                .frame(width: ringDiameter, height: ringDiameter)
                .shadow(color: palette.accent.opacity(0.28), radius: 4, x: 0, y: 1)
                .position(tip)
            Circle()
                .fill(palette.accent)
                .frame(width: 9, height: 9)
                .position(center)
            Circle()
                .fill(palette.panelSurface)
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
        let outer = diameter * 0.486
        let majorInner = diameter * 0.464
        let minorInner = diameter * 0.474
        return ZStack {
            Path { path in
                for index in 0..<count where draft.mode == .hour || index % 5 == 0 {
                    let angle = CGFloat(index) * 2 * .pi / CGFloat(count)
                    let sinA = sin(angle)
                    let cosA = cos(angle)
                    path.move(to: CGPoint(x: center.x + majorInner * sinA, y: center.y - majorInner * cosA))
                    path.addLine(to: CGPoint(x: center.x + outer * sinA, y: center.y - outer * cosA))
                }
            }
            .stroke(Color.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
            if draft.mode != .hour {
                Path { path in
                    for index in 0..<count where index % 5 != 0 {
                        let angle = CGFloat(index) * 2 * .pi / CGFloat(count)
                        let sinA = sin(angle)
                        let cosA = cos(angle)
                        path.move(to: CGPoint(x: center.x + minorInner * sinA, y: center.y - minorInner * cosA))
                        path.addLine(to: CGPoint(x: center.x + outer * sinA, y: center.y - outer * cosA))
                    }
                }
                .stroke(Color.secondary.opacity(0.22), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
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
}
