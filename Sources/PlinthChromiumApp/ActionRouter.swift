import Foundation
import PlinthModel
import PlinthStore

/// Back, forward, reload and stop for a page (the CEF page pool in the app, a fake in tests).
@MainActor
public protocol PageNavigating: AnyObject {
    func goBack(_ page: PageID)
    func goForward(_ page: PageID)
    func reload(_ page: PageID)
    func stopLoading(_ page: PageID)
    /// The page has a browser, or had one put to sleep. A pin's page whose tab was closed, or that
    /// hasn't been opened since launch, has neither: closing another page never goes back to it.
    func isOpen(_ page: PageID) -> Bool
}

/// The window's own panels, and Home.
@MainActor
public protocol WindowPanels: AnyObject {
    /// No panel (command bar, shelf, find) is open.
    var hasNoPanel: Bool { get }
    func openCommandBar(newPage: Bool)
    func toggleShelf()
    func toggleDownloads()
    /// Home shows in place of the store's selected page (a pin whose tab was closed; see Home.swift).
    var isOnHome: Bool { get }
    /// Shows Home instead of the selected page.
    func goHome()
    /// Shows the selected page again.
    func leaveHome()
}

/// Turns what the bar or the sidebar asked for into store changes, exactly as the Mac app's
/// `AppController.handle(_:in:)` does, so both layouts and both apps behave the same.
@MainActor
public enum ActionRouter {
    public static func handle(_ action: BarAction, in windowID: WindowID, store: BrowserStore,
                              pages: PageNavigating, panels: WindowPanels) {
        // On Home nothing is shown, whatever the store still has selected.
        let selected = panels.isOnHome ? nil : store.window(windowID)?.selectedPageID
        switch action {
        case .selectPage(let id):
            // Clicking the page you are already on opens the address editor with its URL selected.
            if selected == id, panels.hasNoPanel {
                panels.openCommandBar(newPage: false)
            } else {
                choose(id, in: windowID, store: store, panels: panels)
            }
        case .closePage(let id): closePage(id, in: windowID, store: store, pages: pages, panels: panels)
        case .selectPin(let id):
            guard let pin = store.pins.first(where: { $0.id == id }) else { break }
            if selected == pin.page.id, panels.hasNoPanel {
                panels.openCommandBar(newPage: false)
            } else {
                choose(pin.page.id, in: windowID, store: store, panels: panels)
            }
        case .selectSite(let id):
            if let site = store.window(windowID)?.sites.first(where: { $0.id == id }) {
                choose(site.currentPage.id, in: windowID, store: store, panels: panels)
            }
        case .toggleFold(let id): store.toggleFold(id, in: windowID)
        case .newPage: panels.openCommandBar(newPage: true)
        case .goBack: if let selected { pages.goBack(selected) }
        case .goForward: if let selected { pages.goForward(selected) }
        case .reload: if let selected { pages.reload(selected) }
        case .stopLoading: if let selected { pages.stopLoading(selected) }
        case .openCommandBar: panels.openCommandBar(newPage: false)
        case .openShelf: panels.toggleShelf()
        case .openDownloads: panels.toggleDownloads()
        case .setKept(let id, let kept): store.setKept(id, kept)
        case .pinSite(let id): store.pin(site: id)
        case .unpin(let id): store.unpin(id, into: windowID)
        case .movePinToFolder(let id, let folder):
            if let folder { store.movePin(id, toFolder: folder) } else { store.createPinFolder(with: id) }
        case .groupPins(let id, let other): store.groupPins(id, onto: other)
        case .removePinFromFolder(let id): store.removePinFromFolder(id)
        case .renamePinFolder(let id, let name): store.renamePinFolder(id, to: name)
        case .ungroupPinFolder(let id): store.ungroupPinFolder(id)
        case .resetPin(let id): store.resetPin(id)
        case .shelveSite(let id): store.shelve(site: id)
        case .closeSite(let id):
            let closing = store.window(windowID)?.sites.first { $0.id == id }?.pages.map(\.id) ?? []
            let next = selected.flatMap {
                closing.contains($0) ? mostRecent(in: windowID, excluding: Set(closing), store: store, isOpen: pages.isOpen) : nil
            }
            store.closeSite(id)
            if let next { store.select(next, in: windowID) }
        case .renamePage(let id, let name): store.rename(id, to: name)
        case .splitWithCurrent(let id):
            if let selected, selected != id { store.split(selected, with: id, in: windowID) }
        case .endSplit: store.endSplit(in: windowID)
        case .moveSite(let id, let index):
            store.moveSite(id, toIndex: realSiteIndex(index, moving: id, in: windowID, store: store), in: windowID)
        case .movePage(let id, let index): store.movePage(id, toIndex: index)
        case .splitPages(let dragged, let target):
            if dragged != target { store.split(target, with: dragged, in: windowID) }
        case .moveSiteToSpace(let id, let space): store.moveSite(id, toSpace: space)
        case .movePinToSpace(let id, let space): store.movePin(id, toSpace: space)
        case .setPinShared(let id, let shared): store.setPinShared(id, shared)
        }
    }

