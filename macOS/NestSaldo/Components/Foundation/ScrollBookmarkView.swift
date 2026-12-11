import AppKit
import SwiftUI

/// AppKit already insets the document for a legacy scroller. Leave room
/// inside the document when a floating scroller can cover its trailing edge.
struct VerticalScrollView<Content: View>: View {
    var trailingPadding: CGFloat = 0
    @ViewBuilder let content: () -> Content

    @State private var scrollerStyle = NSScroller.preferredScrollerStyle
    @State private var overflows = false

    var body: some View {
        let overlayWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay)
        let inset = scrollerStyle == .overlay && overflows ? max(trailingPadding, overlayWidth) : trailingPadding
        ScrollView {
            content().padding(.trailing, inset)
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom
                > geometry.containerSize.height
        } action: { _, value in
            overflows = value
        }
        .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
            scrollerStyle = NSScroller.preferredScrollerStyle
        }
    }
}

enum PixelScrollObservation {
    case user(CGFloat)
    case layout(previous: CGFloat, current: CGFloat)
}

extension View {
    func onPixelScroll(_ position: Binding<ScrollPosition>,
                       observe: @escaping (PixelScrollObservation) -> Void) -> some View {
        onScrollGeometryChange(for: CGFloat.self) { geometry in
            max(0, geometry.contentOffset.y + geometry.contentInsets.top)
        } action: { previous, current in
            if position.wrappedValue.isPositionedByUser {
                observe(.user(current))
            } else {
                observe(.layout(previous: previous, current: current))
            }
        }
    }
}
