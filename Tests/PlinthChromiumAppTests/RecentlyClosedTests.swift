import Foundation
import Testing
import PlinthModel
import PlinthRules
import PlinthFade
import PlinthStore
@testable import PlinthChromiumApp

@MainActor
@Suite struct RecentlyClosedTests {
    let store = BrowserStore(identity: SiteIdentity(), namer: PageNamer(), fader: FadeEngine(), storageDirectory: nil)

    @discardableResult func open(_ url: String, in window: WindowID) -> PageID {
        store.openPage(url: URL(string: url)!, in: window)
    }

    @Test func aClosedWindowComesBackWithItsPagesSplitAndSelection() throws {
        let first = store.createWindow()
        open("https://example.com/", in: first)
        let second = store.createWindow()
        let a = open("https://swift.org/", in: second)
        let b = open("https://swift.org/documentation/", in: second)
        let c = open("https://developer.apple.com/", in: second)
        store.split(a, with: c, in: second)
        store.select(b, in: second)

        let closed = try #require(ClosedWindow(store.window(second)!, shown: nil))
        store.closeWindow(second)
        #expect(store.window(second) == nil)
        #expect(store.shelf.contains { $0.pages.contains { $0.id == a } })

        let reopened = try #require(closed.reopen(in: store))
        let window = try #require(store.window(reopened))
        #expect(Set(window.sites.flatMap(\.pages).map(\.id)) == [a, b, c])
        #expect(window.selectedPageID == b)
        let split = try #require(window.split)
        #expect(Set([split.leading, split.trailing]) == [a, c])
        // Nothing of it is left on the shelf.
        #expect(!store.shelf.contains { $0.pages.contains { [a, b, c].contains($0.id) } })
    }

    @Test func pagesClearedFromTheShelfStayGone() throws {
        let first = store.createWindow()
        open("https://example.com/", in: first)
        let second = store.createWindow()
        let a = open("https://swift.org/", in: second)
        let b = open("https://developer.apple.com/", in: second)
        let closed = try #require(ClosedWindow(store.window(second)!, shown: nil))
        store.closeWindow(second)
        let entry = try #require(store.shelf.first { $0.pages.contains { $0.id == a } })
        store.removeFromShelf(entry: entry.id, page: nil)

        let reopened = try #require(closed.reopen(in: store))
        #expect(store.window(reopened)?.sites.flatMap(\.pages).map(\.id) == [b])

        // With every page gone there is nothing to reopen, and no empty window is made.
        let windows = store.windows.count
        let gone = ClosedWindow(store.window(reopened)!, shown: nil)!
        store.closeWindow(reopened)
        let rest = try #require(store.shelf.first { $0.pages.contains { $0.id == b } })
        store.removeFromShelf(entry: rest.id, page: nil)
        #expect(gone.reopen(in: store) == nil)
        #expect(store.windows.count == windows - 1)
    }

    @Test func privateAndEmptyWindowsAreNotRemembered() {
        let incognito = store.createWindow(isPrivate: true)
        open("https://example.com/", in: incognito)
        #expect(ClosedWindow(store.window(incognito)!, shown: nil) == nil)
        let empty = store.createWindow()
        #expect(ClosedWindow(store.window(empty)!, shown: nil) == nil)
    }

    @Test func theLogKeepsTheNewestAndFindsTheNewestPage() {
        var log = RecentlyClosedLog()
        let window = store.createWindow()
        open("https://swift.org/", in: window)
        let w = ClosedWindow(store.window(window)!, shown: nil)!
        let older = ClosedPageInfo(id: PageID(), url: URL(string: "https://a.example/")!, title: "A")
        let newer = ClosedPageInfo(id: PageID(), url: URL(string: "https://b.example/")!, title: "B")
        log.add(.page(older))
        log.add(.page(newer))
        log.add(.window(w))
        #expect(log.newest == .window(w))
        #expect(log.newestPage == newer)
        log.removePage(newer.id)
        #expect(log.newestPage == older)

        for i in 0..<(RecentlyClosedLog.cap + 5) {
            log.add(.page(ClosedPageInfo(id: PageID(), url: URL(string: "https://\(i).example/")!, title: "\(i)")))
        }
        #expect(log.items.count == RecentlyClosedLog.cap)
        if case .page(let last) = log.newest { #expect(last.title == "\(RecentlyClosedLog.cap + 4)") } else { Issue.record("newest is not a page") }
    }
}
