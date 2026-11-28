import Foundation

// A faithful picture of Arc's sidebar, read from `StorableSidebar.json`. Nothing here touches the disk.

/// Which Chromium profile a space or a row of favourites belongs to.
public enum ArcProfileRef: Hashable, Sendable {
    case standard
    case custom(directory: String)

    /// The profile's folder under Arc's `User Data`. It may no longer exist.
    public var folderName: String {
        switch self {
        case .standard: "Default"
        case .custom(let directory): directory
        }
    }
}

public enum ArcIcon: Sendable, Equatable {
    case emoji(String)
    /// The name of one of Arc's own icons.
    case named(String)
}

/// A colour as Arc stores it (extended sRGB), clamped to 0...1.
public struct ArcColor: Sendable, Equatable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double
    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }
}

public struct ArcTheme: Sendable, Equatable {
    /// The theme's mid tone: the one colour to use if only one will do.
    public var primary: ArcColor?
    /// The window background's colours, one or a gradient.
    public var colors: [ArcColor]
    public init(primary: ArcColor? = nil, colors: [ArcColor] = []) { self.primary = primary; self.colors = colors }
}

public struct ArcTab: Sendable, Equatable {
    public var id: String
    /// The title the page had.
    public var pageTitle: String
    /// The name typed in Arc, when the tab was renamed.
    public var customTitle: String?
    public var url: URL
    public var lastActive: Date?

    public init(id: String, pageTitle: String, customTitle: String? = nil, url: URL, lastActive: Date? = nil) {
        self.id = id; self.pageTitle = pageTitle; self.customTitle = customTitle; self.url = url; self.lastActive = lastActive
    }

    /// What Arc showed in its sidebar.
    public var title: String {
        if let customTitle { return customTitle }
        return pageTitle.isEmpty ? (url.host ?? url.absoluteString) : pageTitle
    }

    /// False for extension pages, `arc://` pages, files and the like.
    public var isWeb: Bool { httpURL(url.absoluteString) != nil }
}

public struct ArcFolder: Sendable, Equatable {
    public var id: String
    public var name: String
    public var icon: ArcIcon?
    /// A folder Arc fills itself (a GitHub "live folder"). Its tabs are the ones it held when saved.
    public var isLive: Bool
    public var children: [ArcNode]

    public init(id: String, name: String, icon: ArcIcon? = nil, isLive: Bool = false, children: [ArcNode]) {
        self.id = id; self.name = name; self.icon = icon; self.isLive = isLive; self.children = children
    }
}

/// Tabs shown side by side.
public struct ArcSplit: Sendable, Equatable {
    public var id: String
    public var name: String?
    public var isVertical: Bool
    public var tabs: [ArcTab]

    public init(id: String, name: String? = nil, isVertical: Bool = false, tabs: [ArcTab]) {
        self.id = id; self.name = name; self.isVertical = isVertical; self.tabs = tabs
    }
}

public indirect enum ArcNode: Sendable, Equatable {
    case tab(ArcTab)
    case folder(ArcFolder)
    case split(ArcSplit)

    /// Every tab in this node, in sidebar order.
    public var tabs: [ArcTab] {
        switch self {
        case .tab(let t): [t]
        case .folder(let f): f.children.flatMap(\.tabs)
        case .split(let s): s.tabs
        }
    }

    /// This node's folders, itself included.
    public var folderCount: Int {
        if case .folder(let f) = self { return 1 + f.children.reduce(0) { $0 + $1.folderCount } }
        return 0
    }
}

public struct ArcSpace: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var icon: ArcIcon?
    public var theme: ArcTheme?
    public var profile: ArcProfileRef
    /// Above the divider.
    public var pinned: [ArcNode]
    /// Below the divider ("Today").
    public var unpinned: [ArcNode]

    public init(id: String, name: String, icon: ArcIcon? = nil, theme: ArcTheme? = nil, profile: ArcProfileRef = .standard,
                pinned: [ArcNode] = [], unpinned: [ArcNode] = []) {
        self.id = id; self.name = name; self.icon = icon; self.theme = theme; self.profile = profile
        self.pinned = pinned; self.unpinned = unpinned
    }
}

