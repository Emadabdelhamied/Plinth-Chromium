import CoreGraphics
import PlinthModel
import PlinthSidebar

/// Where the page sits in a window, for each tab layout. Pure, in AppKit view coordinates
/// (origin bottom-left). The window draws its surface everywhere else and leaves this rect clear,
/// and the page's own window is placed under it.
public struct ContentGeometry: Equatable, Sendable {
    public var layout: TabLayout
    public var sidebarCollapsed: Bool
    /// The chrome is hidden (a page went full screen): the page fills the window.
    public var chromeHidden: Bool
    /// Room kept above the dock for its accessory row (group chips, a group suggestion).
    public var accessoryHeight: CGFloat
    /// In the sidebar layout, the address sits in a strip above the page instead of in the sidebar.
    public var addressOnTop: Bool

    public init(layout: TabLayout, sidebarCollapsed: Bool = false, chromeHidden: Bool = false, accessoryHeight: CGFloat = 0,
                addressOnTop: Bool = false) {
        self.layout = layout; self.sidebarCollapsed = sidebarCollapsed; self.chromeHidden = chromeHidden
        self.accessoryHeight = accessoryHeight; self.addressOnTop = addressOnTop
    }

    public static let accessoryRowHeight: CGFloat = 44

    /// The gap between the page and the window edge or the chrome.
    public static let margin: CGFloat = 8
    /// Height of the strip that holds the traffic lights in the dock layout.
    public static let titlebarHeight: CGFloat = 34
    public static let sidebarWidth: CGFloat = 264
    public static let railWidth: CGFloat = 60
    public static let cornerRadius: CGFloat = 12
    /// The overlay window (panels, flyout) starts this far below the window's top, clear of the traffic lights.
    public static let overlayTopInset: CGFloat = 30
    /// Height of the address field in the strip above the page.
    public static let addressStripHeight: CGFloat = 38
    /// Where the strip starts when the rail is narrower than the traffic lights beside it.
    public static let trafficLightsClearance: CGFloat = 80

    /// The room the dock takes along the bottom: the bar and the inset under it.
    public static var dockHeight: CGFloat {
        let m = BarMetrics.standard
        return m.barHeight + m.bottomInset
    }

    /// Width of the sidebar column (0 in the dock layout).
    public var sidebarColumnWidth: CGFloat {
        guard layout == .sidebar, !chromeHidden else { return 0 }
        return sidebarCollapsed ? Self.railWidth : Self.sidebarWidth
    }

    public func pageFrame(in size: CGSize) -> CGRect {
        if chromeHidden { return CGRect(origin: .zero, size: size) }
        let m = Self.margin
        // Widths and heights are clamped before the rect is made: CGRect would quietly flip a negative size.
        switch layout {
        case .dock:
            let bottom = Self.dockHeight + m + accessoryHeight
            return CGRect(x: m, y: bottom, width: max(0, size.width - 2 * m),
                          height: max(0, size.height - bottom - Self.titlebarHeight))
        case .sidebar:
            let left = sidebarColumnWidth
            // The rail is narrower than the traffic lights, so the page starts below them. With the
            // address above the page, the page starts below its strip instead.
            let top = showsAddressStrip ? m + Self.addressStripHeight + m : sidebarCollapsed ? Self.titlebarHeight : m
            return CGRect(x: left, y: m, width: max(0, size.width - left - m), height: max(0, size.height - m - top))
        }
    }

    /// The address strip shows: the sidebar layout, with the address above the page, chrome showing.
    public var showsAddressStrip: Bool { layout == .sidebar && addressOnTop && !chromeHidden }

    /// The address strip above the page, as wide as the page (clear of the traffic lights beside the
    /// rail), or nil when it doesn't show.
    public func addressStripFrame(in size: CGSize) -> CGRect? {
        guard showsAddressStrip else { return nil }
        let page = pageFrame(in: size)
        let left = max(page.minX, sidebarCollapsed ? Self.trafficLightsClearance : page.minX)
        return CGRect(x: left, y: size.height - Self.margin - Self.addressStripHeight,
                      width: max(0, page.maxX - left), height: Self.addressStripHeight)
    }

