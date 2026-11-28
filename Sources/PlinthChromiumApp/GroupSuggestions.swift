import AppKit
import PlinthModel

/// Group suggestions in the shell. When one is worth making, and how long a "Not now" holds, is the
/// shared store's `GroupSuggestionPolicy`; here are the switch to stop them, the answers, and telling
/// the store when one is actually on screen (an unanswered one retires after a while).
extension ChromiumApp {
    /// The group suggestion to show in a window, if any: none in private windows or when switched off.
    func visibleGroupSuggestion(for window: WindowID) -> GroupSuggestion? {
        guard prefs.value.suggestGroups, !store.isPrivate(window: window) else { return nil }
        return store.groupSuggestion(for: window)
    }

    /// "Not now": remembered for good, and quiet for a while.
    func notNow(_ suggestion: GroupSuggestion) {
        store.dismissSuggestion(suggestion)
    }

    /// "Don't suggest groups". Settings turns them back on.
    func stopSuggestingGroups(declining suggestion: GroupSuggestion) {
        store.dismissSuggestion(suggestion)
        prefs.update { $0.suggestGroups = false }
    }

    /// Called every few seconds while Plinth is the active app.
    func noteGroupSuggestionOnScreen(seconds: TimeInterval) {
        guard let id = keyWindowID, visibleGroupSuggestion(for: id) != nil, let controller = controller(for: id),
              controller.window.occlusionState.contains(.visible), !controller.chrome.chromeHidden else { return }
        // The dock gives its row to group chips once there are groups; the sidebar's rail has no room for it.
        let drawn = switch prefs.value.tabLayout {
        case .dock: store.groups(in: id).isEmpty
        case .sidebar: !prefs.value.sidebarCollapsed
        }
        if drawn { store.noteGroupSuggestionShown(seconds: seconds, in: id) }
    }
}