    /// Selects a page the person chose. On Home, choosing the page hidden under it shows it again: the
    /// store sees no change, as that page is still its selection.
    static func choose(_ page: PageID, in windowID: WindowID, store: BrowserStore, panels: WindowPanels) {
        store.select(page, in: windowID)
        if panels.isOnHome, store.window(windowID)?.selectedPageID == page { panels.leaveHome() }
    }

    /// Closes a page. Closing the page you're on takes you back to the one you used just before it, if
    /// that is still open (pins included), rather than to a neighbour. With nothing open, the window is
    /// left with no page, which shows Home.
    public static func closePage(_ id: PageID, in windowID: WindowID, store: BrowserStore,
                                 pages: PageNavigating, panels: WindowPanels) {
        let wasSelected = !panels.isOnHome && store.window(windowID)?.selectedPageID == id
        // Chosen before closing: the store's own pick counts as a visit and would win otherwise.
        let next = wasSelected ? mostRecent(in: windowID, excluding: [id], store: store, isOpen: pages.isOpen) : nil
        store.closePage(id)
        if let next { store.select(next, in: windowID) }
    }

    /// A pin's "Close Tab": the pin stays, and its page is unloaded (`discard`) to open at the pin's home
    /// page next time. Windows showing it (`shown`) move to their most recently used page that is still
    /// open; a window with none goes Home (`goHome`). The closed pin is never chosen again.
    static func closePinTab(_ pin: SiteID, store: BrowserStore, shown: (WindowID) -> PageID?, isOpen: (PageID) -> Bool,
                            goHome: (WindowID) -> Void, discard: (PageID, URL) -> Void) {
        guard let p = store.pins.first(where: { $0.id == pin }) else { return }
        let page = p.page.id
        // All chosen first: selecting a pin in one window makes it the most recent page in the others.
        let moves = store.windows.filter { shown($0.id) == page }
            .map { ($0.id, mostRecent(in: $0.id, excluding: [page], store: store, isOpen: isOpen)) }
        for (window, next) in moves {
            if let next { store.select(next, in: window) } else { goHome(window) }
        }
        discard(page, p.homeURL)
    }

    /// The most recently used page in the window that is still open, leaving some out: its sites' pages
    /// (always open while they're on the bar) and its pins that are open (`isOpen`).
    static func mostRecent(in windowID: WindowID, excluding: Set<PageID>, store: BrowserStore,
                           isOpen: (PageID) -> Bool) -> PageID? {
        let pins = store.pins(in: windowID).map(\.page).filter { isOpen($0.id) }
        let pages = (store.window(windowID)?.sites.flatMap(\.pages) ?? []) + pins
        return pages.filter { !excluding.contains($0.id) }.max { $0.usage.lastUsed < $1.usage.lastUsed }?.id
    }

    /// The bar and sidebar count only visible sites when a group is focused; the store counts all of them.
    static func realSiteIndex(_ visibleIndex: Int, moving id: SiteID, in windowID: WindowID, store: BrowserStore) -> Int {
        guard let all = store.window(windowID)?.sites else { return visibleIndex }
        let visible = store.visibleSites(in: windowID).filter { $0.id != id }
        let rest = all.filter { $0.id != id }
        guard visible.count != rest.count else { return visibleIndex }
        if visibleIndex < visible.count, let at = rest.firstIndex(where: { $0.id == visible[visibleIndex].id }) { return at }
        if let last = visible.last, let at = rest.firstIndex(where: { $0.id == last.id }) { return at + 1 }
        return visibleIndex
    }
}
