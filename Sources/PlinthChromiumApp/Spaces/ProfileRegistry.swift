import Foundation
import PlinthCEF
import PlinthModel

/// The Chromium profiles behind spaces. The default one is `Chromium/Default`; every other is
/// `Chromium/Profile-<id>`, made the first time a page needs it.
@MainActor
final class ProfileRegistry {
    static let prefix = "Profile-"

    /// The Chromium folder (CEF's root cache path).
    let root: URL
    private var made: [ProfileID: PCEFProfile] = [:]
    /// Applies Plinth's settings to a profile once Chromium has made it.
    var configure: (PCEFProfile) -> Void = { _ in }

    init(root: URL) { self.root = root }

    nonisolated static func folderName(_ id: ProfileID) -> String { prefix + id.raw.uuidString }

    /// The profile folder: extensions, preferences and sign-ins live in it.
    func directory(_ id: ProfileID?) -> URL {
        root.appendingPathComponent(id.map(Self.folderName) ?? "Default", isDirectory: true)
    }

    func profile(_ id: ProfileID?) -> PCEFProfile {
        guard let id else { return .shared }
        if let existing = made[id] { return existing }
        let profile = PCEFProfile.persistent(path: directory(id).path)
        made[id] = profile
        profile.whenReady { [weak self, weak profile] in
            MainActor.assumeIsolated {
                if let profile { self?.configure(profile) }
            }
        }
        return profile
    }

    /// Every profile in use this run.
    var all: [PCEFProfile] { [.shared] + made.values }

    /// The profile a Chromium profile folder belongs to: `.some(nil)` for the default one, nil for
    /// a folder that is neither.
    func id(ofPath path: String) -> ProfileID?? {
        let name = URL(fileURLWithPath: path).lastPathComponent
        if name == "Default" { return .some(nil) }
        guard name.hasPrefix(Self.prefix), let uuid = UUID(uuidString: String(name.dropFirst(Self.prefix.count))) else { return nil }
        return ProfileID(uuid)
    }

    /// Chromium reopens its own windows from `Sessions`; Plinth has its own session, so every
    /// profile's is cleared before Chromium starts.
    nonisolated static func clearSessions(root: URL) {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names where name == "Default" || name.hasPrefix(prefix) {
            try? fm.removeItem(at: root.appendingPathComponent(name, isDirectory: true).appendingPathComponent("Sessions"))
        }
    }

    /// Removes the folders of profiles deleted earlier. Only ids listed for removal go, so a state
    /// file that failed to load never costs anyone their sign-ins. Returns the ids dealt with.
    func removeFolders(of doomed: Set<UUID>, keeping live: [ProfileID]) -> Set<UUID> {
        var done = Set<UUID>()
        for uuid in doomed {
            let id = ProfileID(uuid)
            if live.contains(id) { done.insert(uuid); continue }
            guard made[id] == nil else { continue }
            let folder = directory(id)
            if !FileManager.default.fileExists(atPath: folder.path) || (try? FileManager.default.removeItem(at: folder)) != nil {
                done.insert(uuid)
            }
        }
        return done
    }
}
