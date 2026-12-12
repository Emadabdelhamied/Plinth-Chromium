import Foundation
import SQLite3
import Testing
@testable import PlinthChromiumApp

/// Temporary folders stand in for profiles, with a cut-down copy of Chromium's History database.
@Suite struct ChromiumCleanupTests {
    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url.appendingPathComponent("Default"), withIntermediateDirectories: true)
        return url
    }

    private func query(_ sql: String, _ file: URL) -> [String] {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_open(file.path, &db) == SQLITE_OK, sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW { rows.append(String(cString: sqlite3_column_text(statement, 0))) }
        return rows
    }

    private func database(in root: URL) -> URL {
        let file = root.appendingPathComponent("Default/History")
        let old = ChromiumCleanup.chromiumTime(Date(timeIntervalSince1970: 1_000))
        let new = ChromiumCleanup.chromiumTime(Date(timeIntervalSince1970: 5_000))
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        sqlite3_open(file.path, &db)
        sqlite3_exec(db, """
            CREATE TABLE urls(id INTEGER PRIMARY KEY, url TEXT);
            CREATE TABLE visits(id INTEGER PRIMARY KEY, url INTEGER, visit_time INTEGER);
            CREATE TABLE keyword_search_terms(url_id INTEGER, term TEXT);
            INSERT INTO urls VALUES(1,'https://old.example'),(2,'https://new.example');
            INSERT INTO visits VALUES(1,1,\(old)),(2,2,\(new));
            INSERT INTO keyword_search_terms VALUES(2,'new');
            """, nil, nil, nil)
        return file
    }

    private func touch(_ path: String, in root: URL) {
        let url = root.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data().write(to: url)
    }

    private func exists(_ path: String, in root: URL) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    @Test func onlyVisitsInTheRangeGoAtTheNextLaunch() {
        let root = folder()
        let file = database(in: root)
        ChromiumCleanup.schedule(.init(history: true, historySince: Date(timeIntervalSince1970: 2_000)), storage: root)
        ChromiumCleanup.finishPending(storage: root, root: root)
        #expect(query("SELECT url FROM urls", file) == ["https://old.example"])
        #expect(query("SELECT term FROM keyword_search_terms", file).isEmpty)
    }

    @Test func theWiderRequestWinsAndIsDoneOnce() {
        let root = folder()
        let file = database(in: root)
        ChromiumCleanup.schedule(.init(history: true, historySince: nil), storage: root)
        ChromiumCleanup.schedule(.init(history: true, historySince: Date()), storage: root)
        ChromiumCleanup.finishPending(storage: root, root: root)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        _ = database(in: root)
        ChromiumCleanup.finishPending(storage: root, root: root)
        #expect(query("SELECT url FROM urls", file).count == 2)
    }

    @Test func siteDataAndCacheGoButExtensionsDataStays() {
        let root = folder()
        for path in ["Default/Local Storage/x", "Default/IndexedDB/https_a.example_0.indexeddb.leveldb/x",
                     "Default/IndexedDB/chrome-extension_abc_0.indexeddb.leveldb/x", "Default/Service Worker/Database/x",
                     "Default/Service Worker/CacheStorage/x", "Default/Cache/x", "Default/Local Extension Settings/x",
                     "Default/History"] {
            touch(path, in: root)
        }
        ChromiumCleanup.schedule(BrowsingData(history: false, cookies: true, cache: true), storage: root)
        ChromiumCleanup.finishPending(storage: root, root: root)
        #expect(!exists("Default/Local Storage", in: root))
        #expect(!exists("Default/IndexedDB/https_a.example_0.indexeddb.leveldb", in: root))
        #expect(!exists("Default/Service Worker/CacheStorage", in: root))
        #expect(!exists("Default/Cache", in: root))
        #expect(exists("Default/IndexedDB/chrome-extension_abc_0.indexeddb.leveldb", in: root))
        #expect(exists("Default/Service Worker/Database/x", in: root))
        #expect(exists("Default/Local Extension Settings/x", in: root))
        #expect(exists("Default/History", in: root))
    }
}
