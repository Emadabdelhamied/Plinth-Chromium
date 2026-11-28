import Foundation
import CryptoKit
import SQLite3

/// One cookie read from another browser. Never logged or printed.
public struct ImportedCookie: Sendable, Equatable {
    /// With a leading dot for a cookie its subdomains share, without for one host only.
    public var host: String
    public var name: String
    public var value: String
    public var path: String
    public var isSecure: Bool
    public var isHTTPOnly: Bool
    /// nil for a session cookie.
    public var expires: Date?
    /// Chromium's numbers: -1 unspecified, 0 none, 1 lax, 2 strict.
    public var sameSite: Int
    /// 0 low, 1 medium, 2 high.
    public var priority: Int
    /// The profile folder it came from.
    public var profile: String

    public init(host: String, name: String, value: String, path: String = "/", isSecure: Bool = true, isHTTPOnly: Bool = false,
                expires: Date? = nil, sameSite: Int = -1, priority: Int = 1, profile: String = "Default") {
        self.host = host; self.name = name; self.value = value; self.path = path; self.isSecure = isSecure
        self.isHTTPOnly = isHTTPOnly; self.expires = expires; self.sameSite = sameSite; self.priority = priority; self.profile = profile
    }
}

public struct ImportedCookies: Sendable, Equatable {
    public var cookies: [ImportedCookie] = []
    /// Cookies a site keeps separately for each site it is embedded in, which can't be set from outside.
    public var partitioned = 0
    public var undecryptable = 0
    public init() {}
}

/// A Chromium-family browser's cookie database. Values are encrypted like saved passwords, with the
/// browser's Safe Storage key.
enum ChromiumCookies {
    /// From this database version the decrypted value starts with the SHA-256 of the host, which ties a
    /// value to its cookie (and shows a wrong key).
    static let hostBoundVersion = 24

    struct Row {
        var cookie: ImportedCookie
        /// Empty when the value was stored unencrypted.
        var encrypted: Data
        var hostBound: Bool
    }

    /// Unexpired cookies of one profile, still encrypted. A profile without a cookie database has none.
    static func rows(in folder: URL, source: ImportSource, now: Date) throws(ImportFailure) -> (rows: [Row], partitioned: Int) {
        let candidates = ["Network/Cookies", "Cookies"].map { folder.appendingPathComponent($0) }
        guard let file = candidates.first(where: { Probe.state($0) != .missing }) else { return ([], 0) }
        return try withDatabaseCopy(file, source: source, what: "cookies") { db throws(ImportFailure) in
            var version = 0
            try query(db, "SELECT value FROM meta WHERE key = 'version'", source: source, what: "cookies") { version = Int(text($0, 0)) ?? 0 }
            var partitionColumn = false
            try query(db, "PRAGMA table_info(cookies)", source: source, what: "cookies") {
                if text($0, 1) == "top_frame_site_key" { partitionColumn = true }
            }
            var rows: [Row] = []
            var partitioned = 0
            try query(db, """
                SELECT host_key, name, value, encrypted_value, path, expires_utc, is_secure, is_httponly, has_expires,
                       samesite, priority, \(partitionColumn ? "top_frame_site_key" : "''") FROM cookies
                """, source: source, what: "cookies") { row in
                let expires = sqlite3_column_int(row, 8) != 0 ? ChromiumReader.date(chromeTime: sqlite3_column_int64(row, 5)) : nil
                if let expires, expires <= now { return }
                if !text(row, 11).isEmpty { partitioned += 1; return }
                let length = Int(sqlite3_column_bytes(row, 3))
                let encrypted = length > 0 ? sqlite3_column_blob(row, 3).map { Data(bytes: $0, count: length) } ?? Data() : Data()
                rows.append(Row(cookie: ImportedCookie(
                    host: text(row, 0), name: text(row, 1), value: text(row, 2), path: text(row, 4),
                    isSecure: sqlite3_column_int(row, 6) != 0, isHTTPOnly: sqlite3_column_int(row, 7) != 0, expires: expires,
                    sameSite: Int(sqlite3_column_int(row, 9)), priority: Int(sqlite3_column_int(row, 10)),
                    profile: folder.lastPathComponent), encrypted: encrypted, hostBound: version >= hostBoundVersion))
            }
            return (rows, partitioned)
        }
    }

    static func decrypt(_ row: Row, key: Data) -> String? {
        let blob = row.encrypted
        guard blob.count > 3, blob.prefix(3) == Data("v10".utf8) || blob.prefix(3) == Data("v11".utf8),
              var plain = PasswordCrypto.decrypt(.aes, key: key, iv: Data(repeating: 0x20, count: 16), blob.dropFirst(3)) else { return nil }
        if row.hostBound {
            let digest = Data(SHA256.hash(data: Data(row.cookie.host.utf8)))
            guard plain.count >= digest.count, plain.prefix(digest.count) == digest else { return nil }
            plain = Data(plain.dropFirst(digest.count))
        }
        return String(data: plain, encoding: .utf8)
    }

    static func read(_ source: ImportSource, home: URL, keys: SafeStorageKeyProviding,
                     now: Date = Date()) throws(ImportFailure) -> ImportedCookies {
        guard let item = source.safeStorageItem else { throw Failures.unreadable(source, "cookies") }
        var rows: [Row] = []
        var out = ImportedCookies()
        // The default profile last, so its cookie wins where two profiles hold the same one.
        let profiles = ChromiumProfiles.discover(source, home: home).sorted { a, b in (a.folderName != "Default") && b.folderName == "Default" }
        for profile in profiles {
            let found = try self.rows(in: profile.folder, source: source, now: now)
            rows += found.rows
            out.partitioned += found.partitioned
        }
        // Don't ask the Keychain when there is nothing to unlock.
        var key: Data?
        if rows.contains(where: { !$0.encrypted.isEmpty }) {
            let secret = try keys.safeStoragePassword(service: item.service, account: item.account)
            guard let derived = ChromiumPasswords.key(fromSafeStorage: secret) else { throw Failures.unreadable(source, "cookies") }
            key = derived
        }
        for row in rows {
            var cookie = row.cookie
            if !row.encrypted.isEmpty {
                guard let key, let value = decrypt(row, key: key) else { out.undecryptable += 1; continue }
                cookie.value = value
            }
            out.cookies.append(cookie)
        }
        if out.cookies.isEmpty, out.undecryptable > 0 {
            throw ImportFailure(kind: .unreadable, message: "Plinth found cookies in \(source.displayName) but couldn't decrypt them.")
        }
        return out
    }
}

extension ImportService {
    /// Unexpired cookies from a Chromium-family browser, decrypted with its Safe Storage key from the
    /// Keychain (macOS asks the person first). Other browsers have none to give.
    public static func cookies(from source: ImportSource, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                               keys: SafeStorageKeyProviding = KeychainSafeStorage()) throws(ImportFailure) -> ImportedCookies {
        try ChromiumCookies.read(source, home: home, keys: keys)
    }
}
