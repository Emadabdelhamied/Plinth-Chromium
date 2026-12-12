import Foundation
import Observation
import PlinthCEF

/// The permissions and switches in Settings → Site Settings, each a Chromium content setting.
enum SitePermission: String, CaseIterable, Identifiable, Sendable {
    case camera, microphone, location, notifications, popups, automaticDownloads, javascript, sound
    var id: String { rawValue }

    var title: String {
        switch self {
        case .camera: "Camera"
        case .microphone: "Microphone"
        case .location: "Location"
        case .notifications: "Notifications"
        case .popups: "Pop-ups"
        case .automaticDownloads: "Automatic downloads"
        case .javascript: "JavaScript"
        case .sound: "Sound"
        }
    }

    var symbol: String {
        switch self {
        case .camera: "camera"
        case .microphone: "mic"
        case .location: "location"
        case .notifications: "bell"
        case .popups: "macwindow.on.rectangle"
        case .automaticDownloads: "arrow.down.circle"
        case .javascript: "curlybraces"
        case .sound: "speaker.wave.2"
        }
    }

    var caption: String {
        switch self {
        case .camera: "Video calls and photos. macOS also asks once for Lintel itself."
        case .microphone: "Calls and voice. macOS also asks once for Lintel itself."
        case .location: "Where you are. macOS Location Services must also allow Lintel."
        case .notifications: "Messages a site sends outside its page."
        case .popups: "Windows a site opens without a click."
        case .automaticDownloads: "A site saving several files one after another."
        case .javascript: "Most sites need it. Reload open pages after a change."
        case .sound: "Blocked sites play silently."
        }
    }

    /// The defaults Chromium accepts: it has no "always allow every site" for the camera and the like.
    var defaultChoices: [SiteDecision] {
        switch self {
        case .camera, .microphone, .location, .notifications: [.ask, .block]
        case .popups, .javascript, .sound: [.allow, .block]
        case .automaticDownloads: [.ask, .allow, .block]
        }
    }

    /// Chromium's name for it in `profile.content_settings.exceptions`.
    var preferenceName: String {
        switch self {
        case .camera: "media_stream_camera"
        case .microphone: "media_stream_mic"
        case .location: "geolocation"
        case .notifications: "notifications"
        case .popups: "popups"
        case .automaticDownloads: "automatic_downloads"
        case .javascript: "javascript"
        case .sound: "sound"
        }
    }
}

enum SiteDecision: String, Codable, Sendable {
    case ask, allow, block

    var displayName: String {
        switch self {
        case .ask: "Ask"
        case .allow: "Allow"
        case .block: "Block"
        }
    }
}

/// One site's own setting, as a profile holds it.
struct SiteEntry: Equatable {
    var pattern: String
    var decision: SiteDecision
}

/// One row of the list: every profile's entry for a pattern.
struct SiteException: Equatable, Identifiable {
    var pattern: String
    /// The address to change it by; nil for a pattern only Chromium's settings can edit (wildcards).
    var site: String?
    var decision: SiteDecision
    /// Profiles (spaces) don't agree about it.
    var differs: Bool
    var id: String { pattern }
    var label: String { site ?? pattern }
}

