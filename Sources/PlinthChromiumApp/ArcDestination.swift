import Foundation
import PlinthBrowserImport
import PlinthModel
import PlinthStore

// Where Arc's sidebar goes in Plinth. `ArcSidebarImport` walks the sidebar and asks an
// `ArcDestination` to place each thing; `SpacesArcDestination` (Spaces/SpacesArcDestination.swift)
// gives each Arc space a Plinth space.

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
    /// Called once per Arc space, in sidebar order, before anything is imported. The space carries its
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

        // Every space exists first: favourites belong to the spaces of their profile.
        for space in sidebar.spaces {
            destination.createSpace(space)
            report.spaces += 1
        }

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
