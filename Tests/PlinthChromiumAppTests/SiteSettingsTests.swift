import Foundation
import Testing
@testable import PlinthChromiumApp

/// A profile that keeps content settings in memory, as Chromium's preferences would.
@MainActor
private final class FakeProfile: SiteSettingsProfile {
    var isPrivate = false
    var values: [String: SiteDecision] = [:]

    private func key(_ permission: SitePermission, _ site: String?) -> String { "\(permission.rawValue) \(site ?? "*")" }

    func whenReady(_ block: @escaping () -> Void) { block() }

    func decision(_ permission: SitePermission, site: String?) -> SiteDecision? {
        values[key(permission, site)] ?? values[key(permission, nil)]
    }

    func set(_ decision: SiteDecision?, _ permission: SitePermission, site: String?) {
        if site == nil && isPrivate { return }
        values[key(permission, site)] = decision
    }

    func entries(_ permission: SitePermission) -> [SiteEntry] {
        values.compactMap { key, decision in
            let parts = key.split(separator: " ").map(String.init)
            guard parts[0] == permission.rawValue, parts[1] != "*" else { return nil }
            return SiteEntry(pattern: parts[1] + ":443", decision: decision)
        }
    }
}

@Suite @MainActor struct SiteSettingsTests {
    private func temporaryFolder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func typedSitesBecomeOrigins() {
        #expect(SiteSettingsRules.origin(from: " Example.COM ") == "https://example.com")
        #expect(SiteSettingsRules.origin(from: "https://example.com:443/path?q=1") == "https://example.com")
        #expect(SiteSettingsRules.origin(from: "http://localhost:8765/a") == "http://localhost:8765")
        #expect(SiteSettingsRules.origin(from: "http://127.0.0.1") == "http://127.0.0.1")
        #expect(SiteSettingsRules.origin(from: "") == nil)
        #expect(SiteSettingsRules.origin(from: "two words") == nil)
        #expect(SiteSettingsRules.origin(from: "file:///etc/hosts") == nil)
        #expect(SiteSettingsRules.origin(from: "[*.]example.com") == nil)
    }

