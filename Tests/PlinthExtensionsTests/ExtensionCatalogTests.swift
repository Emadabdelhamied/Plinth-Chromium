import Foundation
import Testing
@testable import PlinthExtensions

@Suite struct ExtensionCatalogTests {
    typealias Profile = InstalledExtensionsTests.Profile
    let blocker = "ddkjiahejlhfcafbddmgiahcphecmpfh"
    let reader = "eimadpbcbfnmbkopoojfekhnkhdbieeh"

    /// One entry as `chrome.developerPrivate.getExtensionsInfo` gives it.
    func entry(_ id: String, name: String, version: String = "1.0", state: String = "ENABLED",
               extra: [String: Any] = [:]) -> [String: Any] {
        var e: [String: Any] = ["id": id, "name": name, "version": version, "state": state, "type": "EXTENSION",
                                "location": "FROM_STORE"]
        e.merge(extra) { _, new in new }
        return e
    }

    @Test func aNewInstallIsReadBeforeChromiumWritesItsPreferences() throws {
        let p = Profile()
        try p.install(id: blocker, version: "1.0", manifest: [
            "manifest_version": 3, "name": "Blocker", "version": "1.0", "options_page": "dashboard.html",
            "action": ["default_popup": "popup.html", "default_title": "Block", "default_icon": ["32": "img/32.png"]],
        ])
        let items = try #require(ExtensionCatalog.items(live: [entry(blocker, name: "Blocker")], disk: [], profile: p.root))
        let item = try #require(items.first)
        #expect(item.popupURL?.absoluteString == "chrome-extension://\(blocker)/popup.html")
        #expect(item.optionsURL?.absoluteString == "chrome-extension://\(blocker)/dashboard.html")
        #expect(item.iconFile?.lastPathComponent == "32.png")
        #expect(item.actionTitle == "Block")
        #expect(item.hasAction && item.isEnabled && item.canModify && !item.isUnpacked)
    }

    @Test func anUpdateUsesTheNewVersionsFolder() throws {
        let p = Profile()
        for version in ["1.0", "2.0"] {
            try p.install(id: blocker, version: version, manifest: [
                "manifest_version": 3, "name": "Blocker", "version": version, "action": ["default_popup": "v\(version).html"],
            ])
        }
        var old = InstalledExtension(id: blocker, name: "Blocker", version: "1.0", isEnabled: true,
                                     directory: p.root.appendingPathComponent("Extensions/\(blocker)/1.0_0"))
        old.popupPath = "v1.0.html"
        let items = try #require(ExtensionCatalog.items(live: [entry(blocker, name: "Blocker", version: "2.0")],
                                                        disk: [old], profile: p.root))
        #expect(items.first?.popupPath == "v2.0.html")
    }

    @Test func stateNamesAndPolicyComeFromChromium() throws {
        let p = Profile()
        let live = [
            entry(reader, name: "zeta", state: "DISABLED", extra: ["userMayModify": false]),
            entry(blocker, name: "Alpha", extra: [
                "location": "UNPACKED", "description": "Blocks", "webStoreUrl": "https://chromewebstore.google.com/detail/x",
                "optionsPage": ["url": "chrome-extension://\(blocker)/o.html", "openInTab": true],
            ]),
            entry("abcdefghijklmnopabcdefghijklmnop", name: "A theme", extra: ["type": "THEME"]),
            entry("not-an-id", name: "Bad"),
        ]
        let items = try #require(ExtensionCatalog.items(live: live, disk: [], profile: p.root))
        #expect(items.map(\.name) == ["Alpha", "zeta"])
        #expect(items[0].isUnpacked && items[0].summary == "Blocks" && items[0].webStoreURL != nil)
        #expect(items[0].optionsURL?.lastPathComponent == "o.html")
        #expect(!items[1].isEnabled && !items[1].canModify)
    }

    @Test func anOptionsPageOutsideTheExtensionIsIgnored() throws {
        let p = Profile()
        let live = [entry(blocker, name: "B", extra: ["optionsPage": ["url": "https://example.com/"]])]
        #expect(ExtensionCatalog.items(live: live, disk: [], profile: p.root)?.first?.optionsURL == nil)
    }

    @Test func aFailedCallIsNotAnEmptyList() {
        let nowhere = URL(fileURLWithPath: "/nonexistent")
        #expect(ExtensionCatalog.items(live: nil, disk: [], profile: nowhere) == nil)
        #expect(ExtensionCatalog.items(live: "error", disk: [], profile: nowhere) == nil)
        #expect(ExtensionCatalog.items(live: [Any](), disk: [], profile: nowhere) == [])
    }

    @Test func permissionsReadPlainly() {
        let all = ExtensionCatalog.permissionLines([
            "simplePermissions": [["message": "Display notifications", "submessages": []]],
            "runtimeHostPermissions": ["hasAllHosts": true, "hostAccess": "ON_ALL_SITES", "hosts": [["host": "<all_urls>", "granted": true]]],
        ])
        #expect(all == ["Display notifications", "Read and change your data on all websites"])
        let some = ExtensionCatalog.permissionLines(["runtimeHostPermissions": [
            "hasAllHosts": false, "hostAccess": "ON_SPECIFIC_SITES",
            "hosts": [["host": "https://*.example.com/*", "granted": true], ["host": "http://example.com/*", "granted": true],
                      ["host": "https://denied.test/*", "granted": false]],
        ]])
        #expect(some == ["Read and change your data on example.com"])
        #expect(ExtensionCatalog.permissionLines(nil).isEmpty)
    }
}

