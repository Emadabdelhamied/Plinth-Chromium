import Foundation

/// A colour as `chrome.action` gives it: red, green, blue and alpha, 0...255.
public struct BadgeColor: Equatable, Sendable {
    public var red, green, blue, alpha: Int
    public init(_ red: Int, _ green: Int, _ blue: Int, _ alpha: Int = 255) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }

    init?(_ value: Any?) {
        guard let parts = value as? [Any], parts.count == 4 else { return nil }
        let numbers = parts.compactMap { ($0 as? NSNumber)?.intValue }
        guard numbers.count == 4 else { return nil }
        self.init(numbers[0], numbers[1], numbers[2], numbers[3])
    }

    /// The badge an extension that never chose a colour gets (Chrome's grey).
    public static let standardBackground = BadgeColor(95, 99, 104)
    public static let white = BadgeColor(255, 255, 255)
    public static let black = BadgeColor(28, 28, 26)

    /// White or near-black, whichever reads better on this colour.
    public var contrastingText: BadgeColor {
        func linear(_ v: Int) -> Double {
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        // Where black text and white text have the same contrast.
        return luminance > 0.179 ? .black : .white
    }
}

/// What an extension's toolbar button shows on one tab, as the extension last set it.
public struct ActionState: Equatable, Sendable {
    public var badgeText: String
    public var badgeColor: BadgeColor?
    public var badgeTextColor: BadgeColor?
    public var title: String
    /// The popup a click opens ("" when a click goes to the extension instead).
    public var popupAddress: String
    public var isEnabled: Bool

    public init(badgeText: String = "", badgeColor: BadgeColor? = nil, badgeTextColor: BadgeColor? = nil,
                title: String = "", popupAddress: String = "", isEnabled: Bool = true) {
        self.badgeText = badgeText
        self.badgeColor = badgeColor
        self.badgeTextColor = badgeTextColor
        self.title = title
        self.popupAddress = popupAddress
        self.isEnabled = isEnabled
    }

    /// The key for the state an extension shows where it set nothing for the tab.
    public static let noTab = -1

    /// The answer to `ExtensionScripts.actionStates`: states keyed by tab id.
    public static func parse(_ value: Any?) -> [Int: ActionState] {
        guard let byTab = value as? [String: Any] else { return [:] }
        var states: [Int: ActionState] = [:]
        for (key, entry) in byTab {
            guard let tab = Int(key), let fields = entry as? [String: Any] else { continue }
            let color = BadgeColor(fields["color"]), textColor = BadgeColor(fields["textColor"])
            var text = fields["text"] as? String ?? ""
            // A blocker showing its blocked count: Chromium keeps the number to its own toolbar and
            // hands everyone else this placeholder.
            if text == "<<declarativeNetRequestActionCount>>" { text = "" }
            states[tab] = ActionState(
                badgeText: text,
                // Fully transparent means the extension never chose one.
                badgeColor: color.flatMap { $0.alpha > 0 ? $0 : nil },
                badgeTextColor: textColor.flatMap { $0.alpha > 0 ? $0 : nil },
                title: fields["title"] as? String ?? "",
                popupAddress: fields["popup"] as? String ?? "",
                isEnabled: fields["enabled"] as? Bool ?? true)
        }
        return states
    }

    /// The badge as it fits a small button: four characters, as in Chrome.
    public var shownBadge: String { String(badgeText.prefix(4)) }
    public var background: BadgeColor { badgeColor ?? .standardBackground }
    public var foreground: BadgeColor { badgeTextColor ?? background.contrastingText }
}

/// What a click on an extension's button does.
public enum ToolbarClick: Equatable, Sendable {
    /// Open this popup under the button.
    case popup(URL)
    /// Tell the extension it was clicked (`chrome.action.onClicked`).
    case action
    /// Nothing to run here: show the button's menu, as Chrome does for a greyed button.
    case menu

    public static func decide(_ item: InstalledExtension, state: ActionState?) -> ToolbarClick {
        guard item.isEnabled, item.hasAction, state?.isEnabled ?? true else { return .menu }
        // What the extension set at run time wins over its manifest.
        let popup = state.map { URL(string: $0.popupAddress) } ?? item.popupURL
        // Only the extension's own pages open in its popup.
        if let popup, popup.scheme == "chrome-extension", popup.host == item.id { return .popup(popup) }
        return .action
    }

    /// The button's tooltip: the extension's title for the tab, else its manifest title, else its name.
    public static func tooltip(_ item: InstalledExtension, state: ActionState?) -> String {
        if let title = state?.title, !title.isEmpty { return title }
        return item.actionTitle.isEmpty ? item.name : item.actionTitle
    }
}
