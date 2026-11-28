import Foundation
import PlinthBrowserImport
import PlinthModel
import PlinthStore

// Where Arc's sidebar goes in Plinth. `ArcSidebarImport` walks the sidebar and asks an
// `ArcDestination` to place each thing; `SingleSpaceArcDestination` places it all on the one bar
// Plinth has today. A destination with spaces of its own replaces only that class.

/// What a destination did with a tab.
enum ArcPlacement: Equatable {
    case added
    /// Put on the shelf instead of the bar.
    case shelved
    case alreadyThere
    /// No room for it as a pin: it is bookmarked instead.
    case noPin
    /// Not a web address (an extension page, say), so Plinth can't keep it.
    case notWeb
}

/// Every method must be safe to call again with the same things: a second import adds nothing twice.
/// `space.id` is Arc's own and stays the same between imports.
@MainActor
protocol ArcDestination: AnyObject {
    /// Called once per Arc space, in sidebar order, before anything is put in it. The space carries its
    /// name, icon, theme colours and Arc profile.
    func createSpace(_ space: ArcSpace)
    /// One of the icons at the top of Arc's sidebar. Arc keeps a row of them per profile.
    func addFavourite(_ tab: ArcTab, profile: ArcProfileRef) -> ArcPlacement
    /// A pinned tab; `folder` is its Arc folder path, outermost first (empty outside folders).
    func addPin(_ tab: ArcTab, in space: ArcSpace, folder: [String]) -> ArcPlacement
    /// A tab from below the divider.
    func openTab(_ tab: ArcTab, in space: ArcSpace) -> ArcPlacement
    /// Where a tab that couldn't be a pin goes, in bookmark folders that mirror Arc.
    func addBookmark(_ tab: ArcTab, path: [String]) -> ArcPlacement
}

struct ArcSidebarReport: Equatable {
    var spaces = 0
    var favouritePins = 0
    var pins = 0
    var pinFolders = 0
    var openTabs = 0
    var shelved = 0
    var bookmarked = 0
    var alreadyThere = 0
    var notWeb = 0
    var splitViews = 0

    var addedAnything: Bool { favouritePins + pins + openTabs + shelved + bookmarked > 0 }
}

@MainActor
enum ArcSidebarImport {
    static let favouritesFolder = "Favourites"

    /// `pins`: favourites and pinned tabs. `tabs`: the tabs below the divider.
    static func run(_ sidebar: ArcSidebar, profileName: (ArcProfileRef) -> String, pins: Bool, tabs: Bool,
                    into destination: ArcDestination) -> ArcSidebarReport {
        var report = ArcSidebarReport()
        guard pins || tabs else { return report }

        func count(_ placement: ArcPlacement, added: WritableKeyPath<ArcSidebarReport, Int>) {
            switch placement {
            case .added: report[keyPath: added] += 1
            case .shelved: report.shelved += 1
            case .alreadyThere: report.alreadyThere += 1
            case .notWeb: report.notWeb += 1
            case .noPin: break
            }
        }

        if pins {
            for row in sidebar.favourites {
                for node in row.items {
                    if case .split = node { report.splitViews += 1 }
                    for tab in node.tabs {
                        let placement = destination.addFavourite(tab, profile: row.profile)
                        if placement == .noPin {
                            var path = [favouritesFolder]
                            if sidebar.favourites.count > 1 { path.append(profileName(row.profile)) }
                            count(destination.addBookmark(tab, path: path), added: \.bookmarked)
                        } else {
                            count(placement, added: \.favouritePins)
                        }
                    }
                }
            }
        }

        // Two spaces may share a name; their bookmark folders must not merge.
        var taken: [String: Int] = [:]
        for space in sidebar.spaces {
            destination.createSpace(space)
            report.spaces += 1
            taken[space.name, default: 0] += 1
            let spaceFolder = taken[space.name] == 1 ? space.name : "\(space.name) \(taken[space.name]!)"
            var folders = Set<[String]>()

            func pin(_ nodes: [ArcNode], _ folder: [String]) {
                for node in nodes {
                    switch node {
                    case .folder(let f):
                        pin(f.children, folder + [f.name])
                    case .split(let split):
                        report.splitViews += 1
                        pin(split.tabs.map(ArcNode.tab), folder)
                    case .tab(let tab):
                        let placement = destination.addPin(tab, in: space, folder: folder)
                        if placement == .noPin {
                            count(destination.addBookmark(tab, path: [spaceFolder] + folder), added: \.bookmarked)
                        } else {
                            if placement == .added, !folder.isEmpty { folders.insert(folder) }
                            count(placement, added: \.pins)
                        }
                    }
                }
            }
            if pins { pin(space.pinned, []) }
            report.pinFolders += folders.count

            if tabs {
                for node in space.unpinned {
                    if case .split = node { report.splitViews += 1 }
                    for tab in node.tabs { count(destination.openTab(tab, in: space), added: \.openTabs) }
                }
            }
        }
        return report
    }
}

