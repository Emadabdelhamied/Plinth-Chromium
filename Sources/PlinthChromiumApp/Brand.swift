import AppKit
import CoreText
import SwiftUI

/// Lintel's brand (a fork of Plinth Chromium, keeping Plinth's colours): a doorway of two ink posts
/// under an ink lintel, with a sky (blue to peach) and a rising sun in the opening, on warm paper.
/// Headings are set in Space Grotesk.
enum Brand {
    /// The app's name, wherever it is shown.
    static let name = "Lintel"
    /// Where the app comes from (shown in About and on the share card).
    static let homePage = URL(string: "https://github.com/Emadabdelhamied/Plinth-Chromium")!
    static let homePageText = "github.com/Emadabdelhamied/Plinth-Chromium"

    static let ink = Color(hex: 0x1C1C1A)
    static let paper = Color(hex: 0xF6F1E7)
    static let sand = Color(hex: 0xD9D0BC)
    static let blue = Color(hex: 0x2F5BEA)
    static let peach = Color(hex: 0xFFC9A3)

    /// The sky in the doorway: blue at the top, warming to peach at the horizon.
    static let sky = LinearGradient(colors: [blue, peach], startPoint: .top, endPoint: .bottom)
    /// The same sky laid sideways, for progress lines.
    static let skyAcross = LinearGradient(colors: [blue, Color(hex: 0x8D86D9), peach], startPoint: .leading, endPoint: .trailing)

    static let displayFamily = "Space Grotesk"

    /// The display face at a size and weight; the rounded system face if Space Grotesk isn't loaded.
    static func display(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        if fontLoaded { return .custom(displayFamily, size: size).weight(weight) }
        return .system(size: size, weight: weight, design: .rounded)
    }

    nonisolated(unsafe) private static var fontLoaded = false
    static var isDisplayFontLoaded: Bool { fontLoaded }

    static let resourceBundleName = "PlinthChromium_PlinthChromiumApp.bundle"

    /// The app's own resource bundle (the font). SwiftPM's `Bundle.module` looks beside the .app, not in
    /// Contents/Resources where bundle.sh puts it, and then at the folder it was built in, so a copy built
    /// anywhere else (GitHub Actions) found neither and stopped at launch. This looks in the app, and uses
    /// SwiftPM's lookup only when running straight from the build folder (swift run, tests); in an app
    /// without the bundle it gives nil, and the system face stands in for Space Grotesk.
    static let resources: Bundle? = {
        if let url = resourceBundleURL(in: Bundle.main) { return Bundle(url: url) }
        return Bundle.main.bundleURL.pathExtension == "app" ? nil : Bundle.module
    }()

    /// Where `main` holds the resource bundle: its Resources folder (an app), or beside it.
    static func resourceBundleURL(in main: Bundle, fileManager: FileManager = .default) -> URL? {
        [main.resourceURL, main.bundleURL].compactMap { $0?.appendingPathComponent(resourceBundleName) }
            .first { fileManager.fileExists(atPath: $0.path) }
    }

    /// Registers the bundled Space Grotesk for this process. Called once at launch.
    static func registerFonts() {
        guard !fontLoaded,
              let url = resources?.url(forResource: "SpaceGrotesk-Variable", withExtension: "ttf", subdirectory: "Fonts")
        else { return }
        var error: Unmanaged<CFError>?
        fontLoaded = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
            || NSFont(name: "SpaceGrotesk-Regular", size: 12) != nil || NSFontManager.shared.availableMembers(ofFontFamily: displayFamily) != nil
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

/// The mark's geometry, on the icon's 280-unit grid (y down). One source for the app icon
/// (`AppIconRenderer`), the small marks (`LintelMarkView`) and the welcome guide (`WelcomeMark`).
enum LintelMark {
    static let grid: CGFloat = 280
    /// The lintel: the beam across the top, wider than the doorway.
    static let beam = CGRect(x: 52, y: 72, width: 176, height: 28)
    static let leftPost = CGRect(x: 76, y: 100, width: 24, height: 116)
    static let rightPost = CGRect(x: 180, y: 100, width: 24, height: 116)
    /// The doorway between the posts, where the sky shows.
    static let opening = CGRect(x: 100, y: 100, width: 80, height: 116)
    /// The sun, low in the doorway; the opening clips it, so it is rising.
    static let sun = CGRect(x: 118, y: 184, width: 44, height: 44)
    static let beamCorner: CGFloat = 5
    static let postCorner: CGFloat = 3
    /// The app-icon tile and its corner.
    static let tileCorner: CGFloat = 64

    /// `rect` on a grid drawn `side` points wide.
    static func scaled(_ rect: CGRect, _ side: CGFloat) -> CGRect {
        let k = side / grid
        return CGRect(x: rect.minX * k, y: rect.minY * k, width: rect.width * k, height: rect.height * k)
    }
}

/// The Lintel mark: two posts under a lintel, with the sky in the doorway. `tile` draws the paper
/// app-icon tile behind it.
struct LintelMarkView: View {
    var size: CGFloat
    var tile = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let k = size / LintelMark.grid
        // On a dark surface without the tile, the ink posts would vanish: draw them in paper instead.
        let line = tile || scheme == .light ? Brand.ink : Brand.paper
        ZStack(alignment: .topLeading) {
            if tile {
                RoundedRectangle(cornerRadius: 62 * k, style: .continuous).fill(Brand.paper)
                RoundedRectangle(cornerRadius: 62 * k, style: .continuous).strokeBorder(Brand.sand, lineWidth: 8 * k)
            }
            Path(LintelMark.scaled(LintelMark.opening, size)).fill(Brand.sky)
            Path(roundedRect: LintelMark.scaled(LintelMark.leftPost, size), cornerRadius: LintelMark.postCorner * k).fill(line)
            Path(roundedRect: LintelMark.scaled(LintelMark.rightPost, size), cornerRadius: LintelMark.postCorner * k).fill(line)
            Path(roundedRect: LintelMark.scaled(LintelMark.beam, size), cornerRadius: LintelMark.beamCorner * k).fill(line)
        }
        .frame(width: size, height: size)
        .accessibilityLabel(Brand.name)
    }
}
