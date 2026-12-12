import Foundation
import CryptoKit
import PlinthRules
import Testing
@testable import PlinthBrowserImport

// A made-up Arc sidebar in the shape Arc writes: its dictionaries are lists alternating key and value.

private func item(_ id: String, parent: String? = nil, title: String? = nil, children: [String] = [], data: [String: Any]) -> [String: Any] {
    ["id": id, "parentID": parent as Any? ?? NSNull(), "title": title as Any? ?? NSNull(), "childrenIds": children,
     "createdAt": 700_000_000.0, "data": data]
}
private func tab(_ id: String, _ url: String, _ saved: String, custom: String? = nil) -> [String: Any] {
    item(id, title: custom, data: ["tab": ["savedURL": url, "savedTitle": saved, "timeLastActiveAt": 700_000_000.0]])
}
private func folder(_ id: String, _ name: String, _ children: [String], icon: [String: Any]? = nil, live: Bool = false) -> [String: Any] {
    var list: [String: Any] = [:]
    if let icon { list["customInfo"] = ["iconType": icon] }
    if live { list["automaticLiveFolderData"] = [:] as [String: Any] }
    return item(id, title: name, children: children, data: ["list": list])
}
private func container(_ id: String, _ children: [String], type: [String: Any] = ["spaceItems": ["_0": "x"]]) -> [String: Any] {
    item(id, children: children, data: ["itemContainer": ["containerType": type]])
}
private func alternating(_ objects: [[String: Any]]) -> [Any] { objects.flatMap { [$0["id"] as! String, $0] as [Any] } }
private func color(_ r: Double, _ g: Double, _ b: Double) -> [String: Any] {
    ["red": r, "green": g, "blue": b, "alpha": 1, "colorSpace": "extendedSRGB"]
}
private var secondProfile: [String: Any] { ["custom": ["_0": ["directoryBasename": "Profile 1", "machineID": "m"]]] }

enum ArcFixture {
    static func sidebar() -> Data {
        let theme: [String: Any] = [
            "primaryColorPalette": ["midTone": color(0.2, 0.4, 1.2)],
            "background": ["appearanceBased": [
                "dark": ["style": ["color": ["_0": ["blendedGradient": ["_0": ["baseColors": [color(0, 0, 0)]]]]]]],
                "light": ["style": ["color": ["_0": ["blendedGradient": ["_0": [
                    "baseColors": [color(1, 0, 0), color(0, 1, 0)], "overlayColors": [color(0, 0, 1)]]]]]]],
            ]],
        ]
        let spaces: [[String: Any]] = [
            ["id": "S1", "title": "Work", "profile": ["default": true],
             "customInfo": ["iconType": ["emoji_v2": "🛠", "emoji": 128736], "windowTheme": theme],
             "containerIDs": ["unpinned", "U1", "pinned", "P1"],
             "newContainerIDs": [["pinned": [:] as [String: Any]], "P1", ["unpinned": [:] as [String: Any]], "U1"]],
            ["id": "S2", "title": "Home", "profile": secondProfile, "customInfo": ["iconType": ["icon": "planet"]],
             "newContainerIDs": [["unpinned": ["_0": [:] as [String: Any]]], "U2", ["pinned": [:] as [String: Any]], "P2"]],
        ]
        let items: [[String: Any]] = [
            // Out of order on purpose: only childrenIds say the order.
            tab("b", "https://b.example/", "B page"),
            container("P1", ["a", "F", "b", "gone"]),
            tab("a", "https://a.example/start", "A page", custom: "My A"),
            folder("F", "Docs", ["c", "G"], icon: ["emoji": 128736]),
            tab("c", "https://c.example/", "C page"),
            folder("G", "Deep", ["d"], live: true),
            tab("d", "chrome-extension://abcdefgh/page.html", "Extension"),
            container("U1", ["split", "easel", "blank", "e"]),
            item("split", children: ["s1", "s2"], data: ["splitView": ["layoutOrientation": "vertical"]]),
            tab("s1", "https://left.example/", "Left"),
            tab("s2", "https://right.example/", "Right"),
            item("easel", data: ["easel": ["title": "Sketch"]]),
            item("blank", data: ["tab": ["savedURL": "", "savedTitle": "Nothing"]]),
            tab("e", "https://e.example/", ""),
            container("P2", ["loop"]),
            folder("loop", "Loop", ["loop", "f"]),
            tab("f", "https://f.example/", "F page"),
            container("U2", []),
            container("TD", ["fav1", "fav2"], type: ["topApps": ["_0": ["default": true]]]),
            tab("fav1", "https://fav.example/", "Fav"),
            tab("fav2", "https://fav-two.example/", "Fav two"),
            container("T1", ["fav3"], type: ["topApps": ["_0": secondProfile]]),
            tab("fav3", "https://other-fav.example/", "Other"),
        ]
        let document: [String: Any] = ["version": 1, "sidebar": ["containers": [
            ["global": [:] as [String: Any]],
            ["spaces": alternating(spaces), "items": alternating(items),
             "topAppsContainerIDs": [secondProfile, "T1", ["default": true], "TD"]],
        ]]]
        return try! JSONSerialization.data(withJSONObject: document)
    }

