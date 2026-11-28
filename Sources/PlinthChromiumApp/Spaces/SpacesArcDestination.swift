import Foundation
import PlinthBrowserImport
import PlinthModel
import PlinthStore

/// Puts Arc's sidebar into Plinth's spaces. Each Arc space becomes a space with its name, icon and
/// colours; favourites become pins shown across the spaces of their profile; pinned tabs become the
/// space's pins and pin folders (nested ones named "Outer / Inner"); the tabs below the divider are
/// opened without loading; and what can't be a pin is bookmarked.
@MainActor
final class SpacesArcDestination: ArcDestination {
    /// More pins than this stop being quick to use, and more open tabs than this crowd the bar.
    static let pinLimit = 60
    static let openLimit = 40

    private let store: BrowserStore
    private let bookmarks: BookmarkStore
    private let window: WindowID
    /// Arc profile folder -> what to call it.
    private let profileNames: [String: String]
    /// Arc space id -> the Plinth space it became, remembered between imports.
    private var known: [String: UUID]
    private let remember: ([String: UUID]) -> Void
    /// Arc profile folder -> the Plinth profile it became.
    private var knownProfiles: [String: UUID]
    private let rememberProfiles: ([String: UUID]) -> Void
    private var spaces: [String: SpaceID] = [:]
    private var opened: [SpaceID: Int] = [:]

    init(store: BrowserStore, bookmarks: BookmarkStore, window: WindowID, profileNames: [String: String],
         known: [String: UUID] = [:], remember: @escaping ([String: UUID]) -> Void = { _ in },
         knownProfiles: [String: UUID] = [:], rememberProfiles: @escaping ([String: UUID]) -> Void = { _ in }) {
        self.store = store; self.bookmarks = bookmarks; self.window = window
        self.profileNames = profileNames; self.known = known; self.remember = remember
        self.knownProfiles = knownProfiles; self.rememberProfiles = rememberProfiles
    }

    convenience init(app: ChromiumApp, data: ArcImport, window: WindowID) {
        self.init(store: app.store, bookmarks: app.bookmarks, window: window,
                  profileNames: Dictionary(data.profiles.map { ($0.folderName, $0.name) }, uniquingKeysWith: { a, _ in a }),
                  known: app.prefs.value.arcSpaces, remember: { map in app.prefs.update { $0.arcSpaces = map } },
                  knownProfiles: app.prefs.value.arcProfiles,
                  rememberProfiles: { map in app.prefs.update { $0.arcProfiles = map } })
    }

    // MARK: Profiles

    /// The Plinth profile for an Arc profile folder: the default for Arc's default (and for a folder
    /// that no longer exists), otherwise the one with its name, made if need be.
    func profile(forFolder folder: String) -> ProfileID? {
        guard folder != "Default", !folder.isEmpty, let name = profileNames[folder] else { return nil }
        if let uuid = knownProfiles[folder], store.profile(ProfileID(uuid)) != nil { return ProfileID(uuid) }
        let wanted = Self.profileName(name, folder: folder)
        let id = store.profiles.first { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }?.id
            ?? store.createProfile(name: wanted)
        knownProfiles[folder] = id.raw
        rememberProfiles(knownProfiles)
        return id
    }

    static func profileName(_ arcName: String, folder: String) -> String {
        "Arc: \(arcName == "Default" ? folder : arcName)"
    }

    // MARK: ArcDestination

    func createSpace(_ space: ArcSpace) {
        if let uuid = known[space.id], store.space(SpaceID(uuid)) != nil {
            spaces[space.id] = SpaceID(uuid)
            return
        }
        let profile = profile(forFolder: space.profile.folderName)
        let name = space.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let taken = Set(spaces.values)
        let id = store.spaces.first {
            !taken.contains($0.id) && $0.profile == profile && $0.name.caseInsensitiveCompare(name) == .orderedSame
        }?.id ?? store.createSpace(name: name, icon: Self.icon(space.icon), colours: Self.colours(space.theme), profile: profile)
        spaces[space.id] = id
        known[space.id] = id.raw
        remember(known)
    }

    func addFavourite(_ tab: ArcTab, profile ref: ArcProfileRef) -> ArcPlacement {
        let profile = profile(forFolder: ref.folderName)
        // The row belongs to a profile, so it hangs off a space on that profile.
        let mine = Set(spaces.values)
        guard let home = store.spaces.first(where: { mine.contains($0.id) && $0.profile == profile })?.id
                ?? store.spaces.first(where: { $0.profile == profile })?.id else { return .noPin }
        return pin(tab, space: home, folder: nil, shared: true)
    }

