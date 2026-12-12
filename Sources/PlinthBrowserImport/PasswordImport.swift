import Foundation
import Security
import SQLite3

/// One saved login read from another browser. Never logged or printed.
public struct ImportedLogin: Sendable, Equatable {
    public var url: URL
    public var username: String
    public var password: String
    public var created: Date?
    /// The Chromium profile folder it came from ("" for other browsers and CSV files).
    public var profile: String
    public init(url: URL, username: String, password: String, created: Date? = nil, profile: String = "") {
        self.url = url; self.username = username; self.password = password; self.created = created; self.profile = profile
    }
}

/// Gives the importer the password a Chromium-family browser keeps in the Keychain ("<Browser> Safe Storage")
/// to protect its saved logins. The real one asks the Keychain, which shows macOS's own "allow access" prompt;
/// tests and scratch profiles pass a fake, so they never touch the real Keychain.
public protocol SafeStorageKeyProviding: Sendable {
    func safeStoragePassword(service: String, account: String) throws(ImportFailure) -> Data
}

public struct KeychainSafeStorage: SafeStorageKeyProviding {
    public init() {}

    public func safeStoragePassword(service: String, account: String) throws(ImportFailure) -> Data {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        switch status {
        case errSecSuccess:
            if let data = out as? Data { return data }
            throw ImportFailure(kind: .unreadable, message: "Lintel couldn't read the key that protects the saved passwords.")
        case errSecItemNotFound:
            throw ImportFailure(kind: .notFound, message: "The key that protects the saved passwords wasn't found in your Keychain. Open the browser once, then try again, or import a CSV export instead.")
        default:
            // errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed: the person said no, or the Keychain is locked.
            throw ImportFailure(kind: .permissionDenied, message: "Lintel needs access to \"\(service)\" in your Keychain to read the saved passwords. Try again and choose Allow when macOS asks, or import a CSV export instead.")
        }
    }
}

/// A fixed Safe Storage password, for tests and scratch profiles that point the importer at fixture folders.
public struct FixedSafeStorage: SafeStorageKeyProviding {
    let password: Data
    public init(password: Data) { self.password = password }
    public func safeStoragePassword(service: String, account: String) throws(ImportFailure) -> Data { password }
}

/// Asks `keys` once for each Keychain item and repeats the answer, a refusal included, so one import
/// that needs the same key twice shows one macOS prompt. Make one per import: it holds the key in memory.
public final class RememberingSafeStorage: SafeStorageKeyProviding, @unchecked Sendable {
    private let keys: SafeStorageKeyProviding
    private let lock = NSLock()
    private var answers: [[String]: Result<Data, ImportFailure>] = [:]

    public init(_ keys: SafeStorageKeyProviding) { self.keys = keys }

    public func safeStoragePassword(service: String, account: String) throws(ImportFailure) -> Data {
        lock.lock(); defer { lock.unlock() }
        if let answer = answers[[service, account]] { return try answer.get() }
        let answer: Result<Data, ImportFailure>
        do throws(ImportFailure) { answer = .success(try keys.safeStoragePassword(service: service, account: account)) }
        catch { answer = .failure(error) }
        answers[[service, account]] = answer
        return try answer.get()
    }
}

extension ImportService {
    /// True when reading `source`'s passwords directly makes macOS ask for Keychain access.
    public static func directPasswordsNeedKeychain(_ source: ImportSource) -> Bool { source.safeStorageItem != nil }

    /// True when Plinth can read `source`'s saved passwords itself (otherwise only a CSV export works).
    public static func canReadPasswordsDirectly(_ source: ImportSource) -> Bool { source.family != .safari }

    /// Saved logins from `source`. Chromium family: every profile's Login Data, decrypted with the browser's
    /// Safe Storage key from the Keychain. Firefox family: the profile's logins.json, decrypted with the key in
    /// key4.db (no primary password). Safari's passwords can't be read by other apps: export them as CSV instead.
    public static func passwords(from source: ImportSource, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                 keys: SafeStorageKeyProviding = KeychainSafeStorage()) throws(ImportFailure) -> [ImportedLogin] {
        switch source.family {
        case .chromium: return try ChromiumPasswords.read(source, home: home, keys: keys)
        case .firefox: return try FirefoxPasswords.read(source, home: home)
        case .safari:
            throw ImportFailure(kind: .unreadable, message: "Safari keeps its passwords in Apple Passwords, where other apps can't read them. In the Passwords app choose File > Export All Passwords, then import that CSV file.")
        }
    }
}

