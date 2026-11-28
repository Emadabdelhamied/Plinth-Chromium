import Foundation

/// Chromium's own list of a profile's extensions (`chrome.developerPrivate.getExtensionsInfo`), turned
/// into what Plinth shows. It is live: an install, a change or a removal appears at once, before Chromium
/// has written its preferences. Names, state and permissions come from it; the popup, icon and action
/// come from each extension's manifest on disk.
public enum ExtensionCatalog {
    /// The extensions in `live`, sorted by name. nil when `live` isn't a list at all, so a failed call is
    /// never mistaken for "nothing installed".
    public static func items(live: Any?, disk: [InstalledExtension], profile: URL,
                             fileManager: FileManager = .default) -> [InstalledExtension]? {
        guard let list = live as? [Any] else { return nil }
        let onDisk = Dictionary(disk.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var found: [InstalledExtension] = []
        for case let entry as [String: Any] in list {
            guard let id = entry["id"] as? String, InstalledExtension.isID(id), let name = entry["name"] as? String,
                  (entry["type"] as? String ?? "EXTENSION") == "EXTENSION" else { continue }
            let location = entry["location"] as? String ?? ""
            let version = entry["version"] as? String ?? ""
            let known = onDisk[id]
            let unpackedPath = (entry["path"] as? String).flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
            // A just-updated extension has a new folder that Chromium's preferences don't name yet.
            let directory = unpackedPath
                ?? (known?.version == version ? known?.directory : nil)
                ?? versionDirectory(id: id, version: version, profile: profile, fileManager: fileManager)
                ?? known?.directory
                ?? profile.appendingPathComponent("Extensions/\(id)", isDirectory: true)
            var item = InstalledExtension(id: id, name: name, version: version,
                                          isEnabled: (entry["state"] as? String) == "ENABLED", directory: directory)
            if let manifest = Manifest.load(from: directory) {
                item.apply(manifest)
            } else if let known {
                item = known
                item.name = name
                item.version = version
                item.isEnabled = (entry["state"] as? String) == "ENABLED"
            }
            if let page = entry["optionsPage"] as? [String: Any], let url = (page["url"] as? String).flatMap(URL.init(string:)),
               url.scheme == "chrome-extension", url.host == id {
                item.optionsURL = url
            }
            if let text = entry["description"] as? String, !text.isEmpty { item.summary = text }
            item.canModify = (entry["userMayModify"] as? Bool ?? true) && !(entry["mustRemainInstalled"] as? Bool ?? false)
            item.permissions = permissionLines(entry["permissions"])
            item.webStoreURL = (entry["webStoreUrl"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
            item.isUnpacked = location == "UNPACKED"
            found.append(item)
        }
        return found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// `<profile>/Extensions/<id>/<version>_<n>`, where Chromium unpacks a store install.
    static func versionDirectory(id: String, version: String, profile: URL, fileManager: FileManager) -> URL? {
        let parent = profile.appendingPathComponent("Extensions/\(id)", isDirectory: true)
        let names = (try? fileManager.contentsOfDirectory(atPath: parent.path)) ?? []
        let matches = names.filter { $0 == version || $0.hasPrefix(version + "_") }
        guard let name = matches.max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) else { return nil }
        return parent.appendingPathComponent(name, isDirectory: true)
    }

    /// What an extension may do, one plain line each: Chromium's warnings, then the sites it can reach.
    public static func permissionLines(_ value: Any?) -> [String] {
        guard let permissions = value as? [String: Any] else { return [] }
        var lines: [String] = []
        for case let permission as [String: Any] in permissions["simplePermissions"] as? [Any] ?? [] {
            guard let message = permission["message"] as? String, !message.isEmpty else { continue }
            let more = (permission["submessages"] as? [Any] ?? []).compactMap { $0 as? String }
            lines.append(more.isEmpty ? message : "\(message): \(more.joined(separator: ", "))")
        }
        guard let access = permissions["runtimeHostPermissions"] as? [String: Any] else { return lines }
        let hosts = (access["hosts"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        guard !hosts.isEmpty else { return lines }
        if (access["hostAccess"] as? String) == "ON_CLICK" {
            lines.append("Reads and changes a site only when you click it")
        } else if access["hasAllHosts"] as? Bool == true {
            lines.append("Read and change your data on all websites")
        } else {
            let sites = hosts.filter { $0["granted"] as? Bool ?? true }.compactMap { ($0["host"] as? String).map(siteName) }
            let unique = sites.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            if !unique.isEmpty {
                let shown = unique.prefix(4).joined(separator: ", ")
                let rest = unique.count > 4 ? " and \(unique.count - 4) more" : ""
                lines.append("Read and change your data on \(shown)\(rest)")
            }
        }
        return lines
    }

    /// "https://*.example.com/*" as "example.com".
    static func siteName(_ pattern: String) -> String {
        var text = pattern
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        if let slash = text.firstIndex(of: "/") { text = String(text[..<slash]) }
        if text.hasPrefix("*.") { text.removeFirst(2) }
        return text.isEmpty ? pattern : text
    }
}
