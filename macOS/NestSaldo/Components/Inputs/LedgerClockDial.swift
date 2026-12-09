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
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 0) {
                    ForEach(LedgerClockPart.allCases, id: \.self) { part in
                        if part != .hour { Text(":").accessibilityHidden(true) }
                        heading(for: part)
                    }
                }
                .font(.title.monospacedDigit().weight(.semibold))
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
                .frame(width: 230, height: 230)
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
                .keyboardShortcut(dialFocused ? nil : .defaultAction)
                .accessibilityIdentifier(accessibilityID + "-apply")
                .disabled(time != draft.original)
            }
        }
        .padding(12)
        .frame(width: 285)
        .focusSection()
        .onExitCommand(perform: close)
    }

    private func heading(for part: LedgerClockPart) -> some View {
        let value = draft.time.displayValue(for: part, usesTwelveHourClock: isTwelveHour)
        let number = String(format: part == .hour && isTwelveHour ? "%d" : "%02d", value)
        return Button {
            draft.mode = part
        } label: {
            Text(number)
                .padding(.horizontal, 3)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(draft.mode == part ? palette.accent : .primary)
        .background(draft.mode == part ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .accessibilityLabel(modeLabel(part))
        .accessibilityValue(number)
        .accessibilityAddTraits(draft.mode == part ? .isSelected : [])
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
            ? CGPoint(x: center.x + (mark.x - center.x) * 0.87, y: center.y + (mark.y - center.y) * 0.87)
            : mark
        let indicatorSize: CGFloat = selectsUnlabeledTick ? 10 : 25
        return ZStack {
            Circle().fill(reduceTransparency ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(0.06))
            Circle().strokeBorder(focus.wrappedValue ? palette.accent : .primary.opacity(0.15),
                                  lineWidth: focus.wrappedValue ? 2 : 1)
            if draft.mode != .hour {
                ticks(center: center, diameter: diameter)
            }
            Path { path in
                path.move(to: center)
                path.addLine(to: tip)
            }
            .stroke(palette.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            Circle().fill(palette.accent).frame(width: 6, height: 6).position(center)
            Circle()
                .fill(palette.primaryFill)
                .frame(width: indicatorSize, height: indicatorSize)
                .position(tip)
            ForEach(scale.labels, id: \.self) { value in
                Text(numberLabel(value))
                    .font(.system(size: 13, weight: value == selection ? .semibold : .regular).monospacedDigit())
                    .foregroundStyle(value == selection ? palette.primaryText : Color.primary)
                    .position(position(for: value, diameter: diameter))
            }
        }
    }

    private func ticks(center: CGPoint, diameter: CGFloat) -> some View {
        Path { path in
            for value in scale.values where value % 5 != 0 {
                let point = position(for: value, diameter: diameter)
                let dx = point.x - center.x
                let dy = point.y - center.y
                path.move(to: CGPoint(x: center.x + dx * 1.06, y: center.y + dy * 1.06))
                path.addLine(to: CGPoint(x: center.x + dx * 1.12, y: center.y + dy * 1.12))
            }
        }
        .stroke(.secondary, style: StrokeStyle(lineWidth: 1, lineCap: .round))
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