    /// The two panes of a split, left then right, `fraction` of the width going to the left one.
    public func splitFrames(in size: CGSize, fraction: Double) -> (CGRect, CGRect) {
        let page = pageFrame(in: size)
        let gap = Self.margin
        let f = min(max(fraction, 0.2), 0.8)
        let leftWidth = ((page.width - gap) * f).rounded()
        let left = CGRect(x: page.minX, y: page.minY, width: leftWidth, height: page.height)
        let right = CGRect(x: left.maxX + gap, y: page.minY, width: page.maxX - left.maxX - gap, height: page.height)
        return (left, right)
    }

    /// The left pane's share of the width when the divider's centre is at `x`, clamped to 0.2...0.8.
    public func splitFraction(forDividerAt x: CGFloat, in size: CGSize) -> Double {
        let page = pageFrame(in: size)
        let gap = Self.margin
        guard page.width > gap else { return 0.5 }
        let f = Double((x - gap / 2 - page.minX) / (page.width - gap))
        return min(max(f, 0.2), 0.8)
    }

    /// The gap between the two panes of a split, where the divider sits.
    public func splitDivider(in size: CGSize, fraction: Double) -> CGRect {
        let (left, right) = splitFrames(in: size, fraction: fraction)
        return CGRect(x: left.maxX, y: left.minY, width: right.minX - left.maxX, height: left.height)
    }

    public var cornerRadius: CGFloat { chromeHidden ? 0 : Self.cornerRadius }

    // MARK: Developer Tools panel

    /// The thin strip above the docked Developer Tools, with their close button.
    public static let inspectorHeaderHeight: CGFloat = 30
    public static let inspectorMinWidth: CGFloat = 320
    public static let inspectedPageMinWidth: CGFloat = 320
    /// The panel's share of the page area until the person drags it.
    public static let inspectorShare: CGFloat = 0.4

    /// A page's room with Developer Tools docked on its right: the page, the gap that resizes, and the panel
    /// (a header the shell draws over the tools' own window).
    public struct InspectorFrames: Equatable, Sendable {
        public var room: CGRect
        public var page: CGRect
        public var divider: CGRect
        public var header: CGRect
        public var tools: CGRect
        public var panel: CGRect { header.union(tools) }
    }

    /// `room` is the page's (a split pane, say); `areaWidth` the whole page area, which the default share is of;
    /// `width` the remembered width.
    public static func inspectorFrames(in room: CGRect, areaWidth: CGFloat, width: CGFloat?) -> InspectorFrames {
        let gap = min(margin, room.width)
        let panelWidth = inspectorWidth(clamping: width ?? (areaWidth * inspectorShare).rounded(), in: room)
        let page = CGRect(x: room.minX, y: room.minY, width: max(0, room.width - gap - panelWidth), height: room.height)
        let divider = CGRect(x: page.maxX, y: room.minY, width: gap, height: room.height)
        let headerHeight = min(inspectorHeaderHeight, room.height)
        let header = CGRect(x: divider.maxX, y: room.maxY - headerHeight, width: panelWidth, height: headerHeight)
        let tools = CGRect(x: divider.maxX, y: room.minY, width: panelWidth, height: room.height - headerHeight)
        return InspectorFrames(room: room, page: page, divider: divider, header: header, tools: tools)
    }

    /// The panel's width when the middle of the gap beside it is dragged to `x`.
    public static func inspectorWidth(forEdgeAt x: CGFloat, in room: CGRect) -> CGFloat {
        inspectorWidth(clamping: (room.maxX - x - margin / 2).rounded(), in: room)
    }

    /// Both keep their minimum; a room too narrow for that is shared equally.
    private static func inspectorWidth(clamping wanted: CGFloat, in room: CGRect) -> CGFloat {
        let available = max(0, room.width - margin)
        let most = available - inspectedPageMinWidth
        guard most >= inspectorMinWidth else { return (available / 2).rounded() }
        return min(max(wanted, inspectorMinWidth), most)
    }
}