enum SiteSettingsRules {
    /// What was typed ("example.com", a whole address) as an origin, or nil when it is no web site.
    static func origin(from input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace), !text.contains("*") else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = parts.encodedHost?.lowercased(), !host.isEmpty
        else { return nil }
        let usual = scheme == "http" ? 80 : 443
        let port = parts.port.flatMap { $0 == usual ? nil : ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)"
    }

    /// The entries in one `profile.content_settings.exceptions.<name>` preference: keys are
    /// "primary,secondary" patterns. Ones tied to a particular embedding page are left alone.
    static func entries(preference: Any?) -> [SiteEntry] {
        guard let all = preference as? [AnyHashable: Any] else { return [] }
        return all.compactMap { key, value in
            guard let patterns = (key as? String)?.split(separator: ",").map(String.init), patterns.count == 2,
                  patterns[1] == "*", patterns[0] != "*",
                  let number = (value as? [AnyHashable: Any])?["setting"] as? Int,
                  let decision = decision(number: number) else { return nil }
            return SiteEntry(pattern: patterns[0], decision: decision)
        }
    }

    /// Chromium's ContentSetting numbers.
    private static func decision(number: Int) -> SiteDecision? {
        switch number {
        case 1: .allow
        case 2: .block
        case 3: .ask
        default: nil
        }
    }

    static func site(forPattern pattern: String) -> String? { origin(from: pattern) }

    /// One list from every profile's entries. Where they disagree, Block is shown: the safer answer.
    static func merge(_ perProfile: [[SiteEntry]]) -> [SiteException] {
        var found: [String: Set<SiteDecision>] = [:]
        for entry in perProfile.flatMap({ $0 }) { found[entry.pattern, default: []].insert(entry.decision) }
        return found.map { pattern, decisions in
            let decision: SiteDecision = decisions.contains(.block) ? .block : decisions.contains(.ask) ? .ask : .allow
            return SiteException(pattern: pattern, site: site(forPattern: pattern), decision: decision, differs: decisions.count > 1)
        }
        .sorted { $0.label < $1.label }
    }
}

/// What Site Settings needs of a Chromium profile (a fake in tests).
@MainActor
protocol SiteSettingsProfile {
    func whenReady(_ block: @escaping () -> Void)
    /// What applies to `site`, or the default for nil.
    func decision(_ permission: SitePermission, site: String?) -> SiteDecision?
    /// nil takes a site's own setting away.
    func set(_ decision: SiteDecision?, _ permission: SitePermission, site: String?)
    func entries(_ permission: SitePermission) -> [SiteEntry]
}

/// What the person set in Site Settings, kept in `site-settings.json` and put into every profile: the
/// ones there are now, and ones made later. Chromium keeps each profile's own copy and its own prompts'
/// answers, which the list shows too.
///
/// `removed` holds sites taken off the list until Chromium has surely written that down: it saves its
/// preferences some seconds after a change, and Lintel's quit doesn't wait for it, so a removal just
/// before quitting would otherwise come back.
struct SiteSettingsRecord: Codable, Equatable {
    var defaults: [String: SiteDecision] = [:]
    var exceptions: [String: [String: SiteDecision]] = [:]
    var removed: [String: Set<String>] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // A missing or unreadable part falls back to nothing rather than losing the whole file.
        defaults = (try? c.decode([String: SiteDecision].self, forKey: .defaults)) ?? [:]
        exceptions = (try? c.decode([String: [String: SiteDecision]].self, forKey: .exceptions)) ?? [:]
        removed = (try? c.decode([String: Set<String>].self, forKey: .removed)) ?? [:]
    }
}

@MainActor
@Observable
final class SiteSettingsStore {
    static let fileName = "site-settings.json"
    @ObservationIgnored private let fileURL: URL?
    private(set) var record = SiteSettingsRecord()
    /// Bumped when a profile changes, so the settings page reads it again.
    private(set) var revision = 0
    /// Every persistent profile: the default one and each space's.
    @ObservationIgnored var profiles: () -> [SiteSettingsProfile] = { [] }

    /// How long after a removal Chromium is sure to have saved it (it writes about every 10 seconds).
    @ObservationIgnored private let settleTime: Duration

    /// `directory` nil keeps everything in memory (tests).
    init(directory: URL?, settleTime: Duration = .seconds(30)) {
        self.settleTime = settleTime
        fileURL = directory?.appendingPathComponent(Self.fileName)
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode(SiteSettingsRecord.self, from: data) {
            record = saved
        }
    }

    /// Puts what was set into a profile that is ready.
    func apply(to profile: SiteSettingsProfile) {
        // The file is read as it is, so only what the page itself could have set goes to Chromium.
        for permission in SitePermission.allCases {
            if let decision = record.defaults[permission.rawValue], permission.defaultChoices.contains(decision) {
                profile.set(decision, permission, site: nil)
            }
            for (site, decision) in record.exceptions[permission.rawValue] ?? [:] where Self.isSite(site) && decision != .ask {
                profile.set(decision, permission, site: site)
            }
            for site in record.removed[permission.rawValue] ?? [] where Self.isSite(site) { profile.set(nil, permission, site: site) }
        }
    }

