import AppKit
import SwiftUI
import PlinthModel

/// A space's look: its colours, and the tint they give the window.
enum SpaceStyle {
    /// The colours the editor offers, brand first.
    static let swatches: [(name: String, hex: String)] = [
        ("Lintel blue", "#2F5BEA"), ("Sky", "#6FA8FF"), ("Peach", "#FF9E6B"), ("Apricot", "#F2B441"),
        ("Coral", "#EA5A6B"), ("Rose", "#D957A8"), ("Violet", "#8A63E8"), ("Teal", "#1FA7A0"),
        ("Moss", "#4F9A55"), ("Slate", "#64748B"), ("Clay", "#B0714F"), ("Ink", "#3A3A36"),
    ]

    /// SF Symbols the editor offers, besides emoji.
    static let symbols = [
        "house.fill", "briefcase.fill", "book.fill", "graduationcap.fill", "hammer.fill", "chevron.left.forwardslash.chevron.right",
        "paintpalette.fill", "music.note", "gamecontroller.fill", "airplane", "cart.fill", "heart.fill",
        "star.fill", "leaf.fill", "moon.fill", "sun.max.fill", "flame.fill", "bolt.fill",
        "person.fill", "person.2.fill", "camera.fill", "film.fill", "dumbbell.fill", "circle.fill",
    ]

    static let emoji = ["🏠", "💼", "📚", "🎓", "🛠️", "💻", "🎨", "🎵", "🎮", "✈️", "🛒", "❤️", "⭐️", "🌿", "🌙", "☀️", "🔥", "⚡️", "🧪", "💰", "🍳", "⚽️", "🐾", "📷"]

    /// "#RRGGBB" as red, green and blue in 0...1; nil for anything else.
    static func components(_ hex: String) -> (r: Double, g: Double, b: Double)? {
        var s = Substring(hex)
        if s.hasPrefix("#") { s = s.dropFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }

    static func hex(_ r: Double, _ g: Double, _ b: Double) -> String {
        func byte(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }

    static func color(_ hex: String) -> Color? {
        components(hex).map { Color(red: $0.r, green: $0.g, blue: $0.b) }
    }

    /// The colour as an accent: very dark ones lift on a dark surface and very light ones deepen on
    /// a light one, so the current page still reads.
    static func accent(_ hex: String, dark: Bool) -> Color? {
        guard var c = components(hex) else { return nil }
        let light = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
        if dark, light < 0.35 {
            let lift = (0.35 - light) * 1.2
            c = (c.r + (1 - c.r) * lift, c.g + (1 - c.g) * lift, c.b + (1 - c.b) * lift)
        } else if !dark, light > 0.65 {
            let keep = 0.65 / light
            c = (c.r * keep, c.g * keep, c.b * keep)
        }
        return Color(red: c.r, green: c.g, blue: c.b)
    }
}

/// The wash a space lays over the window's surface. Empty colours draw nothing.
struct SpaceTint: Equatable {
    var colours: [Color] = []
    var opacity: Double = 0

    init() {}

    init(_ space: Space?, scheme: ColorScheme) {
        colours = (space?.colours ?? []).compactMap(SpaceStyle.color)
        opacity = colours.isEmpty ? 0 : (scheme == .dark ? 0.20 : 0.17)
    }

    var isEmpty: Bool { colours.isEmpty }

    /// Top left to bottom right.
    var gradient: Gradient {
        let stops = colours.count == 1 ? [colours[0], colours[0]] : colours
        return Gradient(colors: stops.map { $0.opacity(opacity) })
    }

    /// The wash filling a view that covers the whole window.
    var wash: LinearGradient { LinearGradient(gradient: gradient, startPoint: .topLeading, endPoint: .bottomTrailing) }
}

/// A space's emoji or symbol.
struct SpaceIcon: View {
    let space: Space
    var size: CGFloat = 14

    var body: some View {
        Group {
            if space.iconIsSymbol, NSImage(systemSymbolName: space.icon, accessibilityDescription: nil) != nil {
                Image(systemName: space.icon).font(.system(size: size, weight: .semibold))
            } else {
                Text(space.iconIsSymbol ? "●" : space.icon).font(.system(size: size))
            }
        }
        .accessibilityHidden(true)
    }
}