    @Test func chromiumExceptionPreferencesAreRead() {
        let pref: [String: Any] = [
            "https://example.com:443,*": ["setting": 2, "last_modified": "1"],
            "http://localhost:8765,*": ["setting": 1],
            "[*.]example.org,*": ["setting": 1],
            "https://embedded.example:443,https://other.example:443": ["setting": 1],
            "https://asked.example:443,*": ["last_used": "1"],
        ]
        let entries = SiteSettingsRules.entries(preference: pref).sorted { $0.pattern < $1.pattern }
        #expect(entries == [
            SiteEntry(pattern: "[*.]example.org", decision: .allow),
            SiteEntry(pattern: "http://localhost:8765", decision: .allow),
            SiteEntry(pattern: "https://example.com:443", decision: .block),
        ])
        #expect(SiteSettingsRules.entries(preference: nil).isEmpty)
    }

    @Test func onlyPlainOriginsCanBeChanged() {
        #expect(SiteSettingsRules.site(forPattern: "https://example.com:443") == "https://example.com")
        #expect(SiteSettingsRules.site(forPattern: "http://localhost:8765") == "http://localhost:8765")
        #expect(SiteSettingsRules.site(forPattern: "[*.]example.org") == nil)
        #expect(SiteSettingsRules.site(forPattern: "https://[*.]example.org") == nil)
    }

    @Test func oneListAcrossProfiles() {
        let list = SiteSettingsRules.merge([
            [SiteEntry(pattern: "https://a.example:443", decision: .allow)],
            [SiteEntry(pattern: "https://a.example:443", decision: .block),
             SiteEntry(pattern: "https://b.example:443", decision: .allow)],
        ])
        #expect(list.map(\.label) == ["https://a.example", "https://b.example"])
        #expect(list[0].decision == .block)
        #expect(list[0].differs)
        #expect(!list[1].differs)
    }

    @Test func allowIsNeverADefaultForTheCamera() {
        for permission in [SitePermission.camera, .microphone, .location, .notifications] {
            #expect(permission.defaultChoices == [.ask, .block])
        }
        #expect(SitePermission.javascript.defaultChoices == [.allow, .block])
    }

    @Test func changesReachEveryProfileAndSurvive() {
        let folder = temporaryFolder()
        let first = FakeProfile(), second = FakeProfile()
        let store = SiteSettingsStore(directory: folder)
        store.profiles = { [first, second] }
        store.setDefault(.block, for: .camera)
        store.setException(.allow, for: .camera, site: "https://example.com")
        #expect(second.decision(.camera, site: nil) == .block)
        #expect(second.decision(.camera, site: "https://example.com") == .allow)

        // A profile made later, after a restart, gets the same.
        let later = FakeProfile()
        let reloaded = SiteSettingsStore(directory: folder)
        reloaded.apply(to: later)
        #expect(later.decision(.camera, site: nil) == .block)
        #expect(later.decision(.camera, site: "https://example.com") == .allow)
    }

    @Test func removingTakesTheSiteAwayEverywhereAndForGood() {
        let folder = temporaryFolder()
        let profile = FakeProfile()
        let store = SiteSettingsStore(directory: folder)
        store.profiles = { [profile] }
        store.setException(.block, for: .popups, site: "https://example.com")
        store.removeException(for: .popups, site: "https://example.com")
        #expect(store.exceptions(for: .popups).isEmpty)
        let later = FakeProfile()
        SiteSettingsStore(directory: folder).apply(to: later)
        #expect(later.entries(.popups).isEmpty)
    }

    @Test func aRemovalChromiumMayNotHaveSavedIsMadeAgain() {
        let folder = temporaryFolder()
        let store = SiteSettingsStore(directory: folder)
        store.setException(.block, for: .sound, site: "https://example.com")
        store.removeException(for: .sound, site: "https://example.com")
        // Chromium quit before saving: the profile still has the site.
        let stale = FakeProfile()
        stale.set(.block, .sound, site: "https://example.com")
        let next = SiteSettingsStore(directory: folder)
        next.profiles = { [stale] }
        next.finishRemovals()
        #expect(stale.entries(.sound).isEmpty)
    }

    @Test func aRemovalIsForgottenOnceItIsSaved() async throws {
        let store = SiteSettingsStore(directory: nil, settleTime: .milliseconds(10))
        store.removeException(for: .sound, site: "https://example.com")
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.record.removed.isEmpty)
    }

    @Test func aFileWithoutEveryPartStillLoads() throws {
        let record = try JSONDecoder().decode(SiteSettingsRecord.self, from: Data(#"{"defaults":{"camera":"block"}}"#.utf8))
        #expect(record.defaults == ["camera": .block])
        #expect(record.removed.isEmpty)
    }

    @Test func aHandEditedFileCannotPutBadInputIntoAProfile() throws {
        let folder = temporaryFolder()
        let file = #"{"defaults":{"camera":"allow","javascript":"ask","nonsense":"block"},"#
            + #""exceptions":{"popups":{"two words":"block","chrome://settings":"allow","[*.]example.com":"block","https://ok.example":"ask"}},"#
            + #""removed":{"sound":["file:///etc"]}}"#
        try Data(file.utf8).write(to: folder.appendingPathComponent(SiteSettingsStore.fileName))
        let profile = FakeProfile()
        SiteSettingsStore(directory: folder).apply(to: profile)
        #expect(profile.values.isEmpty)
    }

    @Test func aDefaultNotOfferedIsRefused() {
        let store = SiteSettingsStore(directory: nil)
        let profile = FakeProfile()
        store.profiles = { [profile] }
        store.setDefault(.allow, for: .camera)
        #expect(profile.values.isEmpty)
    }
}
