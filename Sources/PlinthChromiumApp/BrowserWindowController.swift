import AppKit
import Observation
import SwiftUI
import PlinthAI
import PlinthCEF
import PlinthModel
import PlinthSettings
import PlinthPanels
import PlinthStore

/// Per-window UI state the SwiftUI chrome reads.
@MainActor
@Observable
final class WindowChrome {
    enum Panel: Equatable {
        case none
        case command(text: String, newPage: Bool)
        case shelf
        case downloads
        case find
        /// Plinth's own history (⌘Y, see History.swift).
        case history
        /// Bookmarks and their folders (⌥⌘B, see Bookmarks.swift).
        case bookmarks
        /// The card shown after ⌘D (see Bookmarks.swift).
        case bookmark(id: UUID, isNew: Bool)
        /// Ask About This Page (⌘J, see Ask.swift).
        case ask
        /// The space editor; nil makes a new space (Spaces/SpaceEditor.swift).
        case space(SpaceID?)
    }

    var panel: Panel = .none
    var findNotFound = false
    /// The bar's last layout was compact (lets the engine add hysteresis).
    @ObservationIgnored var barWasCompact = false
    /// A page went full screen: the chrome steps aside and the page fills the window.
    var chromeHidden = false
    /// Pages whose Chromium window is showing under the hole, with where it sits (view coordinates).
    var attached: [PageID: CGRect] = [:]
    /// Shown while the selected page's window is still being made.
    var pendingFrames: [CGRect] = []
    var extensionsMenuOpen = false
    /// Which way the last space switch went (+1 to a later space), for the sidebar's slide.
    var spaceDirection = 1
    /// The dock's pages don't fit, so sideways scrolling over it belongs to them.
    @ObservationIgnored var barScrolls = false
    /// The collapsed sidebar is showing in full over the page while the pointer is on it.
    var flyoutOpen = false
    /// A short message, such as pages being put away on the shelf.
    var notice: String?
    /// The "where you left off" card, shown only after a site comes back from the shelf (ResumeCards.swift).
    var resumeCard: ResumeCard?
    /// The page inside the peek card, in view coordinates, once its window is showing (Peek/).
    var peekPage: CGRect?
    /// The page inside a popup's card, likewise (Popups/).
    var popupPage: CGRect?
    /// The gap between split panes (view coordinates), where the divider can be dragged.
    var splitDivider: CGRect?
    var draggingDivider = false
    /// Where each shown page's docked Developer Tools are (view coordinates), and the one being resized.
    var inspectors: [PageID: ContentGeometry.InspectorFrames] = [:]
    var draggingInspector: PageID?
    // Ask (Ask.swift).
    var askScope: AskScope = .page
    var askAnswer = ""
    var askStreaming = false
    var askMessage: String?
    var askQuestion = ""
}

/// A clear window above the pages that holds what floats over them: the panels and the sidebar's
/// hover flyout. It ignores the mouse whenever neither is showing, so the page gets every click.
final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// One Plinth window. It draws the chrome (dock or sidebar) and leaves room for the page; the selected
/// page's own Chromium window sits in that room as a child window above it, so it gets clicks and keys
/// directly. Panels and the sidebar flyout float above the page in a clear overlay window.
@MainActor
final class BrowserWindowController: NSObject, NSWindowDelegate, WindowPanels {
    unowned let app: ChromiumApp
    let windowID: WindowID
    let window: NSWindow
    let overlay: OverlayWindow
    let chrome = WindowChrome()
    private var flyoutClose: DispatchWorkItem?
    private var titleClickMonitor: Any?
    private var noticeTask: DispatchWorkItem?
    let isPrivate: Bool
    /// Pages currently placed under the hole, left to right.
    private(set) var shown: [PageID] = []
    private var frameSave: DispatchWorkItem?
    /// Swipes between spaces (Spaces/SpaceSwipe.swift).
    var swipe = SpaceSwipe()
    var swipeMonitor: Any?
    /// Reads and sums up the page for the resume card.
    var resumeTask: Task<Void, Never>?
    /// The resume card's own small window, made on first use.
    var resumeCardWindow: ResumeCardWindow?
    var resumeCardRetryPending = false
    var lastResumeCardSize: CGSize = .zero
    /// The link preview over the page, while one is showing (Peek/PeekWindowFeatures.swift).
    var peek: PeekController?
    /// The card holding a popup of a page on screen (Popups/PopupWindowFeatures.swift), made on first use.
    var popupCard: PopupCard?
    /// The answer being written for Ask.
    var askTask: Task<Void, Never>?
    /// The split's left share while the divider is being dragged; saved to the store when it's let go.
    private var liveSplitFraction: Double?
    /// The Developer Tools panel's width while its edge is being dragged; saved when it's let go.
    private var liveInspectorWidth: CGFloat?

