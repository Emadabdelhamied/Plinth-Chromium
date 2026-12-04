import Foundation

/// The built-in ad and tracker blocker: uBlock Origin Lite, shipped inside the app (Scripts/fetch-ublock.sh,
/// copied in by bundle.sh) and loaded as an unpacked extension at launch, on by default. It blocks with
/// Chromium's own declarativeNetRequest rules, so nothing about the pages you visit leaves the Mac.
///
/// Chromium reads `--load-extension` only at launch, so turning it on in a run that started without it
/// takes effect at the next launch. Turning it off stops it at once (and it isn't loaded next time).
enum BuiltInBlocker {
    /// Fixed by the key fetch-ublock.sh adds to its manifest, so it is the same wherever the app is.
    static let extensionID = "oibdldjnnfjjlkhjnmaaabfdcgokcanh"

    /// Set at launch: the blocker was handed to Chromium this run.
    nonisolated(unsafe) static var loadedThisRun = false

    /// The copy inside the app. nil in a build without it (a bare `swift build`).
    static func folder(in resources: URL? = Bundle.main.resourceURL) -> URL? {
        guard let folder = resources?.appendingPathComponent("ublock", isDirectory: true),
              FileManager.default.fileExists(atPath: folder.appendingPathComponent("manifest.json").path) else { return nil }
        return folder
    }

    /// The unpacked extensions to load at launch: the developer's own (`PLINTH_LOAD_EXTENSION`), and
    /// the blocker when it is on and in the app.
    static func extensionsToLoad(developer: String?, blockAds: Bool, blocker: URL?) -> [String] {
        var paths = developer.map { $0.split(separator: ",").map(String.init) } ?? []
        if blockAds, let blocker { paths.append(blocker.path) }
        return paths
    }
}

extension ChromiumApp {
    /// The switch in Settings → Privacy & Security.
    func setBlockAds(_ on: Bool) {
        prefs.update { $0.blockAds = on }
        // Loaded this run: turn it on or off in every profile now. Otherwise it starts at the next launch.
        guard BuiltInBlocker.loadedThisRun else { return }
        extensions.setEnabledInEveryProfile(BuiltInBlocker.extensionID, on)
    }

    /// What Settings says under the switch, if anything.
    var blockerNote: String? {
        guard prefs.value.blockAds else { return nil }
        if BuiltInBlocker.folder() == nil { return "This build of Lintel doesn't include the blocker. Build it with Scripts/bundle.sh." }
        if !BuiltInBlocker.loadedThisRun { return "Blocking starts the next time Lintel opens." }
        return nil
    }
}
