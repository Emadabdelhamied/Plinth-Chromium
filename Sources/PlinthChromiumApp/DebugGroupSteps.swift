import Foundation
import PlinthModel
import PlinthStore

/// Scripted checks of group suggestions (see DebugSteps.swift).
extension DebugSteps {
    /// The calm rules, or with PLINTH_GROUPS_QUICK ones that need no days of use, so a scripted check
    /// can earn a suggestion in seconds.
    static func groupPolicy(_ env: [String: String]) -> GroupSuggestionPolicy {
        var policy = GroupSuggestionPolicy.calm
        guard env["PLINTH_GROUPS_QUICK"] != nil else { return policy }
        policy.launchQuiet = 0
        policy.minTogether = 20
        policy.minTogetherPerDay = 5
        policy.minDays = 1
        policy.minSwitches = 1
        policy.searchInterval = 0
        return policy
    }

    static func runGroups(_ command: String, _ arg: String, _ app: ChromiumApp) -> Bool {
        let store = app.store!
        guard let wid = app.keyWindowID ?? store.windows.first?.id else { return false }
        switch command {
        case "groupuse":
            // Moves round the window's first three sites, a tick on each.
            for _ in 0..<(Int(arg) ?? 10) {
                for site in (store.window(wid)?.sites ?? []).prefix(3) {
                    store.selectSite(site.id, in: wid)
                    store.noteCoOpen(seconds: 5)
                }
            }
        case "groupoffer":
            // Offers the window's first three sites, whatever the evidence (still not just after launch).
            store.debugOfferGroup((store.window(wid)?.sites ?? []).prefix(3).map(\.key), in: wid)
        case "groupstate":
            let state = store.groupSuggestionState
            log("groups: on=\(app.prefs.value.suggestGroups) shown=\(app.visibleGroupSuggestion(for: wid)?.siteNames ?? []) "
                + "offer=\(state.offer?.hosts ?? []) seen=\(state.offer?.seen ?? 0) strikes=\(state.strikes) "
                + "quietUntil=\(state.quietUntil.map { "\($0)" } ?? "-") "
                + "dismissed=\(state.dismissals.map { $0.hosts.joined(separator: "+") + ($0.soft ? " (soft)" : "") })")
        case "groupnotnow":
            if let s = app.visibleGroupSuggestion(for: wid) { app.notNow(s) }
        case "groupnever":
            if let s = app.visibleGroupSuggestion(for: wid) { app.stopSuggestingGroups(declining: s) }
        case "groupson":
            app.prefs.update { $0.suggestGroups = true }
        default:
            return false
        }
        return true
    }
}
