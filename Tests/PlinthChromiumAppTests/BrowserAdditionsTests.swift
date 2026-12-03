import AppKit
import Foundation
import Testing
import PlinthModel
import PlinthRules
import PlinthFade
import PlinthSidebar
import PlinthStore
@testable import PlinthChromiumApp

/// A pin's "Close Tab": the pin stays, its page is unloaded and opens at its home page next time.
@MainActor
@Suite struct ClosePinTabTests {
    let store = BrowserStore(identity: SiteIdentity(), namer: PageNamer(), fader: FadeEngine(), storageDirectory: nil)
    let window: WindowID

    init() { window = store.createWindow() }

    func open(_ url: String) -> PageID { store.openPage(url: URL(string: url)!, in: window) }
    var selected: PageID? { store.window(window)?.selectedPageID }

    /// Pins the site of a page just opened at `url`, and returns the pin.
    func pin(_ url: String) -> PinnedSite {
        let page = open(url)
        let site = store.window(window)!.sites.first { $0.pages.contains { $0.id == page } }!
        store.pin(site: site.id)
        return store.pins.first { $0.page.id == page }!
    }

    /// Pages whose tab is closed; every other page is open.
    final class Pages {
        var closed = Set<PageID>()
        var discarded: [(PageID, URL)] = []
        var home: [WindowID] = []
    }

    /// "Close Tab" on a pin, as the app does it: the store's selection is what each window shows, a
    /// discarded page is closed from then on, and Home is recorded.
    func closeTab(_ pin: PinnedSite, _ pages: Pages) {
        ActionRouter.closePinTab(pin.id, store: store, shown: { store.window($0)?.selectedPageID },
                                 isOpen: { !pages.closed.contains($0) }, goHome: { pages.home.append($0) }) { page, url in
            pages.discarded.append((page, url))
            pages.closed.insert(page)
        }
    }

    @Test func theShownPinMakesWayForTheLastPageUsedAndIsUnloaded() {
        let other = open("https://swift.org/")
        let pin = pin("https://example.com/")
        store.selectPin(pin.id, in: window)
        #expect(selected == pin.page.id)
        let pages = Pages()
        closeTab(pin, pages)
        #expect(selected == other)
        #expect(pages.discarded.map(\.0) == [pin.page.id])
        #expect(pages.discarded.map(\.1) == [pin.homeURL])
        #expect(pages.home.isEmpty)
        #expect(store.pins.contains { $0.id == pin.id })
    }

    @Test func aPinInTheBackgroundIsUnloadedWithoutMovingTheSelection() {
        let pin = pin("https://example.com/")
        let shown = open("https://swift.org/")
        let pages = Pages()
        closeTab(pin, pages)
        #expect(selected == shown)
        #expect(pages.discarded.map(\.0) == [pin.page.id])
    }

    @Test func withNothingElseOpenTheWindowGoesHome() {
        let pin = pin("https://example.com/")
        store.selectPin(pin.id, in: window)
        let pages = Pages()
        closeTab(pin, pages)
        #expect(pages.home == [window])
        #expect(pages.discarded.map(\.0) == [pin.page.id])
    }

    /// The reported bug: closing two pins in turn bounced between them, each reopening the other.
    @Test func closingTwoPinsInTurnNeverReopensTheFirst() {
        let a = pin("https://a.com/")
        let b = pin("https://b.com/")
        store.selectPin(a.id, in: window)
        store.selectPin(b.id, in: window)
        let pages = Pages()
        closeTab(b, pages)
        #expect(selected == a.page.id)
        closeTab(a, pages)
        #expect(pages.home == [window])
        #expect(Set(pages.discarded.map(\.0)) == [a.page.id, b.page.id])
    }

    @Test func aPinNotOpenedSinceLaunchIsNotWhereClosingGoes() {
        let notOpened = pin("https://a.com/")
        let b = pin("https://b.com/")
        store.selectPin(notOpened.id, in: window)
        store.selectPin(b.id, in: window)
        let pages = Pages()
        pages.closed = [notOpened.page.id]
        closeTab(b, pages)
        #expect(pages.home == [window])
    }
}

@Suite struct AddressStripGeometryTests {
    let size = CGSize(width: 1200, height: 800)

    @Test func theAddressAboveThePageMovesThePageDown() {
        let inSidebar = ContentGeometry(layout: .sidebar)
        let onTop = ContentGeometry(layout: .sidebar, addressOnTop: true)
        let m = ContentGeometry.margin
        #expect(inSidebar.addressStripFrame(in: size) == nil)
        #expect(onTop.pageFrame(in: size).maxY == size.height - (m + ContentGeometry.addressStripHeight + m))
        let strip = onTop.addressStripFrame(in: size)!
        #expect(strip.minX == onTop.pageFrame(in: size).minX && strip.maxX == onTop.pageFrame(in: size).maxX)
        #expect(strip.maxY == size.height - m)
        #expect(strip.minY > onTop.pageFrame(in: size).maxY)
    }