// MARK: - Chromium family

enum ChromiumPasswords {
    /// The AES-128 key Chromium derives on macOS: PBKDF2-HMAC-SHA1(safe-storage password, "saltysalt", 1003 rounds).
    static func key(fromSafeStorage password: Data) -> Data? {
        PasswordCrypto.pbkdf2(.sha1, password: password, salt: Data("saltysalt".utf8), iterations: 1003, keyLength: 16)
    }

    /// "v10" / "v11" + AES-128-CBC (IV of 16 spaces, PKCS#7). nil for anything else or a wrong key.
    static func decrypt(_ blob: Data, key: Data) -> String? {
        guard blob.count > 3, let prefix = String(data: blob.prefix(3), encoding: .ascii), prefix == "v10" || prefix == "v11" else { return nil }
        let iv = Data(repeating: 0x20, count: 16)
        guard let plain = PasswordCrypto.decrypt(.aes, key: key, iv: iv, blob.dropFirst(3)) else { return nil }
        return String(data: plain, encoding: .utf8)
    }

    /// A saved login as stored, its password still encrypted.
    struct Encrypted {
        var url: URL
        var username: String
        var blob: Data
        var created: Date?
        var profile: String
    }

    /// One profile's Login Data (and the account-synced copy newer versions keep beside it).
    static func encrypted(in folder: URL, source: ImportSource) throws(ImportFailure) -> [Encrypted] {
        var out: [Encrypted] = []
        for name in ["Login Data", "Login Data For Account"] {
            let file = folder.appendingPathComponent(name)
            guard Probe.state(file) == .exists else { continue }
            try withDatabaseCopy(file, source: source, what: "saved passwords") { db throws(ImportFailure) in
                try query(db, "SELECT origin_url, username_value, password_value, date_created FROM logins WHERE blacklisted_by_user = 0",
                          source: source, what: "saved passwords") { row in
                    guard let url = httpURL(text(row, 0)) else { return }
                    let length = Int(sqlite3_column_bytes(row, 2))
                    guard length > 0, let bytes = sqlite3_column_blob(row, 2) else { return }
                    let created = sqlite3_column_int64(row, 3)
                    out.append(Encrypted(url: url, username: text(row, 1), blob: Data(bytes: bytes, count: length),
                                         created: created > 0 ? ChromiumReader.date(chromeTime: created) : nil,
                                         profile: folder.lastPathComponent))
                }
            }
        }
        return out
    }

    static func read(_ source: ImportSource, home: URL, keys: SafeStorageKeyProviding) throws(ImportFailure) -> [ImportedLogin] {
        guard let item = source.safeStorageItem else { throw Failures.unreadable(source, "saved passwords") }
        let profiles = ChromiumProfiles.discover(source, home: home).filter { profile in
            ["Login Data", "Login Data For Account"].contains { Probe.state(profile.folder.appendingPathComponent($0)) == .exists }
        }
        if profiles.isEmpty {
            if Probe.state(source.dataFolder(home: home)) == .denied { throw Failures.denied(source) }
            throw Failures.notFound(source, "saved passwords")
        }
        var rows: [Encrypted] = []
        for profile in profiles { rows += try encrypted(in: profile.folder, source: source) }
        // Nothing saved: don't make macOS ask for the Keychain to unlock nothing.
        if rows.isEmpty { return [] }
        let secret = try keys.safeStoragePassword(service: item.service, account: item.account)
        guard let key = key(fromSafeStorage: secret) else { throw Failures.unreadable(source, "saved passwords") }

        var out: [ImportedLogin] = []
        var undecryptable = 0
        for row in rows {
            guard let password = decrypt(row.blob, key: key), !password.isEmpty else { undecryptable += 1; continue }
            out.append(ImportedLogin(url: row.url, username: row.username, password: password, created: row.created, profile: row.profile))
        }
        if out.isEmpty, undecryptable > 0 {
            throw ImportFailure(kind: .unreadable, message: "Lintel found \(undecryptable) saved password\(undecryptable == 1 ? "" : "s") in \(source.displayName) but couldn't decrypt them. They may use a newer format Lintel doesn't know yet: export them as a CSV file and import that instead.")
        }
        return out
    }
}

// MARK: - Firefox family