    static func archive(_ rows: [(url: String, at: Double)]) -> Data {
        let items = rows.enumerated().flatMap { i, row -> [Any] in
            ["x\(i)", ["archivedAt": row.at, "reason": "auto", "source": ["space": ["_0": "S1"]],
                       "sidebarItem": ["id": "x\(i)", "data": ["tab": ["savedURL": row.url, "savedTitle": "Old"]]]] as [String: Any]]
        }
        return try! JSONSerialization.data(withJSONObject: ["version": 1, "items": items])
    }

    static func arc(_ home: FakeHome) -> URL { home.url.appendingPathComponent("Library/Application Support/Arc") }
    static func write(_ data: Data, to url: URL) {
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! data.write(to: url)
    }
}

@Suite struct ArcSidebarTests {
    @Test func spacesKeepOrderIconsThemesAndProfiles() throws {
        let sidebar = try ArcSidebarParser.parse(ArcFixture.sidebar())
        #expect(sidebar.spaces.map(\.name) == ["Work", "Home"])
        #expect(sidebar.spaces[0].icon == .emoji("🛠"))
        #expect(sidebar.spaces[1].icon == .named("planet"))
        #expect(sidebar.spaces[0].theme?.primary == ArcColor(red: 0.2, green: 0.4, blue: 1))
        // The light background, without its overlay.
        #expect(sidebar.spaces[0].theme?.colors == [ArcColor(red: 1, green: 0, blue: 0), ArcColor(red: 0, green: 1, blue: 0)])
        #expect(sidebar.spaces[1].theme == nil)
        #expect(sidebar.spaces.map(\.profile) == [.standard, .custom(directory: "Profile 1")])
    }

    @Test func pinnedTreeKeepsOrderFoldersAndCustomTitles() throws {
        let work = try ArcSidebarParser.parse(ArcFixture.sidebar()).spaces[0]
        #expect(work.pinned.flatMap(\.tabs).map(\.id) == ["a", "c", "d", "b"])
        guard case .tab(let first) = work.pinned[0], case .folder(let docs) = work.pinned[1],
              case .folder(let deep) = docs.children[1] else { Issue.record("shape"); return }
        #expect(first.title == "My A")
        #expect(first.customTitle == "My A")
        #expect(first.pageTitle == "A page")
        #expect(docs.name == "Docs")
        #expect(docs.icon == .emoji("🛠"))
        #expect(deep.isLive)
        #expect(!deep.children.flatMap(\.tabs)[0].isWeb)
        #expect(first.lastActive == Date(timeIntervalSinceReferenceDate: 700_000_000))
    }

    @Test func unpinnedSplitsAndWhatCannotBeRead() throws {
        let sidebar = try ArcSidebarParser.parse(ArcFixture.sidebar())
        let today = sidebar.spaces[0].unpinned
        guard case .split(let split) = today[0] else { Issue.record("no split"); return }
        #expect(split.isVertical)
        #expect(split.tabs.map(\.title) == ["Left", "Right"])
        #expect(today.flatMap(\.tabs).map(\.id) == ["s1", "s2", "e"])
        #expect(today.flatMap(\.tabs)[2].title == "e.example")
        #expect(sidebar.unsupported == ["easel": 1])
        #expect(sidebar.tabsWithoutAddress == 1)
        #expect(sidebar.missingItems == 1)
        // A folder that lists itself is read once.
        #expect(sidebar.spaces[1].pinned.flatMap(\.tabs).map(\.id) == ["f"])
        #expect(sidebar.folderCount == 3)
    }

