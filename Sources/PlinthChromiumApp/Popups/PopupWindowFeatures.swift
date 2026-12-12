import AppKit
import PlinthModel

// A popup's card in a Lintel window: showing, placing, closing, opening as a page or in split view.

extension BrowserWindowController {
    /// Shows the popup of a page on screen, the selected page's first, and hides any other.
    func syncPopup() {
        let selected = app.store.window(windowID)?.selectedPageID
        let pages = selected.map { id in shown.contains(id) ? [id] + shown : shown } ?? shown
        guard let popup = app.popups.stacks.top(among: pages) else {
            if popupCard?.popup != nil { popupCard?.hide() }
            if chrome.popupPage != nil { chrome.popupPage = nil }
            return
        }
        let card = popupCard ?? PopupCard(host: self)
        popupCard = card
        let size = window.contentView?.bounds.size ?? window.frame.size
        let page = card.show(popup, over: geometry.pageFrame(in: size), radius: geometry.cornerRadius, in: window)
        if chrome.popupPage != page { chrome.popupPage = page }
        keepOverlayOnTop()
    }

    var popupHasKeyboard: Bool {
        guard let card = popupCard, let popup = card.popup else { return false }
        return card.window.isKeyWindow || popup.browser.hostWindow?.isKeyWindow == true
    }

    /// The keyboard is in this window or one of its pages.
    var hasKeyboard: Bool {
        NSApp.keyWindow.map { $0 === window || $0.parent === window } ?? false
    }

    /// Closes the popup on screen. Returns whether there was one.
    @discardableResult
    func closePopup() -> Bool {
        guard let popup = popupCard?.popup else { return false }
        app.popups.close(popup)
        return true
    }

    /// A click beside the card closes it, except while it loads: a stray click shouldn't end a sign-in.
    func clickedPopupBackdrop() {
        if popupCard?.popup?.isLoading == false { closePopup() }
    }

    func press(_ button: PopupButton) {
        switch button {
        case .close: closePopup()
        case .expand: expandPopup(split: false)
        case .split: expandPopup(split: true)
        }
    }

    /// The popup becomes a page in this window, keeping its Chromium browser (and so its opener).
    func expandPopup(split: Bool) {
        guard let popup = popupCard?.popup, let opener = app.popups.stacks.opener(of: popup) else { return }
        popupCard?.hide()
        chrome.popupPage = nil
        app.popups.remove(popup)
        let browser = popup.browser
        let url = MiniPromotion.address(current: browser.address, initial: popup.initialURL)
        // A page can only keep a browser of its own space's profile.
        if !isPrivate { app.showSpace(onProfileAt: browser.profile.path, in: windowID) }
        app.pool.offerForAdoption(browser, url: url)
        let page = app.store.openPage(url: url, in: windowID, select: true, opener: opener)
        app.pool.endAdoption()
        if split { app.store.split(opener, with: page, in: windowID) }
        refreshContent()
        window.makeKeyAndOrderFront(nil)
        focusPage()
    }
}