    @Test func besideTheRailTheStripStartsClearOfTheTrafficLights() {
        let strip = ContentGeometry(layout: .sidebar, sidebarCollapsed: true, addressOnTop: true).addressStripFrame(in: size)!
        #expect(strip.minX == ContentGeometry.trafficLightsClearance)
    }

    @Test func theDockAndFullScreenHaveNoStrip() {
        #expect(ContentGeometry(layout: .dock, addressOnTop: true).addressStripFrame(in: size) == nil)
        #expect(ContentGeometry(layout: .dock, addressOnTop: true).pageFrame(in: size) == ContentGeometry(layout: .dock).pageFrame(in: size))
        let full = ContentGeometry(layout: .sidebar, chromeHidden: true, addressOnTop: true)
        #expect(full.addressStripFrame(in: size) == nil)
        #expect(full.pageFrame(in: size) == CGRect(origin: .zero, size: size))
    }
}

@Suite struct QuittingTests {
    @Test func onlyTheLastWindowQuitsAndOnlyWithTheSetting() {
        #expect(ChromiumApp.closingQuits(setting: true, isTerminating: false, otherBrowserWindows: 0, miniWindows: 0))
        #expect(!ChromiumApp.closingQuits(setting: false, isTerminating: false, otherBrowserWindows: 0, miniWindows: 0))
        #expect(!ChromiumApp.closingQuits(setting: true, isTerminating: false, otherBrowserWindows: 1, miniWindows: 0))
        #expect(!ChromiumApp.closingQuits(setting: true, isTerminating: false, otherBrowserWindows: 0, miniWindows: 1))
        #expect(!ChromiumApp.closingQuits(setting: true, isTerminating: true, otherBrowserWindows: 0, miniWindows: 0))
    }

    @Test func aSettingsFileFromBeforeTheseOptionsGetsTheirDefaults() throws {
        let old = Data(#"{"tabLayout":"sidebar","sidebarCollapsed":true}"#.utf8)
        let prefs = try JSONDecoder().decode(ShellPreferences.self, from: old)
        #expect(prefs.tabLayout == .sidebar && prefs.sidebarCollapsed)
        #expect(!prefs.addressOnTop)
        #expect(prefs.quitWhenLastWindowCloses)
        #expect(!prefs.warnBeforeQuitting)
        #expect(prefs.sleepAfterMinutes == 30)
        #expect(prefs.windowsOnHome.isEmpty)
    }

    @MainActor @Test func theNewOptionsAreSaved() {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lintel-prefs-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        ShellPreferencesStore(directory: dir).update {
            $0.addressOnTop = true; $0.quitWhenLastWindowCloses = false; $0.warnBeforeQuitting = true
        }
        let again = ShellPreferencesStore(directory: dir).value
        #expect(again.addressOnTop && !again.quitWhenLastWindowCloses && again.warnBeforeQuitting)
    }

    @MainActor @Test func theWindowsOnHomeAreRememberedForTheNextLaunch() {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lintel-prefs-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let window = UUID()
        ShellPreferencesStore(directory: dir).update { $0.windowsOnHome = [window] }
        #expect(ShellPreferencesStore(directory: dir).value.windowsOnHome == [window])
    }
}

@Suite struct HomeTests {
    @Test func theGreetingFollowsTheTimeOfDay() {
        #expect(HomeView.greeting(hour: 5) == "Good morning")
        #expect(HomeView.greeting(hour: 11) == "Good morning")
        #expect(HomeView.greeting(hour: 12) == "Good afternoon")
        #expect(HomeView.greeting(hour: 17) == "Good afternoon")
        #expect(HomeView.greeting(hour: 18) == "Good evening")
        #expect(HomeView.greeting(hour: 2) == "Good evening")
    }

