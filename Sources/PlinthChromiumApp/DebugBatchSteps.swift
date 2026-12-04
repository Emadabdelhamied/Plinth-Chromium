import AppKit
import PlinthModel

/// Scripted steps for Recently Closed, the recent-pages switcher, muting, automatic picture in picture
/// and the ad blocker. Listed in DebugSteps.swift.
extension DebugSteps {
    static func runBatch(_ command: String, _ arg: String, _ app: ChromiumApp) async -> Bool {
        let store = app.store!
        switch command {
        case "reopen":
            // ⇧⌘T.
            app.menuReopen(nil)
        case "closed":
            // The Recently Closed menu, newest first.
            let items = app.recentlyClosed.items.reversed().map { item -> String in
                switch item {
                case .page(let info): "page:\(info.title)"
                case .window(let closed): "window:\(closed.title)+\(closed.pages.count - 1)"
                }
            }
            log("closed: \(items) windows=\(store.windows.count)")
        case "reopenitem":
            // reopenitem <n>: the n-th item of the Recently Closed menu, newest first.
            let n = Int(arg) ?? 1
            app.reopenItem(at: app.recentlyClosed.items.count - n)
        case "switcher":
            // switcher [back]: ⌃Tab (⌃⇧Tab), pressed again while it is running.
            app.tabSwitcher.press(backwards: arg == "back", in: app.keyWindowID)
        case "switcherlet":
            // Letting go of Control.
            app.tabSwitcher.finish(switching: true)
        case "switcherstate":
            log("switcher: \(app.tabSwitcher.debugState)")
        case "sound":
            // Which pages play sound, which are muted, and whether the page in front is muted in Chromium.
            let name = { (id: PageID) in store.page(id)?.name ?? "?" }
            let front = app.keyWindowID.flatMap { app.shownSelection(in: $0) }
            log("sound: playing=\(app.soundingPages.map(name).sorted()) mutedPages=\(app.mutedPages.map(name).sorted()) "
                + "mutedSites=\(app.prefs.value.mutedSites.sorted()) front=\(front.map(name) ?? "-") "
                + "frontMuted=\(front.flatMap { app.pool.existing($0)?.isAudioMuted }.map(String.init) ?? "-")")
        case "mutepage":
            app.menuMutePage(nil)
        case "mutesite":
            app.menuMuteSite(nil)
        case "pipstate":
            let floated = app.autoPictureInPicture.floated.map { store.page($0)?.name ?? "?" }.sorted()
            log("pip: floated=\(floated) on=\(app.prefs.value.autoPictureInPicture)")
        default:
            return false
        }
        return true
    }
}