    @Test func favouritesPerProfileDefaultFirst() throws {
        let sidebar = try ArcSidebarParser.parse(ArcFixture.sidebar())
        #expect(sidebar.favourites.map(\.profile) == [.standard, .custom(directory: "Profile 1")])
        #expect(sidebar.favourites[0].items.flatMap(\.tabs).map(\.id) == ["fav1", "fav2"])
        #expect(sidebar.favourites[1].items.flatMap(\.tabs).map(\.id) == ["fav3"])
        #expect(sidebar.favouriteTabs.count == 3)
    }

    @Test func readsTheSyncCopyInItsOwnOrder() throws {
        func wrapped(_ objects: [[String: Any]]) -> [Any] {
            objects.flatMap { [$0["id"] as! String, ["value": $0]] as [Any] }
        }
        let document: [String: Any] = ["sidebar": ["containers": []], "sidebarSyncState": [
            "container": ["value": ["orderedSpaceIDs": ["S1", "S2"], "topAppsContainerID": "TD"]],
            "spaceModels": wrapped([["id": "S2", "title": "Second", "containerIDs": ["pinned", "P2"]],
                                    ["id": "S1", "title": "First", "containerIDs": ["pinned", "P1"]]]),
            "items": wrapped([container("P1", ["a"]), tab("a", "https://a.example/", "A"), container("P2", []),
                              container("TD", ["f"], type: ["topApps": [:] as [String: Any]]), tab("f", "https://f.example/", "F")]),
        ]]
        let sidebar = try ArcSidebarParser.parse(try JSONSerialization.data(withJSONObject: document))
        #expect(sidebar.spaces.map(\.name) == ["First", "Second"])
        #expect(sidebar.pinnedTabs.map(\.id) == ["a"])
        #expect(sidebar.favouriteTabs.map(\.id) == ["f"])
    }

    @Test(arguments: ["", "[]", "{}", "{\"sidebar\": 3}", "{\"sidebar\": {}}"])
    func damagedFilesFailCleanly(_ text: String) {
        #expect(throws: ImportFailure.self) { _ = try ArcSidebarParser.parse(Data(text.utf8)) }
    }
}

@Suite struct ArcLibraryTests {
    /// An Arc with two profiles: history in both, logins and cookies in one.
    private func makeArc() -> FakeHome {
        let home = FakeHome()
        ArcFixture.write(ArcFixture.sidebar(), to: ArcFixture.arc(home).appendingPathComponent("StorableSidebar.json"))
        ArcFixture.write(ArcFixture.archive([("https://history.example/", 700_000_100), ("https://gone.example/", 700_000_200),
                                             ("https://gone.example/", 700_000_050), ("arc://settings", 700_000_000)]),
                         to: ArcFixture.arc(home).appendingPathComponent("StorableArchiveItems.json"))
        let root = home.root(.arc)
        writeLocalState(root, names: ["Default": "Personal", "Profile 1": "Studio"])
        writeChromiumHistory(root.appendingPathComponent("Default"), [("https://history.example/", "H", 1_750_000_000)])
        writeChromiumHistory(root.appendingPathComponent("Profile 1"), [("https://studio.example/", "S", 1_750_000_100)])
        return home
    }

    @Test func readsProfilesCountsAndArchive() throws {
        let home = makeArc()
        writeLoginData(home.root(.arc).appendingPathComponent("Default"), rows: [("https://site.example/", "me", "secret")])
        let arc = try ArcImport.read(home: home.url)
        #expect(arc.profiles.map(\.folderName) == ["Default", "Profile 1"])
        #expect(arc.profiles.map(\.name) == ["Personal", "Studio"])
        #expect(arc.profiles.map(\.visitCount) == [1, 1])
        #expect(arc.visitCount == 2)
        #expect(arc.loginCount == 1)
        #expect(arc.bookmarkCount == 0)
        #expect(arc.spaces.count == 2)
        #expect(arc.archived.count == 4)
        #expect(arc.profileName(.custom(directory: "Profile 1")) == "Studio")
        #expect(arc.profileName(.custom(directory: "Profile 9")) == "Profile 9")
        #expect(arc.sidebarFailure == nil)
    }

