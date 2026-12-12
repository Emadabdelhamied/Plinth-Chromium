import Foundation

/// Decides which imported cookies may be stored. An import must never sign anyone out: it doesn't
/// overwrite a cookie the profile already has, and it never brings over Google account cookies,
/// which Google ties to the browser that got them and treats a copy of as stolen.
public enum CookiePlan {
    /// Name, host and path only, never a value. The host has no leading dot and is lower case.
    public struct Key: Hashable, Sendable {
        public var host: String
        public var name: String
        public var path: String

        public init(host: String, name: String, path: String) {
            self.host = Self.normalised(host)
            self.name = name
            self.path = path
        }

        init(_ cookie: ImportedCookie) { self.init(host: cookie.host, name: cookie.name, path: cookie.path) }

        private static func normalised(_ host: String) -> String {
            let lower = host.lowercased()
            return lower.hasPrefix(".") ? String(lower.dropFirst()) : lower
        }
    }

    public struct Result: Equatable, Sendable {
        public var toStore: [ImportedCookie] = []
        /// Skipped because the profile already has that cookie.
        public var leftAlone = 0
        /// Skipped because they belong to a Google account.
        public var google = 0
    }

    /// Second-level labels under a country code, as in google.co.uk and google.com.au.
    private static let secondLevel: Set<String> = ["co", "com", "org", "net", "gov", "edu", "ac", "or", "ne", "go"]
    private static let otherGoogleHosts = ["youtube.com", "googleusercontent.com", "gmail.com"]

    public static func isGoogleAccountHost(_ host: String) -> Bool {
        var labels = host.lowercased().split(separator: ".", omittingEmptySubsequences: true).map(String.init)
        guard !labels.isEmpty else { return false }
        let joined = labels.joined(separator: ".")
        for domain in otherGoogleHosts where joined == domain || joined.hasSuffix("." + domain) { return true }
        // google.<tld> or google.<co|com|...>.<tld>, with any subdomain in front.
        while labels.count >= 2 {
            if labels[0] == "google" {
                let rest = labels.dropFirst()
                return rest.count == 1 || (rest.count == 2 && secondLevel.contains(rest[rest.startIndex]))
            }
            labels.removeFirst()
        }
        return false
    }

    public static func make(_ cookies: [ImportedCookie], existing: Set<Key>) -> Result {
        var result = Result()
        for cookie in cookies {
            if isGoogleAccountHost(cookie.host) { result.google += 1 }
            else if existing.contains(Key(cookie)) { result.leftAlone += 1 }
            else { result.toStore.append(cookie) }
        }
        return result
    }
}