    init(app: ChromiumApp, windowID: WindowID) {
        self.app = app
        self.windowID = windowID
        isPrivate = app.store.isPrivate(window: windowID)
        let saved = app.store.window(windowID)?.frame
        let frame = saved.flatMap { $0.count == 4 ? NSRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil }
            ?? NSRect(x: 0, y: 0, width: 1280, height: 820)
        window = NSWindow(contentRect: frame,
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        overlay = OverlayWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        // Lets the bridge find Plinth's windows (to float sign-in windows over them).
        window.identifier = NSUserInterfaceItemIdentifier("plinth.main")
        window.minSize = NSSize(width: 560, height: 380)
        // Transparent where the page shows through; clicks there pass to the page's window below.
        window.isOpaque = false
        window.backgroundColor = .clear
        window.delegate = self
        if saved == nil { window.center() } else { window.setFrame(frame, display: false) }
        let root = NSHostingView(rootView: WindowRoot(app: app, controller: self, chrome: chrome))
        root.frame = NSRect(origin: .zero, size: frame.size)
        root.autoresizingMask = [.width, .height]
        // By default the hosting view turns its SwiftUI content's size into the window's min and max
        // size, which locks the window. The window sizes the content, not the other way round.
        root.sizingOptions = []
        window.contentView = root

        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        overlay.hasShadow = false
        overlay.ignoresMouseEvents = true
        overlay.isReleasedWhenClosed = false
        let overlayRoot = NSHostingView(rootView: OverlayRoot(app: app, controller: self, chrome: chrome))
        overlayRoot.sizingOptions = []
        overlay.contentView = overlayRoot
        window.addChildWindow(overlay, ordered: .above)
        overlay.setFrame(overlayFrame, display: false)
        // A double-click in the title area zooms (or minimises) the window, as the Mac setting says.
        // SwiftUI covers the title bar here, so AppKit never sees those clicks on its own.
        titleClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, event.clickCount == 2, event.window === self.window,
                  self.isTitleArea(event.locationInWindow) else { return event }
            self.titleBarDoubleClicked()
            return nil
        }
        installSpaceSwipe()
        observeStore()
        refreshContent()
    }

    /// The strip along the top that acts as a title bar: everything above the page, away from buttons.
    func isTitleArea(_ point: NSPoint) -> Bool {
        let height = window.contentView?.bounds.height ?? window.frame.height
        guard point.y > height - 38 else { return false }
        // The address strip above the page is a field to click, not title bar.
        if let strip = geometry.addressStripFrame(in: window.contentView?.bounds.size ?? window.frame.size),
           strip.contains(point) { return false }
        switch geometry.layout {
        case .dock:
            // The extension buttons sit at the top right, the space switcher beside the traffic lights.
            return point.x < (window.contentView?.bounds.width ?? 0) - app.extensions.stripWidth(in: windowID)
                && point.x > 110 + CGFloat(app.store.spaces.count) * 30 + 110
        case .sidebar:
            let column = geometry.sidebarColumnWidth
            // Over the page's top margin, or the sidebar's header between the traffic lights and its buttons
            // (only the collapse button when back, forward and reload sit above the page).
            let buttons: CGFloat = geometry.showsAddressStrip ? 40 : 130
            return point.x > column || (point.x > 76 && point.x < column - buttons)
        }
    }