    @Test func historyIsPerProfileAndAddsOnlyForgottenArchivedTabs() throws {
        let home = makeArc()
        let perProfile = try ArcImport.history(home: home.url, limit: 100)
        #expect(perProfile.map(\.profile.name) == ["Personal", "Studio"])
        #expect(perProfile[1].visits.map { $0.url.host } == ["studio.example"])
        let all = try ImportService.readHistory(.arc, home: home.url, limit: 100)
        #expect(all.map { $0.url.host } == ["studio.example", "history.example", "gone.example"])
        #expect(try ImportService.readHistory(.arc, home: home.url, limit: 2).count == 2)
    }

    @Test func noBookmarksFileIsNotAFailureButNoArcIs() throws {
        let home = makeArc()
        #expect(try ImportService.readBookmarks(.arc, home: home.url).isEmpty)
        writeChromiumBookmarks(home.root(.arc).appendingPathComponent("Profile 1"), bar: [chromeNode("A", "https://a.example/")])
        #expect(try ImportService.readBookmarks(.arc, home: home.url).map(\.url.host) == ["a.example"])
        #expect(throws: ImportFailure.self) { _ = try ImportService.readBookmarks(.arc, home: FakeHome().url) }
        #expect(throws: ImportFailure.self) { _ = try ArcImport.read(home: FakeHome().url) }
    }

    @Test func aDamagedSidebarStillLeavesTheRest() throws {
        let home = makeArc()
        home.write("not json", to: ArcFixture.arc(home).appendingPathComponent("StorableSidebar.json"))
        let arc = try ArcImport.read(home: home.url)
        #expect(arc.sidebarFailure?.kind == .unreadable)
        #expect(arc.visitCount == 2)
    }

    @Test func aFolderMacOSWontOpenSaysSo() throws {
        let home = makeArc()
        let folder = ArcFixture.arc(home).path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        do throws(ImportFailure) {
            _ = try ArcImport.read(home: home.url)
            Issue.record("read a closed folder")
        } catch {
            #expect(error.kind == .permissionDenied)
            #expect(error.message.contains("Full Disk Access"))
        }
    }

    @Test func neverWritesToArc() throws {
        let home = makeArc()
        func snapshot() -> [String: Data] {
            let all = FileManager.default.enumerator(at: ArcFixture.arc(home), includingPropertiesForKeys: nil)!.allObjects as! [URL]
            return Dictionary(uniqueKeysWithValues: all.map { ($0.path, (try? Data(contentsOf: $0)) ?? Data()) })
        }
        let before = snapshot()
        _ = try ArcImport.read(home: home.url)
        _ = try ImportService.readHistory(.arc, home: home.url, limit: 10)
        #expect(snapshot() == before)
    }

    @Test func noSavedLoginsMeansNoKeychainPrompt() throws {
        let home = makeArc()
        writeLoginData(home.root(.arc).appendingPathComponent("Default"), rows: [])
        let keys = RecordingKeys()
        #expect(try ImportService.passwords(from: .arc, home: home.url, keys: keys).isEmpty)
        #expect(keys.asked.isEmpty)
    }

    @Test func loginsSayWhichProfileTheyCameFrom() throws {
        let home = makeArc()
        writeLoginData(home.root(.arc).appendingPathComponent("Profile 1"), rows: [("https://site.example/", "me", "secret")])
        let keys = RecordingKeys()
        let logins = try ImportService.passwords(from: .arc, home: home.url, keys: keys)
        #expect(logins.map(\.profile) == ["Profile 1"])
        #expect(keys.asked == ["Arc Safe Storage|Arc"])
    }
}

@Suite struct ArcSettingsTests {
    private func write(_ object: [String: Any], _ file: URL) {
        ArcFixture.write(try! JSONSerialization.data(withJSONObject: object), to: file)
    }

