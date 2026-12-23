import AppKit
import SwiftUI

enum WindowToolbarMetrics {
    static let sidebarOverlayWidth: CGFloat = 680

    static func actionInset(workspaceWidth: CGFloat) -> CGFloat {
        // The native toolbar already leaves four points outside the hosted item.
        let nativeMargin: CGFloat = 4
        if workspaceWidth < MainPageLayout.compactWidth { return 6 }
        return MainPageLayout.gutter(for: workspaceWidth) + MainPageLayout.inset - nativeMargin
    }

    static func titleInContent(windowWidth: CGFloat) -> Bool {
        // At minimum width, AppKit repeatedly invalidates hosted items
        // while trying to fit the title between navigation and page actions.
        windowWidth < 600
    }

    static func title(windowWidth: CGFloat, contentLeading: CGFloat, titleOrigin: CGFloat,
                      actionWidth: CGFloat) -> (leading: CGFloat, width: CGFloat) {
        let gap: CGFloat = 7
        let leading = titleOrigin > 0 ? max(gap, contentLeading - titleOrigin) : gap
        let available = windowWidth - titleOrigin - leading - actionWidth
        return (leading, max(32, available - 16))
    }
}

struct WindowToolbarBridge: NSViewRepresentable {
    let update: (CGFloat) -> Void

    func makeNSView(context: Context) -> PositionView { PositionView() }

    func updateNSView(_ view: PositionView, context: Context) {
        view.update = update
        view.report()
    }

    class PositionView: NSView {
        var update: ((CGFloat) -> Void)?
        private var previous: CGFloat?

        override func layout() {
            super.layout()
            report()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report()
        }

        func report() {
            guard window != nil else { return }
            let origin = convert(bounds.origin, to: nil).x.rounded()
            guard origin > 0, origin != previous else { return }
            previous = origin
            // Layout can run while SwiftUI is updating the hosted toolbar item.
            DispatchQueue.main.async { [weak self] in self?.update?(origin) }
        }
    }
}
