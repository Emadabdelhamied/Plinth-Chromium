import Foundation
import SQLite3

/// One of Arc's Chromium profiles: a folder under `Arc/User Data` with its own history, logins,
/// cookies, extensions and search engine.
public struct ArcProfile: Sendable, Equatable, Identifiable {
    /// "Default", "Profile 1", … — what the sidebar's spaces and favourites refer to.
    public var folderName: String
    /// The name Arc shows for it.
    public var name: String
    public var folder: URL
    public var visitCount = 0
    public var bookmarkCount = 0
    public var loginCount = 0
    public var cookieCount = 0
    public var extensions: [ArcExtension] = []
    public var searchEngine: ArcSearchEngine?

    public var id: String { folderName }

    public init(folderName: String, name: String, folder: URL) {
        self.folderName = folderName; self.name = name; self.folder = folder
    }
}

/// Everything Plinth can read from Arc without the Keychain.
public struct ArcImport: Sendable, Equatable {
    public var profiles: [ArcProfile]
    public var sidebar: ArcSidebar
    /// Tabs Arc closed or archived.
    public var archived: [ArcTab]
    /// Why the sidebar is empty, when it couldn't be read but the rest could.
    public var sidebarFailure: ImportFailure?

    public init(profiles: [ArcProfile] = [], sidebar: ArcSidebar = ArcSidebar(), archived: [ArcTab] = [],
                sidebarFailure: ImportFailure? = nil) {
        self.profiles = profiles; self.sidebar = sidebar; self.archived = archived; self.sidebarFailure = sidebarFailure
    }

    public var spaces: [ArcSpace] { sidebar.spaces }
    public var favourites: [ArcFavourites] { sidebar.favourites }
    public var visitCount: Int { profiles.reduce(0) { $0 + $1.visitCount } }
    public var bookmarkCount: Int { profiles.reduce(0) { $0 + $1.bookmarkCount } }
    public var loginCount: Int { profiles.reduce(0) { $0 + $1.loginCount } }
    public var cookieCount: Int { profiles.reduce(0) { $0 + $1.cookieCount } }

    /// Every profile's extensions, each listed once.
    public var extensions: [ArcExtension] {
        var seen = Set<String>()
        return profiles.flatMap(\.extensions).filter { seen.insert($0.id).inserted }
    }

    /// The default profile's search engine, or the first any profile names.
    public var searchEngine: ArcSearchEngine? {
        profiles.first { $0.folderName == "Default" }?.searchEngine ?? profiles.lazy.compactMap(\.searchEngine).first
    }

    /// What to call a profile the sidebar refers to.
    public func profileName(_ ref: ArcProfileRef) -> String {
        profiles.first { $0.folderName == ref.folderName }?.name ?? ref.folderName
    }

    /// Reads the sidebar and counts what each profile holds. Only reads Arc's files; databases are
    /// copied to a temporary folder first. Takes a moment: call it off the main thread.
    public static func read(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws(ImportFailure) -> ArcImport {
        try ArcReader.read(home: home)
    }

    /// Each profile's visits, newest first, so history can go to the Plinth profile that matches.
    /// Profiles without history are left out.
    public static func history(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                               limit: Int) throws(ImportFailure) -> [(profile: ArcProfile, visits: [ImportedVisit])] {
        try ArcReader.profileHistory(home: home, limit: limit)
    }
}

/// Arc keeps history, logins, cookies and extensions like any Chromium browser, in `Arc/User Data`.
/// Its saved tabs are not bookmarks: they live in `StorableSidebar.json`, in the folder above.
enum ArcReader {
    static func folder(_ home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Arc", isDirectory: true)
    }

    static func sidebar(home: URL) throws(ImportFailure) -> ArcSidebar {
        let file = folder(home).appendingPathComponent("StorableSidebar.json")
        if Probe.state(file) == .missing, Probe.state(folder(home)) == .denied { throw Failures.denied(.arc) }
        return try ArcSidebarParser.parse(try readFile(file, source: .arc, what: "sidebar"))
    }

    static func read(home: URL) throws(ImportFailure) -> ArcImport {
        var out = ArcImport()
        do throws(ImportFailure) { out.sidebar = try sidebar(home: home) }
        catch {
            if error.kind == .permissionDenied { throw error }
            out.sidebarFailure = error
        }
        out.profiles = profiles(home: home)
        if out.profiles.isEmpty {
            if Probe.state(ImportSource.arc.dataFolder(home: home)) == .denied { throw Failures.denied(.arc) }
            if let failure = out.sidebarFailure { throw failure }
        }
        for i in out.profiles.indices { fill(&out.profiles[i]) }
        out.archived = archivedTabs(home: home)
        return out
    }

