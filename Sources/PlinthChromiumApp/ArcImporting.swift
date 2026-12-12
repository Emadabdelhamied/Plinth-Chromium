import Foundation
import PlinthBrowserImport
import PlinthCEF
import PlinthModel
import PlinthStore

/// What to bring over from Arc. The search engine and sign-ins change how Plinth behaves, so they
/// are off until asked for. Saved passwords are on: people moving over expect them.
struct ArcImportChoices: Equatable {
    var pins = true
    var openTabs = true
    var history = true
    var bookmarks = true
    var searchEngine = false
    /// Cookies. Reading them makes macOS ask for the Keychain.
    var signIns = false
    /// Saved passwords. These need the Keychain too.
    var passwords = true

    var isEmpty: Bool { !(pins || openTabs || history || bookmarks || searchEngine || signIns || passwords) }
}

struct ArcImportOutcome: Equatable {
    var sidebar = ArcSidebarReport()
    var history = 0
    var bookmarks = 0
    var cookies = 0
    /// Cookies not stored because the profile already had them.
    var cookiesLeftAlone = 0
    /// Google account cookies, which are never brought over.
    var cookiesGoogle = 0
    var passwords = PasswordImportResult()
    /// Why no passwords came over. Kept apart so it never hides what the rest of the import did.
    var passwordFailure: String?
    var notes: [String] = []
}

extension ChromiumApp {
    /// The window imported tabs go to: the one in use, never a private one.
    private var arcImportWindow: WindowID {
        if let id = keyWindowID, !store.isPrivate(window: id) { return id }
        return store.windows.first { !$0.isPrivate }?.id ?? store.createWindow()
    }

    /// Imports what `choices` asks for from `data` (read with `ArcImport.read`). Each Arc space
    /// becomes a Plinth space, and each Arc profile besides the default one a Plinth profile.
    /// Running it again adds nothing twice.
    func importArc(_ data: ArcImport, _ choices: ArcImportChoices) async throws(ImportFailure) -> ArcImportOutcome {
        var outcome = ArcImportOutcome()
        var failures: [ImportFailure] = []
        let home = importHome
        // Cookies and passwords are locked with the same key: ask macOS for it once.
        let keys = RememberingSafeStorage(safeStorageKeys)
        let place = SpacesArcDestination(app: self, data: data, window: arcImportWindow)

        if choices.pins || choices.openTabs {
            if let failure = data.sidebarFailure {
                failures.append(failure)
                outcome.notes.append("Arc's sidebar wasn't imported. " + failure.message)
            } else {
                outcome.sidebar = ArcSidebarImport.run(data.sidebar, profileName: data.profileName,
                                                       pins: choices.pins, tabs: choices.openTabs, into: place)
                outcome.notes += ArcImportCopy.sidebarNotes(outcome.sidebar, data: data, pins: choices.pins)
            }
        }

        if choices.bookmarks && data.bookmarkCount > 0 {
            do {
                let report = try await ImportService.run(.arc, bookmarks: true, history: false,
                                                         into: store, bookmarkStore: bookmarks, home: home)
                outcome.bookmarks = report.bookmarksImported
                outcome.notes += report.notes
            } catch {
                let failure = error as? ImportFailure ?? ImportFailure(kind: .unreadable, message: "The import didn't finish.")
                failures.append(failure)
                outcome.notes.append(failure.message)
            }
        }

        if choices.history {
            let cap = BrowserStore.importHistoryCap
            let read = await Task.detached { () -> Result<[(profile: ArcProfile, visits: [ImportedVisit])], ImportFailure> in
                do throws(ImportFailure) { return .success(try ArcImport.history(home: home, limit: cap)) }
                catch { return .failure(error) }
            }.value
            switch read {
            case .success(let profiles):
                // Each profile's history goes to the Plinth profile its spaces use.
                for found in profiles where !found.visits.isEmpty {
                    let visits = found.visits.map { (title: $0.title, url: $0.url, date: $0.date) }
                    outcome.history += store.importHistory(visits, profile: place.profile(forFolder: found.profile.folderName))
                }
                if profiles.allSatisfy({ $0.visits.isEmpty }) { outcome.notes.append("Arc had no history to import.") }
            case .failure(let failure):
                failures.append(failure)
                outcome.notes.append("History wasn't imported. " + failure.message)
            }
        }

        if choices.searchEngine, let found = data.searchEngine {
            settings.update { $0.searchEngine = found.engine }
            outcome.notes.append("Lintel now searches with \(found.name).")
        }

        if choices.signIns {
            let read = await Task.detached { () -> Result<ImportedCookies, ImportFailure> in
                do throws(ImportFailure) { return .success(try ImportService.cookies(from: .arc, home: home, keys: keys)) }
                catch { return .failure(error) }
            }.value
            switch read {
            case .success(let found):
                var tried = 0, unchecked = 0
                // The default profile's cookies go in last, so it wins where two Arc profiles share a Plinth one.
                let byProfile = Dictionary(grouping: found.cookies) { place.profile(forFolder: $0.profile) }
                for (id, cookies) in byProfile {
                    tried += cookies.count
                    let kept = await keep(cookies.sorted { ($0.profile == "Default" ? 1 : 0) < ($1.profile == "Default" ? 1 : 0) },
                                          in: profileRegistry.profile(id))
                    outcome.cookies += kept.stored
                    outcome.cookiesLeftAlone += kept.leftAlone
                    outcome.cookiesGoogle += kept.google
                    unchecked += kept.unchecked
                }
                let left = found.partitioned + found.undecryptable + tried - outcome.cookies
                    - outcome.cookiesLeftAlone - outcome.cookiesGoogle - unchecked
                if left > 0 { outcome.notes.append("\(ArcImportCopy.counted(left, "cookie")) couldn't be brought over, so a few sites may ask you to sign in.") }
                outcome.notes += ArcImportCopy.cookieNotes(leftAlone: outcome.cookiesLeftAlone, google: outcome.cookiesGoogle, unchecked: unchecked)
            case .failure(let failure):
                failures.append(failure)
                outcome.notes.append("Sign-ins weren't imported. " + failure.message)
            }
        }

        // After the sidebar, so the spaces' profiles exist.
        if choices.passwords {
            let read = await Task.detached { () -> Result<[ImportedLogin], ImportFailure> in
                do throws(ImportFailure) { return .success(try ImportService.passwords(from: .arc, home: home, keys: keys)) }
                catch { return .failure(error) }
            }.value
            switch read {
            case .success(let logins):
                outcome.passwords = self.passwords.save(imported: logins) { place.profile(forFolder: $0.profile) }
                let saved = outcome.passwords
                if saved.failed > 0 { outcome.notes.append("\(ArcImportCopy.counted(saved.failed, "password")) couldn't be saved to the Keychain.") }
                if saved.skipped > 0 { outcome.notes.append("\(ArcImportCopy.counted(saved.skipped, "saved password")) without a website Lintel can use \(saved.skipped == 1 ? "was" : "were") left out.") }
            case .failure(let failure):
                outcome.passwordFailure = "Passwords weren't imported. " + failure.message
            }
        }

        // Nothing at all came over: report why rather than an empty success.
        if let first = failures.first, outcome.passwordFailure == nil, !outcome.sidebar.addedAnything, outcome.history == 0,
           outcome.bookmarks == 0, outcome.cookies == 0, outcome.passwords.added + outcome.passwords.duplicates == 0 {
            throw first
        }
        return outcome
    }

