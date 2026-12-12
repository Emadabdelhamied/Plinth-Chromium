import AppKit
import Observation
import PlinthCEF
import PlinthModel

/// One popup: the very browser Chromium made for window.open, so the opener, postMessage and
/// window.close() keep working. Its delegate while it is a card; the pool takes over when it becomes a page.
@MainActor
@Observable
final class PopupPage: NSObject, @preconcurrency PCEFBrowserDelegate {
    @ObservationIgnored let browser: PCEFBrowser
    @ObservationIgnored let initialURL: URL
    @ObservationIgnored private unowned let center: PopupCenter
    var url: URL?
    var isLoading = true
    var progress = 0.0
    var canGoBack = false
    var canGoForward = false

    init(browser: PCEFBrowser, center: PopupCenter) {
        self.browser = browser
        self.center = center
        initialURL = URL(string: browser.address).flatMap { $0.scheme == nil ? nil : $0 } ?? URL(string: "about:blank")!
        url = initialURL
        super.init()
    }

    func browser(_ browser: PCEFBrowser, didChangeAddress address: String) {
        if let url = URL(string: address) { self.url = url }
    }

    func browser(_ browser: PCEFBrowser, didChangeTitle title: String) {}
    func browser(_ browser: PCEFBrowser, didChangeFaviconURL url: String?) {}

    func browserLoadingStateChanged(_ browser: PCEFBrowser) {
        isLoading = browser.isLoading
        canGoBack = browser.canGoBack
        canGoForward = browser.canGoForward
        if !browser.isLoading { progress = 1 }
    }

    func browser(_ browser: PCEFBrowser, didChangeProgress progress: Double) { self.progress = progress }

    func browser(_ browser: PCEFBrowser, openURL url: String, disposition: PCEFOpenDisposition, userGesture: Bool) -> Bool {
        let target = URL(string: url)
        switch LinkOpening.decide(LinkDisposition(disposition), userGesture: userGesture, url: target) {
        case .popup:
            return false
        case .peek:
            browser.loadURL(url)
        case .page(let background):
            if let target { center.openPage(target, from: self, background: background) }
        case .otherApp:
            // The card closes first, so the question isn't hidden under it.
            if userGesture, let target { center.askOtherApp(target, from: self) }
        }
        return true
    }

    func browser(_ browser: PCEFBrowser, takePopup popup: PCEFBrowser) -> Bool {
        center.take(popup, above: self)
    }

    func browser(_ browser: PCEFBrowser, fullscreenChanged fullscreen: Bool) {}

    func browser(_ browser: PCEFBrowser, shouldNavigateTo url: String, linkClick: Bool, isRedirect: Bool) -> Bool {
        guard let target = URL(string: url), LinkOpening.belongsToOtherApp(target) else { return true }
        if linkClick || isRedirect { center.askOtherApp(target, from: self) }
        return false
    }

    func browser(_ browser: PCEFBrowser, handleKeyEquivalent event: NSEvent) -> Bool {
        NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
    }

    /// window.close(), or a popup Chromium dropped (one that only started a download).
    func browserDidClose(_ browser: PCEFBrowser) { center.remove(self) }

    func browserHostWindowReady(_ browser: PCEFBrowser) {
        // Next turn: CEF is still making the window.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.center.hostReady(self)
        }
    }

    func browserDidActivate(_ browser: PCEFBrowser) {}
}

/// The popups of every window, by the page that opened them.
@MainActor
final class PopupCenter {
    private unowned let app: ChromiumApp
    private(set) var stacks = PopupStacks<PopupPage>()

    init(app: ChromiumApp) { self.app = app }

    func take(_ browser: PCEFBrowser, from opener: PageID) -> Bool {
        guard !app.isTerminating else { return false }
        let popup = PopupPage(browser: browser, center: self)
        browser.delegate = popup
        stacks.push(popup, for: opener)
        app.windowShowing(opener).flatMap(app.controller(for:))?.closePeek()
        refresh()
        return true
    }

    /// A popup asked for a popup of its own.
    func take(_ browser: PCEFBrowser, above popup: PopupPage) -> Bool {
        guard let opener = stacks.opener(of: popup) else { return false }
        return take(browser, from: opener)
    }

    /// Closes a popup: the close button, Escape, ⌘W or the backdrop.
    func close(_ popup: PopupPage) {
        remove(popup)
        popup.browser.close()
    }

    /// Takes a popup out without closing its browser.
    func remove(_ popup: PopupPage) {
        guard stacks.remove(popup) != nil else { return }
        popup.browser.attach(to: nil, frame: .zero, cornerRadius: 0)
        refresh(focusing: true)
    }

    func openerClosed(_ page: PageID) {
        let popups = stacks.removeAll(for: page)
        guard !popups.isEmpty else { return }
        for popup in popups {
            popup.browser.attach(to: nil, frame: .zero, cornerRadius: 0)
            popup.browser.close()
        }
        refresh()
    }

    /// Quitting.
    func closeAll() {
        for popup in stacks.removeAll() { popup.browser.close() }
    }

    func hostReady(_ popup: PopupPage) {
        refresh()
        for c in app.allControllers where c.popupCard?.popup === popup { c.focusPage() }
    }

    func openPage(_ url: URL, from popup: PopupPage, background: Bool) {
        guard let opener = stacks.opener(of: popup), let window = app.windowShowing(opener) ?? app.keyWindowID else { return }
        app.store.openPage(url: url, in: window, select: !background, opener: opener)
    }

    func askOtherApp(_ url: URL, from popup: PopupPage) {
        guard let opener = stacks.opener(of: popup), let window = app.windowShowing(opener) ?? app.keyWindowID,
              let controller = app.controller(for: window) else { return }
        let site = popup.url?.host
        close(popup)
        app.otherApps.request(url, site: site, in: controller.window)
    }

    private func refresh(focusing: Bool = false) {
        // A store change may be in the middle of laying out: the next turn is safe.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.app.isTerminating else { return }
            for c in self.app.allControllers {
                let had = c.popupCard?.popup
                c.syncPopup()
                if had !== c.popupCard?.popup, focusing || c.popupCard?.popup != nil, c.window.isKeyWindow || c.hasKeyboard { c.focusPage() }
            }
        }
    }
}