enum FirefoxPasswords {
    static func masterPasswordMessage(_ source: ImportSource) -> String {
        "\(source.displayName)'s saved passwords are protected by a primary password, which Lintel can't unlock. In \(source.displayName), remove the primary password under Settings > Privacy & Security, or export the logins to CSV (about:logins > ••• > Export Passwords) and import that file."
    }

    static func read(_ source: ImportSource, home: URL) throws(ImportFailure) -> [ImportedLogin] {
        guard let profile = FirefoxProfiles.primary(root: source.dataFolder(home: home)) else {
            if Probe.state(source.dataFolder(home: home)) == .denied { throw Failures.denied(source) }
            throw Failures.notFound(source, "saved passwords")
        }
        let loginsJSON = try readFile(profile.appendingPathComponent("logins.json"), source: source, what: "saved passwords")
        let material = try withDatabaseCopy(profile.appendingPathComponent("key4.db"), source: source, what: "password key") { db throws(ImportFailure) in
            try readKeyMaterial(db, source: source)
        }
        return try decryptLogins(loginsJSON, material: material, source: source)
    }

    struct KeyMaterial {
        var globalSalt: Data
        var passwordCheck: Data
        /// (a102 key id, a11 encrypted key) pairs from nssPrivate.
        var keys: [(id: Data, blob: Data)]
    }

    static func readKeyMaterial(_ db: OpaquePointer, source: ImportSource) throws(ImportFailure) -> KeyMaterial {
        func blob(_ row: OpaquePointer, _ column: Int32) -> Data {
            let n = Int(sqlite3_column_bytes(row, column))
            guard n > 0, let p = sqlite3_column_blob(row, column) else { return Data() }
            return Data(bytes: p, count: n)
        }
        var salt = Data(), check = Data()
        try query(db, "SELECT item1, item2 FROM metaData WHERE id = 'password'", source: source, what: "password key") { row in
            salt = blob(row, 0); check = blob(row, 1)
        }
        var keys: [(Data, Data)] = []
        try query(db, "SELECT a11, a102 FROM nssPrivate", source: source, what: "password key") { row in
            let a11 = blob(row, 0)
            if !a11.isEmpty { keys.append((blob(row, 1), a11)) }
        }
        guard !salt.isEmpty, !check.isEmpty, !keys.isEmpty else { throw Failures.unreadable(source, "password key") }
        return KeyMaterial(globalSalt: salt, passwordCheck: check, keys: keys.map { (id: $0.0, blob: $0.1) })
    }

    /// Decrypts a PBE-wrapped blob: SEQUENCE { SEQUENCE { algorithm OID, parameters }, OCTET STRING ciphertext }.
    /// Handles NSS's two schemes: the legacy SHA-1 / 3DES one and PBES2 (PBKDF2-SHA256 + AES-256-CBC).
    static func decryptPBE(_ blob: Data, globalSalt: Data, password: Data = Data()) -> Data? {
        guard let root = DERNode.parse(blob), let top = root.children, top.count == 2,
              let algorithm = top[0].children, algorithm.count == 2, algorithm[0].tag == DERNode.oid,
              top[1].tag == DERNode.octetString else { return nil }
        let oid = algorithm[0].content
        let ciphertext = top[1].content
        if oid == OID.pbeSHA1TripleDES {
            guard let params = algorithm[1].children, params.count >= 1, params[0].tag == DERNode.octetString else { return nil }
            let entrySalt = params[0].content
            let hp = PasswordCrypto.sha1(globalSalt + password)
            let pes = entrySalt + Data(repeating: 0, count: max(0, 20 - entrySalt.count))
            let chp = PasswordCrypto.sha1(hp + entrySalt)
            let k1 = PasswordCrypto.hmacSHA1(key: chp, pes + entrySalt)
            let tk = PasswordCrypto.hmacSHA1(key: chp, pes)
            let k2 = PasswordCrypto.hmacSHA1(key: chp, tk + entrySalt)
            let k = k1 + k2
            return PasswordCrypto.decrypt(.tripleDES, key: k.prefix(24), iv: k.suffix(8), ciphertext)
        }
        if oid == OID.pbes2 {
            guard let params = algorithm[1].children, params.count == 2,
                  let kdf = params[0].children, kdf.count == 2, kdf[0].content == OID.pbkdf2,
                  let kdfParams = kdf[1].children, kdfParams.count >= 2, kdfParams[0].tag == DERNode.octetString,
                  let iterations = kdfParams[1].intValue,
                  let enc = params[1].children, enc.count == 2, enc[0].content == OID.aes256CBC,
                  enc[1].tag == DERNode.octetString else { return nil }
            var keyLength = 32
            if kdfParams.count >= 3, let n = kdfParams[2].intValue { keyLength = n }
            guard keyLength == 32, iterations > 0, iterations <= 10_000_000 else { return nil }
            // NSS stores a 14-byte IV and prepends 04 0E (an OCTET STRING header) to make the 16 AES needs.
            var iv = enc[1].content
            if iv.count == 14 { iv = Data([0x04, 0x0E]) + iv }
            let seed = PasswordCrypto.sha1(globalSalt + password)
            guard let key = PasswordCrypto.pbkdf2(.sha256, password: seed, salt: kdfParams[0].content, iterations: iterations, keyLength: 32) else { return nil }
            return PasswordCrypto.decrypt(.aes, key: key, iv: iv, ciphertext)
        }
        return nil
    }