    /// Stores what `CookiePlan` allows. Never overwrites: if the profile's cookies can't be listed,
    /// nothing is stored and the cookies count as `unchecked`.
    private func keep(_ cookies: [ImportedCookie], in profile: PCEFProfile) async -> (stored: Int, leftAlone: Int, google: Int, unchecked: Int) {
        let existing: [PCEFCookieKey]? = await withCheckedContinuation { done in
            profile.whenReady { profile.existingCookieKeys { done.resume(returning: $0) } }
        }
        guard let existing else {
            let google = cookies.filter { CookiePlan.isGoogleAccountHost($0.host) }.count
            return (0, 0, google, cookies.count - google)
        }
        let plan = CookiePlan.make(cookies, existing: Set(existing.map { CookiePlan.Key(host: $0.host, name: $0.name, path: $0.path) }))
        let converted = plan.toStore.map { source in
            let cookie = PCEFCookie()
            cookie.host = source.host
            cookie.name = source.name
            cookie.value = source.value
            cookie.path = source.path
            cookie.isSecure = source.isSecure
            cookie.isHTTPOnly = source.isHTTPOnly
            cookie.expires = source.expires
            cookie.sameSite = source.sameSite
            cookie.priority = source.priority
            return cookie
        }
        let stored: Int = await withCheckedContinuation { done in
            profile.whenReady { profile.storeCookies(converted) { done.resume(returning: $0) } }
        }
        return (stored, plan.leftAlone, plan.google, 0)
    }
}

/// The words the Arc import screen and its results use.
enum ArcImportCopy {
    static func counted(_ n: Int, _ noun: String, _ plural: String? = nil) -> String {
        "\(n.formatted()) \(n == 1 ? noun : plural ?? noun + "s")"
    }

