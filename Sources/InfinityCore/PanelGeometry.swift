import Foundation
import CoreGraphics

public struct PanelGeometry {
    public let frame: CGRect
    public let gap: CGFloat
    public let bar: CGFloat

    public init(screen: CGRect, inset: CGFloat, left: CGRect?, right: CGRect?, menuHeight: CGFloat, expanded: Bool, sessionWings: Bool = false) {
        let middle: CGFloat
        if inset > 0, let left, let right, right.minX > left.maxX {
            gap = right.minX - left.maxX
            middle = (left.maxX + right.minX) / 2
            bar = inset
        } else {
            gap = 12
            middle = screen.midX
            bar = max(22, menuHeight)
        }
        let width = min(screen.width, max(gap + 128 + (sessionWings && !expanded ? 124 : 0), expanded ? 420 : 0))
        let height = min(screen.height, bar + (expanded ? 370 : 0))
        frame = CGRect(x: min(max(screen.minX, middle - width / 2), screen.maxX - width),
                       y: screen.maxY - height, width: width, height: height)
    }
}