    private func titleBarDoubleClicked() {
        let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
        switch action {
        case "Minimize": window.performMiniaturize(nil)
        case "None": break
        default: window.performZoom(nil)
        }
    }

    var geometry: ContentGeometry {
        ContentGeometry(layout: app.prefs.value.tabLayout, sidebarCollapsed: app.prefs.value.sidebarCollapsed,
                        chromeHidden: chrome.chromeHidden,
                        accessoryHeight: app.prefs.value.tabLayout == .dock && hasAccessories ? ContentGeometry.accessoryRowHeight : 0,
                        addressOnTop: app.prefs.value.addressOnTop)
    }

    /// The geometry as SwiftUI should draw it: reads the observed state so views follow changes.
    func geometryForDrawing(_ chrome: WindowChrome) -> ContentGeometry {
        _ = chrome.chromeHidden
        _ = app.prefs.value
        return geometry
    }

    /// The dock shows group chips, or a suggestion to make a group, in a row above the bar.
    var hasAccessories: Bool {
        !app.store.groups(in: windowID).isEmpty || app.visibleGroupSuggestion(for: windowID) != nil
    }

    private var contentSize: CGSize { window.contentView?.bounds.size ?? window.frame.size }

    // MARK: Content

    private func observeStore() {
        withObservationTracking {
            _ = app.store.window(windowID)
            _ = app.store.pins
            _ = app.store.groups
            // The dock's row for a suggestion takes height from the page.
            _ = app.visibleGroupSuggestion(for: windowID)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.refreshContent()
                self.observeStore()
            }
        }
    }

    /// The pages to show, left to right: the selected page, and its split partner when the split is on.
    /// None on Home.
    private func pagesToShow() -> (ids: [PageID], fraction: Double) {
        guard let state = app.store.window(windowID), let selected = app.shownSelection(in: windowID) else { return ([], 0.5) }
        guard let split = state.split, split.contains(selected) else { return ([selected], 0.5) }
        let order = BarOrder.pageOrder(pins: app.store.pins(in: windowID), sites: state.sites)
        let leadingFirst = (order.firstIndex(of: split.leading) ?? 0) <= (order.firstIndex(of: split.trailing) ?? 0)
        return (leadingFirst ? [split.leading, split.trailing] : [split.trailing, split.leading],
                leadingFirst ? split.fraction : 1 - split.fraction)
    }

    func refreshContent() {
        // A store change that lands after Quit began would make a fresh browser that nothing then closes.
        guard !app.isTerminating else { return }
        app.dropStaleHome(windowID)
        let (ids, fraction) = pagesToShow()
        let size = contentSize
        let g = geometry
        let shownFraction = ids.count == 2 ? (liveSplitFraction ?? fraction) : fraction
        var rooms: [CGRect] = ids.count == 2
            ? { let (a, b) = g.splitFrames(in: size, fraction: shownFraction); return [a, b] }()
            : ids.isEmpty ? [] : [g.pageFrame(in: size)]
        // A page with Developer Tools open gives up the right of its room to them.
        let inspectors = dockInspectors(&rooms, pages: ids, in: size)
        if chrome.inspectors != inspectors { chrome.inspectors = inspectors }
        // A page shown as a device gets the device's screen, centred in its room (Devices/).
        let frames = app.devices.place(rooms, pages: ids, in: self)
        let divider = ids.count == 2 && !chrome.chromeHidden ? g.splitDivider(in: size, fraction: shownFraction) : nil
        if chrome.splitDivider != divider { chrome.splitDivider = divider }

        // Developer Tools can hold the keyboard: going out of sight with it, or taking it as they come back.
        let toolsHadKeys = inspectorHasKeyboard(shown) || popupHasKeyboard

        // A video playing in a page that is going out of sight floats on in picture in picture, and
        // comes back when its page does (AutoPictureInPicture.swift). Asked before the page is hidden.
        app.autoPictureInPicture.pagesLeft(shown.filter { !ids.contains($0) })
        app.autoPictureInPicture.pagesArrived(ids.filter { !shown.contains($0) })
        // Take away pages that are no longer on screen.
        for id in shown where !ids.contains(id) {
            app.pool.existing(id)?.attach(to: nil, frame: .zero, cornerRadius: 0)
            chrome.attached[id] = nil
        }
        let changed = shown != ids
        shown = ids
        if changed {
            for id in ids { if let b = app.pool.existing(id) { app.snapshots.schedule(id, browser: b) } }
        }

        var pending: [CGRect] = []
        for (id, frame) in zip(ids, frames) {
            guard let page = app.store.page(id) else { continue }
            let browser = app.pool.browser(for: page)
            if browser.hostWindow != nil {
                browser.attach(to: window, frame: window.convertToScreen(frame),
                              cornerRadius: app.devices.cornerRadius(for: id, in: windowID) ?? g.cornerRadius)
                if chrome.attached[id] != frame { chrome.attached[id] = frame }
                let tools = inspectors[id]?.tools
                browser.attachInspector(to: tools == nil ? nil : window, frame: tools.map(window.convertToScreen) ?? .zero)
            } else {
                pending.append(frame)   // drawn as a blank page until Chromium's window exists
            }
        }
        if chrome.pendingFrames != pending { chrome.pendingFrames = pending }
        dropResumeCardIfStale()
        syncResumeCardWindow()
        syncPeek()
        syncPopup()
        app.loyalty?.cards.layout(in: self)
        app.flutter.layoutBar(in: self)
        keepOverlayOnTop()
        for id in chrome.attached.keys where !ids.contains(id) { chrome.attached[id] = nil }
        app.nativeVideo.refreshAll()

        let name = app.shownSelection(in: windowID).flatMap { app.store.page($0)?.name } ?? "Lintel"
        window.title = (isPrivate ? "Private — " : "") + name
        if changed {
            closePeek()
            if chrome.panel == .find { chrome.panel = .none }
            if chrome.panel == .none, window.isKeyWindow || app.pool.existing(ids.first ?? PageID())?.hostWindow?.isKeyWindow == true
                || toolsHadKeys || inspectorHasKeyboard(ids) {
                focusPage()
            }
            // Showing the tools again can give their window the keyboard a turn later; it is the page's.
            if !inspectors.isEmpty {
                DispatchQueue.main.async { [weak self] in
                    if let self, self.inspectorHasKeyboard(self.shown) { self.focusPage() }
                }
            }
        }
    }

    // MARK: Developer Tools panel

    private func dockInspectors(_ rooms: inout [CGRect], pages: [PageID], in size: CGSize) -> [PageID: ContentGeometry.InspectorFrames] {
        // A page in full screen has the whole window.
        guard !chrome.chromeHidden else { return [:] }
        var docked: [PageID: ContentGeometry.InspectorFrames] = [:]
        let width = liveInspectorWidth ?? app.prefs.value.inspectorWidth.map { CGFloat($0) }
        for (index, id) in pages.enumerated() where index < rooms.count && app.pool.existing(id)?.inspectorWindow != nil {
            let frames = ContentGeometry.inspectorFrames(in: rooms[index], areaWidth: geometry.pageFrame(in: size).width, width: width)
            docked[id] = frames
            rooms[index] = frames.page
        }
        return docked
    }

    private func inspectorHasKeyboard(_ pages: [PageID]) -> Bool {
        pages.contains { app.pool.existing($0)?.inspectorWindow?.isKeyWindow == true }
    }

    /// The page's Developer Tools opened (they take the keyboard) or closed (the page takes it back).
    func inspectorChanged(_ id: PageID) {
        refreshContent()
        guard shown.contains(id), chrome.panel == .none, let browser = app.pool.existing(id) else { return }
        if browser.inspectorWindow != nil {
            browser.focusInspector()
        } else if NSApp.keyWindow == nil || NSApp.keyWindow === window || NSApp.keyWindow?.parent === window {
            browser.hostWindow?.makeKey()
            browser.focus()
        }
    }

    /// The panel's left edge moved to `x` (view coordinates).
    func dragInspectorEdge(of id: PageID, to x: CGFloat) {
        guard let room = chrome.inspectors[id]?.room else { return }
        chrome.draggingInspector = id
        liveInspectorWidth = ContentGeometry.inspectorWidth(forEdgeAt: x, in: room)
        refreshContent()
    }

    func endInspectorDrag() {
        chrome.draggingInspector = nil
        guard let width = liveInspectorWidth else { return }
        app.prefs.update { $0.inspectorWidth = Double(width) }
        liveInspectorWidth = nil
        refreshContent()
    }

    /// Double-clicking the edge goes back to the default share.
    func resetInspectorWidth() {
        app.prefs.update { $0.inspectorWidth = nil }
        refreshContent()
    }

    /// The split divider moved to `x` (view coordinates). The pages follow it at once; the store
    /// keeps the new size when the drag ends.
    func dragSplitDivider(to x: CGFloat) {
        guard shown.count == 2 else { return }
        chrome.draggingDivider = true
        liveSplitFraction = geometry.splitFraction(forDividerAt: x, in: contentSize)
        refreshContent()
    }

    func endSplitDividerDrag() {
        chrome.draggingDivider = false
        guard let live = liveSplitFraction else { return }
        liveSplitFraction = nil
        let (ids, _) = pagesToShow()
        guard ids.count == 2, let split = app.store.window(windowID)?.split else { refreshContent(); return }
        // The stored fraction belongs to the split's leading page, which may be shown on the right.
        app.store.setSplitFraction(ids.first == split.leading ? live : 1 - live, in: windowID)
        refreshContent()
    }

    /// Double-clicking the divider makes the two pages the same width.
    func resetSplitDivider() {
        app.store.setSplitFraction(0.5, in: windowID)
        refreshContent()
    }

    /// A page's Chromium window just appeared: put it in place if it should be showing.
    func hostReady(_ id: PageID) {
        if shown.contains(id) { refreshContent() }
    }

    func focusPage() {
        guard chrome.panel == .none else { return }
        // A popup over the page has the keyboard before it.
        if let popup = popupCard?.popup?.browser, popup.hostWindow != nil {
            popup.hostWindow?.makeKey()
            popup.focus()
            return
        }
        guard let id = shown.first, let browser = app.pool.existing(id) else { return }
        browser.hostWindow?.makeKey()
        browser.focus()
    }

    func setChromeHidden(_ hidden: Bool) {
        guard chrome.chromeHidden != hidden else { return }
        if hidden { closePeek() }
        chrome.chromeHidden = hidden
        refreshContent()
    }

    // MARK: Overlay

    /// The overlay takes the mouse only while something is showing in it.
    private func syncOverlay() {
        let interactive = chrome.panel != .none || chrome.flyoutOpen
        overlay.ignoresMouseEvents = !interactive
        if overlay.frame != overlayFrame { overlay.setFrame(overlayFrame, display: true) }
        keepOverlayOnTop()
    }

    /// The window less its title strip, so the traffic lights stay visible and usable under a panel.
    var overlayFrame: NSRect {
        var f = window.frame
        if !window.styleMask.contains(.fullScreen) { f.size.height -= ContentGeometry.overlayTopInset }
        return f
    }

    /// Pages are children of the window too; the resume card, the level-up card and the popup and peek cards with
    /// their pages (when showing) and then the overlay stay above all of them, with the welcome guide on top while it is open. Child windows stack in the order they were
    /// added, so those are re-added last when they aren't.
    func keepOverlayOnTop() {
        let floating: [NSWindow] = [resumeCardWindow, app.loyalty?.cards.window, app.flutter.barWindow(for: windowID), popupCard?.window,
                                    popupCard?.popup?.browser.hostWindow, peek?.window, peek?.browser?.hostWindow].compactMap { $0 }
            .filter { $0.parent === window } + [overlay] + [app.welcome?.window].compactMap { $0 }.filter { $0.parent === window }
        guard let children = window.childWindows,
              !zip(children.suffix(floating.count), floating).allSatisfy({ $0 === $1 }) || children.count < floating.count
        else { return }
        for w in floating { window.removeChildWindow(w) }
        for w in floating { window.addChildWindow(w, ordered: .above) }
        overlay.setFrame(overlayFrame, display: false)
    }

    /// Shows the full sidebar over the page while the pointer is on the rail.
    func openFlyout() {
        flyoutClose?.cancel()
        guard !chrome.flyoutOpen, chrome.panel == .none else { return }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { chrome.flyoutOpen = true }
        syncOverlay()
    }

    /// Closes the flyout shortly after the pointer leaves it (a quick return keeps it open).
    func closeFlyout(after delay: TimeInterval = 0.25) {
        flyoutClose?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.chrome.flyoutOpen else { return }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { self.chrome.flyoutOpen = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.syncOverlay() }
        }
        flyoutClose = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Shows a short notice over the page for a few seconds.
    func showNotice(_ text: String) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { chrome.notice = text }
        noticeTask?.cancel()
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.25)) { self?.chrome.notice = nil }
        }
        noticeTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: work)
    }

    // MARK: Panels

    var hasNoPanel: Bool { chrome.panel == .none }

    // MARK: Home (Home.swift)

    var isOnHome: Bool { app.isOnHome(windowID) }
    func goHome() { app.goHome(in: windowID) }
    func leaveHome() { app.leaveHome(windowID) }

    func showPanel(_ panel: WindowChrome.Panel) {
        if chrome.flyoutOpen { chrome.flyoutOpen = false }
        if panel != .none { closePeek() }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) { chrome.panel = panel }
        syncOverlay()
        if panel != .none { overlay.makeKey() }
    }

    func openCommandBar(newPage: Bool) {
        // A new page may open the homepage or a blank page (Settings) instead of the command bar.
        if newPage, case .open(let url) = NewPageAction.decide(app.settings.value) {
            closePeek()
            dismissPanel()
            app.store.openPage(url: url, in: windowID)
            refreshContent()
            return
        }
        let current = newPage ? "" : (app.shownSelection(in: windowID).flatMap { app.store.page($0)?.url.absoluteString } ?? "")
        showPanel(.command(text: current, newPage: newPage))
    }

    /// Home's search bar: it always searches, whatever a new page shows.
    func openHomeSearch() { showPanel(.command(text: "", newPage: true)) }

    func toggleShelf() {
        if chrome.panel == .shelf { dismissPanel() } else { showPanel(.shelf) }
    }

    func toggleDownloads() {
        if chrome.panel == .downloads { dismissPanel() } else { showPanel(.downloads) }
    }

    func openFind() {
        chrome.findNotFound = false
        showPanel(.find)
    }

    @discardableResult
    func dismissPanel() -> Bool {
        guard chrome.panel != .none else { return false }
        if chrome.panel == .ask { stopAsk() }
        if chrome.panel == .find, let id = shown.first { app.pool.existing(id)?.stopFinding() }
        withAnimation(.easeOut(duration: 0.18)) { chrome.panel = .none }
        syncOverlay()
        focusPage()
        return true
    }

    func submit(_ submission: CommandSubmission) {
        let store = app.store!
        // On Home nothing is replaced: what is typed opens a new page.
        let selected = app.shownSelection(in: windowID)
        dismissPanel()
        switch submission {
        case .text(let text, let newPage):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let url: URL
            switch app.resolver.resolve(trimmed) {
            case .url(let resolved):
                url = resolved
                store.recordSuggestionPick(url: resolved)
            case .search(let query): url = app.resolver.searchURL(for: query)
            }
            // A new page for a website a space claims opens in that space.
            if newPage || selected == nil, !isPrivate, case .url = app.resolver.resolve(trimmed),
               let space = store.space(forLink: url, fromApp: nil), space != store.window(windowID)?.spaceID {
                app.switchSpace(space, in: windowID)
                store.openPage(url: url, in: windowID, select: true, opener: nil)
                break
            }
            open(url, newPage: newPage || selected == nil, replacing: selected)
        case .result(let result):
            store.recordSuggestionPick(result)
            switch result.target {
            case .openPage(let page, let otherWindow):
                app.choose(page, in: otherWindow)
                if otherWindow != windowID { bringForward(otherWindow) }
            case .pin(let pin):
                if isPrivate, let url = store.url(of: result.target) {
                    open(url, newPage: true, replacing: selected)
                } else if let page = store.pins.first(where: { $0.id == pin })?.page.id {
                    app.choose(page, in: windowID)
                }
            case .shelf(let entry, let page):
                if isPrivate {
                    if let url = store.url(of: result.target) { open(url, newPage: true, replacing: selected) }
                } else {
                    let ids = store.restore(entry: entry, page: page, into: windowID)
                    refreshContent()
                    showResumeCard(forRestored: ids)
                }
            case .history(let url):
                open(url, newPage: true, replacing: selected)
            }
        }
        refreshContent()
    }

    private func open(_ url: URL, newPage: Bool, replacing selected: PageID?) {
        // An address typed from a pin that leaves the pin's site opens as an ordinary page, like a link would.
        let leavesPin = selected.flatMap { id in app.store.pins.first { $0.page.id == id } }
            .map { app.identity.key(for: url) != $0.key } ?? false
        if !newPage, !leavesPin, let selected {
            app.store.navigate(selected, to: url)
        } else {
            app.store.openPage(url: url, in: windowID, select: true, opener: nil)
        }
    }

    func find(_ text: String, backwards: Bool) {
        guard let id = shown.first, let browser = app.pool.existing(id) else { return }
        guard !text.isEmpty else { chrome.findNotFound = false; browser.stopFinding(); return }
        browser.find(text, forward: !backwards)
    }

    // MARK: Window delegate

    func saveFrame() {
        frameSave?.cancel()
        frameSave = nil
        let f = window.frame
        app.store.setFrame([f.origin.x, f.origin.y, f.size.width, f.size.height], for: windowID)
    }

    private func scheduleFrameSave() {
        frameSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveFrame() }
        frameSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func windowDidResize(_ notification: Notification) {
        overlay.setFrame(overlayFrame, display: true)
        refreshContent()
        scheduleFrameSave()
    }

    func windowDidMove(_ notification: Notification) { scheduleFrameSave() }

    func windowDidBecomeKey(_ notification: Notification) { app.mainWindowBecameKey(windowID) }

    /// The last window's close button quits (when that's the setting) rather than leaving Lintel running
    /// with no window. Quitting before the window goes keeps its pages for next time, as ⌘Q does.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard app.closingQuits(windowID) else { return true }
        NSApp.terminate(nil)
        return false
    }

    func windowWillClose(_ notification: Notification) {
        saveFrame()
        closePeek()
        popupCard?.tearDown()
        popupCard = nil
        for id in shown { app.pool.existing(id)?.attach(to: nil, frame: .zero, cornerRadius: 0) }
        resumeTask?.cancel()
        if let card = resumeCardWindow { window.removeChildWindow(card); card.orderOut(nil) }
        app.loyalty?.celebration.windowClosing(windowID)
        app.flutter.windowClosed(windowID)
        app.devices.windowClosed(windowID)
        window.removeChildWindow(overlay)
        overlay.orderOut(nil)
        if let titleClickMonitor { NSEvent.removeMonitor(titleClickMonitor) }
        if let swipeMonitor { NSEvent.removeMonitor(swipeMonitor) }
        swipeMonitor = nil
        titleClickMonitor = nil
        shown = []
        app.windowDidClose(windowID)
    }

    func windowDidEnterFullScreen(_ notification: Notification) { refreshContent() }
    func windowDidExitFullScreen(_ notification: Notification) { refreshContent() }
}
