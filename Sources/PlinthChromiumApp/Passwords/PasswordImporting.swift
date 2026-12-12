import Foundation
import PlinthBrowserImport
import PlinthModel
import PlinthPasswords

/// What saving another browser's logins did. Counts only, never the logins.
struct PasswordImportResult: Equatable {
    var added = 0
    var duplicates = 0
    var failed = 0
    /// No website Lintel could fill them on.
    var skipped = 0
}

/// Saves logins read from another browser, for Settings ▸ Passwords and the Arc import.
enum PasswordImporting {
    /// Each login goes to the vault of the profile `profile` names for it. Saved logins are never overwritten.
    @MainActor
    static func save(_ imported: [ImportedLogin], profile: (ImportedLogin) -> ProfileID?,
                     vault: (ProfileID?) -> PasswordVault) -> PasswordImportResult {
        var result = PasswordImportResult()
        var byProfile: [ProfileID?: [Login]] = [:]
        for item in imported {
            guard let origin = WebOrigin(url: item.url) else { result.skipped += 1; continue }
            byProfile[profile(item), default: []].append(Login(origin: origin, username: item.username, password: item.password,
                                                               created: item.created ?? Date()))
        }
        for (id, logins) in byProfile {
            let merged = vault(id).merge(logins)
            result.added += merged.added; result.duplicates += merged.duplicates; result.failed += merged.failed
        }
        return result
    }
}

extension PasswordsController {
    func save(imported: [ImportedLogin], profile: (ImportedLogin) -> ProfileID?) -> PasswordImportResult {
        let result = PasswordImporting.save(imported, profile: profile, vault: { vault(for: $0) })
        model.reload()
        return result
    }
}