    @Test func theDateIsWrittenTheBritishWay() {
        let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 20))!
        #expect(HomeView.dateLine(date) == "Thursday 3 December")
    }

    @Test func asManyTilesAsFitUpToEight() {
        #expect(HomeView.tileCount(640) == 6)
        #expect(HomeView.tileCount(260) == 2)
        #expect(HomeView.tileCount(2000) == 8)
        #expect(HomeView.tileCount(40) == 0)
    }

    @Test func recentlyPutAwayIsTheNewestThreeEntries() {
        func entry(_ host: String, minutesAgo: Double, pages: Int = 1) -> ShelfEntry {
            let at = Date(timeIntervalSince1970: 1_000_000 - minutesAgo * 60)
            return ShelfEntry(key: SiteKey(host), name: host, pages: (0..<pages).map { n in
                Page(url: URL(string: "https://\(host)/\(n)")!, name: "\(host) \(n)", usage: Usage(firstUsed: at, lastUsed: at))
            }, shelvedAt: at)
        }
        let shelf = [entry("old.com", minutesAgo: 90), entry("empty.com", minutesAgo: 1, pages: 0), entry("new.com", minutesAgo: 2),
                     entry("mid.com", minutesAgo: 30, pages: 2), entry("older.com", minutesAgo: 120)]
        #expect(HomeView.recentlyPutAway(shelf).map(\.1.name) == ["new.com 0", "mid.com 0", "old.com 0"])
    }

    @Test func aPageJustPutAwaySaysSo() {
        let now = Date()
        #expect(HomeShelfRow.ago(now.addingTimeInterval(-10), now: now) == "just now")
        #expect(HomeShelfRow.ago(now.addingTimeInterval(-7200), now: now).contains("2"))
    }
}

@Suite struct GitHubUpdatesTests {
    static func releaseJSON(tag: String, dmgs: [String]) -> Data {
        let assets = dmgs.map { ["name": $0, "browser_download_url": "https://github.com/o/r/releases/download/\(tag)/\($0)"] }
            + [["name": "appcast.xml", "browser_download_url": "https://github.com/o/r/releases/download/\(tag)/appcast.xml"]]
        let object: [String: Any] = ["tag_name": tag, "html_url": "https://github.com/o/r/releases/tag/\(tag)", "assets": assets]
        return try! JSONSerialization.data(withJSONObject: object)
    }

    @Test func versionsCompareNumberByNumber() {
        #expect(GitHubUpdates.isNewer("0.2.1", than: "0.2.0"))
        #expect(GitHubUpdates.isNewer("0.10.0", than: "0.9.9"))
        #expect(GitHubUpdates.isNewer("v1.0", than: "0.99.1"))
        #expect(!GitHubUpdates.isNewer("0.2.0", than: "0.2.0"))
        #expect(!GitHubUpdates.isNewer("0.2", than: "0.2.0"))
        #expect(!GitHubUpdates.isNewer("0.1.9", than: "0.2.0"))
    }

    @Test func eachProcessorGetsItsOwnDiskImage() {
        let data = Self.releaseJSON(tag: "v0.3.0", dmgs: ["Lintel-0.3.0.dmg", "Lintel-0.3.0-Intel.dmg"])
        let intel = GitHubUpdates.release(from: data, arch: "x86_64")
        let arm = GitHubUpdates.release(from: data, arch: "arm64")
        #expect(intel?.version == "0.3.0")
        #expect(intel?.disk?.lastPathComponent == "Lintel-0.3.0-Intel.dmg")
        #expect(arm?.disk?.lastPathComponent == "Lintel-0.3.0.dmg")
        #expect(intel?.page.absoluteString == "https://github.com/o/r/releases/tag/v0.3.0")
        #expect(GitHubUpdates.release(from: Self.releaseJSON(tag: "v0.3.0", dmgs: ["Lintel-0.3.0.dmg"]), arch: "x86_64")?.disk == nil)
        #expect(GitHubUpdates.release(from: Data("{}".utf8), arch: "arm64") == nil)
    }

