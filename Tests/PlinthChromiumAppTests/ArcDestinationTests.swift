import Foundation
import Testing
import PlinthBrowserImport
import PlinthModel
import PlinthRules
import PlinthStore
@testable import PlinthChromiumApp

@MainActor @Suite struct ArcDestinationTests {
    private func tab(_ url: String, _ title: String = "Title", custom: String? = nil) -> ArcTab {
        ArcTab(id: url, pageTitle: title, customTitle: custom, url: URL(string: url)!)
    }

    private func sidebar() -> ArcSidebar {
        var s = ArcSidebar()
        s.favourites = [ArcFavourites(profile: .standard, items: [.tab(tab("https://fav.example/"))])]
        s.spaces = [
            ArcSpace(id: "S1", name: "Work", pinned: [
                .tab(tab("https://a.example/", custom: "My A")),
                .folder(ArcFolder(id: "F1", name: "Reading", children: [
                    .tab(tab("https://b.example/")),
                    // The site is pinned already: this one is bookmarked.
                    .tab(tab("https://a.example/second")),
                    .folder(ArcFolder(id: "F2", name: "Later", children: [.tab(tab("https://c.example/"))])),
                ])),
                .tab(tab("chrome-extension://abc/page.html")),
            ], unpinned: [.tab(tab("https://today.example/1")), .tab(tab("https://today.example/2"))]),
            ArcSpace(id: "S2", name: "Home", pinned: [
                .folder(ArcFolder(id: "F3", name: "Reading", children: [.tab(tab("https://d.example/"))])),
                .tab(tab("https://fav.example/")),
            ]),
        ]
        return s
    }

    private func rig() -> (BrowserStore, BookmarkStore, WindowID) {
        let store = BrowserStore(identity: SiteIdentity(), namer: PageNamer(), fader: ChromiumApp.fader(for: .standard),
                                 storageDirectory: nil)
        return (store, BookmarkStore(storageDirectory: nil), store.createWindow())
    }

    private func run(_ s: ArcSidebar, _ store: BrowserStore, _ bookmarks: BookmarkStore, _ window: WindowID,
                     pins: Bool = true, tabs: Bool = true) -> ArcSidebarReport {
        ArcSidebarImport.run(s, profileName: { $0.folderName }, pins: pins, tabs: tabs,
                             into: SingleSpaceArcDestination(store: store, bookmarks: bookmarks, window: window))
    }

    private func pins(_ store: BrowserStore) -> [String] {
        store.pins.map { $0.key.host + ($0.folder.map { "@" + $0.name } ?? "") }
    }

    private func bookmarkPaths(_ bookmarks: BookmarkStore) -> [String] {
        bookmarks.bookmarks.map { bookmarks.path(of: $0.folder).joined(separator: "/") + " " + $0.url.path }
    }