    func addPin(_ tab: ArcTab, in space: ArcSpace, folder: [String]) -> ArcPlacement {
        guard let id = spaces[space.id] else { return .noPin }
        return pin(tab, space: id, folder: folder.isEmpty ? nil : folder.joined(separator: " / "), shared: false)
    }

    private func pin(_ tab: ArcTab, space: SpaceID, folder: String?, shared: Bool) -> ArcPlacement {
        guard tab.isWeb else { return .notWeb }
        if store.pins.filter({ $0.space == space }).count >= Self.pinLimit {
            return store.pins(visibleIn: space).contains { $0.homeURL == tab.url || $0.page.url == tab.url } ? .alreadyThere : .noPin
        }
        switch store.importPin(Self.page(tab), folderNamed: folder, space: space, shared: shared) {
        case .added: return .added
        case .alreadyPinned: return .alreadyThere
        case .siteTaken: return .noPin
        case .notWeb: return .notWeb
        }
    }

    func openTab(_ tab: ArcTab, in space: ArcSpace) -> ArcPlacement {
        guard tab.isWeb else { return .notWeb }
        guard let id = spaces[space.id] else { return addBookmark(tab, path: [space.name]) }
        let full = opened[id, default: 0] >= Self.openLimit
        switch full ? store.importShelvedPage(Self.page(tab), space: id)
                    : store.importOpenPage(Self.page(tab), into: window, space: id) {
        case .added:
            if !full { opened[id, default: 0] += 1 }
            return full ? .shelved : .added
        case .alreadyThere: return .alreadyThere
        case .notWeb: return .notWeb
        }
    }

    func addBookmark(_ tab: ArcTab, path: [String]) -> ArcPlacement {
        guard tab.isWeb else { return .notWeb }
        let result = bookmarks.importItems([(title: tab.title, url: tab.url, folder: path)],
                                           under: ImportService.folderName(for: .arc))
        return result.added > 0 ? .added : .alreadyThere
    }

    // MARK: Looks

    private static func page(_ tab: ArcTab) -> ImportedPage {
        ImportedPage(url: tab.url, title: tab.pageTitle, customName: tab.customTitle)
    }

    /// Arc's own icon names that have a close SF Symbol.
    static let symbols: [String: String] = [
        "home": "house.fill", "house": "house.fill", "briefcase": "briefcase.fill", "work": "briefcase.fill",
        "book": "book.fill", "books": "book.fill", "school": "graduationcap.fill", "graduation": "graduationcap.fill",
        "star": "star.fill", "heart": "heart.fill", "flame": "flame.fill", "fire": "flame.fill", "bolt": "bolt.fill",
        "lightning": "bolt.fill", "moon": "moon.fill", "sun": "sun.max.fill", "leaf": "leaf.fill", "music": "music.note",
        "game": "gamecontroller.fill", "gamecontroller": "gamecontroller.fill", "airplane": "airplane", "cart": "cart.fill",
        "shopping": "cart.fill", "person": "person.fill", "people": "person.2.fill", "camera": "camera.fill",
        "film": "film.fill", "movie": "film.fill", "hammer": "hammer.fill", "tool": "hammer.fill",
        "code": "chevron.left.forwardslash.chevron.right", "terminal": "chevron.left.forwardslash.chevron.right",
        "palette": "paintpalette.fill", "paint": "paintpalette.fill", "dumbbell": "dumbbell.fill",
    ]

    static func icon(_ icon: ArcIcon?) -> String {
        switch icon {
        case .emoji(let emoji) where !emoji.isEmpty: return emoji
        case .named(let name):
            let lower = name.lowercased()
            if let exact = symbols[lower] { return exact }
            return symbols.keys.sorted().first { lower.contains($0) }.flatMap { symbols[$0] } ?? "circle.fill"
        default: return "circle.fill"
        }
    }

    static func colours(_ theme: ArcTheme?) -> [String] {
        guard let theme else { return [] }
        let source = theme.colors.isEmpty ? theme.primary.map { [$0] } ?? [] : theme.colors
        var out: [String] = []
        for c in source.prefix(Space.maxColours) {
            let hex = SpaceStyle.hex(c.red, c.green, c.blue)
            if !out.contains(hex) { out.append(hex) }
        }
        return out
    }
}

extension ChromiumApp {
    /// The Plinth profile an Arc profile folder was imported as; the default when it wasn't.
    func arcProfile(forFolder folder: String) -> ProfileID? {
        guard folder != "Default" else { return nil }
        if let uuid = prefs.value.arcProfiles[folder], store.profile(ProfileID(uuid)) != nil { return ProfileID(uuid) }
        guard let found = ImportService.profiles(.arc, home: importHome).first(where: { $0.folderName == folder }) else { return nil }
        let wanted = SpacesArcDestination.profileName(found.name, folder: folder)
        return store.profiles.first { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }?.id
    }
}