    /// The key that encrypts logins.json values, or a clear failure when a primary password is set.
    static func loginKey(_ material: KeyMaterial, preferring keyID: Data?, source: ImportSource) throws(ImportFailure) -> Data {
        // With no primary password the check value decrypts under the empty password to "password-check".
        guard let check = decryptPBE(material.passwordCheck, globalSalt: material.globalSalt),
              check.starts(with: Data("password-check".utf8)) else {
            throw ImportFailure(kind: .unreadable, message: masterPasswordMessage(source))
        }
        let candidates = material.keys.filter { keyID == nil || $0.id == keyID } + material.keys
        for candidate in candidates {
            guard let key = decryptPBE(candidate.blob, globalSalt: material.globalSalt) else { continue }
            // 3DES keys are 24 bytes, AES keys 32; some stores pad the value.
            if key.count >= 32 { return key.prefix(32) }
            if key.count >= 24 { return key.prefix(24) }
        }
        throw Failures.unreadable(source, "password key")
    }

    /// One logins.json value: SEQUENCE { OCTET STRING keyId, SEQUENCE { cipher OID, OCTET STRING iv }, OCTET STRING ciphertext }.
    static func decryptField(_ base64: String, key: Data) -> String? {
        guard let blob = Data(base64Encoded: base64), let root = DERNode.parse(blob), let parts = root.children, parts.count == 3,
              let alg = parts[1].children, alg.count == 2, alg[1].tag == DERNode.octetString,
              parts[2].tag == DERNode.octetString else { return nil }
        let cipher: PasswordCrypto.Cipher
        if alg[0].content == OID.tripleDESCBC { cipher = .tripleDES }
        else if alg[0].content == OID.aes256CBC { cipher = .aes }
        else { return nil }
        let usable = cipher == .aes ? key.prefix(32) : key.prefix(24)
        guard usable.count == (cipher == .aes ? 32 : 24),
              let plain = PasswordCrypto.decrypt(cipher, key: Data(usable), iv: alg[1].content, parts[2].content) else { return nil }
        return String(data: plain, encoding: .utf8)
    }

    static func keyID(of base64: String) -> Data? {
        guard let blob = Data(base64Encoded: base64), let root = DERNode.parse(blob), let parts = root.children,
              let first = parts.first, first.tag == DERNode.octetString else { return nil }
        return first.content
    }

    static func decryptLogins(_ json: Data, material: KeyMaterial, source: ImportSource) throws(ImportFailure) -> [ImportedLogin] {
        guard let doc = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let logins = doc["logins"] as? [[String: Any]] else { throw Failures.unreadable(source, "saved passwords") }
        if logins.isEmpty { return [] }
        let firstID = logins.compactMap { ($0["encryptedPassword"] as? String).flatMap(keyID(of:)) }.first
        let key = try loginKey(material, preferring: firstID, source: source)
        var out: [ImportedLogin] = []
        for login in logins {
            guard let host = login["hostname"] as? String, let url = httpURL(host),
                  let encPassword = login["encryptedPassword"] as? String, let password = decryptField(encPassword, key: key),
                  !password.isEmpty else { continue }
            let username = (login["encryptedUsername"] as? String).flatMap { decryptField($0, key: key) } ?? ""
            let created = (login["timeCreated"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
            out.append(ImportedLogin(url: url, username: username, password: password, created: created))
        }
        return out
    }
}
