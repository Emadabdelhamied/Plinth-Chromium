import Foundation
import PlinthCEF

/// Settings → Privacy → Clear browsing data: what to remove, and how much history.
struct BrowsingData: Equatable {
    enum Range: String, CaseIterable {
        case lastHour, lastDay, lastWeek, allTime

        var displayName: String {
            switch self {
            case .lastHour: "Last hour"
            case .lastDay: "Last 24 hours"
            case .lastWeek: "Last 7 days"
            case .allTime: "All time"
            }
        }

        /// The start of the range; nil means everything.
        func since(now: Date = Date()) -> Date? {
            switch self {
            case .lastHour: now.addingTimeInterval(-3600)
            case .lastDay: now.addingTimeInterval(-86400)
            case .lastWeek: now.addingTimeInterval(-7 * 86400)
            case .allTime: nil
            }
        }
    }

    var history = true
    var cookies = true
    var cache = true
    /// For history only: cookies, site data and the cache are cleared whole.
    var range = Range.lastHour

    var isEmpty: Bool { !history && !cookies && !cache }
}

/// Chromium's own "Delete browsing data" (chrome://settings) is not used: in this build it can stop the
/// browser on a check inside Chromium, or never answer. Cookies and the cache go through CEF's calls;
/// what can't be cleared safely while Chromium runs goes at the next launch (ChromiumCleanup).
extension ChromiumApp {
    /// Clears every persistent profile (private windows keep nothing). Returns how many history entries
    /// Lintel removed and how many profiles Chromium didn't answer for.
    func clearBrowsingData(_ data: BrowsingData) async -> (historyRemoved: Int, profiles: Int, failed: Int) {
        guard !data.isEmpty else { return (0, 0, 0) }
        var removed = 0
        if data.history { removed = clearHistory(since: data.range.since()) }
        ChromiumCleanup.schedule(data, storage: storageDirectory)
        guard data.cookies || data.cache else { return (removed, 0, 0) }
        // A profile with no folder yet has nothing to clear.
        let ids = store.profiles.map(\.id).filter { FileManager.default.fileExists(atPath: profileRegistry.directory($0).path) }
        let profiles = [PCEFProfile.shared] + ids.map { profileRegistry.profile($0) }
        var failed = 0
        for profile in profiles {
            await withCheckedContinuation { done in profile.whenReady { done.resume() } }
            var done = true
            if data.cookies {
                done = await withCheckedContinuation { answer in profile.deleteAllCookies { answer.resume(returning: $0) } }
            }
            if data.cache {
                let cleared = await withCheckedContinuation { answer in profile.clearHTTPCache { answer.resume(returning: $0) } }
                done = done && cleared
            }
            if !done { failed += 1 }
            PCEFRuntime.log("clear browsing data: \(profile.path.map { ($0 as NSString).lastPathComponent } ?? "-"): \(done)")
        }
        return (removed, profiles.count, failed)
    }
}
