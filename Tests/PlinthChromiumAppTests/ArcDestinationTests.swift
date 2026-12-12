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
            ArcSpace(id: "S1", name: "Work", icon: .emoji("💼"),
                     theme: ArcTheme(colors: [ArcColor(red: 1, green: 0, blue: 0)]), pinned: [
                .tab(tab("https://a.example/", custom: "My A")),
                .folder(ArcFolder(id: "F1", name: "Reading", children: [
                    .tab(tab("https://b.example/")),
                    // The site is pinned already: this one is bookmarked.
                    .tab(tab("https://a.example/second")),
                    .folder(ArcFolder(id: "F2", name: "Later", children: [.tab(tab("https://c.example/"))])),
                ])),
                .tab(tab("chrome-extension://abc/page.html")),
            ], unpinned: [.tab(tab("https://today.example/1")), .tab(tab("https://today.example/2"))]),
            ArcSpace(id: "S2", name: "Uni", icon: .named("graduation"), profile: .custom(directory: "Profile 1"), pinned: [
                .folder(ArcFolder(id: "F3", name: "Reading", children: [.tab(tab("https://d.example/"))])),
                .tab(tab("https://a.example/")),
            ]),
        ]
        return s
    }

    private func rig() -> (BrowserStore, BookmarkStore, WindowID) {
        let store = BrowserStore(identity: SiteIdentity(), namer: PageNamer(), fader: ChromiumApp.fader(for: .standard),
                                 storageDirectory: nil)
        let window = store.createWindow()
        store.enableSpaces(name: "Home", icon: "house.fill")
        return (store, BookmarkStore(storageDirectory: nil), window)
    }

    private func destination(_ store: BrowserStore, _ bookmarks: BookmarkStore, _ window: WindowID,
                             known: [String: UUID] = [:], remember: @escaping ([String: UUID]) -> Void = { _ in }) -> SpacesArcDestination {
        SpacesArcDestination(store: store, bookmarks: bookmarks, window: window,
                             profileNames: ["Default": "Me", "Profile 1": "Student"], known: known, remember: remember)
    }

    private func run(_ s: ArcSidebar, _ store: BrowserStore, _ bookmarks: BookmarkStore, _ window: WindowID,
                     pins: Bool = true, tabs: Bool = true, into place: SpacesArcDestination? = nil) -> ArcSidebarReport {
        ArcSidebarImport.run(s, profileName: { $0.folderName }, pins: pins, tabs: tabs,
                             into: place ?? destination(store, bookmarks, window))
    }

    private func pins(_ store: BrowserStore, _ space: String) -> [String] {
        let id = store.spaces.first { $0.name == space }!.id
        return store.pins.filter { $0.space == id }.map { $0.key.host + ($0.folder.map { "@" + $0.name } ?? "") }
    }

    private func bookmarkPaths(_ bookmarks: BookmarkStore) -> [String] {
        bookmarks.bookmarks.map { bookmarks.path(of: $0.folder).joined(separator: "/") + " " + $0.url.path }
    }

    @Test func eachArcSpaceBecomesASpaceWithItsPinsTabsAndProfile() {
        let (store, bookmarks, window) = rig()
        let report = run(sidebar(), store, bookmarks, window)
        #expect(store.spaces.map(\.name) == ["Home", "Work", "Uni"])
        let work = store.spaces[1], uni = store.spaces[2]
        #expect(work.icon == "💼")
        #expect(work.colours == ["#FF0000"])
        #expect(uni.icon == "graduationcap.fill")
        #expect(work.profile == nil)
        #expect(store.profile(uni.profile)?.name == "Arc: Student")
        #expect(pins(store, "Work") == ["fav.example", "a.example", "b.example@Reading", "c.example@Reading / Later"])
        // The same site can be pinned in two spaces, and two spaces' "Reading" folders stay apart.
        #expect(pins(store, "Uni") == ["d.example@Reading", "a.example"])
        // The favourite shows in every space on its profile, not on another's.
        #expect(store.pins(visibleIn: store.spaces[0].id).map(\.key.host) == ["fav.example"])
        #expect(!store.pins(visibleIn: uni.id).contains { $0.key.host == "fav.example" })
        #expect(bookmarkPaths(bookmarks) == ["Imported from Arc/Work/Reading /second"])
        // The tabs are in Work, and the window is still on Home with nothing loaded.
        #expect(store.window(window)?.spaceID == store.spaces[0].id)
        #expect(store.window(window)?.sites.isEmpty == true)
        #expect(store.window(window)?.parked.first { $0.space == work.id }?.sites.flatMap(\.pages).map(\.url.path) == ["/1", "/2"])
        #expect(store.history.isEmpty)
        #expect(report == ArcSidebarReport(spaces: 2, favouritePins: 1, pins: 5, pinFolders: 3, openTabs: 2, shelved: 0,
                                           bookmarked: 1, alreadyThere: 0, notWeb: 1, splitViews: 0))
        #expect(store.checkInvariants().isEmpty)
    }

    @Test func importingTwiceAddsNothing() {
        let (store, bookmarks, window) = rig()
        var map: [String: UUID] = [:]
        _ = run(sidebar(), store, bookmarks, window, into: destination(store, bookmarks, window) { map = $0 })
        // A space renamed since is still the same space.
        var renamed = store.spaces[1]
        renamed.name = "Day job"
        store.updateSpace(renamed)
        let spaces = store.spaces, pinsBefore = store.pins, stateBefore = store.window(window)!, marks = bookmarks.bookmarks
        let again = run(sidebar(), store, bookmarks, window, into: destination(store, bookmarks, window, known: map))
        #expect(!again.addedAnything)
        #expect(store.spaces == spaces)
        #expect(store.profiles.count == 1)
        #expect(store.pins == pinsBefore)
        #expect(store.window(window) == stateBefore)
        #expect(bookmarks.bookmarks == marks)
        #expect(store.shelf.isEmpty)
    }

    @Test func choicesLeaveTheOtherHalfAlone() {
        let (store, bookmarks, window) = rig()
        _ = run(sidebar(), store, bookmarks, window, pins: false)
        #expect(store.pins.isEmpty)
        #expect(bookmarks.bookmarks.isEmpty)
        let (other, marks, second) = rig()
        _ = run(sidebar(), other, marks, second, tabs: false)
        #expect(other.window(second)?.parked.isEmpty == true)
        #expect(other.pins.count == 6)
    }

    @Test func overflowGoesToBookmarksAndTheShelfNotAway() {
        let (store, bookmarks, window) = rig()
        var s = ArcSidebar()
        let many = SpacesArcDestination.pinLimit + 3, open = SpacesArcDestination.openLimit + 5
        s.spaces = [ArcSpace(id: "S", name: "Big",
                             pinned: (0..<many).map { .tab(tab("https://p\($0).example/")) },
                             unpinned: (0..<open).map { .tab(tab("https://t\($0).example/")) })]
        var map: [String: UUID] = [:]
        let report = run(s, store, bookmarks, window, into: destination(store, bookmarks, window) { map = $0 })
        #expect(report.pins == SpacesArcDestination.pinLimit)
        #expect(report.bookmarked == 3)
        #expect(report.openTabs == SpacesArcDestination.openLimit)
        #expect(report.shelved == 5)
        let again = run(s, store, bookmarks, window, into: destination(store, bookmarks, window, known: map))
        #expect(!again.addedAnything)
        #expect(store.checkInvariants().isEmpty)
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
        // Spaces first, so favourites have somewhere to go.
        #expect(Array(recorder.log.prefix(4)) == ["space Work", "space Work", "fav Default", "mark Favourites"])
        #expect(recorder.log.contains("pin S1 Reading>Later"))
        #expect(recorder.log.contains("mark Work/Reading/Later"))
        // A second space of the same name gets a folder of its own.
        #expect(recorder.log.contains("mark Work 2/Reading"))
    }

    @Test func cookieNotesSayWhatWasLeftAlone() {
        #expect(ArcImportCopy.cookieNotes(leftAlone: 0, google: 0, unchecked: 0).isEmpty)
        #expect(ArcImportCopy.cookieNotes(leftAlone: 1, google: 0, unchecked: 0)
                == ["1 cookie was left alone because you're already signed in there."])
        let notes = ArcImportCopy.cookieNotes(leftAlone: 3, google: 5, unchecked: 2)
        #expect(notes.count == 3)
        #expect(notes[0].hasPrefix("3 cookies were left alone"))
        #expect(notes[1] == "Google accounts aren't brought over: sign in to them again.")
    }

    @Test func wordsForTheScreen() {
        #expect(ArcImportCopy.pinsSummary(sidebar()) == "1 favourite and 7 pinned tabs in 3 folders, from 2 spaces.")
        #expect(ArcImportCopy.pinsSummary(ArcSidebar()) == "Arc has none.")
        var outcome = ArcImportOutcome()
        #expect(ArcImportCopy.summary(outcome) == "Nothing new to import: Lintel already has it.")
        outcome.sidebar.pins = 2
        outcome.sidebar.pinFolders = 1
        outcome.history = 3
        #expect(ArcImportCopy.summary(outcome) == "Imported 2 pins (1 pin folder) and 3 history entries.")
    }
}
