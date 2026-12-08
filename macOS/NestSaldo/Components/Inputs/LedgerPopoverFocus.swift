import AppKit
import SwiftUI

// Native picker popovers own their close lifecycle and restore the actual
// responder of the source window when they close.
struct NativeLedgerPickerButton: NSViewRepresentable {
    let title: String
    let label: String
    let value: String
    let accessibilityID: String
    let symbol: String
    let iconOnly: Bool
    let help: String?
    let glassHorizontalInset: CGFloat?
    let fillsColumn: Bool
    let presentation: LedgerPickerTrigger.Presentation

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeNSView(context: Context) -> Trigger {
        let button = Trigger(frame: .zero)
        button.bezelStyle = .rounded
        button.setButtonType(.momentaryPushIn)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.target = context.coordinator
        button.action = #selector(Coordinator.activate(_:))
        return button
    }

    func updateNSView(_ button: Trigger, context: Context) {
        if context.coordinator.owner.symbol != symbol {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        context.coordinator.owner = self
        context.coordinator.environment = context.environment
        button.isBordered = glassHorizontalInset == nil
        button.glassHorizontalInset = glassHorizontalInset
        let displayedTitle = iconOnly ? "" : title
        if button.title != displayedTitle { button.title = displayedTitle }
        button.imagePosition = iconOnly ? .imageOnly : .imageLeading
        button.imageHugsTitle = glassHorizontalInset != nil || fillsColumn
        button.alignment = fillsColumn ? .left : .center
        button.toolTip = help
        if button.isEnabled != context.environment.isEnabled { button.isEnabled = context.environment.isEnabled }
        button.setAccessibilityIdentifier(accessibilityID)
        button.setAccessibilityLabel(label)
        button.setAccessibilityValue(value)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView button: Trigger, context: Context) -> CGSize? {
        guard fillsColumn, let width = proposal.width, width.isFinite else { return nil }
        return CGSize(width: width, height: button.intrinsicContentSize.height)
    }

    static func dismantleNSView(_ button: Trigger, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    final class Trigger: NSButton {
        var glassHorizontalInset: CGFloat? {
            didSet {
                if oldValue != glassHorizontalInset { invalidateIntrinsicContentSize() }
            }
        }

        override var intrinsicContentSize: NSSize {
            let size = super.intrinsicContentSize
            guard let glassHorizontalInset else { return size }
            let width = max(22, size.width) + 2 * glassHorizontalInset
            return NSSize(width: max(PageActionGlassMetrics.minimumWidth, width), height: PageActionGlassMetrics.height)
        }

        override func accessibilityFrame() -> NSRect {
            guard !isBordered, let window else { return super.accessibilityFrame() }
            return window.convertToScreen(convert(bounds, to: nil))
        }

        override var alignmentRectInsets: NSEdgeInsets {
            isBordered ? super.alignmentRectInsets : NSEdgeInsets()
        }

        override var acceptsFirstResponder: Bool { isEnabled }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 49, calendarKeyModifiers(event).isEmpty { // Space
                if !event.isARepeat { performClick(nil) }
                return
            }
            super.keyDown(with: event)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSPopoverDelegate {
        var owner: NativeLedgerPickerButton
        var environment = EnvironmentValues()

        private var popover: NSPopover?
        private var session: LedgerPickerPopoverSession?
        private weak var trigger: Trigger?
        private var returnFocusOnClose = false
        private var presentationID = UUID()

        init(owner: NativeLedgerPickerButton) { self.owner = owner }

        @objc func activate(_ button: Trigger) {
            guard button.isEnabled else { return }
            let content: (LedgerPickerPopoverSession) -> AnyView
            switch owner.presentation {
            case let .action(action):
                // SwiftUI restores the source responder when its panel closes.
                // A mouse press on a borderless AppKit button may not move it.
                if let window = button.window, window.firstResponder !== button {
                    window.makeFirstResponder(button)
                }
                action()
                return
            case let .popover(panel):
                content = panel
            }
            if let popover, popover.isShown {
                session?.close()
                return
            }
            guard let source = button.window else { return }
            let popover = NSPopover()
            let session = LedgerPickerPopoverSession(sourceWindow: source)
            session.close = { [weak self, weak popover] in
                guard let self, let popover, self.popover === popover else { return }
                self.returnFocusOnClose = true
                popover.performClose(nil)
            }

            let view = content(session)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { [weak popover] size in
                    guard let popover, size.width > 0, size.height > 0, popover.contentSize != size else { return }
                    popover.contentSize = size
                }
                .environment(\.themePalette, environment.themePalette)
                .environment(\.colorScheme, environment.colorScheme)
                .environment(\.locale, environment.locale)
                .environment(\.calendar, environment.calendar)
                .environment(\.timeZone, environment.timeZone)
                .tint(environment.themePalette.accent)
                .disclosureGroupStyle(FullWidthDisclosureStyle())
            let hosting = NSHostingController(rootView: view)
            popover.behavior = .transient
            popover.contentViewController = hosting
            popover.contentSize = hosting.view.fittingSize
            popover.delegate = self
            self.popover = popover
            self.session = session
            trigger = button
            returnFocusOnClose = false
            presentationID = UUID()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        }

        func popoverDidShow(_ notification: Notification) {
            guard (notification.object as? NSPopover) === popover else { return }
            session?.calendar?.takeFocus()
        }

        func popoverDidClose(_ notification: Notification) {
            guard (notification.object as? NSPopover) === popover else { return }
            let sourceWindow = session?.sourceWindow
            let button = trigger
            let closedID = presentationID
            let restore = returnFocusOnClose
            popover = nil
            session = nil
            trigger = nil
            returnFocusOnClose = false
            guard restore else { return }
            // Wait for AppKit to finish its close dispatch before overriding
            // the old responder it may have saved when this popover opened.
            DispatchQueue.main.async { [weak self, weak sourceWindow, weak button] in
                guard let self, self.presentationID == closedID, self.popover == nil,
                      let sourceWindow, sourceWindow.isVisible, let button,
                      button.window === sourceWindow, button.isEnabled, !button.isHiddenOrHasHiddenAncestor else { return }
                if !sourceWindow.isKeyWindow { sourceWindow.makeKey() }
                if sourceWindow.firstResponder !== button { sourceWindow.makeFirstResponder(button) }
            }
        }

        func tearDown() {
            returnFocusOnClose = false
            popover?.close()
        }
    }
}

@MainActor
final class LedgerPickerPopoverSession {
    weak var sourceWindow: NSWindow?
    weak var calendar: LedgerCalendarPopoverKeyboard.CalendarButton?
    var close: () -> Void = {}

    init(sourceWindow: NSWindow) { self.sourceWindow = sourceWindow }
}

@MainActor
private func calendarKeyModifiers(_ event: NSEvent) -> NSEvent.ModifierFlags {
    event.modifierFlags.intersection([.command, .control, .option, .shift])
}

// One native keyboard and AX control for the currently active date. The SwiftUI
// day cells keep their original drawing and click/VoiceOver actions.
struct LedgerCalendarPopoverKeyboard: NSViewRepresentable {
    let session: LedgerPickerPopoverSession
    let dateLabel: String
    let focusChanged: (Bool) -> Void
    let move: (Int) -> Void
    let select: () -> Void
    var isEditingText: () -> Bool = { false }

    func makeNSView(context: Context) -> CalendarButton {
        CalendarButton(owner: self)
    }

    func updateNSView(_ view: CalendarButton, context: Context) {
        view.owner = self
        view.setAccessibilityLabel(dateLabel)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CalendarButton, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height, width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    static func dismantleNSView(_ view: CalendarButton, coordinator: ()) {
        view.stop()
    }

    final class CalendarButton: NSButton {
        var owner: LedgerCalendarPopoverKeyboard
        private var monitor: Any?

        init(owner: LedgerCalendarPopoverKeyboard) {
            self.owner = owner
            super.init(frame: .zero)
            title = ""
            isBordered = false
            focusRingType = .none
            setButtonType(.momentaryPushIn)
            target = self
            action = #selector(selectDay)
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityIdentifier("ledger-calendar-active-day")
            setAccessibilityLabel(owner.dateLabel)
        }

        required init?(coder: NSCoder) { nil }

        override var acceptsFirstResponder: Bool { true }

        // This control represents keyboard focus for the grid. Pointer clicks
        // still go to each visible day cell.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            reportFocus()
            return accepted
        }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            reportFocus()
            return resigned
        }

        override func keyDown(with event: NSEvent) {
            if !handleCalendarKey(event) { super.keyDown(with: event) }
        }

        private func handleCalendarKey(_ event: NSEvent) -> Bool {
            guard calendarKeyModifiers(event).isEmpty else { return false }
            switch event.keyCode {
            case 123: owner.move(-1) // Left
            case 124: owner.move(1)  // Right
            case 125: owner.move(7)  // Down
            case 126: owner.move(-7) // Up
            case 36, 49, 76: // Return, Space, keypad Enter
                if !event.isARepeat { performClick(nil) }
            default: return false
            }
            return true
        }

        @objc private func selectDay() { owner.select() }

        private func reportFocus() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.owner.focusChanged(self.window?.firstResponder === self)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            owner.session.calendar = self
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let shouldDeliver = MainActor.assumeIsolated {
                    guard let self else { return true }
                    return self.shouldDeliver(event)
                }
                return shouldDeliver ? event : nil
            }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window, self.monitor != nil else { return }
                self.takeFocus()
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            if owner.session.calendar === self { owner.session.calendar = nil }
        }

        func takeFocus() {
            guard let window, window.isVisible else { return }
            if !window.isKeyWindow { window.makeKey() }
            if window.firstResponder !== self { window.makeFirstResponder(self) }
        }

        private func shouldDeliver(_ event: NSEvent) -> Bool {
            let source = owner.session.sourceWindow
            guard let window, window.isVisible, let eventWindow = event.window ?? NSApp.keyWindow,
                  eventWindow === window || eventWindow === source else { return true }
            let modifiers = calendarKeyModifiers(event)
            if event.keyCode == 53, modifiers.isEmpty { // Escape
                owner.session.close()
                return false
            }
            let targetsBackground = eventWindow !== window ||
                (window === source && window.firstResponder is NSTextView && !owner.isEditingText())
            if targetsBackground { takeFocus() }
            // An event addressed to the source window will not reach the
            // calendar's keyDown after focus moves. Handle it once here.
            if window.firstResponder === self, handleCalendarKey(event) { return false }
            if targetsBackground { return false }
            if event.keyCode == 48, modifiers.isEmpty || modifiers == .shift { // Tab or Shift-Tab
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, let window, self.window === window, self.monitor != nil else { return }
                    let source = self.owner.session.sourceWindow
                    if source?.isKeyWindow == true &&
                        (source !== window || (window.firstResponder is NSTextView && !self.owner.isEditingText())) {
                        self.takeFocus()
                    }
                }
            }
            return true
        }
    }
}