    @Test func listsOnlyStoreExtensionsWithTheirNames() {
        let home = FakeHome()
        let profile = home.url.appendingPathComponent("Default")
        let a = String(repeating: "a", count: 32), b = String(repeating: "b", count: 32), c = String(repeating: "c", count: 32)
        let d = String(repeating: "d", count: 32)
        write(["extensions": ["settings": [
            a: ["from_webstore": true, "location": 1, "path": "\(a)/1.0_0", "disable_reasons": [] as [Int]],
            b: ["from_webstore": false, "location": 5, "manifest": ["name": "Built in"]],
            c: ["from_webstore": true, "location": 1, "manifest": ["name": "A theme", "theme": [:] as [String: Any]]],
            d: ["from_webstore": true, "location": 1, "manifest": ["name": "Off"], "disable_reasons": [1]],
        ]]], profile.appendingPathComponent("Secure Preferences"))
        write(["name": "__MSG_extName__", "default_locale": "en"], profile.appendingPathComponent("Extensions/\(a)/1.0_0/manifest.json"))
        write(["extname": ["message": "Notes"]], profile.appendingPathComponent("Extensions/\(a)/1.0_0/_locales/en/messages.json"))
        let found = ArcSettingsReader.extensions(profile: profile)
        #expect(found == [ArcExtension(id: a, name: "Notes"), ArcExtension(id: d, name: "Off", isEnabled: false)])
        #expect(found[0].storeURL.absoluteString == "https://chromewebstore.google.com/detail/\(a)")
    }

    @Test(arguments: [
        ("{google:baseURL}search?q={searchTerms}&{google:RLZ}ie=UTF-8", SearchEngine(kind: .google)),
        ("https://duckduckgo.com/?q={searchTerms}", SearchEngine(kind: .duckDuckGo)),
        ("https://www.bing.com/search?q={searchTerms}&form=x", SearchEngine(kind: .bing)),
        ("https://search.brave.com/search?q={searchTerms}", SearchEngine(kind: .brave)),
        ("https://find.example/s?client={inputEncoding}&q={searchTerms}",
         SearchEngine(kind: .custom, customTemplate: "https://find.example/s?q=%s")),
    ])
    func mapsSearchTemplates(_ template: String, _ expected: SearchEngine) {
        #expect(ArcSettingsReader.engine(template: template) == expected)
    }

    @Test func readsTheDefaultSearchEngine() {
        let home = FakeHome()
        let profile = home.url.appendingPathComponent("Default")
        write(["default_search_provider_data": ["template_url_data": ["short_name": "Ecosia", "url": "https://www.ecosia.org/search?q={searchTerms}"]]],
              profile.appendingPathComponent("Secure Preferences"))
        #expect(ArcSettingsReader.searchEngine(profile: profile) == ArcSearchEngine(name: "Ecosia", engine: SearchEngine(kind: .ecosia)))
        #expect(ArcSettingsReader.searchEngine(profile: home.url) == nil)
        #expect(ArcSettingsReader.engine(template: "nonsense") == nil)
    }
}

@Suite struct ChromiumCookieTests {
    /// What Chromium stores from database version 24: SHA-256 of the host, then the value, encrypted.
    private func blob(_ value: String, host: String, bound: Bool = true, secret: Data = fakeSafeStorage) -> Data {
        var plain = bound ? Data(SHA256.hash(data: Data(host.utf8))) : Data()
        plain += Data(value.utf8)
        return Data("v10".utf8) + PasswordCrypto.encrypt(.aes, key: ChromiumPasswords.key(fromSafeStorage: secret)!,
                                                         iv: Data(repeating: 0x20, count: 16), plain)!
    }

    private struct Row { var host: String; var name: String; var blob: Data = Data(); var plain = ""; var expires: Double?; var partition = "" }

    private func write(_ profile: URL, version: Int = 24, _ rows: [Row]) {
        var sql = ["CREATE TABLE meta (key TEXT, value TEXT)", "INSERT INTO meta VALUES ('version', '\(version)')",
                   """
                   CREATE TABLE cookies (host_key TEXT, top_frame_site_key TEXT, name TEXT, value TEXT, encrypted_value BLOB, path TEXT,
                   expires_utc INTEGER, is_secure INTEGER, is_httponly INTEGER, has_expires INTEGER, samesite INTEGER, priority INTEGER)
                   """]
        for r in rows {
            let expires = r.expires.map { Int64(($0 + 11_644_473_600) * 1_000_000) } ?? 0
            sql.append("INSERT INTO cookies VALUES ('\(r.host)', '\(r.partition)', '\(r.name)', '\(r.plain)', \(hexLiteral(r.blob)), '/', \(expires), 1, 1, \(r.expires == nil ? 0 : 1), 1, 1)")
        }
        makeSQLite(profile.appendingPathComponent("Cookies"), sql)
        ArcFixture.write(Data("{}".utf8), to: profile.appendingPathComponent("Preferences"))
    }