    private static func isSite(_ site: String) -> Bool { SiteSettingsRules.origin(from: site) == site }

    /// At launch: a removal that may not have been saved is made again in every profile.
    func finishRemovals() {
        guard record.removed.values.contains(where: { !$0.isEmpty }) else { return }
        for profile in profiles() { profile.whenReady { [weak self] in self?.apply(to: profile) } }
        settle()
    }

    private func settle() {
        let pending = record.removed
        Task { [weak self, settleTime] in
            try? await Task.sleep(for: settleTime)
            self?.forget(pending)
        }
    }

    private func forget(_ removals: [String: Set<String>]) {
        for (permission, sites) in removals {
            record.removed[permission]?.subtract(sites)
            if record.removed[permission]?.isEmpty == true { record.removed[permission] = nil }
        }
        save()
    }

    /// Makes the profiles that aren't loaded yet and reads them again once they are.
    func load() {
        for profile in profiles() { profile.whenReady { [weak self] in self?.revision += 1 } }
    }

    func currentDefault(for permission: SitePermission) -> SiteDecision {
        _ = revision
        // The profile first: a change made in Chromium's own settings shows too.
        return profiles().first?.decision(permission, site: nil) ?? record.defaults[permission.rawValue]
            ?? permission.defaultChoices[0]
    }

    func exceptions(for permission: SitePermission) -> [SiteException] {
        _ = revision
        return SiteSettingsRules.merge(profiles().map { $0.entries(permission) })
    }

    func setDefault(_ decision: SiteDecision, for permission: SitePermission) {
        guard permission.defaultChoices.contains(decision) else { return }
        record.defaults[permission.rawValue] = decision
        save()
        change { $0.set(decision, permission, site: nil) }
    }

    /// `site` is an origin (see `SiteSettingsRules.origin`).
    func setException(_ decision: SiteDecision, for permission: SitePermission, site: String) {
        guard decision != .ask, Self.isSite(site) else { return }
        record.exceptions[permission.rawValue, default: [:]][site] = decision
        record.removed[permission.rawValue]?.remove(site)
        save()
        change { $0.set(decision, permission, site: site) }
    }

    func removeException(for permission: SitePermission, site: String) {
        guard Self.isSite(site) else { return }
        record.exceptions[permission.rawValue]?[site] = nil
        record.removed[permission.rawValue, default: []].insert(site)
        save()
        change { $0.set(nil, permission, site: site) }
        settle()
    }

    private func change(_ body: @escaping (SiteSettingsProfile) -> Void) {
        for profile in profiles() {
            profile.whenReady { [weak self] in
                body(profile)
                self?.revision += 1
            }
        }
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(record) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

extension PCEFProfile: SiteSettingsProfile {
    private static func type(_ permission: SitePermission) -> PCEFSiteSetting {
        switch permission {
        case .camera: .camera
        case .microphone: .microphone
        case .location: .location
        case .notifications: .notifications
        case .popups: .popups
        case .automaticDownloads: .automaticDownloads
        case .javascript: .javaScript
        case .sound: .sound
        }
    }

    func decision(_ permission: SitePermission, site: String?) -> SiteDecision? {
        switch contentSetting(Self.type(permission), url: site) {
        case .allow: .allow
        case .block: .block
        case .ask: .ask
        default: nil
        }
    }

    func set(_ decision: SiteDecision?, _ permission: SitePermission, site: String?) {
        let value: PCEFSettingValue = switch decision {
        case .allow: .allow
        case .block: .block
        case .ask: .ask
        case nil: .default
        }
        setContentSetting(value, setting: Self.type(permission), url: site)
    }

    func entries(_ permission: SitePermission) -> [SiteEntry] {
        SiteSettingsRules.entries(preference: preferenceValue("profile.content_settings.exceptions.\(permission.preferenceName)"))
    }
}
