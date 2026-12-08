import AppKit
import SwiftUI

struct LedgerClockDialEditor: View {
    let title: String
    @Binding var time: LedgerLocalTime
    let strings: AppLocalization
    let accessibilityID: String
    private let original: LedgerLocalTime
    let focusOnAppear: Bool
    let close: () -> Void

    @State private var draft: LedgerLocalTime
    @State private var mode: LedgerClockDialMode = .hour

    init(title: String, time: Binding<LedgerLocalTime>, strings: AppLocalization,
         accessibilityID: String, focusOnAppear: Bool = false, close: @escaping () -> Void) {
        self.title = title
        self._time = time
        self.strings = strings
        self.accessibilityID = accessibilityID
        self.original = time.wrappedValue
        self._draft = State(initialValue: time.wrappedValue)
        self.focusOnAppear = focusOnAppear
        self.close = close
    }

    private var isTwelveHour: Bool { strings.usesTwelveHourClock }

    private var clockText: String {
        let hour = draft.displayValue(for: .hour, usesTwelveHourClock: isTwelveHour)
        return String(format: isTwelveHour ? "%d:%02d" : "%02d:%02d", hour, draft.minute)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(clockText)
                    .font(.title.monospacedDigit().weight(.semibold))
                    .accessibilityHidden(true)
                Spacer(minLength: 8)
                if isTwelveHour {
                    let periods = strings.clockPeriods
                    GlassSegmentedPicker(title: strings.catalog("catalog.inputClockPeriod"),
                                         selection: Binding(get: { draft.isAfternoon },
                                                            set: { draft = draft.settingAfternoon($0) }),
                                         options: [false, true], accessibilityID: accessibilityID + "-period") {
                        $0 ? periods.afternoon : periods.morning
                    }
                }
            }
            GlassSegmentedPicker(title: title, selection: $mode, options: [.hour, .minute],
                                 accessibilityID: accessibilityID + "-mode", label: modeLabel)
            LedgerClockDial(time: $draft, mode: $mode, strings: strings, label: modeLabel(mode),
                            accessibilityID: accessibilityID + "-face", focusOnAppear: focusOnAppear)
                .frame(width: 230, height: 230)
                .frame(maxWidth: .infinity)
            Divider()
            HStack {
                Button(strings.catalog("catalog.cancel"), role: .cancel, action: close)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier(accessibilityID + "-cancel")
                Spacer()
                Button(strings.catalog("catalog.inputApply")) {
                    guard time == original else { return }
                    time = draft
                    close()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(accessibilityID + "-apply")
                .disabled(time != original)
            }
        }
        .padding(12)
        .frame(width: 285)
        .focusSection()
        .onExitCommand(perform: close)
    }

    private func modeLabel(_ mode: LedgerClockDialMode) -> String {
        strings.catalog(mode == .hour ? "catalog.inputClockHour" : "catalog.inputClockMinute")
    }
}

private struct LedgerClockDial: View {
    @Binding var time: LedgerLocalTime
    @Binding var mode: LedgerClockDialMode
    let strings: AppLocalization
    let label: String
    let accessibilityID: String
    let focusOnAppear: Bool

    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @FocusState private var focused: Bool

    private var scale: LedgerClockDialScale {
        LedgerClockDialScale(mode: mode, usesTwelveHourClock: strings.usesTwelveHourClock)
    }

    private var selection: Int { time.displayValue(for: mode.part, usesTwelveHourClock: strings.usesTwelveHourClock) }

    private var spokenValue: String {
        let number = numberLabel(selection)
        if mode == .hour && strings.usesTwelveHourClock {
            let periods = strings.clockPeriods
            return number + " " + (time.isAfternoon ? periods.afternoon : periods.morning)
        }
        return number
    }

    var body: some View {
        GeometryReader { geometry in
            let diameter = geometry.size.width
            dial(diameter: diameter)
                .contentShape(Circle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if select(gesture, diameter: diameter) { focused = true }
                    }
                    .onEnded { gesture in
                        if select(gesture, diameter: diameter), mode == .hour { mode = .minute }
                    })
        }
        .focusable(interactions: .edit)
        .focused($focused)
        .onAppear { if focusOnAppear { focused = true } }
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow], phases: [.down, .repeat]) { key in
            let modifiers: EventModifiers = [.command, .option, .control, .shift]
            guard key.modifiers.intersection(modifiers).isEmpty else { return .ignored }
            step(by: key.key == .upArrow || key.key == .rightArrow ? 1 : -1)
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(spokenValue)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(by: 1)
            case .decrement: step(by: -1)
            @unknown default: break
            }
        }
        .accessibilityIdentifier(accessibilityID)
    }

    private func dial(diameter: CGFloat) -> some View {
        let center = CGPoint(x: diameter / 2, y: diameter / 2)
        let mark = position(for: selection, diameter: diameter)
        let selectsUnlabeledMinute = mode == .minute && selection % 5 != 0
        let tip = selectsUnlabeledMinute
            ? CGPoint(x: center.x + (mark.x - center.x) * 0.87, y: center.y + (mark.y - center.y) * 0.87)
            : mark
        let indicatorSize: CGFloat = selectsUnlabeledMinute ? 10 : 25
        return ZStack {
            Circle().fill(reduceTransparency ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(0.06))
            Circle().strokeBorder(focused ? palette.accent : .primary.opacity(0.15), lineWidth: focused ? 2 : 1)
            if mode == .minute {
                minuteTicks(center: center, diameter: diameter)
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

    private func minuteTicks(center: CGPoint, diameter: CGFloat) -> some View {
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
        String(format: mode == .hour && strings.usesTwelveHourClock ? "%d" : "%02d", value)
    }

    private func position(for value: Int, diameter: CGFloat) -> CGPoint {
        let point = scale.point(for: value)
        return CGPoint(x: point.x * diameter, y: point.y * diameter)
    }

    private func select(_ gesture: DragGesture.Value, diameter: CGFloat) -> Bool {
        let start = CGPoint(x: gesture.startLocation.x / diameter, y: gesture.startLocation.y / diameter)
        let point = CGPoint(x: gesture.location.x / diameter, y: gesture.location.y / diameter)
        guard scale.acceptsPointerStart(at: start), let value = scale.value(at: point),
              let updated = time.setting(mode.part, to: value, usesTwelveHourClock: strings.usesTwelveHourClock)
        else { return false }
        time = updated
        return true
    }

    private func step(by offset: Int) {
        time = time.stepping(mode.part, by: offset, usesTwelveHourClock: strings.usesTwelveHourClock)
    }
}
