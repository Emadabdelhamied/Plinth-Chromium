import AppKit
import SwiftUI
import PlinthLoyalty

/// Draws the Lintel icon in a colourway, on `LintelMark`'s 280 by 280 grid: the tile, the sky and the
/// sun in the doorway, then the posts and the lintel in the colourway's frame colour.
enum AppIconRenderer {
    private static func ns(_ hex: String) -> NSColor {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    /// The tile alone, filling the image. With `dockMargin` the tile sits inside the margin macOS
    /// icons have (about 10% a side).
    static func image(_ way: LoyaltyColourway, size: CGFloat, dockMargin: Bool = false) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            let inset = dockMargin ? rect.width * 0.1 : 0
            let box = rect.insetBy(dx: inset, dy: inset)
            let k = box.width / LintelMark.grid
            func r(_ grid: CGRect) -> NSRect { LintelMark.scaled(grid, box.width).offsetBy(dx: box.minX, dy: box.minY) }

            let tile = NSBezierPath(roundedRect: r(CGRect(x: 0.5, y: 0.5, width: 279, height: 279)),
                                    xRadius: LintelMark.tileCorner * k, yRadius: LintelMark.tileCorner * k)
            ns(way.tile).setFill(); tile.fill()
            let lightTile = way.id == "sunrise" || way.id == "meadow" || way.id == "ember" || way.id == "mono"
            // Light tiles carry a border a shade darker than the tile; dark ones a faint light edge.
            (lightTile ? ns("#D9D0BC") : NSColor(white: 1, alpha: 0.16)).setStroke()
            tile.lineWidth = k; tile.stroke()

            // The sky and the rising sun, inside the doorway. When the sky is the posts' colour (Mono), a
            // gap of tile shows between them, so the doorway doesn't merge into one block.
            let o = LintelMark.opening
            let sameAsPosts = way.sky.count == 1 && way.sky[0] == way.frame
            let sky = sameAsPosts ? CGRect(x: o.minX + 6, y: o.minY + 6, width: o.width - 12, height: o.height - 6) : o
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: r(sky)).addClip()
            let colours = way.sky.count > 1 ? way.sky.map(ns) : [ns(way.sky[0]), ns(way.sky[0])]
            let locations: [CGFloat] = colours.count == 3 ? [0, 0.6, 1] : [0, 1]
            // The view is flipped: the gradient angle 90 runs top to bottom.
            NSGradient(colors: colours, atLocations: locations, colorSpace: .sRGB)?.draw(in: r(LintelMark.opening), angle: 90)
            ns(way.sun).setFill()
            NSBezierPath(ovalIn: r(LintelMark.sun)).fill()
            NSGraphicsContext.restoreGraphicsState()

            // The posts, then the lintel across them.
            ns(way.frame).setFill()
            for post in [LintelMark.leftPost, LintelMark.rightPost] {
                NSBezierPath(roundedRect: r(post), xRadius: LintelMark.postCorner * k, yRadius: LintelMark.postCorner * k).fill()
            }
            NSBezierPath(roundedRect: r(LintelMark.beam), xRadius: LintelMark.beamCorner * k, yRadius: LintelMark.beamCorner * k).fill()
            return true
        }
    }

    /// A PNG exactly `pixels` wide.
    static func png(_ way: LoyaltyColourway, pixels: Int, dockMargin: Bool) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: pixels, height: pixels)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image(way, size: CGFloat(pixels), dockMargin: dockMargin).draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    /// The Sunrise icon (the one the app ships with) as an .iconset for `iconutil -c icns`, with the margin
    /// macOS icons have, and a picture of every colourway beside it. Scripts/dev/make-icon.sh uses it.
    static func exportIconSet(to folder: URL) throws {
        let iconset = folder.appending(path: "Lintel.iconset")
        try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
                try png(.sunrise, pixels: points * scale, dockMargin: true)?.write(to: iconset.appending(path: name))
            }
        }
        for way in LoyaltyColourway.all {
            try png(way, pixels: 256, dockMargin: true)?.write(to: folder.appending(path: "colourway-\(way.id).png"))
        }
    }
}

extension ChromiumApp {
    /// The Dock icon follows the setting while Plinth runs. The Finder icon is part of the signed app
    /// and cannot change; the Dock icon reverts to it when Plinth quits, and is set again at launch.
    func applyAppIcon() {
        let id = settings.value.appIcon
        guard let loyalty, let way = LoyaltyColourway.named(id), id != LoyaltyColourway.sunrise.id, loyalty.engine.isUnlocked(way) else {
            NSApp.applicationIconImage = nil
            return
        }
        NSApp.applicationIconImage = AppIconRenderer.image(way, size: 512, dockMargin: true)
    }
}

/// The icon picker in Settings.
struct AppIconPicker: View {
    let app: ChromiumApp
    @Environment(\.settingsTheme) private var t

    var body: some View {
        let level = app.loyaltyLevel ?? 1
        // A saved icon the level no longer unlocks is not shown as selected: Sunrise is in use.
        let chosen = LoyaltyColourway.named(app.settings.value.appIcon).flatMap { $0.unlockLevel <= level ? $0 : nil } ?? .sunrise
        HStack(spacing: 14) {
            ForEach(LoyaltyColourway.all) { way in
                let locked = way.unlockLevel > level
                let on = chosen.id == way.id
                Button {
                    if !locked { app.settings.update { $0.appIcon = way.id } }
                } label: {
                    VStack(spacing: 6) {
                        Image(nsImage: AppIconRenderer.image(way, size: 56))
                            .resizable().frame(width: 56, height: 56)
                            .opacity(locked ? 0.4 : 1)
                            .overlay { if locked { Image(systemName: "lock.fill").font(.system(size: 14, weight: .semibold)).foregroundStyle(t.p.primary) } }
                            .padding(3)
                            .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(on ? t.accent : .clear, lineWidth: 2.5))
                        Text(way.name).font(.system(size: 11, weight: on ? .semibold : .regular)).foregroundStyle(locked ? t.p.tertiary : t.p.primary)
                        Text(locked ? "Level \(way.unlockLevel)" : " ").font(.system(size: 10)).foregroundStyle(t.p.tertiary)
                    }
                }
                .buttonStyle(.plain)
                .disabled(locked)
                .help(locked ? "\(way.name) unlocks at level \(way.unlockLevel)" : way.name)
                .accessibilityLabel(locked ? "\(way.name) icon, locked until level \(way.unlockLevel)" : "\(way.name) icon")
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
