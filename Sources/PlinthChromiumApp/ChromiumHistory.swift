import Foundation
import SQLite3

/// The part of "Clear browsing data" done before Chromium starts, when nothing has the files open:
/// Chromium's own list of visits, what sites stored, and the cache folders.
enum ChromiumCleanup {
    static let fileName = "clear-at-launch.json"

    struct Pending: Codable, Equatable {
        var history = false
        /// Where the history to go starts; nil: all of it.
        var historySince: Date?
        var siteData = false
        var cache = false

        /// Both requests together: the wider range of history wins.
        mutating func add(_ other: Pending) {
            if other.history {
                historySince = history ? historySince.flatMap { old in other.historySince.map { min(old, $0) } } : other.historySince
                history = true
            }
            siteData = siteData || other.siteData
            cache = cache || other.cache
        }
    }

    /// What sites stored, in a profile folder. Service workers stay registered (an extension's is one
    /// too); only their caches go.
    static let siteDataFolders = ["Local Storage", "Session Storage", "File System", "databases", "WebStorage",
                                  "Service Worker/CacheStorage"]
    static let cacheFolders = ["Cache", "Code Cache"]

    /// Chromium counts microseconds since 1601.
    static func chromiumTime(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 + 11_644_473_600) * 1_000_000) }

    static func schedule(_ data: BrowsingData, storage: URL, now: Date = Date()) {
        schedule(Pending(history: data.history, historySince: data.history ? data.range.since(now: now) : nil,
                         siteData: data.cookies, cache: data.cache), storage: storage)
    }

    static func schedule(_ wanted: Pending, storage: URL) {
        let file = storage.appendingPathComponent(fileName)
        var pending = read(file) ?? Pending()
        pending.add(wanted)
        try? JSONEncoder().encode(pending).write(to: file, options: .atomic)
    }

    private static func read(_ file: URL) -> Pending? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Pending.self, from: $0) }
    }

    /// Call before Chromium starts. `root` is the folder holding the profile folders.
    static func finishPending(storage: URL, root: URL) {
        let file = storage.appendingPathComponent(fileName)
        guard let pending = read(file) else { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names where name == "Default" || name.hasPrefix(ProfileRegistry.prefix) {
            let profile = root.appendingPathComponent(name, isDirectory: true)
            if pending.history { clearHistory(since: pending.historySince, profile: profile) }
            if pending.siteData {
                remove(siteDataFolders, in: profile)
                removeSiteDatabases(profile.appendingPathComponent("IndexedDB"))
            }
            if pending.cache { remove(cacheFolders, in: profile) }
        }
        try? FileManager.default.removeItem(at: file)
    }

    private static func remove(_ names: [String], in folder: URL) {
        for name in names { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
    }

    /// IndexedDB is a folder per origin, extensions' among them: theirs stay.
    private static func removeSiteDatabases(_ folder: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        remove(names.filter { !$0.hasPrefix("chrome-extension_") }, in: folder)
    }

    private static func clearHistory(since: Date?, profile: URL) {
        // Made again from the history: the colours of visited links.
        remove(["Visited Links"], in: profile)
        let history = profile.appendingPathComponent("History")
        if let since, FileManager.default.fileExists(atPath: history.path), removeVisits(from: chromiumTime(since), in: history) { return }
        // Everything, or a database that wouldn't take the change: then all of it goes.
        remove(["History", "History-journal", "Top Sites", "Top Sites-journal", "Shortcuts", "Shortcuts-journal"], in: profile)
    }

    private static func removeVisits(from time: Int64, in file: URL) -> Bool {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(file.path, &db) == SQLITE_OK else { return false }
        let sql = """
            BEGIN;
            DELETE FROM visits WHERE visit_time >= \(time);
            DELETE FROM urls WHERE id NOT IN (SELECT url FROM visits);
            DELETE FROM keyword_search_terms WHERE url_id NOT IN (SELECT id FROM urls);
            COMMIT;
            """
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { return false }
        // Rows that only described what has gone. One at a time: not every Chromium has every table.
        for leftover in [
            "visit_source WHERE id NOT IN (SELECT id FROM visits)",
            "content_annotations WHERE visit_id NOT IN (SELECT id FROM visits)",
            "context_annotations WHERE visit_id NOT IN (SELECT id FROM visits)",
            "clusters_and_visits WHERE visit_id NOT IN (SELECT id FROM visits)",
            "visited_links WHERE link_url_id NOT IN (SELECT id FROM urls)",
            "segment_usage WHERE segment_id IN (SELECT id FROM segments WHERE url_id NOT IN (SELECT id FROM urls))",
            "segments WHERE url_id NOT IN (SELECT id FROM urls)",
        ] {
            sqlite3_exec(db, "DELETE FROM " + leftover, nil, nil, nil)
        }
        return true
    }
}
