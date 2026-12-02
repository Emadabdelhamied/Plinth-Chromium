import SwiftUI
import PlinthPanels

// The guide's opening: the Lintel mark builds itself and the sun rises, then the two ways this build
// shows pages (the dock and the sidebar) slide up beneath it.

/// The brand mark (`LintelMark`'s 280-unit grid), drawn in code so it can animate and follow dark mode:
/// Sunrise in light, the Dusk colourway in dark.
struct WelcomeMark: View {
    var dark: Bool
    var size: CGFloat
    /// 0...1 each: the tile fades in, the posts rise, the lintel comes down onto them, then the sky
    /// fills the doorway and the sun rises in it.
    var tile = 1.0
    var posts = 1.0
    var beam = 1.0
    var sky = 1.0
    var sun = 1.0

    private var tileColour: Color { dark ? Color(welcomeHex: 0x1B1A2E) : Color(welcomeHex: 0xF6F1E7) }
    private var edge: Color { dark ? Color(welcomeHex: 0x3A3958) : Color(welcomeHex: 0xD9D0BC) }
    private var ink: Color { dark ? Color(welcomeHex: 0xF4EEE6) : Color(welcomeHex: 0x1C1C1A) }
    private var gradient: LinearGradient {
        LinearGradient(stops: dark
            ? [.init(color: Color(welcomeHex: 0x3A2A7A), location: 0), .init(color: Color(welcomeHex: 0xB0509A), location: 0.6), .init(color: Color(welcomeHex: 0xFF9E7A), location: 1)]
            : [.init(color: Color(welcomeHex: 0x2F5BEA), location: 0), .init(color: Color(welcomeHex: 0x93AAFF), location: 0.6), .init(color: Color(welcomeHex: 0xFFC9A3), location: 1)],
                       startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        let k = size / LintelMark.grid
        let opening = LintelMark.scaled(LintelMark.opening, size)
        let sunRect = LintelMark.scaled(LintelMark.sun, size)
        ZStack {
            RoundedRectangle(cornerRadius: LintelMark.tileCorner * k, style: .continuous).fill(tileColour)
                .overlay(RoundedRectangle(cornerRadius: LintelMark.tileCorner * k, style: .continuous).strokeBorder(edge, lineWidth: 1))
                .opacity(tile)
            Path(opening).fill(gradient).opacity(sky)
            Circle().fill(Color(welcomeHex: dark ? 0xFFE0B8 : 0xFFF1DA))
                .frame(width: sunRect.width, height: sunRect.height)
                .position(x: sunRect.midX, y: sunRect.midY + (1 - sun) * 60 * k)
                .frame(width: size, height: size)
                .mask(Path(opening).frame(width: size, height: size))
                .opacity(sun > 0 ? 1 : 0)
            block(LintelMark.leftPost, corner: LintelMark.postCorner).opacity(posts).offset(y: (1 - posts) * 22 * k)
            block(LintelMark.rightPost, corner: LintelMark.postCorner).opacity(posts).offset(y: (1 - posts) * 22 * k)
            block(LintelMark.beam, corner: LintelMark.beamCorner).opacity(beam).offset(y: -(1 - beam) * 26 * k)
        }
        .frame(width: size, height: size)
        .compositingGroup()
        .accessibilityHidden(true)
    }

    /// A post or the lintel, in ink.
    private func block(_ grid: CGRect, corner: CGFloat) -> some View {
        let k = size / LintelMark.grid
        let rect = LintelMark.scaled(grid, size)
        return RoundedRectangle(cornerRadius: corner * k, style: .continuous).fill(ink)
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
            .frame(width: size, height: size)
    }
}

/// About 2.6 s: the mark builds itself, the sun rises, then a dock and a sidebar slide up beneath it.
/// Click anywhere, or press Esc, Return or Space, to skip. With Reduce Motion it is a short still fade.
struct WelcomeIntro: View {
    var reduceMotion: Bool
    var accent: Color
    var onDone: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var start = Date()
    @State private var stillShown = false
    @FocusState private var focused: Bool
    static let duration = 2.6

    /// Eased progress of `t` between `a` and `b`.
    private func seg(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let x = min(max((t - a) / (b - a), 0), 1)
        return 1 - pow(1 - x, 3)
    }

    var body: some View {
        let p = PanelPalette(scheme)
        ZStack {
            if reduceMotion {
                scene(t: Self.duration, p: p).opacity(stillShown ? 1 : 0)
            } else {
                TimelineView(.animation) { context in
                    scene(t: context.date.timeIntervalSince(start), p: p)
                }
            }
            VStack {
                Spacer()
                Text("Click or press Esc to skip").font(.system(size: 11.5)).foregroundStyle(p.tertiary).padding(.bottom, 18)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onDone)
        .focusable().focusEffectDisabled().focused($focused)
        .onKeyPress(.return) { onDone(); return .handled }
        .onKeyPress(.space) { onDone(); return .handled }
        .onKeyPress(.escape) { onDone(); return .handled }
        .onKeyPress(.rightArrow) { onDone(); return .handled }
        .onAppear { focused = true }
        .task {
            if reduceMotion {
                withAnimation(.easeOut(duration: 0.5)) { stillShown = true }
                try? await Task.sleep(for: .seconds(1.8))
            } else {
                start = Date()
                try? await Task.sleep(for: .seconds(Self.duration + 0.15))
            }
            if !Task.isCancelled { onDone() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Welcome to Lintel")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Skips the animation")
    }

    @ViewBuilder private func scene(t: Double, p: PanelPalette) -> some View {
        let dark = scheme == .dark
        let lift = seg(t, 1.35, 1.95)
        let chrome = seg(t, 1.7, 2.3)
        ZStack {
            // A soft glow behind the mark that warms as the sun comes up.
            Circle().fill(RadialGradient(colors: [(dark ? Color(welcomeHex: 0xB0509A) : Color(welcomeHex: 0xFFC9A3)).opacity(0.32 * seg(t, 0.8, 1.6)), .clear],
                                         center: .center, startRadius: 0, endRadius: 190))
                .frame(width: 380, height: 380).offset(y: -60 - 18 * lift)
            WelcomeMark(dark: dark, size: 160,
                        tile: seg(t, 0, 0.45), posts: seg(t, 0.1, 0.7), beam: seg(t, 0.35, 1.05),
                        sky: seg(t, 0.8, 1.25), sun: seg(t, 0.95, 1.6))
                .scaleEffect(0.94 + 0.06 * seg(t, 0, 1.6))
                .offset(y: -76 - 18 * lift)
            VStack(spacing: 4) {
                Text("Lintel").font(.system(size: 30, weight: .semibold)).kerning(-1.3).foregroundStyle(p.primary)
                Text("on Chromium").font(.system(size: 13, weight: .medium)).foregroundStyle(p.secondary)
            }
            .opacity(seg(t, 1.3, 1.85)).offset(y: 40 - 18 * lift + (1 - seg(t, 1.3, 1.85)) * 8)
            HStack(spacing: 18) {
                MiniWindowSketch(layout: .dock, accent: accent, highlighted: false)
                MiniWindowSketch(layout: .sidebar, accent: accent, highlighted: false)
            }
            .scaleEffect(0.82)
            .opacity(chrome)
            .offset(y: 168 + (1 - chrome) * 30)
        }
    }
}

extension Color {
    init(welcomeHex hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}
