import Foundation
import Testing
import PlinthModel
@testable import PlinthChromiumApp

@Suite struct PageSoundTests {
    @Test func aPageSoundsWhileAnyOfItsFramesDoes() {
        var sound = PageAudibility()
        let page = PageID(), other = PageID()
        let took1 = sound.take(["type": "audible", "frame": "top", "on": true], from: page)
        #expect(took1)
        let took2 = sound.take(["type": "audible", "frame": "video", "on": true], from: page)
        #expect(took2)
        #expect(sound.pages == [page])
        let took3 = sound.take(["type": "audible", "frame": "top", "on": false], from: page)
        #expect(took3)
        #expect(sound.pages == [page])
        let took4 = sound.take(["type": "audible", "frame": "video", "on": false], from: page)
        #expect(took4)
        #expect(sound.pages.isEmpty)
        // Other messages (native video's) are left alone.
        let took5 = sound.take(["type": "reset"], from: other)
        #expect(!took5)
        let took6 = sound.take(["type": "audible", "on": true], from: other)
        #expect(!took6)
        _ = sound.take(["type": "audible", "frame": "a", "on": true], from: other)
        sound.forget(other)
        #expect(sound.pages.isEmpty)
    }

    @Test func bothMediaScriptsRunWithTheirOwnPost() {
        let combined = PageSoundScript.combined(with: "(function (post) { post({ type: 'reset' }); })")
        #expect(combined.hasPrefix("(function (post) {"))
        #expect(combined.contains("__plinthSound"))
        #expect(combined.contains("type: 'reset'"))
    }

    @Test func mutedSitesSurviveAndOldFilesStillLoad() throws {
        var prefs = ShellPreferences()
        prefs.mutedSites = ["youtube.com"]
        let data = try JSONEncoder().encode(prefs)
        #expect(try JSONDecoder().decode(ShellPreferences.self, from: data).mutedSites == ["youtube.com"])
        let old = try JSONDecoder().decode(ShellPreferences.self, from: Data(#"{"tabLayout":"sidebar"}"#.utf8))
        #expect(old.mutedSites.isEmpty)
    }
}

@Suite struct BuiltInBlockerTests {
    @Test func theBlockerLoadsAfterTheDevelopersOwnWhenOn() {
        let blocker = URL(fileURLWithPath: "/Applications/Lintel.app/Contents/Resources/ublock")
        #expect(BuiltInBlocker.extensionsToLoad(developer: "/a,/b", blockAds: true, blocker: blocker) == ["/a", "/b", blocker.path])
        #expect(BuiltInBlocker.extensionsToLoad(developer: nil, blockAds: false, blocker: blocker).isEmpty)
        // A build without it loads only the developer's.
        #expect(BuiltInBlocker.extensionsToLoad(developer: "/a", blockAds: true, blocker: nil) == ["/a"])
    }

    @Test func theBlockerIsFoundOnlyWithItsManifest() throws {
        let resources = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: resources) }
        try FileManager.default.createDirectory(at: resources.appendingPathComponent("ublock"), withIntermediateDirectories: true)
        #expect(BuiltInBlocker.folder(in: resources) == nil)
        try Data("{}".utf8).write(to: resources.appendingPathComponent("ublock/manifest.json"))
        #expect(BuiltInBlocker.folder(in: resources)?.lastPathComponent == "ublock")
        // On by default, and an older settings file turns it on.
        #expect(ShellPreferences().blockAds)
        #expect(try JSONDecoder().decode(ShellPreferences.self, from: Data("{}".utf8)).blockAds)
    }
}