/// The icons at the top of the sidebar. Arc keeps one row per profile.
public struct ArcFavourites: Sendable, Equatable {
    public var profile: ArcProfileRef
    public var items: [ArcNode]
    public init(profile: ArcProfileRef, items: [ArcNode]) { self.profile = profile; self.items = items }
}

public struct ArcSidebar: Sendable, Equatable {
    public var spaces: [ArcSpace] = []
    /// The default profile first. Profiles with no favourites are left out.
    public var favourites: [ArcFavourites] = []
    /// Sidebar items that aren't tabs or folders (easels, Arc documents…), counted by Arc's name for them.
    public var unsupported: [String: Int] = [:]
    /// Tabs with no address.
    public var tabsWithoutAddress = 0
    /// Entries a folder or space lists that aren't in the file.
    public var missingItems = 0

    public init() {}

    public var favouriteTabs: [ArcTab] { favourites.flatMap { $0.items.flatMap(\.tabs) } }
    public var pinnedTabs: [ArcTab] { spaces.flatMap { $0.pinned.flatMap(\.tabs) } }
    public var unpinnedTabs: [ArcTab] { spaces.flatMap { $0.unpinned.flatMap(\.tabs) } }
    public var folderCount: Int {
        spaces.reduce(0) { $0 + ($1.pinned + $1.unpinned).reduce(0) { $0 + $1.folderCount } }
    }
}

// MARK: - Parsing

/// Reads Arc's sidebar document. Swift writes its dictionaries as lists that alternate key and value
/// (`[id, object, id, object]`), items form a tree through `childrenIds`, and each space names the two
/// containers (pinned and unpinned) that are the roots of its part of the tree.
public enum ArcSidebarParser {
    static let maxDepth = 32

