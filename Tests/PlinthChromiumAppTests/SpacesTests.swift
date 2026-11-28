import Foundation
import Testing
import PlinthBrowserImport
import PlinthModel
@testable import PlinthChromiumApp

@Suite struct SpaceSwipeTests {
    /// Feeds one gesture and returns the offsets it produced and how many events it took.
    private func gesture(_ deltas: [(CGFloat, CGFloat)]) -> (offsets: [Int], handled: Int) {
        var swipe = SpaceSwipe()
        var offsets: [Int] = [], handled = 0
        for (i, d) in deltas.enumerated() {
            let r = swipe.feed(began: i == 0, ended: i == deltas.count - 1, dx: d.0, dy: d.1)
            if let o = r.offset { offsets.append(o) }
            if r.handled { handled += 1 }
        }
        return (offsets, handled)
    }

    @Test func aSwipeToTheLeftGoesToTheNextSpaceOnce() {
        let r = gesture(Array(repeating: (-20, 1), count: 12))
        #expect(r.offsets == [1])
        #expect(r.handled == 12)
        #expect(gesture(Array(repeating: (25, 0), count: 4)).offsets == [-1])
    }

    @Test func scrollingIsLeftAlone() {
        let r = gesture([(1, 12), (30, 20), (40, 30), (50, 10)])
        #expect(r.offsets.isEmpty)
        #expect(r.handled == 0)
        #expect(gesture([(-10, 0), (-10, 0)]).offsets.isEmpty)
    }

    @Test func aNewGestureStartsAfresh() {
        var swipe = SpaceSwipe()
        _ = swipe.feed(began: true, ended: false, dx: -50, dy: 0)
        _ = swipe.feed(began: false, ended: true, dx: 0, dy: 0)
        #expect(swipe.feed(began: true, ended: false, dx: -30, dy: 0).offset == nil)
        #expect(swipe.feed(began: false, ended: false, dx: -40, dy: 0).offset == 1)
    }
}

@Suite struct SpaceLookTests {
    @Test func coloursParseAndRoundTrip() {
        #expect(SpaceStyle.components("#2F5BEA") != nil)
        #expect(SpaceStyle.components("2F5BEA") != nil)
        #expect(SpaceStyle.components("#12") == nil)
        #expect(SpaceStyle.components("#GGGGGG") == nil)
        let c = SpaceStyle.components("#8A63E8")!
        #expect(SpaceStyle.hex(c.r, c.g, c.b) == "#8A63E8")
        #expect(SpaceStyle.hex(-1, 2, 0.5) == "#00FF80")
    }

    @Test @MainActor func arcIconsAndThemesCarryOver() {
        #expect(SpacesArcDestination.icon(.emoji("🎓")) == "🎓")
        #expect(SpacesArcDestination.icon(.named("briefcase")) == "briefcase.fill")
        #expect(SpacesArcDestination.icon(.named("somethingNew")) == "circle.fill")
        #expect(SpacesArcDestination.icon(nil) == "circle.fill")
        let red = ArcColor(red: 1, green: 0, blue: 0)
        let theme = ArcTheme(primary: red, colors: [red, red, ArcColor(red: 0, green: 0, blue: 1)])
        #expect(SpacesArcDestination.colours(theme) == ["#FF0000", "#0000FF"])
        #expect(SpacesArcDestination.colours(ArcTheme(primary: red)) == ["#FF0000"])
        #expect(SpacesArcDestination.colours(nil).isEmpty)
    }

    @Test func aFreshDraftPicksSomethingUnused() {
        let home = Space(name: "Home", icon: "house.fill", colours: [SpaceStyle.swatches[0].hex])
        let draft = SpaceDraft.fresh(among: [home])
        #expect(draft.name == "Space 2")
        #expect(draft.icon != "house.fill")
        #expect(draft.colours != home.colours)
        var typed = draft
        typed.domains = "github.com, linear.app\n docs.example.com"
        #expect(typed.domainList == ["github.com", "linear.app", "docs.example.com"])
        typed.name = "  "
        #expect(!typed.canSave)
    }

    @Test @MainActor func profileFoldersAreRecognised() {
        let root = URL(fileURLWithPath: "/tmp/plinth-test/Chromium", isDirectory: true)
        let registry = ProfileRegistry(root: root)
        let id = ProfileID()
        #expect(registry.directory(nil).lastPathComponent == "Default")
        #expect(registry.directory(id).lastPathComponent == "Profile-" + id.raw.uuidString)
        #expect(registry.id(ofPath: registry.directory(id).path) == .some(id))
        #expect(registry.id(ofPath: root.appendingPathComponent("Default").path) == .some(nil))
        #expect(registry.id(ofPath: "/elsewhere/Other") == nil)
    }

    @Test @MainActor func onlyListedProfileFoldersAreRemoved() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = ProfileRegistry(root: root)
        let doomed = ProfileID(), kept = ProfileID(), unlisted = ProfileID()
        for id in [doomed, kept, unlisted] {
            try FileManager.default.createDirectory(at: registry.directory(id), withIntermediateDirectories: true)
        }
        let done = registry.removeFolders(of: [doomed.raw, kept.raw], keeping: [kept])
        #expect(done == [doomed.raw, kept.raw])
        #expect(!FileManager.default.fileExists(atPath: registry.directory(doomed).path))
        #expect(FileManager.default.fileExists(atPath: registry.directory(kept).path))
        #expect(FileManager.default.fileExists(atPath: registry.directory(unlisted).path))
    }
}
