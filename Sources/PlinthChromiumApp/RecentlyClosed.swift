import AppKit
import PlinthModel
import PlinthStore

/// A window closed while others stayed open. Its pages went to the shelf (`BrowserStore.closeWindow`);
/// this keeps enough to bring them back as they were: the same pages, in the same order and space,
/// with the same page in front and the same split.
struct ClosedWindow: Equatable {
    var space: SpaceID?
    var frame: [Double]?
    /// Every page it held, in bar order: the space in front first, then the pages parked in its other spaces.
    var pages: [PageID]
    var selected: PageID?
    var split: SplitPair?
    /// The name of the page in front, for the menu.
    var title: String

    /// What `window` holds now. nil for a private window (it leaves no trace) or one with no pages.
    init?(_ window: WindowState, shown: PageID?) {
        guard !window.isPrivate else { return nil }
        let pages = window.sites.flatMap(\.pages) + window.parked.flatMap { $0.sites.flatMap(\.pages) }
        guard !pages.isEmpty else { return nil }
        space = window.spaceID
        frame = window.frame
        self.pages = pages.map(\.id)
        let selected = shown ?? window.selectedPageID
        self.selected = selected
        split = window.split
        let front = pages.first { $0.id == selected } ?? pages[0]
        title = front.name.isEmpty ? front.url.host() ?? front.url.absoluteString : front.name
    }

    /// Opens a new window and brings the pages back into it from the shelf. Pages since cleared from
    /// the shelf (or brought back some other way) are left out. Returns nil when none are left.
    @MainActor
    @discardableResult
    func reopen(in store: BrowserStore) -> WindowID? {
        let shelved = pages.filter { page in store.shelf.contains { $0.pages.contains { $0.id == page } } }
        guard !shelved.isEmpty else { return nil }
        let id = store.createWindow()
        if let frame { store.setFrame(frame, for: id) }
        for page in shelved {
            // Each page goes back to the space it was in (`restore` switches to it).
            guard let entry = store.shelf.first(where: { $0.pages.contains { $0.id == page } }) else { continue }
            store.restore(entry: entry.id, page: page, into: id)
        }
        if let space, store.space(space) != nil { store.switchSpace(space, in: id) }
        let back = Set(store.window(id)?.sites.flatMap(\.pages).map(\.id) ?? [])
        if let split, back.contains(split.leading), back.contains(split.trailing) {
            store.split(split.leading, with: split.trailing, in: id)
        }
        if let selected, back.contains(selected) { store.select(selected, in: id) }
        return id
    }
}

/// A page closed by hand, as the Recently Closed menu shows it.
struct ClosedPageInfo: Equatable {
    var id: PageID
    var url: URL
    var title: String
}

/// What was closed lately, newest last: pages closed by hand and windows closed while others stayed
/// open. ⇧⌘T takes the newest; the Recently Closed menu lists them all. Pure, so it can be tested.
struct RecentlyClosedLog: Equatable {
    enum Item: Equatable {
        case page(ClosedPageInfo)
        case window(ClosedWindow)
    }

    static let cap = 20
    private(set) var items: [Item] = []

    mutating func add(_ item: Item) {
        items.append(item)
        if items.count > Self.cap { items.removeFirst(items.count - Self.cap) }
    }

    var newest: Item? { items.last }

    /// Forgets a page (it was reopened, or opened again from the menu).
    mutating func removePage(_ id: PageID) {
        items.removeAll { if case .page(let info) = $0 { info.id == id } else { false } }
    }

    mutating func remove(at index: Int) {
        guard items.indices.contains(index) else { return }
        items.remove(at: index)
    }

    /// The newest page closed by hand: the one the store's own reopen brings back.
    var newestPage: ClosedPageInfo? {
        for item in items.reversed() { if case .page(let info) = item { return info } }
        return nil
    }
}

