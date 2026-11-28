import CoreGraphics
import Foundation

/// Where an extension's popup goes: hanging from its button, like Chrome's. Screen coordinates,
/// origin bottom-left.
public enum PopupPlacement {
    /// Chrome's limits for a toolbar popup.
    public static let minimum = CGSize(width: 25, height: 25)
    public static let maximum = CGSize(width: 800, height: 600)
    static let gap: CGFloat = 6
    static let edge: CGFloat = 8

    public static func frame(content: CGSize, anchor: CGRect, screen: CGRect) -> CGRect {
        let width = min(max(content.width, minimum.width), min(maximum.width, screen.width - 2 * edge))
        let height = min(max(content.height, minimum.height), min(maximum.height, screen.height - 2 * edge))
        // Opens towards the middle of the screen: a button on the right keeps the popup's right edge.
        var x = anchor.midX > screen.midX ? anchor.maxX - width : anchor.minX
        x = min(max(x, screen.minX + edge), screen.maxX - width - edge)
        // Below the button if it fits there, else above it (the sidebar's lower buttons).
        let below = anchor.minY - gap - height, above = anchor.maxY + gap
        var y = below
        if below < screen.minY + edge {
            y = above + height <= screen.maxY - edge ? above : screen.minY + edge
        }
        return CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded())
    }
}