/// Everything on the one bar: favourites and pinned tabs become pins (Arc folders become pin folders,
/// nested ones named "Outer / Inner"), the tabs below the divider are opened without loading, and what
/// can't be a pin is bookmarked.
@MainActor
final class SingleSpaceArcDestination: ArcDestination {
    /// More pins than this stop being quick to use, and more open tabs than this crowd the bar.
    static let pinLimit = 60
    static let openLimit = 40

    private let store: BrowserStore
    private let bookmarks: BookmarkStore
    private let window: WindowID
    private var opened = 0
    /// Which space each pin folder name stands for, so two spaces' "Reading" folders stay apart.
    private var folderOwners: [String: String] = [:]

    init(store: BrowserStore, bookmarks: BookmarkStore, window: WindowID) {
        self.store = store; self.bookmarks = bookmarks; self.window = window
    }

    func createSpace(_ space: ArcSpace) {}

    func addFavourite(_ tab: ArcTab, profile: ArcProfileRef) -> ArcPlacement {
        pin(tab, folder: nil)
    }

    func addPin(_ tab: ArcTab, in space: ArcSpace, folder: [String]) -> ArcPlacement {
        guard !folder.isEmpty else { return pin(tab, folder: nil) }
        var name = BrowserStore.importedFolderName(folder.joined(separator: " / "))
        if let wanted = name, let owner = folderOwners[wanted], owner != space.id {
            name = BrowserStore.importedFolderName("\(space.name) · \(wanted)")
        }
        if let name, folderOwners[name] == nil { folderOwners[name] = space.id }
        return pin(tab, folder: name)
    }

    private func pin(_ tab: ArcTab, folder: String?) -> ArcPlacement {
        guard tab.isWeb else { return .notWeb }
        if store.pins.count >= Self.pinLimit {
            return store.pins.contains { $0.homeURL == tab.url || $0.page.url == tab.url } ? .alreadyThere : .noPin
        }
        switch store.importPin(Self.page(tab), folderNamed: folder) {
        case .added: return .added
        case .alreadyPinned: return .alreadyThere
        case .siteTaken: return .noPin
        case .notWeb: return .notWeb
        }
    }

    func openTab(_ tab: ArcTab, in space: ArcSpace) -> ArcPlacement {
        guard tab.isWeb else { return .notWeb }
        if opened >= Self.openLimit {
            return store.importBookmarks([(title: tab.title, url: tab.url)]) > 0 ? .shelved : .alreadyThere
        }
        switch store.importOpenPage(Self.page(tab), into: window) {
        case .added:
            opened += 1
            return .added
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

    private static func page(_ tab: ArcTab) -> ImportedPage {
        ImportedPage(url: tab.url, title: tab.pageTitle, customName: tab.customTitle)
    }
}