    @Test func decryptsUnexpiredCookiesAndSkipsPartitionedOnes() throws {
        let home = FakeHome()
        let profile = home.root(.arc).appendingPathComponent("Default")
        let future = Date().timeIntervalSince1970 + 86_400
        write(profile, [Row(host: ".a.example", name: "sid", blob: blob("one", host: ".a.example"), expires: future),
                        Row(host: "b.example", name: "session", blob: blob("two", host: "b.example")),
                        Row(host: "b.example", name: "open", plain: "three", expires: future),
                        Row(host: "b.example", name: "old", blob: blob("x", host: "b.example"), expires: 1_000_000),
                        Row(host: "b.example", name: "part", blob: blob("x", host: "b.example"), partition: "https://c.example"),
                        // Moved onto another host: the value no longer belongs to it.
                        Row(host: "b.example", name: "moved", blob: blob("x", host: ".a.example"))])
        let keys = RecordingKeys()
        let found = try ImportService.cookies(from: .arc, home: home.url, keys: keys)
        #expect(found.cookies.map(\.value) == ["one", "two", "three"])
        #expect(found.cookies[0].host == ".a.example")
        #expect(found.cookies[0].isHTTPOnly)
        #expect(found.cookies[0].sameSite == 1)
        #expect(found.cookies[1].expires == nil)
        #expect(found.partitioned == 1)
        #expect(found.undecryptable == 1)
        #expect(keys.asked == ["Arc Safe Storage|Arc"])
    }

    @Test func olderDatabasesHaveNoHostPrefixAndAWrongKeyFails() throws {
        let home = FakeHome()
        let profile = home.root(.arc).appendingPathComponent("Default")
        write(profile, version: 23, [Row(host: "a.example", name: "n", blob: blob("plain", host: "", bound: false))])
        #expect(try ImportService.cookies(from: .arc, home: home.url, keys: RecordingKeys()).cookies.map(\.value) == ["plain"])
        #expect(throws: ImportFailure.self) {
            _ = try ImportService.cookies(from: .arc, home: home.url, keys: FixedSafeStorage(password: Data("wrong".utf8)))
        }
    }

    private func makeCookiesAndLogin() -> FakeHome {
        let home = FakeHome()
        let profile = home.root(.arc).appendingPathComponent("Default")
        write(profile, [Row(host: "a.example", name: "n", blob: blob("v", host: "a.example"))])
        writeLoginData(profile, rows: [("https://site.example/", "me", "secret")])
        return home
    }

    @Test func cookiesAndPasswordsInOneImportAskTheKeychainOnce() throws {
        let home = makeCookiesAndLogin()
        let keys = RecordingKeys()
        let remembered = RememberingSafeStorage(keys)
        #expect(try ImportService.cookies(from: .arc, home: home.url, keys: remembered).cookies.count == 1)
        #expect(try ImportService.passwords(from: .arc, home: home.url, keys: remembered).count == 1)
        #expect(keys.asked == ["Arc Safe Storage|Arc"])
    }

    @Test func aRefusalIsNotAskedAboutAgain() {
        final class Refusing: SafeStorageKeyProviding, @unchecked Sendable {
            var asked = 0
            func safeStoragePassword(service: String, account: String) throws(ImportFailure) -> Data {
                asked += 1
                throw ImportFailure(kind: .permissionDenied, message: "Refused.")
            }
        }
        let home = makeCookiesAndLogin()
        let keys = Refusing()
        let remembered = RememberingSafeStorage(keys)
        #expect(throws: ImportFailure.self) { _ = try ImportService.cookies(from: .arc, home: home.url, keys: remembered) }
        #expect(throws: ImportFailure.self) { _ = try ImportService.passwords(from: .arc, home: home.url, keys: remembered) }
        #expect(keys.asked == 1)
    }

    @Test func nothingEncryptedMeansNoKeychainPrompt() throws {
        let home = FakeHome()
        write(home.root(.arc).appendingPathComponent("Default"), [Row(host: "a.example", name: "n", plain: "v")])
        let keys = RecordingKeys()
        #expect(try ImportService.cookies(from: .arc, home: home.url, keys: keys).cookies.count == 1)
        #expect(keys.asked.isEmpty)
    }
}