    /// GitHub's answers, from the stand-in server (no network).
    @Test func whatGitHubSaysBecomesWhatLintelSays() async {
        let newer = StubServer.newPort(), same = StubServer.newPort(), none = StubServer.newPort(), broken = StubServer.newPort()
        StubServer.serve(port: newer) { _, _ in (200, Self.releaseJSON(tag: "v0.3.0", dmgs: ["Lintel-0.3.0-Intel.dmg"])) }
        StubServer.serve(port: same) { _, _ in (200, Self.releaseJSON(tag: "v0.2.0", dmgs: [])) }
        StubServer.serve(port: none) { request, _ in
            #expect(request.url?.path() == "/repos/\(GitHubUpdates.repository)/releases/latest")
            return (404, Data(#"{"message":"Not Found"}"#.utf8))
        }
        StubServer.serve(port: broken) { _, _ in (500, Data()) }
        func check(_ port: Int) async -> GitHubUpdates.Outcome {
            await GitHubUpdates.check(currentVersion: "0.2.0", arch: "x86_64", api: URL(string: "https://api.example.test:\(port)")!,
                                      session: StubServer.session)
        }
        guard case .available(let release) = await check(newer) else { Issue.record("expected an update"); return }
        #expect(release.version == "0.3.0" && release.disk?.lastPathComponent == "Lintel-0.3.0-Intel.dmg")
        #expect(await check(same) == .upToDate(version: "0.2.0"))
        #expect(await check(none) == .noReleases)
        guard case .failed = await check(broken) else { Issue.record("expected a failure"); return }
        guard case .failed = await check(StubServer.newPort()) else { Issue.record("expected no connection"); return }
    }
}

/// Site icons are kept small: some sites serve them thousands of pixels wide.
@Suite struct FaviconSizeTests {
    /// A plain square-ish picture, `width` by `height` pixels, in `type` (PNG by default).
    static func picture(_ sizes: [(Int, Int)], type: String = "public.png") -> Data {
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, type as CFString, sizes.count, nil)!
        for (w, h) in sizes {
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        }
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    @Test func aHugeIconIsDecodedSmall() throws {
        let icon = try #require(Favicons.icon(from: Self.picture([(2000, 1000)])))
        #expect(icon.wasShrunk)
        let rep = try #require(icon.image.representations.first)
        #expect(rep.pixelsWide == Favicons.maxPixels && rep.pixelsHigh == Favicons.maxPixels / 2)
    }

    @Test func aSmallIconStaysAsItIs() throws {
        let icon = try #require(Favicons.icon(from: Self.picture([(32, 32)])))
        #expect(!icon.wasShrunk)
        #expect(icon.image.representations.first?.pixelsWide == 32)
    }

    @Test func anIcoFileGivesItsLargestPictureShrunk() throws {
        let icon = try #require(Favicons.icon(from: Self.picture([(16, 16), (256, 256)], type: "com.microsoft.ico")))
        #expect(icon.wasShrunk)
        #expect(icon.image.representations.first?.pixelsWide == Favicons.maxPixels)
    }

    @Test func somethingThatIsntAPictureIsNothing() {
        #expect(Favicons.icon(from: Data("<html>not an icon</html>".utf8)) == nil)
    }
}

/// Pages out of sight for long enough go to sleep; pages on screen, loading or recently used don't.
@Suite struct PageSleepTests {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let a = PageID(), b = PageID(), c = PageID(), d = PageID(), e = PageID()

    func candidates(after: TimeInterval = 30 * 60, shown: Set<PageID> = [], loading: Set<PageID> = []) -> Set<PageID> {
        let used: [PageID: Date] = [a: now.addingTimeInterval(-3600), b: now.addingTimeInterval(-60),
                                    c: now.addingTimeInterval(-3600), d: now.addingTimeInterval(-1800)]
        return Set(PageSleep.candidates(loaded: [a, b, c, d, e], shown: shown, lastUsed: { used[$0] },
                                        isLoading: { loading.contains($0) }, now: now, after: after))
    }

    @Test func onlyPagesOutOfSightLongEnoughSleep() {
        // b was used a minute ago; e is unknown to the store.
        #expect(candidates() == [a, c, d])
        #expect(candidates(after: 3600) == [a, c])
    }

    @Test func pagesOnScreenOrLoadingStayAwake() {
        #expect(candidates(shown: [a], loading: [c]) == [d])
    }

    @Test func neverMeansNever() {
        #expect(candidates(after: 0).isEmpty)
    }

    @Test func theChoicesReadPlainly() {
        #expect(PageSleep.choices.map(StartupSettingsView.sleepName)
                == ["Never", "After 15 minutes", "After 30 minutes", "After 1 hour", "After 2 hours"])
    }
}

/// The app finds its resource bundle (the font) inside itself, wherever it was built.
@Suite struct ResourceBundleTests {
    /// A bare .app with an Info.plist, and the resource bundle in Contents/Resources when `withBundle`.
    func app(withBundle: Bool) throws -> Bundle {
        let root = FileManager.default.temporaryDirectory.appending(path: "lintel-bundle-\(UUID().uuidString)/Test.app")
        let contents = root.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents.appending(path: "Resources"), withIntermediateDirectories: true)
        try Data(#"<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>test.app</string></dict></plist>"#.utf8)
            .write(to: contents.appending(path: "Info.plist"))
        if withBundle {
            try FileManager.default.createDirectory(at: contents.appending(path: "Resources/\(Brand.resourceBundleName)/Fonts"),
                                                    withIntermediateDirectories: true)
        }
        return try #require(Bundle(url: root))
    }

    @Test func itIsFoundInTheAppsResources() throws {
        let app = try app(withBundle: true)
        let found = try #require(Brand.resourceBundleURL(in: app))
        #expect(found.path.hasSuffix("Contents/Resources/\(Brand.resourceBundleName)"))
    }

    @Test func anAppWithoutItHasNone() throws {
        #expect(Brand.resourceBundleURL(in: try app(withBundle: false)) == nil)
    }
}
