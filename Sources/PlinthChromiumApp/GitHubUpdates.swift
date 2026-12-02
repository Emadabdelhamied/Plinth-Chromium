import AppKit
import Foundation

/// "Check for Updates…" in a build without Sparkle (one not made by release.sh): asks GitHub for the
/// latest release of Lintel's repository and says whether it is newer than this copy, offering the disk
/// image for this Mac's processor. Release builds keep Sparkle, which reads the same releases' feeds and
/// also installs the update.
enum GitHubUpdates {
    /// The repository whose releases hold Lintel's disk images (release.sh's RELEASES_REPO).
    static let repository = "Emadabdelhamied/Plinth-Chromium"

    struct Release: Equatable, Sendable {
        var version: String
        /// The release's page on GitHub.
        var page: URL
        /// The disk image for this Mac's processor, when the release has one.
        var disk: URL?
    }

    enum Outcome: Equatable, Sendable {
        case upToDate(version: String)
        case available(Release)
        case noReleases
        case failed(String)
    }

    /// This build's processor, as release.sh names it.
    static var currentArch: String {
        #if arch(x86_64)
        "x86_64"
        #else
        "arm64"
        #endif
    }

    /// The release in a `GET /repos/{repo}/releases/latest` response. Intel's disk image ends in
    /// "-Intel.dmg"; Apple silicon's is the other one.
    static func release(from data: Data, arch: String) -> Release? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = object["tag_name"] as? String,
              let page = (object["html_url"] as? String).flatMap(URL.init(string:)) else { return nil }
        let assets = (object["assets"] as? [[String: Any]] ?? []).compactMap { asset -> (name: String, url: URL)? in
            guard let name = asset["name"] as? String, name.lowercased().hasSuffix(".dmg"),
                  let url = (asset["browser_download_url"] as? String).flatMap(URL.init(string:)) else { return nil }
            return (name, url)
        }
        let intel = { (name: String) in name.lowercased().hasSuffix("-intel.dmg") }
        let disk = assets.first { arch == "x86_64" ? intel($0.name) : !intel($0.name) }?.url
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, page: page, disk: disk)
    }

    /// Whether `candidate` is a later version than `current`, comparing the numbers one by one
    /// ("0.10.0" is later than "0.9.1"). A leading "v" is ignored; missing numbers count as 0.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        func numbers(_ v: String) -> [Int] {
            let trimmed = v.hasPrefix("v") ? String(v.dropFirst()) : v
            return trimmed.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let a = numbers(candidate), b = numbers(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Asks GitHub. `api` is GitHub's API address (tests point it elsewhere).
    static func check(currentVersion: String, arch: String = currentArch, api: URL = URL(string: "https://api.github.com")!,
                      session: URLSession = .shared) async -> Outcome {
        var request = URLRequest(url: api.appending(path: "repos/\(repository)/releases/latest"))
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 404 { return .noReleases }
            guard status == 200, let latest = release(from: data, arch: arch) else {
                return .failed("GitHub answered with an error (HTTP \(status)).")
            }
            return isNewer(latest.version, than: currentVersion) ? .available(latest) : .upToDate(version: currentVersion)
        } catch {
            return .failed("Lintel couldn't reach GitHub. Check the internet connection and try again.")
        }
    }

    /// This copy's version (CFBundleShortVersionString).
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Checks and says what it found in an alert, offering the download when there is a newer release.
    @MainActor static func checkAndShow() {
        let version = currentVersion
        Task { @MainActor in
            let outcome = await check(currentVersion: version)
            let alert = NSAlert()
            switch outcome {
            case .upToDate(let version):
                alert.messageText = "Lintel is up to date"
                alert.informativeText = "You have version \(version), the newest on GitHub."
            case .available(let release):
                alert.messageText = "Lintel \(release.version) is available"
                alert.informativeText = "You have version \(version). Download the new one from GitHub, open it and drag Lintel to Applications."
                alert.addButton(withTitle: release.disk == nil ? "View Release" : "Download")
                if release.disk != nil { alert.addButton(withTitle: "View Release") }
                alert.addButton(withTitle: "Not Now")
                switch alert.runModal() {
                case .alertFirstButtonReturn: NSWorkspace.shared.open(release.disk ?? release.page)
                case .alertSecondButtonReturn where release.disk != nil: NSWorkspace.shared.open(release.page)
                default: break
                }
                return
            case .noReleases:
                alert.messageText = "No releases yet"
                alert.informativeText = "Lintel's GitHub repository has no releases to update to yet."
            case .failed(let reason):
                alert.alertStyle = .warning
                alert.messageText = "Couldn't check for updates"
                alert.informativeText = reason
            }
            alert.runModal()
        }
    }
}