@Suite struct ToolbarButtonTests {
    let id = "ddkjiahejlhfcafbddmgiahcphecmpfh"

    func item(popup: String? = "popup.html", enabled: Bool = true, action: Bool = true) -> InstalledExtension {
        var item = InstalledExtension(id: id, name: "Blocker", version: "1", isEnabled: enabled, popupPath: popup,
                                      directory: URL(fileURLWithPath: "/tmp"))
        item.hasAction = action
        return item
    }

    @Test func readsStatesByTab() throws {
        let states = ActionState.parse([
            "7": ["text": "12", "color": [217, 48, 37, 255], "textColor": [0, 0, 0, 0], "title": "12 blocked",
                  "popup": "chrome-extension://\(id)/p.html", "enabled": false],
            "-1": ["text": "", "color": [0, 0, 0, 0]],
            "nonsense": ["text": "x"],
        ])
        #expect(states.count == 2)
        let tab = try #require(states[7])
        #expect(tab.badgeText == "12" && tab.title == "12 blocked" && !tab.isEnabled)
        #expect(tab.background == BadgeColor(217, 48, 37))
        #expect(tab.foreground == .white)
        #expect(states[ActionState.noTab]?.background == .standardBackground)
    }

    @Test func badgeTextContrastsAndIsShort() {
        #expect(BadgeColor(255, 220, 0).contrastingText == .black)
        #expect(BadgeColor(20, 20, 120).contrastingText == .white)
        #expect(ActionState(badgeText: "123456").shownBadge == "1234")
        #expect(ActionState(badgeColor: .white, badgeTextColor: BadgeColor(1, 2, 3)).foreground == BadgeColor(1, 2, 3))
    }

    @Test func theBlockedCountPlaceholderIsNotShown() {
        let states = ActionState.parse(["3": ["text": "<<declarativeNetRequestActionCount>>"]])
        #expect(states[3]?.shownBadge == "")
    }

    @Test func clickOpensThePopupTheExtensionSetsNow() {
        let own = "chrome-extension://\(id)/other.html"
        #expect(ToolbarClick.decide(item(), state: nil) == .popup(URL(string: "chrome-extension://\(id)/popup.html")!))
        #expect(ToolbarClick.decide(item(), state: ActionState(popupAddress: own)) == .popup(URL(string: own)!))
        // setPopup("") turns a popup button into a click button, and back.
        #expect(ToolbarClick.decide(item(), state: ActionState(popupAddress: "")) == .action)
        #expect(ToolbarClick.decide(item(popup: nil), state: ActionState(popupAddress: own)) == .popup(URL(string: own)!))
    }

    @Test func clickNeverOpensAnotherOriginsPage() {
        for address in ["https://example.com/", "chrome-extension://\(String(repeating: "a", count: 32))/p.html"] {
            #expect(ToolbarClick.decide(item(), state: ActionState(popupAddress: address)) == .action)
        }
    }

    @Test func greyedButtonsShowTheirMenu() {
        #expect(ToolbarClick.decide(item(popup: nil), state: nil) == .action)
        #expect(ToolbarClick.decide(item(), state: ActionState(isEnabled: false)) == .menu)
        #expect(ToolbarClick.decide(item(enabled: false), state: nil) == .menu)
        #expect(ToolbarClick.decide(item(action: false), state: nil) == .menu)
    }

    @Test func tooltipFallsBackToTheName() {
        var item = item()
        #expect(ToolbarClick.tooltip(item, state: nil) == "Blocker")
        item.actionTitle = "Block"
        #expect(ToolbarClick.tooltip(item, state: ActionState()) == "Block")
        #expect(ToolbarClick.tooltip(item, state: ActionState(title: "3 blocked")) == "3 blocked")
    }
}

@Suite struct ExtensionPinsTests {
    @Test func whatWasThereAtFirstStaysUnpinnedAndNewInstallsArePinned() {
        var pins = ExtensionPins()
        #expect(pins.sync(installed: ["a", "b"]) == [])
        #expect(pins.pinned == [])
        #expect(pins.sync(installed: ["a", "b", "c"]) == ["c"])
        #expect(pins.pinned == ["c"])
    }

