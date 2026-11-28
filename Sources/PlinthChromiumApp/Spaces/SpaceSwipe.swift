import AppKit
import PlinthModel

/// A two-finger sideways swipe over the chrome, turned into "next" or "previous" space.
struct SpaceSwipe {
    /// How far the fingers travel before the space changes.
    static let distance: CGFloat = 60

    private var travelled: CGFloat = 0
    /// nil until the gesture shows which way it is going.
    private var sideways: Bool?
    private var fired = false

    /// One scroll event of a trackpad gesture. `dx` and `dy` are the fingers' movement (left and up
    /// negative). `handled` events belong to the swipe and must not scroll anything.
    mutating func feed(began: Bool, ended: Bool, dx: CGFloat, dy: CGFloat) -> (handled: Bool, offset: Int?) {
        if began { self = SpaceSwipe() }
        if sideways == nil, abs(dx) + abs(dy) > 0.5 { sideways = abs(dx) > abs(dy) * 1.5 }
        guard sideways == true else { return (false, nil) }
        defer { if ended { sideways = false } }
        travelled += dx
        guard !fired, abs(travelled) >= Self.distance else { return (true, nil) }
        fired = true
        // Fingers to the left bring the next space in from the right.
        return (true, travelled < 0 ? 1 : -1)
    }
}

extension BrowserWindowController {
    /// Watches for swipes over the sidebar, or the dock and the strip above the page.
    func installSpaceSwipe() {
        swipeMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.takesSwipe(event) else { return event }
                return nil
            }
        }
    }

    private func takesSwipe(_ event: NSEvent) -> Bool {
        // Momentum after the fingers lift never switches again.
        guard !isPrivate, app.store.spaces.count > 1, event.hasPreciseScrollingDeltas, event.momentumPhase == [],
              event.phase != [], isSwipeArea(event) else { return false }
        let direction: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        let result = swipe.feed(began: event.phase.contains(.began),
                                ended: event.phase.contains(.ended) || event.phase.contains(.cancelled),
                                dx: event.scrollingDeltaX * direction, dy: event.scrollingDeltaY * direction)
        if let offset = result.offset { app.switchSpace(offset: offset, in: windowID) }
        return result.handled
    }

    private func isSwipeArea(_ event: NSEvent) -> Bool {
        let inFlyout = event.window === overlay && chrome.flyoutOpen
        guard event.window === window || inFlyout else { return false }
        let point = event.locationInWindow
        let height = window.contentView?.bounds.height ?? window.frame.height
        let g = geometry
        switch g.layout {
        case .sidebar:
            return point.x < (inFlyout ? ContentGeometry.sidebarWidth : g.sidebarColumnWidth)
        case .dock:
            // The strip along the top, and the dock itself unless it has pages of its own to scroll.
            return point.y > height - ContentGeometry.titlebarHeight
                || (point.y < ContentGeometry.dockHeight && !chrome.barScrolls)
        }
    }
}
