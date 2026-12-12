import Foundation
import Observation
import PlinthSidebar

/// Settings that only the Chromium build has, kept next to the shared `settings.json` in
/// `chromium-settings.json`, so the shared settings file keeps its format.
public struct ShellPreferences: Codable, Equatable, Sendable {
    /// Bottom dock or sidebar, for every window.
    public var tabLayout: TabLayout = .dock
    /// The sidebar is shrunk to its icon rail.
    public var sidebarCollapsed = false
    /// Pin folders the sidebar shows as a titled list of their pins rather than as one icon tile.
    public var listFolders: Set<UUID> = []
    /// Offer to group sites used together (GroupSuggestions.swift).
    public var suggestGroups = true
    /// Profiles deleted in Settings whose folders go at the next launch (Spaces/ProfileRegistry.swift).
    public var profilesToRemove: Set<UUID> = []
    /// Arc space id -> the space it was imported as, so importing again finds it.
    public var arcSpaces: [String: UUID] = [:]
    /// Arc profile folder -> the profile it was imported as, which may since have been renamed.
    public var arcProfiles: [String: UUID] = [:]
    /// In the sidebar layout, the address sits in a strip above the page instead of in the sidebar.
    public var addressOnTop = false
    /// Closing the last browser window quits, keeping its pages for next time as ⌘Q does.
    public var quitWhenLastWindowCloses = true
    /// "Hold ⌘Q to quit" (QuitConfirmation.swift). Off: ⌘Q quits at once.
    public var warnBeforeQuitting = false
    /// Pages out of sight this many minutes are unloaded until they are shown again (PageSleep). 0: never.
    public var sleepAfterMinutes = 30
    /// The windows that were on Home at quit (Home.swift), so they open on Home again. Cleared at launch.
    public var windowsOnHome: Set<UUID> = []
    /// Websites (site key hosts) whose pages are always muted (PageSound.swift).
    public var mutedSites: Set<String> = []
    /// A video playing with sound floats in picture in picture when you leave its page (AutoPictureInPicture.swift).
    public var autoPictureInPicture = true
    /// The built-in ad and tracker blocker (BuiltInBlocker.swift).
    public var blockAds = true
    /// The docked Developer Tools panel's width in points, once dragged (nil: a share of the page area).
    public var inspectorWidth: Double?

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Unknown or missing values fall back to the defaults rather than failing the whole file.
        tabLayout = (try? c.decode(TabLayout.self, forKey: .tabLayout)) ?? .dock
        sidebarCollapsed = (try? c.decode(Bool.self, forKey: .sidebarCollapsed)) ?? false
        listFolders = (try? c.decode(Set<UUID>.self, forKey: .listFolders)) ?? []
        suggestGroups = (try? c.decode(Bool.self, forKey: .suggestGroups)) ?? true
        profilesToRemove = (try? c.decode(Set<UUID>.self, forKey: .profilesToRemove)) ?? []
        arcSpaces = (try? c.decode([String: UUID].self, forKey: .arcSpaces)) ?? [:]
        arcProfiles = (try? c.decode([String: UUID].self, forKey: .arcProfiles)) ?? [:]
        addressOnTop = (try? c.decode(Bool.self, forKey: .addressOnTop)) ?? false
        quitWhenLastWindowCloses = (try? c.decode(Bool.self, forKey: .quitWhenLastWindowCloses)) ?? true
        warnBeforeQuitting = (try? c.decode(Bool.self, forKey: .warnBeforeQuitting)) ?? false
        sleepAfterMinutes = (try? c.decode(Int.self, forKey: .sleepAfterMinutes)) ?? 30
        windowsOnHome = (try? c.decode(Set<UUID>.self, forKey: .windowsOnHome)) ?? []
        mutedSites = (try? c.decode(Set<String>.self, forKey: .mutedSites)) ?? []
        autoPictureInPicture = (try? c.decode(Bool.self, forKey: .autoPictureInPicture)) ?? true
        blockAds = (try? c.decode(Bool.self, forKey: .blockAds)) ?? true
        inspectorWidth = try? c.decode(Double.self, forKey: .inspectorWidth)
    }
}

/// Loads and saves `ShellPreferences`, and tells observers about changes.
@MainActor
@Observable
public final class ShellPreferencesStore {
    public static let fileName = "chromium-settings.json"
    @ObservationIgnored public let fileURL: URL?
    public private(set) var value: ShellPreferences
    @ObservationIgnored private var observers: [(ShellPreferences, ShellPreferences) -> Void] = []

    /// `directory` nil keeps everything in memory (tests).
    public init(directory: URL?) {
        fileURL = directory?.appendingPathComponent(Self.fileName)
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode(ShellPreferences.self, from: data) {
            value = saved
        } else {
            value = ShellPreferences()
        }
    }

    public func update(_ body: (inout ShellPreferences) -> Void) {
        let old = value
        body(&value)
        guard value != old else { return }
        if let fileURL, let data = try? JSONEncoder().encode(value) { try? data.write(to: fileURL, options: .atomic) }
        for observer in observers { observer(old, value) }
    }

    public func observe(_ handler: @escaping (_ old: ShellPreferences, _ new: ShellPreferences) -> Void) {
        observers.append(handler)
    }
}