    @Test func placesFavouritesPinsFoldersTabsAndBookmarks() {
        let (store, bookmarks, window) = rig()
        let report = run(sidebar(), store, bookmarks, window)
        #expect(pins(store) == ["fav.example", "a.example", "b.example@Reading", "c.example@Reading / Later",
                                "d.example@Home · Reading"])
        #expect(store.pins[1].name == "My A")
        #expect(bookmarkPaths(bookmarks) == ["Imported from Arc/Work/Reading /second"])
        #expect(store.window(window)?.sites.flatMap(\.pages).map(\.url.path) == ["/1", "/2"])
        #expect(store.history.isEmpty)
        #expect(report == ArcSidebarReport(spaces: 2, favouritePins: 1, pins: 4, pinFolders: 3, openTabs: 2, shelved: 0,
                                           bookmarked: 1, alreadyThere: 1, notWeb: 1, splitViews: 0))
        #expect(store.checkInvariants().isEmpty)
    }

    @Test func importingTwiceAddsNothing() {
        let (store, bookmarks, window) = rig()
        _ = run(sidebar(), store, bookmarks, window)
        let pinsBefore = store.pins, sitesBefore = store.window(window)!.sites, marks = bookmarks.bookmarks
        let folders = bookmarks.folders
        let again = run(sidebar(), store, bookmarks, window)
        #expect(!again.addedAnything)
        #expect(again.alreadyThere == 9)
        #expect(store.pins == pinsBefore)
        #expect(store.window(window)!.sites == sitesBefore)
        #expect(bookmarks.bookmarks == marks)
        #expect(bookmarks.folders == folders)
        #expect(store.shelf.isEmpty)
    }

    @Test func choicesLeaveTheOtherHalfAlone() {
        let (store, bookmarks, window) = rig()
        _ = run(sidebar(), store, bookmarks, window, pins: false)
        #expect(store.pins.isEmpty)
        #expect(bookmarks.bookmarks.isEmpty)
        #expect(store.window(window)?.sites.count == 1)
        let (other, marks, second) = rig()
        _ = run(sidebar(), other, marks, second, tabs: false)
        #expect(other.window(second)?.sites.isEmpty == true)
        #expect(other.pins.count == 5)
    }

    @Test func overflowGoesToBookmarksAndTheShelfNotAway() {
        let (store, bookmarks, window) = rig()
        var s = ArcSidebar()
        let many = SingleSpaceArcDestination.pinLimit + 3, open = SingleSpaceArcDestination.openLimit + 5
        s.spaces = [ArcSpace(id: "S", name: "Big",
                             pinned: (0..<many).map { .tab(tab("https://p\($0).example/")) },
                             unpinned: (0..<open).map { .tab(tab("https://t\($0).example/")) })]
        let report = run(s, store, bookmarks, window)
        #expect(report.pins == SingleSpaceArcDestination.pinLimit)
        #expect(report.bookmarked == 3)
        #expect(report.openTabs == SingleSpaceArcDestination.openLimit)
        #expect(report.shelved == 5)
        let again = run(s, store, bookmarks, window)
        #expect(!again.addedAnything)
    }

    @Test func anotherDestinationHearsEverySpaceAndPath() {
        final class Recorder: ArcDestination {
            var log: [String] = []
            func createSpace(_ space: ArcSpace) { log.append("space \(space.name)") }
            func addFavourite(_ tab: ArcTab, profile: ArcProfileRef) -> ArcPlacement { log.append("fav \(profile.folderName)"); return .noPin }
            func addPin(_ tab: ArcTab, in space: ArcSpace, folder: [String]) -> ArcPlacement { log.append("pin \(space.id) \(folder.joined(separator: ">"))"); return .noPin }
            func openTab(_ tab: ArcTab, in space: ArcSpace) -> ArcPlacement { log.append("tab \(space.id)"); return .added }
            func addBookmark(_ tab: ArcTab, path: [String]) -> ArcPlacement { log.append("mark \(path.joined(separator: "/"))"); return .added }
        }
        var s = sidebar()
        s.spaces[1].name = "Work"
        let recorder = Recorder()
        _ = ArcSidebarImport.run(s, profileName: { _ in "Me" }, pins: true, tabs: true, into: recorder)
        #expect(Array(recorder.log.prefix(3)) == ["fav Default", "mark Favourites", "space Work"])
        #expect(recorder.log.contains("pin S1 Reading>Later"))
        #expect(recorder.log.contains("mark Work/Reading/Later"))
        // A second space of the same name gets a folder of its own.
        #expect(recorder.log.contains("mark Work 2/Reading"))
    }

    @Test func wordsForTheScreen() {
        #expect(ArcImportCopy.pinsSummary(sidebar()) == "1 favourite and 7 pinned tabs in 3 folders, from 2 spaces.")
        #expect(ArcImportCopy.pinsSummary(ArcSidebar()) == "Arc has none.")
        var outcome = ArcImportOutcome()
        #expect(ArcImportCopy.summary(outcome) == "Nothing new to import: Plinth already has it.")
        outcome.sidebar.pins = 2
        outcome.sidebar.pinFolders = 1
        outcome.history = 3
        #expect(ArcImportCopy.summary(outcome) == "Imported 2 pins (1 pin folder) and 3 history entries.")
    }
}
