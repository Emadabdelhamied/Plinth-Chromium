import AppKit
import SwiftUI
import PlinthLoyalty
import PlinthModel

// The level-up card's own small window: like the resume card, a child of the browser window above its
// pages and below the overlay, exactly the size of the card, so its buttons get clicks and every click
// outside it still reaches the page. It moves and goes full screen with its window.

/// Never key, so the page keeps the keyboard.
final class LevelUpWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Takes the first click (its window is never key) and says when the pointer is on the card.
private final class LevelUpHostingView: NSHostingView<AnyView> {
    var onHover: ((Bool) -> Void)?
    private var tracking: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    // SwiftUI has tracking areas of its own that report here too: only this one counts.
    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if event.trackingArea === tracking { onHover?(true) }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if event.trackingArea === tracking { onHover?(false) }
    }
}

@MainActor final class LevelUpCards: LevelUpDisplay {
    /// How long a card stays when left alone, and after the pointer leaves it or the share sheet closes.
    static let stays: TimeInterval = 9
    static let staysAfterwards: TimeInterval = 4
    /// From the page's bottom edge to the card.
    private static let lift: CGFloat = 16

    private unowned let app: ChromiumApp
    /// A preview's share earns nothing.
    private lazy var previewSharer = ShareCardSharer(onShared: {})
    private(set) var window: LevelUpWindow?
    private(set) var host: WindowID?
    private var timeout: DispatchWorkItem?
    private var resignObserver: NSObjectProtocol?
    private var isSharing = false

    private var presenter: LevelUpPresenter? { app.loyalty?.celebration }