    /// What the cookie import left alone, and why.
    static func cookieNotes(leftAlone: Int, google: Int, unchecked: Int) -> [String] {
        var notes: [String] = []
        if leftAlone > 0 {
            notes.append("\(counted(leftAlone, "cookie")) \(leftAlone == 1 ? "was" : "were") left alone because you're already signed in there.")
        }
        if google > 0 { notes.append("Google accounts aren't brought over: sign in to them again.") }
        if unchecked > 0 {
            notes.append("\(counted(unchecked, "cookie")) \(unchecked == 1 ? "was" : "were") left alone because Lintel couldn't check what it already has.")
        }
        return notes
    }

    static func list(_ parts: [String]) -> String {
        parts.count > 1 ? parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1] : parts.first ?? ""
    }

    /// "5 favourites and 7 pinned tabs in 2 folders, from 3 spaces."
    static func pinsSummary(_ sidebar: ArcSidebar) -> String {
        let favourites = sidebar.favouriteTabs.count, pinned = sidebar.pinnedTabs.count, folders = sidebar.folderCount
        guard favourites + pinned > 0 else { return "Arc has none." }
        var tabs = counted(pinned, "pinned tab")
        if folders > 0 { tabs += " in " + counted(folders, "folder") }
        return "\(list([counted(favourites, "favourite"), tabs])), from \(counted(sidebar.spaces.count, "space"))."
    }

    static func summary(_ outcome: ArcImportOutcome) -> String {
        let s = outcome.sidebar
        var parts: [String] = []
        if s.favouritePins + s.pins > 0 {
            var text = counted(s.favouritePins + s.pins, "pin")
            if s.pinFolders > 0 { text += " (\(counted(s.pinFolders, "pin folder")))" }
            parts.append(text)
        }
        if s.openTabs > 0 { parts.append(counted(s.openTabs, "open tab")) }
        if s.shelved > 0 { parts.append(counted(s.shelved, "page") + " on the shelf") }
        if s.bookmarked + outcome.bookmarks > 0 { parts.append(counted(s.bookmarked + outcome.bookmarks, "bookmark")) }
        if outcome.history > 0 { parts.append(counted(outcome.history, "history entry", "history entries")) }
        if outcome.cookies > 0 { parts.append(counted(outcome.cookies, "cookie")) }
        let passwords = outcome.passwords
        if passwords.added > 0 { parts.append(counted(passwords.added, "password")) }
        let already = passwords.duplicates == 0 ? nil
            : "\(counted(passwords.duplicates, "password")) \(passwords.duplicates == 1 ? "was" : "were") already there."
        // A refused password read says so itself: don't claim Lintel already has everything.
        let main = !parts.isEmpty ? "Imported \(list(parts))."
            : outcome.passwordFailure == nil ? "Nothing new to import: Lintel already has it." : nil
        return [main, already].compactMap { $0 }.joined(separator: " ")
    }

    /// Says where things went, and everything that didn't come over as it was.
    static func sidebarNotes(_ report: ArcSidebarReport, data: ArcImport, pins: Bool) -> [String] {
        var notes: [String] = []
        if report.spaces > 0, report.addedAnything {
            let names = list(data.spaces.map(\.name))
            notes.append("\(names) \(report.spaces == 1 ? "is a space" : "are spaces") in Lintel now (⌃1–⌃9).")
        }
        if report.bookmarked > 0 {
            notes.append("A site can be pinned once. \(counted(report.bookmarked, "other tab")) \(report.bookmarked == 1 ? "is" : "are") in Bookmarks (⌥⌘B), in \"\(ImportService.folderName(for: .arc))\", in folders like Arc's.")
        }
        if report.alreadyThere > 0 {
            notes.append("\(counted(report.alreadyThere, "tab")) \(report.alreadyThere == 1 ? "was" : "were") already in Lintel, or listed twice in Arc.")
        }
        if report.splitViews > 0 { notes.append("Tabs from Arc's split views came over one by one.") }
        if report.notWeb > 0 {
            notes.append("\(counted(report.notWeb, "tab")) \(report.notWeb == 1 ? "was" : "were") left out because \(report.notWeb == 1 ? "it isn't a web page" : "they aren't web pages") (an extension or Arc page).")
        }
        let other = data.sidebar.unsupported.values.reduce(0, +)
        if pins, other > 0 { notes.append("\(counted(other, "item")) that only Arc can open, like easels and notes, \(other == 1 ? "was" : "were") left out.") }
        return notes
    }
}