    public static func parse(_ data: Data) throws(ImportFailure) -> ArcSidebar {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Failures.unreadable(.arc, "sidebar")
        }
        let sidebar = json["sidebar"] as? [String: Any]
        let sync = json["sidebarSyncState"] as? [String: Any]
        let containers = (sidebar?["containers"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
        guard sidebar != nil || sync != nil else { throw Failures.unreadable(.arc, "sidebar") }

        var itemObjects = containers.flatMap { objects($0["items"]) }
        var spaceObjects = containers.flatMap { objects($0["spaces"]) }
        var topApps = containers.compactMap { $0["topAppsContainerIDs"] as? [Any] }.flatMap { $0 }
        let syncContainer = unwrap(sync?["container"] as? [String: Any])
        // The copy kept for syncing, for a file whose own lists are empty.
        if itemObjects.isEmpty { itemObjects = objects(sync?["items"]) }
        if topApps.isEmpty { topApps = syncContainer?["topAppsContainerIDs"] as? [Any] ?? [] }
        if spaceObjects.isEmpty {
            spaceObjects = objects(sync?["spaceModels"])
            // That copy is unordered; the order is listed beside it.
            if let order = syncContainer?["orderedSpaceIDs"] as? [String] {
                let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
                spaceObjects.sort { (rank[$0["id"] as? String ?? ""] ?? .max) < (rank[$1["id"] as? String ?? ""] ?? .max) }
            }
        }
        if containers.isEmpty, itemObjects.isEmpty, spaceObjects.isEmpty { throw Failures.unreadable(.arc, "sidebar") }

        var tree = Tree()
        var order: [String] = []
        for item in itemObjects {
            guard let id = item["id"] as? String else { continue }
            if tree.items[id] == nil { order.append(id) }
            tree.items[id] = item
        }

        var out = ArcSidebar()
        var seenSpaces = Set<String>()
        for space in spaceObjects {
            guard let id = space["id"] as? String, seenSpaces.insert(id).inserted else { continue }
            let roots = containerIDs(space)
            let info = space["customInfo"] as? [String: Any]
            let title = (space["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            out.spaces.append(ArcSpace(
                id: id,
                name: title.isEmpty ? "Space \(out.spaces.count + 1)" : title,
                icon: icon(info), theme: theme(info),
                profile: profile(space["profile"]),
                pinned: roots.pinned.map { tree.children(of: $0) } ?? [],
                unpinned: roots.unpinned.map { tree.children(of: $0) } ?? []))
        }

        var rows: [(profile: ArcProfileRef, id: String)] = []
        var pendingKey: ArcProfileRef?
        for entry in topApps {
            if let id = entry as? String {
                rows.append((pendingKey ?? .standard, id))
                pendingKey = nil
            } else {
                pendingKey = profile(entry)
            }
        }
        // Older files name a single container, and some name none: the containers say what they are.
        if let single = syncContainer?["topAppsContainerID"] as? String, !rows.contains(where: { $0.id == single }),
           !rows.contains(where: { $0.profile == .standard }) {
            rows.append((.standard, single))
        }
        if rows.isEmpty {
            for id in order {
                guard let type = containerType(tree.items[id]), let top = type["topApps"] as? [String: Any] else { continue }
                rows.append((profile(top["_0"]), id))
            }
        }
        rows.sort { a, b in
            if (a.profile == .standard) != (b.profile == .standard) { return a.profile == .standard }
            return a.profile.folderName.localizedStandardCompare(b.profile.folderName) == .orderedAscending
        }
        for row in rows {
            let items = tree.children(of: row.id)
            guard !items.isEmpty else { continue }
            if let i = out.favourites.firstIndex(where: { $0.profile == row.profile }) {
                out.favourites[i].items += items
            } else {
                out.favourites.append(ArcFavourites(profile: row.profile, items: items))
            }
        }

        out.unsupported = tree.unsupported
        out.tabsWithoutAddress = tree.tabsWithoutAddress
        out.missingItems = tree.missing
        return out
    }

    /// The item tree. Each item is visited once, so a damaged file with loops can't recurse for ever.
    private struct Tree {
        var items: [String: [String: Any]] = [:]
        var visited = Set<String>()
        var unsupported: [String: Int] = [:]
        var tabsWithoutAddress = 0
        var missing = 0

        mutating func children(of id: String, depth: Int = 0) -> [ArcNode] {
            guard let item = items[id] else { missing += 1; return [] }
            var out: [ArcNode] = []
            for child in (item["childrenIds"] as? [String]) ?? [] { out += nodes(child, depth: depth + 1) }
            return out
        }

        mutating func nodes(_ id: String, depth: Int) -> [ArcNode] {
            guard depth <= ArcSidebarParser.maxDepth, visited.insert(id).inserted else { return [] }
            guard let item = items[id] else { missing += 1; return [] }
            let data = item["data"] as? [String: Any] ?? [:]
            let title = (item["title"] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }

            if let tab = data["tab"] as? [String: Any] {
                var out: [ArcNode] = []
                if let address = tab["savedURL"] as? String, let url = URL(string: address), url.scheme != nil {
                    out.append(.tab(ArcTab(id: id, pageTitle: tab["savedTitle"] as? String ?? "", customTitle: title, url: url,
                                           lastActive: ArcSidebarParser.date(tab["timeLastActiveAt"]))))
                } else {
                    tabsWithoutAddress += 1
                }
                return out + children(of: id, depth: depth)
            }
            if let list = data["list"] as? [String: Any] {
                return [.folder(ArcFolder(id: id, name: title ?? "Folder",
                                          icon: ArcSidebarParser.icon(list["customInfo"] as? [String: Any]),
                                          isLive: list["automaticLiveFolderData"] != nil,
                                          children: children(of: id, depth: depth)))]
            }
            if let split = data["splitView"] as? [String: Any] {
                let inner = children(of: id, depth: depth)
                let tabs = inner.flatMap(\.tabs)
                guard tabs.count > 1 else { return inner }
                return [.split(ArcSplit(id: id, name: title,
                                        isVertical: (split["layoutOrientation"] as? String) == "vertical", tabs: tabs))]
            }
            if data["itemContainer"] == nil { unsupported[data.keys.sorted().first ?? "unknown", default: 0] += 1 }
            return children(of: id, depth: depth)
        }
    }

    // MARK: Pieces

    /// The objects in a list that alternates ids and objects (or is just objects). Sync wraps each in `value`.
    private static func objects(_ value: Any?) -> [[String: Any]] {
        ((value as? [Any]) ?? []).compactMap { unwrap($0 as? [String: Any]) }
    }

    private static func unwrap(_ object: [String: Any]?) -> [String: Any]? {
        (object?["value"] as? [String: Any]) ?? object
    }

    /// `["pinned", id, "unpinned", id]`, in either order; newer files write the keys as `{"pinned": {}}`.
    private static func containerIDs(_ space: [String: Any]) -> (pinned: String?, unpinned: String?) {
        var pinned: String?, unpinned: String?
        for list in [space["containerIDs"], space["newContainerIDs"]] {
            var key: String?
            for entry in (list as? [Any]) ?? [] {
                if let marker = (entry as? [String: Any])?.keys.first {
                    key = marker
                } else if let text = entry as? String {
                    if text == "pinned" || text == "unpinned" { key = text; continue }
                    if key == "pinned", pinned == nil { pinned = text }
                    if key == "unpinned", unpinned == nil { unpinned = text }
                    key = nil
                }
            }
        }
        return (pinned, unpinned)
    }

    private static func containerType(_ item: [String: Any]?) -> [String: Any]? {
        (((item?["data"] as? [String: Any])?["itemContainer"]) as? [String: Any])?["containerType"] as? [String: Any]
    }

    /// `{"default": true}` or `{"custom": {"_0": {"directoryBasename": "Profile 1"}}}`.
    static func profile(_ value: Any?) -> ArcProfileRef {
        guard let custom = (value as? [String: Any])?["custom"] as? [String: Any],
              let inner = custom["_0"] as? [String: Any],
              let directory = inner["directoryBasename"] as? String, !directory.isEmpty, directory != "Default" else { return .standard }
        return .custom(directory: directory)
    }

    static func icon(_ customInfo: [String: Any]?) -> ArcIcon? {
        guard let type = customInfo?["iconType"] as? [String: Any] else { return nil }
        if let emoji = type["emoji_v2"] as? String, !emoji.isEmpty { return .emoji(emoji) }
        if let code = type["emoji"] as? Int, let scalar = UnicodeScalar(code) { return .emoji(String(scalar)) }
        if let name = type["icon"] as? String, !name.isEmpty { return .named(name) }
        return nil
    }

    private static func color(_ value: Any?) -> ArcColor? {
        guard let c = value as? [String: Any], let r = c["red"] as? NSNumber, let g = c["green"] as? NSNumber,
              let b = c["blue"] as? NSNumber else { return nil }
        func clamp(_ n: Double) -> Double { n.isFinite ? min(max(n, 0), 1) : 0 }
        return ArcColor(red: clamp(r.doubleValue), green: clamp(g.doubleValue), blue: clamp(b.doubleValue),
                        alpha: clamp((c["alpha"] as? NSNumber)?.doubleValue ?? 1))
    }

    static func theme(_ customInfo: [String: Any]?) -> ArcTheme? {
        guard let window = customInfo?["windowTheme"] as? [String: Any] else { return nil }
        let primary = color((window["primaryColorPalette"] as? [String: Any])?["midTone"])
        let colors = backgroundColors(window["background"], depth: 0)
        if primary == nil, colors.isEmpty { return nil }
        return ArcTheme(primary: primary, colors: colors)
    }

    /// The first `baseColors` list (or single `color`) under the background, taking light before dark.
    private static func backgroundColors(_ value: Any?, depth: Int) -> [ArcColor] {
        guard depth < 12, let object = value as? [String: Any] else { return [] }
        if let list = object["baseColors"] as? [Any] { return list.compactMap(color) }
        if let single = color(object["color"]) { return [single] }
        for key in object.keys.sorted(by: { ($0 == "light" ? "" : $0) < ($1 == "light" ? "" : $1) }) where key != "overlayColors" {
            let found = backgroundColors(object[key], depth: depth + 1)
            if !found.isEmpty { return found }
        }
        return []
    }

    /// Arc writes dates as seconds since 2001.
    static func date(_ value: Any?) -> Date? {
        guard let seconds = (value as? NSNumber)?.doubleValue, seconds > 0 else { return nil }
        return Date(timeIntervalSinceReferenceDate: seconds)
    }
}
