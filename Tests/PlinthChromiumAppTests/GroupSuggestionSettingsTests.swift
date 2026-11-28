import Foundation
import Testing
import PlinthStore
@testable import PlinthChromiumApp

@MainActor
@Suite struct GroupSuggestionSettingsTests {
    @Test func suggestionsAreOnUntilSwitchedOffAndThatIsSaved() throws {
        var prefs = ShellPreferences()
        #expect(prefs.suggestGroups)
        prefs.suggestGroups = false
        let back = try JSONDecoder().decode(ShellPreferences.self, from: JSONEncoder().encode(prefs))
        #expect(!back.suggestGroups)
    }

    /// Earlier builds saved a "Not now" snooze here; the store remembers dismissals itself now.
    @Test func aFileWithTheOldSnoozeStillLoads() throws {
        let json = #"{"tabLayout":"sidebar","suggestionSnooze":{"hosts":["a.com"],"until":800000000}}"#
        let old = try JSONDecoder().decode(ShellPreferences.self, from: Data(json.utf8))
        #expect(old.tabLayout == .sidebar && old.suggestGroups)
    }

    @Test func theAppUsesTheCalmRulesUnlessAScriptedCheckAsksForQuickOnes() {
        #expect(DebugSteps.groupPolicy([:]) == .calm)
        #expect(DebugSteps.groupPolicy(["PLINTH_GROUPS_QUICK": "1"]).launchQuiet == 0)
    }
}