    static func profiles(home: URL) -> [ArcProfile] {
        ChromiumProfiles.discover(.arc, home: home).map {
            ArcProfile(folderName: $0.folderName.isEmpty ? "Default" : $0.folderName, name: $0.name, folder: $0.folder)
        }
    }

    /// Counts and settings. Anything unreadable counts as nothing here; the import itself reports why.
    private static func fill(_ profile: inout ArcProfile) {
        let history = profile.folder.appendingPathComponent("History")
        profile.visitCount = (try? withDatabaseCopy(history, source: .arc, what: "history") { db throws(ImportFailure) in
            var n = 0
            try query(db, """
                SELECT count(*) FROM visits v JOIN urls u ON u.id = v.url
                WHERE (u.url LIKE 'http://%' OR u.url LIKE 'https://%')
                """, source: .arc, what: "history") { n = Int(sqlite3_column_int64($0, 0)) }
            return n
        }) ?? 0
        if let data = try? Data(contentsOf: profile.folder.appendingPathComponent("Bookmarks")) {
            profile.bookmarkCount = (try? ChromiumReader.parseBookmarks(data, source: .arc))?.count ?? 0
        }
        profile.loginCount = (try? ChromiumPasswords.encrypted(in: profile.folder, source: .arc))?.count ?? 0
        profile.cookieCount = (try? ChromiumCookies.rows(in: profile.folder, source: .arc, now: Date()))?.rows.count ?? 0
        profile.extensions = ArcSettingsReader.extensions(profile: profile.folder)
        profile.searchEngine = ArcSettingsReader.searchEngine(profile: profile.folder)
    }

    static func profileHistory(home: URL, limit: Int) throws(ImportFailure) -> [(profile: ArcProfile, visits: [ImportedVisit])] {
        let found = profiles(home: home).filter { Probe.state($0.folder.appendingPathComponent("History")) != .missing }
        if found.isEmpty {
            if Probe.state(ImportSource.arc.dataFolder(home: home)) == .denied { throw Failures.denied(.arc) }
            throw Failures.notFound(.arc, "history")
        }
        var out: [(profile: ArcProfile, visits: [ImportedVisit])] = []
        var lastFailure: ImportFailure?
        for profile in found {
            do throws(ImportFailure) {
                out.append((profile, try ChromiumReader.visits(in: profile.folder, source: .arc, limit: limit)))
            } catch { lastFailure = error }
        }
        if out.isEmpty, let lastFailure { throw lastFailure }
        return out
    }

    /// Chromium's history, plus archived tabs whose page it no longer remembers.
    static func history(home: URL, limit: Int) throws(ImportFailure) -> [ImportedVisit] {
        let visits = try ChromiumReader.history(.arc, home: home, limit: limit)
        var known = Set(visits.map(\.url))
        var extra: [ImportedVisit] = []
        for tab in archivedTabs(home: home) where tab.isWeb {
            guard let date = tab.lastActive, known.insert(tab.url).inserted else { continue }
            extra.append(ImportedVisit(title: tab.pageTitle, url: tab.url, date: date))
        }
        guard !extra.isEmpty else { return visits }
        return Array((visits + extra).sorted { $0.date > $1.date }.prefix(limit))
    }

    /// Profile bookmarks. Arc seldom writes a `Bookmarks` file, so having none is not a failure.
    static func bookmarks(home: URL) throws(ImportFailure) -> [ImportedBookmark] {
        let all = ChromiumProfiles.discover(.arc, home: home)
        if !all.isEmpty, all.allSatisfy({ Probe.state($0.folder.appendingPathComponent("Bookmarks")) == .missing }) { return [] }
        return try ChromiumReader.bookmarks(.arc, home: home)
    }

    static func archivedTabs(home: URL) -> [ArcTab] {
        guard let data = try? Data(contentsOf: folder(home).appendingPathComponent("StorableArchiveItems.json")) else { return [] }
        return parseArchive(data)
    }

    /// `{"items": [id, {"archivedAt": …, "sidebarItem": {…}}, …]}`.
    static func parseArchive(_ data: Data) -> [ArcTab] {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let items = json["items"] as? [Any] else { return [] }
        return items.compactMap { entry in
            guard let record = entry as? [String: Any], let item = record["sidebarItem"] as? [String: Any],
                  let tab = (item["data"] as? [String: Any])?["tab"] as? [String: Any],
                  let address = tab["savedURL"] as? String, let url = URL(string: address), url.scheme != nil else { return nil }
            return ArcTab(id: item["id"] as? String ?? address, pageTitle: tab["savedTitle"] as? String ?? "",
                          customTitle: (item["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }, url: url,
                          lastActive: ArcSidebarParser.date(tab["timeLastActiveAt"]) ?? ArcSidebarParser.date(record["archivedAt"]))
        }
    }
}