/// The app's side: remembering pages and windows as they close, ⇧⌘T, and the Recently Closed menu.
extension ChromiumApp {
    /// Keeps what a page shows, so it can be named in the menu once it has closed (the store has
    /// let go of it by the time it says so). Private pages are never kept.
    func rememberPage(_ id: PageID) {
        guard let window = store.windowID(containing: id), !store.isPrivate(window: window),
              let page = store.page(id) else { return }
        let title = page.rawTitle.isEmpty ? page.name : page.rawTitle
        knownPages[id] = ClosedPageInfo(id: id, url: page.url, title: title.isEmpty ? page.url.absoluteString : title)
    }

    /// A page left the store. Only a page it still knew was open by hand counts: shelved pages were
    /// forgotten when they went to the shelf, and private ones were never kept.
    func pageDidClose(_ id: PageID) {
        guard let info = knownPages.removeValue(forKey: id) else { return }
        recentlyClosed.add(.page(info))
    }

    /// Called just before a window that isn't the last one closes and its pages go to the shelf.
    func windowWillClose(_ id: WindowID) {
        guard let window = store.window(id), let closed = ClosedWindow(window, shown: shownSelection(in: id)) else { return }
        recentlyClosed.add(.window(closed))
    }

    /// ⇧⌘T: the newest thing closed, a window or a page.
    func reopenNewest(in window: WindowID) {
        if case .window = recentlyClosed.newest {
            reopenItem(at: recentlyClosed.items.count - 1)
        } else if let page = store.reopenClosedPage(in: window) {
            recentlyClosed.removePage(page)
        } else if let last = recentlyClosed.items.lastIndex(where: { if case .window = $0 { true } else { false } }) {
            reopenItem(at: last)
        }
    }

    /// One item of the Recently Closed menu.
    func reopenItem(at index: Int) {
        guard recentlyClosed.items.indices.contains(index) else { return }
        let item = recentlyClosed.items[index]
        let isNewestPage = recentlyClosed.newestPage.map { item == .page($0) } ?? false
        recentlyClosed.remove(at: index)
        switch item {
        case .window(let closed):
            guard let id = closed.reopen(in: store) else { return }
            showController(for: id)
        case .page(let info):
            guard let window = keyWindowID else { return }
            // The newest one is the store's to bring back, with its history and place. An older one
            // opens afresh at its address (the store only reopens in order).
            if isNewestPage, let page = store.reopenClosedPage(in: window) {
                recentlyClosed.removePage(page)
            } else {
                store.openPage(url: info.url, in: window)
            }
        }
    }

    @objc func menuReopenItem(_ sender: NSMenuItem) { reopenItem(at: sender.tag) }
}

/// File ▸ Recently Closed, filled when it opens.
@MainActor
final class RecentlyClosedMenu: NSObject, NSMenuDelegate {
    static let title = "Recently Closed"
    private weak var app: ChromiumApp?

    init(app: ChromiumApp) { self.app = app }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let app else { return }
        let items = app.recentlyClosed.items
        guard !items.isEmpty else {
            menu.addItem(NSMenuItem(title: "Nothing Closed Lately", action: nil, keyEquivalent: ""))
            return
        }
        for (index, item) in items.enumerated().reversed() {
            let entry: NSMenuItem
            switch item {
            case .page(let info):
                entry = NSMenuItem(title: Self.shorten(info.title), action: #selector(ChromiumApp.menuReopenItem(_:)), keyEquivalent: "")
                entry.image = app.pool.favicons.image(for: app.identity.key(for: info.url)).map(Self.small)
                entry.toolTip = info.url.absoluteString
            case .window(let closed):
                let others = closed.pages.count - 1
                let title = others == 0 ? "Window: \(Self.shorten(closed.title))"
                    : "Window: \(Self.shorten(closed.title)) and \(others) other page\(others == 1 ? "" : "s")"
                entry = NSMenuItem(title: title, action: #selector(ChromiumApp.menuReopenItem(_:)), keyEquivalent: "")
                entry.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
            }
            entry.target = app
            entry.tag = index
            menu.addItem(entry)
        }
    }

    private static func shorten(_ text: String) -> String {
        text.count > 60 ? String(text.prefix(59)) + "…" : text
    }

    private static func small(_ image: NSImage) -> NSImage {
        let copy = image.copy() as? NSImage ?? image
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }
}
