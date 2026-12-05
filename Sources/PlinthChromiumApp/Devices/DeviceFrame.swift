import CoreGraphics
import Foundation

/// A phone, tablet or screen a page can be shown as (View ▸ Show as Device). Sizes are CSS pixels, as the
/// browsers on those devices report them, so a Flutter web app lays out as it would there.
struct DeviceProfile: Identifiable, Equatable, Sendable {
    enum Platform: String, Codable, CaseIterable, Sendable {
        case iOS, android, desktop
        var title: String {
            switch self {
            case .iOS: "iOS"
            case .android: "Android"
            case .desktop: "Desktop"
            }
        }
    }
    enum Kind: Sendable { case phone, tablet, desktop }

    var id: String
    var name: String
    var width: Int
    var height: Int
    /// window.devicePixelRatio on the device.
    var scaleFactor: Double
    var platform: Platform
    var kind: Kind
    /// The screen's corner radius at full size, in points (0 for square screens).
    var cornerRadius: CGFloat
    /// The model in an Android user agent.
    var model = ""

    static let customID = "custom"

    static let all: [DeviceProfile] = [
        .init(id: "iphone-se", name: "iPhone SE", width: 375, height: 667, scaleFactor: 2, platform: .iOS, kind: .phone, cornerRadius: 0),
        .init(id: "iphone-16", name: "iPhone 16", width: 393, height: 852, scaleFactor: 3, platform: .iOS, kind: .phone, cornerRadius: 55),
        .init(id: "iphone-16-pro-max", name: "iPhone 16 Pro Max", width: 440, height: 956, scaleFactor: 3, platform: .iOS, kind: .phone,
              cornerRadius: 62),
        .init(id: "pixel-8", name: "Pixel 8", width: 412, height: 915, scaleFactor: 2.625, platform: .android, kind: .phone,
              cornerRadius: 40, model: "Pixel 8"),
        .init(id: "galaxy-s24", name: "Galaxy S24", width: 360, height: 780, scaleFactor: 3, platform: .android, kind: .phone,
              cornerRadius: 36, model: "SM-S921B"),
        .init(id: "ipad-mini", name: "iPad mini", width: 744, height: 1133, scaleFactor: 2, platform: .iOS, kind: .tablet, cornerRadius: 22),
        .init(id: "ipad-air", name: "iPad Air 11″", width: 820, height: 1180, scaleFactor: 2, platform: .iOS, kind: .tablet, cornerRadius: 18),
        .init(id: "ipad-pro-13", name: "iPad Pro 13″", width: 1032, height: 1376, scaleFactor: 2, platform: .iOS, kind: .tablet,
              cornerRadius: 18),
        .init(id: "pixel-tablet", name: "Pixel Tablet", width: 800, height: 1280, scaleFactor: 2, platform: .android, kind: .tablet,
              cornerRadius: 20, model: "Pixel Tablet"),
        .init(id: "laptop", name: "Laptop", width: 1280, height: 800, scaleFactor: 2, platform: .desktop, kind: .desktop, cornerRadius: 10),
        .init(id: "desktop", name: "Desktop", width: 1920, height: 1080, scaleFactor: 1, platform: .desktop, kind: .desktop, cornerRadius: 4),
    ]

    static func named(_ id: String) -> DeviceProfile? { all.first { $0.id == id } }

    /// A size of the person's own, on a platform they choose.
    static func custom(width: Int, height: Int, platform: Platform) -> DeviceProfile {
        let kind: Kind = platform == .desktop ? .desktop : min(width, height) >= 600 ? .tablet : .phone
        return DeviceProfile(id: customID, name: "Custom", width: width, height: height, scaleFactor: platform == .desktop ? 1 : 2,
                             platform: platform, kind: kind, cornerRadius: kind == .phone ? 36 : kind == .tablet ? 18 : 6,
                             model: platform == .android ? "Android" : "")
    }

    var isMobile: Bool { platform != .desktop }

    /// What the page sees as navigator.userAgent, and as navigator.platform. Flutter decides its target
    /// platform from these (Cupertino or Material behaviour), so the device's own matter. Nil for desktop.
    var userAgent: (agent: String, platform: String)? {
        switch (platform, kind) {
        case (.iOS, .tablet):
            return ("Mozilla/5.0 (iPad; CPU OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1",
                    "iPad")
        case (.iOS, _):
            return ("Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1",
                    "iPhone")
        case (.android, .tablet):
            return ("Mozilla/5.0 (Linux; Android 15; \(model)) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36",
                    "Linux armv8l")
        case (.android, _):
            return ("Mozilla/5.0 (Linux; Android 15; \(model)) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/137.0.0.0 Mobile Safari/537.36",
                    "Linux armv8l")
        case (.desktop, _):
            return nil
        }
    }

    /// The bezel around the screen, in points.
    var bezel: CGFloat {
        switch kind {
        case .phone: 11
        case .tablet: 14
        case .desktop: 7
        }
    }
}

/// How one page is shown as a device.
struct DeviceFrameState: Equatable, Sendable {
    enum Scheme: String, CaseIterable, Sendable { case system, light, dark }

    var profileID: String
    var landscape = false
    var scheme: Scheme = .system
    var customWidth = 400
    var customHeight = 800
    var customPlatform: DeviceProfile.Platform = .android

