import SwiftUI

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
