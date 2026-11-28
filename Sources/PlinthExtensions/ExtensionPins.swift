import Foundation

/// Which extensions a Chromium profile keeps in Plinth's toolbar, in their order. Kept in a file inside
/// that profile's folder, so each profile has its own and removing the profile removes it.
public struct ExtensionPins: Codable, Equatable, Sendable {
    public var pinned: [String] = []
    /// Every extension seen installed. nil until the first full list, so extensions that were already
    /// there when pinning arrived aren't all pinned at once.
    public var known: [String]?

    public init(pinned: [String] = [], known: [String]? = nil) {
        self.pinned = pinned
        self.known = known
    }

    public static let fileName = "Plinth Extensions.json"

    public static func load(from profile: URL) -> ExtensionPins {
        guard let data = try? Data(contentsOf: profile.appendingPathComponent(fileName)),
              let pins = try? JSONDecoder().decode(ExtensionPins.self, from: data) else { return ExtensionPins() }
        return pins
    }

    public func save(to profile: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        try? data.write(to: profile.appendingPathComponent(Self.fileName), options: .atomic)
    }

    public func isPinned(_ id: String) -> Bool { pinned.contains(id) }

    public mutating func set(_ id: String, pinned on: Bool) {
        if !on { pinned.removeAll { $0 == id } } else if !pinned.contains(id) { pinned.append(id) }
    }

    /// Brings the pins in line with Chromium's full list of installed extensions (disabled ones
    /// included): a newly installed one goes into the toolbar, so you can see it arrived, and removed
    /// ones are forgotten. Returns the new ones.
    @discardableResult
    public mutating func sync(installed ids: [String]) -> [String] {
        let installed = Set(ids)
        pinned.removeAll { !installed.contains($0) }
        guard let before = known else {
            known = ids.sorted()
            return []
        }
        let new = ids.filter { !before.contains($0) }
        for id in new { set(id, pinned: true) }
        known = ids.sorted()
        return new
    }

    /// The pinned extensions in toolbar order, leaving out any that are off.
    public func toolbar(_ items: [InstalledExtension]) -> [InstalledExtension] {
        pinned.compactMap { id in items.first { $0.id == id && $0.isEnabled } }
    }
}