    @Test func unpinningSticksAndRemovalForgets() {
        var pins = ExtensionPins()
        pins.sync(installed: [])
        pins.sync(installed: ["a", "b"])
        pins.set("a", pinned: false)
        pins.sync(installed: ["a", "b"])
        #expect(pins.pinned == ["b"])
        pins.sync(installed: ["a"])
        #expect(pins.pinned == [] && pins.known == ["a"])
        #expect(pins.sync(installed: ["a", "b"]) == ["b"])
    }

    @Test func eachProfileKeepsItsOwnPins() throws {
        let one = FileManager.default.temporaryDirectory.appendingPathComponent("pins-\(UUID().uuidString)")
        let two = FileManager.default.temporaryDirectory.appendingPathComponent("pins-\(UUID().uuidString)")
        var pins = ExtensionPins()
        pins.set("a", pinned: true)
        pins.set("b", pinned: true)
        pins.set("a", pinned: true)
        pins.save(to: one)
        #expect(ExtensionPins.load(from: one).pinned == ["a", "b"])
        #expect(ExtensionPins.load(from: two) == ExtensionPins())
    }

    @Test func theToolbarKeepsPinOrderAndLeavesOutWhatIsOff() {
        func item(_ id: String, on: Bool) -> InstalledExtension {
            InstalledExtension(id: id, name: id, version: "1", isEnabled: on, directory: URL(fileURLWithPath: "/tmp"))
        }
        let pins = ExtensionPins(pinned: ["c", "gone", "a", "b"])
        #expect(pins.toolbar([item("a", on: true), item("b", on: false), item("c", on: true)]).map(\.id) == ["c", "a"])
    }
}

@Suite struct ExtensionScriptsTests {
    @Test func valuesCannotAddCode() {
        let script = ExtensionScripts.setEnabled("a\"); alert(1); (\"", false)
        #expect(script.contains(#""a\"); alert(1); (\"""#))
        #expect(ExtensionScripts.literal("a\u{2028}b") == "\"a\\u2028b\"")
        #expect(ExtensionScripts.literal([1, 2]) == "[1,2]")
    }

    @Test func noPageAsksForTheStateWithNoTab() {
        #expect(ExtensionScripts.actionStates(tabs: []).contains("[-1]"))
        #expect(ExtensionScripts.actionStates(tabs: [5, 9]).contains("[5,9]"))
        #expect(ExtensionScripts.click(tab: 42).contains("chrome.tabs.get(42)"))
    }

    @Test func idsAreThirtyTwoLettersFromAToP() {
        #expect(InstalledExtension.isID("ddkjiahejlhfcafbddmgiahcphecmpfh"))
        #expect(!InstalledExtension.isID("ddkjiahejlhfcafbddmgiahcphecmpf"))
        #expect(!InstalledExtension.isID("zdkjiahejlhfcafbddmgiahcphecmpfh"))
        #expect(!InstalledExtension.isID("../../../../../../../../../etc/x"))
    }
}

@Suite struct PopupPlacementTests {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func aButtonOnTheRightKeepsThePopupsRightEdge() {
        let anchor = CGRect(x: 1360, y: 860, width: 28, height: 28)
        let frame = PopupPlacement.frame(content: CGSize(width: 360, height: 500), anchor: anchor, screen: screen)
        #expect(frame == CGRect(x: 1028, y: 354, width: 360, height: 500))
    }

    @Test func aSidebarButtonOpensRightwardsAndAboveWhenThereIsNoRoomBelow() {
        let anchor = CGRect(x: 20, y: 40, width: 28, height: 28)
        let frame = PopupPlacement.frame(content: CGSize(width: 360, height: 500), anchor: anchor, screen: screen)
        #expect(frame.minX == 20)
        #expect(frame.minY == anchor.maxY + 6)
    }

    @Test func staysWithinChromesLimitsAndTheScreen() {
        let anchor = CGRect(x: 700, y: 860, width: 28, height: 28)
        let big = PopupPlacement.frame(content: CGSize(width: 5000, height: 5000), anchor: anchor, screen: screen)
        #expect(big.size == CGSize(width: 800, height: 600))
        let tiny = PopupPlacement.frame(content: CGSize(width: 1, height: 1), anchor: anchor, screen: screen)
        #expect(tiny.size == CGSize(width: 25, height: 25))
        let short = CGRect(x: 0, y: 0, width: 600, height: 300)
        let squeezed = PopupPlacement.frame(content: CGSize(width: 800, height: 600),
                                            anchor: CGRect(x: 300, y: 150, width: 28, height: 28), screen: short)
        #expect(short.contains(squeezed))
    }
}
