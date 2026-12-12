import Foundation
import PlinthCEF
import PlinthModel

/// Sleeping pages: a page out of sight for longer than the setting (Settings → Startup & Pages) has its
/// browser closed to free memory, and loads again at the same address when it is next shown. Chromium's
/// own Memory Saver wouldn't do it here: each page is the only, active tab of its own Chromium window.
enum PageSleep {
    /// The choices in Settings, in minutes (0: never).
    static let choices = [0, 15, 30, 60, 120]

    /// Loaded pages that may sleep: not on screen in any window, not loading, and unused for `after`
    /// seconds or more. Pages playing sound are left out later, by asking them (`playingScript`).
    static func candidates(loaded: [PageID], shown: Set<PageID>, lastUsed: (PageID) -> Date?,
                           isLoading: (PageID) -> Bool, now: Date, after: TimeInterval) -> [PageID] {
        guard after > 0 else { return [] }
        return loaded.filter { id in
            guard !shown.contains(id), !isLoading(id), let used = lastUsed(id) else { return false }
            return now.timeIntervalSince(used) >= after
        }
    }

    /// True in a page playing something you can hear, or a video in picture in picture (main frame only:
    /// a player in another site's frame can't be seen from here).
    static let playingScript = """
        (() => document.pictureInPictureElement != null ||
            [...document.querySelectorAll('video, audio')].some(m => !m.paused && !m.ended && !m.muted && m.volume > 0))()
        """

    /// How often the app looks for pages to put to sleep.
    static let checkInterval: TimeInterval = 60
}

extension ChromiumApp {
    /// Starts (or stops, with the setting at Never) the minute-by-minute check for pages to sleep.
    func schedulePageSleep() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        guard prefs.value.sleepAfterMinutes > 0 else { return }
        sleepTimer = Timer.scheduledTimer(withTimeInterval: PageSleep.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.sleepUnusedPages(after: TimeInterval(self.prefs.value.sleepAfterMinutes * 60)) }
            }
        }
    }

    /// Puts to sleep the pages unused for `after` seconds, except those playing sound, and returns them.
    @discardableResult
    func sleepUnusedPages(after: TimeInterval, now: Date = Date()) async -> [PageID] {
        guard !isTerminating else { return [] }
        let shown = Set(allControllers.flatMap(\.shown))
        let candidates = PageSleep.candidates(loaded: pool.loadedPageIDs, shown: shown,
                                              lastUsed: { [store] in store?.page($0)?.usage.lastUsed },
                                              isLoading: { [pool] in pool?.isLoading($0) ?? false }, now: now, after: after)
        var slept: [PageID] = []
        for id in candidates {
            // Developer Tools and popups stay with their page until the person closes them.
            guard let browser = pool.existing(id), browser.inspectorWindow == nil, !popups.stacks.has(id) else { continue }
            let playing = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                browser.evaluateJavaScript(PageSleep.playingScript) { done.resume(returning: ($0 as? Bool) ?? false) }
            }
            // Shown or closed while it was asked: leave it.
            guard !playing, pool.existing(id) === browser, !allControllers.contains(where: { $0.shown.contains(id) }) else { continue }
            putToSleep(id)
            slept.append(id)
        }
        if !slept.isEmpty { PCEFRuntime.log("sleep: \(slept.count) page(s) unloaded") }
        return slept
    }

    /// Closes a page's browser and what goes with it, as when it changes profile: the page stays, and a
    /// browser is made at its address when it is next shown.
    func putToSleep(_ id: PageID) {
        nativeVideo.remove(id)
        passwords.pageClosed(id)
        pool.unload(id)
    }
}