    /// The device, turned the way it is.
    var profile: DeviceProfile {
        var p = profileID == DeviceProfile.customID
            ? DeviceProfile.custom(width: customWidth, height: customHeight, platform: customPlatform)
            : DeviceProfile.named(profileID) ?? DeviceProfile.all[1]
        if landscape { swap(&p.width, &p.height) }
        return p
    }
}

/// Where a device goes in a page's room: centred, below its toolbar, at full size or smaller to fit.
enum DeviceLayout {
    /// Room kept above the device for its toolbar, and below it for the Flutter bar.
    static let topRoom: CGFloat = 54
    static let bottomRoom: CGFloat = 52
    static let sideRoom: CGFloat = 20
    /// Smaller than this and the page can't be read: the device stays this size and is cropped instead.
    static let smallestScale: CGFloat = 0.2

    /// The screen's rectangle (AppKit coordinates, like `stage`) and how much the page is scaled down.
    static func place(_ device: DeviceProfile, in stage: CGRect) -> (screen: CGRect, scale: CGFloat) {
        let room = CGRect(x: stage.minX + sideRoom, y: stage.minY + bottomRoom,
                          width: max(0, stage.width - 2 * sideRoom), height: max(0, stage.height - topRoom - bottomRoom))
        let w = CGFloat(device.width), h = CGFloat(device.height), b = device.bezel
        let fit = min(1, (room.width - 2 * b) / w, (room.height - 2 * b) / h)
        // Whole percents, so the size shown in the toolbar is the size used.
        let scale = max(smallestScale, (fit * 100).rounded(.down) / 100)
        let size = CGSize(width: (w * scale).rounded(), height: (h * scale).rounded())
        let origin = CGPoint(x: (room.midX - size.width / 2).rounded(), y: (room.midY - size.height / 2).rounded())
        return (CGRect(origin: origin, size: size), scale)
    }
}

/// What a page's DevTools session is told, to look like the device. Compared with what was sent last,
/// so only what changed is sent again.
struct DeviceEmulation: Equatable, Sendable {
    var width: Int
    var height: Int
    var scaleFactor: Double
    var mobile: Bool
    var scale: Double
    var landscape: Bool
    var userAgent: String?
    var navigatorPlatform: String?
    var platform: DeviceProfile.Platform
    var scheme: DeviceFrameState.Scheme

    init(state: DeviceFrameState, scale: CGFloat) {
        let p = state.profile
        width = p.width
        height = p.height
        scaleFactor = p.scaleFactor
        mobile = p.isMobile
        self.scale = Double(scale)
        landscape = state.landscape
        userAgent = p.userAgent?.agent
        navigatorPlatform = p.userAgent?.platform
        platform = p.platform
        scheme = state.scheme
    }

    var metrics: [String: Any] {
        ["width": width, "height": height, "deviceScaleFactor": scaleFactor, "mobile": mobile, "scale": scale,
         "screenWidth": width, "screenHeight": height,
         "screenOrientation": landscape ? ["type": "landscapePrimary", "angle": 90] : ["type": "portraitPrimary", "angle": 0]]
    }

    var media: [String: Any] {
        scheme == .system ? ["features": []] : ["features": [["name": "prefers-color-scheme", "value": scheme.rawValue]]]
    }

    /// The DevTools calls that take a page from `old` (nil: nothing sent yet) to this, and whether the page
    /// must then reload: a web app reads its platform once, when it starts.
    func calls(from old: DeviceEmulation?) -> (calls: [(String, [String: Any])], reload: Bool) {
        var calls: [(String, [String: Any])] = []
        if old?.userAgent != userAgent || old?.navigatorPlatform != navigatorPlatform || old == nil {
            // An empty agent takes the override away.
            calls.append(("Emulation.setUserAgentOverride", ["userAgent": userAgent ?? "", "platform": navigatorPlatform ?? ""]))
        }
        if old?.mobile != mobile || old == nil {
            calls.append(("Emulation.setTouchEmulationEnabled", ["enabled": mobile, "maxTouchPoints": mobile ? 5 : 1]))
            calls.append(("Emulation.setEmitTouchEventsForMouse", ["enabled": mobile, "configuration": "mobile"]))
        }
        if old?.scheme != scheme || old == nil { calls.append(("Emulation.setEmulatedMedia", media)) }
        // The size last: the page redraws when it resizes, and should see the rest by then.
        if old.map({ $0.width != width || $0.height != height || $0.scaleFactor != scaleFactor || $0.mobile != mobile
            || $0.scale != scale || $0.landscape != landscape }) ?? true {
            calls.append(("Emulation.setDeviceMetricsOverride", metrics))
        }
        let reload = old.map { $0.platform != platform } ?? (platform != .desktop)
        return (calls, reload)
    }

    /// Takes every override away. The page reloads if it was shown as a phone or tablet.
    static func clearing(_ old: DeviceEmulation) -> (calls: [(String, [String: Any])], reload: Bool) {
        // The size last, as in `calls(from:)`.
        ([("Emulation.setUserAgentOverride", ["userAgent": ""]),
          ("Emulation.setTouchEmulationEnabled", ["enabled": false]),
          ("Emulation.setEmitTouchEventsForMouse", ["enabled": false]),
          ("Emulation.setEmulatedMedia", ["features": []]),
          ("Emulation.clearDeviceMetricsOverride", [:])],
         old.platform != .desktop)
    }
}
