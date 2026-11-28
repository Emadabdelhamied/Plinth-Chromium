import Foundation
import PlinthRules

/// An extension someone added to Arc from the Chrome Web Store. Plinth can't copy it over (Chromium
/// guards what it has installed), but it can offer its store page.
public struct ArcExtension: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var isEnabled: Bool

    public init(id: String, name: String, isEnabled: Bool = true) {
        self.id = id; self.name = name; self.isEnabled = isEnabled
    }

    public var storeURL: URL { URL(string: "https://chromewebstore.google.com/detail/\(id)")! }
}

/// The search engine a profile uses.
public struct ArcSearchEngine: Sendable, Equatable {
    public var name: String
    /// The same engine as Plinth writes it.
    public var engine: SearchEngine
    public init(name: String, engine: SearchEngine) { self.name = name; self.engine = engine }
}

/// Reads a Chromium profile's `Preferences` and `Secure Preferences`.
enum ArcSettingsReader {
    /// Chromium's "component" install locations: parts of the browser itself.
    static let builtInLocations: Set<Int> = [5, 10]

    private static func json(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        // Some manifests start with a byte order mark.
        let text = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
        return (try? JSONSerialization.jsonObject(with: Data(text))) as? [String: Any]
    }

    private static func dig(_ object: [String: Any]?, _ keys: String...) -> [String: Any]? {
        var current = object
        for key in keys { current = current?[key] as? [String: Any] }
        return current
    }

    static func extensions(profile: URL) -> [ArcExtension] {
        var settings: [String: [String: Any]] = [:]
        for file in ["Preferences", "Secure Preferences"] {
            for case let (id, entry as [String: Any]) in dig(json(profile.appendingPathComponent(file)), "extensions", "settings") ?? [:] {
                settings[id, default: [:]].merge(entry) { _, new in new }
            }
        }
        var out: [ArcExtension] = []
        for (id, entry) in settings {
            guard id.count == 32, id.allSatisfy({ ("a"..."p").contains($0) }), entry["from_webstore"] as? Bool == true,
                  !builtInLocations.contains(entry["location"] as? Int ?? 0) else { continue }
            let folder = (entry["path"] as? String).map {
                $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : profile.appendingPathComponent("Extensions/\($0)", isDirectory: true)
            }
            guard let manifest = (entry["manifest"] as? [String: Any]) ?? folder.flatMap({ json($0.appendingPathComponent("manifest.json")) }),
                  manifest["theme"] == nil, manifest["app"] == nil else { continue }
            var name = manifest["name"] as? String ?? id
            if name.hasPrefix("__MSG_"), name.hasSuffix("__") {
                let key = name.dropFirst(6).dropLast(2).lowercased()
                let locale = manifest["default_locale"] as? String ?? "en"
                let messages = folder.flatMap { json($0.appendingPathComponent("_locales/\(locale)/messages.json")) } ?? [:]
                let found = messages.first { $0.key.lowercased() == key }?.value as? [String: Any]
                name = found?["message"] as? String ?? id
            }
            let disabled: Bool
            if let reasons = entry["disable_reasons"] as? [Any] { disabled = !reasons.isEmpty }
            else if let reasons = entry["disable_reasons"] as? Int { disabled = reasons != 0 }
            else { disabled = entry["state"] as? Int == 0 }
            out.append(ArcExtension(id: id, name: name, isEnabled: !disabled))
        }
        return out.sorted { ($0.name.localizedLowercase, $0.id) < ($1.name.localizedLowercase, $1.id) }
    }

    static func searchEngine(profile: URL) -> ArcSearchEngine? {
        let secure = json(profile.appendingPathComponent("Secure Preferences"))
        let plain = json(profile.appendingPathComponent("Preferences"))
        let data = dig(secure, "default_search_provider_data", "template_url_data")
            ?? dig(plain, "default_search_provider_data", "template_url_data")
            ?? dig(plain, "default_search_provider_data", "mirrored_template_url_data")
        guard let data, let url = data["url"] as? String, let engine = engine(template: url) else { return nil }
        return ArcSearchEngine(name: data["short_name"] as? String ?? engine.kind.displayName, engine: engine)
    }

    /// Chromium's template (`{searchTerms}`, plus placeholders of its own) as a Plinth engine.
    static func engine(template: String) -> SearchEngine? {
        if template.hasPrefix("{google:baseURL}") { return SearchEngine(kind: .google) }
        guard template.contains("{searchTerms}") else { return nil }
        var text = template.replacingOccurrences(of: "{searchTerms}", with: "%s")
        // Parameters whose value Chromium fills in itself mean nothing here.
        text = text.replacingOccurrences(of: #"[^?&=]+=\{[^}]*\}&?"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\{[^}]*\}"#, with: "", options: .regularExpression)
        while text.hasSuffix("&") || text.hasSuffix("?") { text.removeLast() }
        guard let host = URL(string: text.replacingOccurrences(of: "%s", with: "x"))?.host?.lowercased() else { return nil }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        switch bare {
        case "google.com": return SearchEngine(kind: .google)
        case "duckduckgo.com": return SearchEngine(kind: .duckDuckGo)
        case "bing.com": return SearchEngine(kind: .bing)
        case "ecosia.org": return SearchEngine(kind: .ecosia)
        case "search.brave.com": return SearchEngine(kind: .brave)
        default: return SearchEngine.isValid(template: text) ? SearchEngine(kind: .custom, customTemplate: text) : nil
        }
    }
}