    init(app: ChromiumApp) {
        self.app = app
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.presenter?.appResigned() }
        }
    }

    /// Whether the next card is drawn without movement (the system's Reduce Motion, or a scripted check).
    var forcesStill = false
    private var still: Bool { forcesStill || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func present(_ news: LevelUpNews, in id: WindowID, isPreview: Bool) {
        remove(animated: false)
        guard let controller = app.controller(for: id) else { return }
        let still = self.still
        let view = LevelUpCardHost(app: app, news: news, still: still,
                                   onSee: { [weak self] in self?.see() },
                                   onShare: { [weak self] view in self?.share(news, isPreview: isPreview, from: view) },
                                   onDismiss: { [weak self] in self?.dismiss() })
        let content = LevelUpHostingView(rootView: AnyView(view))
        content.sizingOptions = [.intrinsicContentSize]
        let size = content.fittingSize
        content.frame = NSRect(origin: .zero, size: size)
        content.onHover = { [weak self] inside in
            guard let self, !self.isSharing else { return }
            if inside { self.timeout?.cancel() } else { self.startTimeout(after: Self.staysAfterwards) }
        }

        let card = LevelUpWindow(contentRect: content.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        card.isOpaque = false
        card.backgroundColor = .clear
        // The system's shadow, not a drawn one: it takes no clicks, so nothing outside the card does.
        card.hasShadow = true
        card.isReleasedWhenClosed = false
        card.animationBehavior = .none
        card.contentView = content
        window = card
        host = id

        let target = frame(for: size, in: controller)
        card.setFrame(still ? target : target.offsetBy(dx: 0, dy: -14), display: true)
        card.alphaValue = 0
        controller.window.addChildWindow(card, ordered: .above)
        controller.keepOverlayOnTop()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = still ? 0.2 : 0.35
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            card.animator().alphaValue = 1
            if !still { card.animator().setFrame(target, display: true) }
        } completionHandler: { [weak card] in
            MainActor.assumeIsolated { card?.invalidateShadow() }
        }
        startTimeout(after: Self.stays)
        // VoiceOver hears it without the focus moving.
        NSAccessibility.post(element: controller.window, notification: .announcementRequested, userInfo: [
            .announcement: "\(news.title). \(news.unlockText)", .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    func remove(animated: Bool) {
        timeout?.cancel()
        timeout = nil
        isSharing = false
        host = nil
        guard let card = window else { return }
        window = nil
        let gone = {
            card.parent?.removeChildWindow(card)
            card.orderOut(nil)
        }
        guard animated, card.parent?.isVisible == true, card.isVisible else { return gone() }
        card.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            card.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { gone() }
        }
    }

    /// Follows its window's size; a page that went full screen is left alone.
    func layout(in controller: BrowserWindowController) {
        guard let card = window, host == controller.windowID else { return }
        if controller.chrome.chromeHidden { presenter?.remove(); return }
        let target = frame(for: card.frame.size, in: controller)
        if card.frame != target { card.setFrame(target, display: true) }
    }

    /// Bottom centre of the page, kept inside the window however small it is.
    private func frame(for size: CGSize, in controller: BrowserWindowController) -> NSRect {
        let bounds = controller.window.contentView?.bounds.size ?? controller.window.frame.size
        let page = controller.window.convertToScreen(controller.geometry.pageFrame(in: bounds))
        let y = min(page.minY + Self.lift, controller.window.frame.maxY - ContentGeometry.titlebarHeight - size.height)
        return NSRect(x: (page.midX - size.width / 2).rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    private func startTimeout(after delay: TimeInterval) {
        timeout?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.presenter?.timedOut() }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: Buttons

    func see() {
        presenter?.acknowledge()
        presenter?.remove()
        app.showSettings()
        SettingsWindowController.shared?.select(section: SettingsSection.loyalty.rawValue)
    }

    func share(_ news: LevelUpNews, isPreview: Bool, from view: NSView) {
        guard let loyalty = app.loyalty else { return }
        presenter?.acknowledge()
        var content = ShareCard.content(for: loyalty.engine, appIcon: app.settings.value.appIcon)
        if isPreview {
            content.level = news.level
            content.points = news.level.threshold
        }
        // The card waits while the share sheet is up, since the sheet opens from it (and not for ever,
        // should the sheet never say it closed).
        isSharing = true
        startTimeout(after: 120)
        let card = window
        (isPreview ? previewSharer : loyalty.cardSharer).present(content, from: view) { [weak self] in
            guard let self, self.window === card else { return }
            self.isSharing = false
            self.startTimeout(after: Self.staysAfterwards)
        }
    }

    func dismiss() {
        presenter?.acknowledge()
        presenter?.remove()
    }
}

/// The card with the app's accent, read here so it follows the colour scheme.
private struct LevelUpCardHost: View {
    let app: ChromiumApp
    var news: LevelUpNews
    var still: Bool
    var onSee: () -> Void
    var onShare: (NSView) -> Void
    var onDismiss: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        LevelUpCardView(news: news, accent: app.accent(scheme), still: still,
                        onSee: onSee, onShare: onShare, onDismiss: onDismiss)
            .fixedSize()
    }
}

extension ChromiumApp {
    /// Where the person is now, as far as a waiting level-up is concerned.
    var levelUpMoment: LevelUpMoment {
        guard let loyalty else { return LevelUpMoment(appIsActive: false) }
        var moment = LevelUpMoment(isQuiet: loyalty.silentUntil.map { Date() < $0 } ?? false,
                                   appIsActive: NSApp.isActive || loyalty.assumesActive)
        moment.front = frontBrowserController.map { controller in
            LevelUpMoment.Front(
                window: controller.windowID, isPrivate: controller.isPrivate,
                isOnScreen: controller.window.isVisible && !controller.window.isMiniaturized && controller.window.isOnActiveSpace,
                isBusy: controller.chrome.panel != .none || controller.peek != nil || controller.chrome.chromeHidden || welcome != nil)
        }
        return moment
    }

    /// The browser window the person is in: none while Settings, a mini window or another window is in front.
    var frontBrowserController: BrowserWindowController? {
        guard var top = NSApp.keyWindow ?? NSApp.mainWindow else {
            return loyalty?.assumesActive == true ? keyController : nil
        }
        // Pages, the overlay and the cards are children of their browser window.
        while let parent = top.parent { top = parent }
        return allControllers.first { $0.window === top }
    }
}
