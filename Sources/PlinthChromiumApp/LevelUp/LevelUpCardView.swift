import AppKit
import SwiftUI
import PlinthLoyalty

/// The level-up card: the unlocked icon's arch rising off its plinth with a few quiet pieces of
/// confetti, the level, what it unlocked, and what to do about it.
struct LevelUpCardView: View {
    var news: LevelUpNews
    var accent: Color
    /// Reduce Motion: everything is drawn where it ends up.
    var still: Bool
    var onSee: () -> Void
    /// The view the share sheet opens from.
    var onShare: (NSView) -> Void
    var onDismiss: () -> Void

    static let width: CGFloat = 308
    static let cornerRadius: CGFloat = 20

    @Environment(\.colorScheme) private var scheme
    @State private var shareAnchor = AnchorBox()

    var body: some View {
        let dark = scheme == .dark
        let surface = dark ? Color(hex: 0x272522) : Color(hex: 0xFAF8F3)
        let primary = dark ? Brand.paper.opacity(0.94) : Brand.ink
        let secondary = dark ? Brand.paper.opacity(0.66) : Brand.ink.opacity(0.64)
        let line = dark ? Brand.paper.opacity(0.14) : Brand.sand

        VStack(spacing: 0) {
            LevelUpHero(way: news.colourway, still: still)
                .frame(height: 128)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                .overlay(alignment: .topTrailing) { dismissButton }
                .padding(7)
            VStack(spacing: 4) {
                Text(news.title).font(Brand.display(20, weight: .bold)).foregroundStyle(primary)
                    .accessibilityAddTraits(.isHeader)
                Text(news.unlockText).font(.system(size: 12.5)).foregroundStyle(secondary)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 18).padding(.top, 5)
            HStack(spacing: 8) {
                Button(action: onSee) {
                    Text("See it").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 118, height: 30)
                        .background(Capsule().fill(accent))
                }
                .buttonStyle(PressStyle(scale: 0.97))
                .help("Open Points & Levels")
                Button { if let view = shareAnchor.view { onShare(view) } } label: {
                    Text("Share…").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(primary)
                        .frame(width: 118, height: 30)
                        .background(Capsule().fill(dark ? Brand.paper.opacity(0.08) : Brand.ink.opacity(0.04)))
                        .overlay(Capsule().strokeBorder(line, lineWidth: 1))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressStyle(scale: 0.97))
                .background(AnchorView(box: shareAnchor))
                .help("Share your level")
            }
            .padding(.top, 13).padding(.bottom, 15)
        }
        .frame(width: Self.width)
        .background(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous).fill(surface))
        .overlay(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous).strokeBorder(line, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("New level")
    }

    private var dismissButton: some View {
        let way = news.colourway
        return Button(action: onDismiss) {
            Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(Color(hexString: way.frame).opacity(0.7))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color(hexString: way.frame).opacity(0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle(scale: 0.9))
        .padding(7)
        .help("Dismiss")
        .accessibilityLabel("Dismiss")
    }
}

private final class AnchorBox { weak var view: NSView? }

private struct AnchorView: NSViewRepresentable {
    let box: AnchorBox
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { box.view = view }
}

/// The icon's drawing (a 280 by 280 grid, as in AppIconRenderer) taken apart so it can move: the arch
/// rises from behind the plinth and the sun comes up inside it.
private struct LevelUpHero: View {
    var way: LoyaltyColourway
    var still: Bool
    @State private var risen = false
    @State private var sunUp = false
    @State private var scattered = false
    @State private var settled = false

    var body: some View {
        let up = still || risen
        let colours = way.sky.map { Color(hexString: $0) }
        let frame = Color(hexString: way.frame)
        GeometryReader { geo in
            // The mark spans y 55...236 of the grid; leave a little air above and below it.
            let k = (geo.size.height - 22) / 181
            let origin = CGPoint(x: geo.size.width / 2 - 140 * k, y: 11 - 55 * k)
            ZStack(alignment: .topLeading) {
                Color(hexString: way.tile)
                confetti(in: geo.size)
                ZStack(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) {
                        LinearGradient(colors: colours.count > 1 ? colours : [colours[0], colours[0]], startPoint: .top, endPoint: .bottom)
                            .frame(width: 96 * k, height: 132 * k)
                            .offset(x: origin.x + 92 * k, y: origin.y + 60 * k)
                        Circle().fill(Color(hexString: way.sun))
                            .frame(width: 52 * k, height: 52 * k)
                            .offset(x: origin.x + 114 * k, y: origin.y + (still || sunUp ? 160 : 204) * k)
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                    .clipShape(IconArch(origin: origin, k: k))
                    IconArch(origin: origin, k: k).stroke(frame, style: StrokeStyle(lineWidth: 10 * k, lineJoin: .round))
                }
                .offset(y: up ? 0 : 140 * k)
                // Cut off at the plinth, so the arch comes up from behind it.
                .mask(alignment: .top) { Rectangle().frame(height: origin.y + 194 * k) }
                ForEach([CGRect(x: 72, y: 190, width: 136, height: 20), CGRect(x: 50, y: 214, width: 180, height: 20)], id: \.minY) { slab in
                    RoundedRectangle(cornerRadius: 4 * k, style: .continuous).fill(frame)
                        .frame(width: slab.width * k, height: slab.height * k)
                        .offset(x: origin.x + slab.minX * k, y: origin.y + slab.minY * k)
                }
            }
        }
        .accessibilityHidden(true)
        .onAppear {
            guard !still else { return }
            withAnimation(.spring(response: 0.75, dampingFraction: 0.76).delay(0.15)) { risen = true }
            withAnimation(.easeOut(duration: 0.9).delay(0.55)) { sunUp = true }
            withAnimation(.easeOut(duration: 0.9).delay(0.5)) { scattered = true }
            withAnimation(.easeInOut(duration: 2.6).delay(1.4)) { settled = true }
        }
    }

    /// Where each piece comes to rest, as a share of the hero's size, with its tilt. Fixed, so the
    /// scatter always looks composed and stays clear of the arch.
    private static let pieces: [(x: CGFloat, y: CGFloat, tilt: Double, round: Bool)] = [
        (0.07, 0.30, -28, false), (0.13, 0.66, 40, true), (0.19, 0.16, 18, false), (0.24, 0.47, -55, false),
        (0.29, 0.24, 0, true), (0.17, 0.84, 12, false), (0.72, 0.19, -14, false), (0.78, 0.55, 62, false),
        (0.83, 0.34, 0, true), (0.90, 0.72, -36, false), (0.75, 0.80, 24, true), (0.93, 0.46, 48, false),
    ]

    private var confettiColours: [String] {
        switch way.id {
        // The top of a dark sky vanishes on a dark tile: the sun's colour takes its place.
        case LoyaltyColourway.dusk.id, LoyaltyColourway.midnight.id: Array(way.sky.dropFirst()) + [way.sun]
        // One sky colour: the brand's sand and a grey keep it from reading as dirt.
        case LoyaltyColourway.mono.id: way.sky + ["#D9D0BC", "#8A8780"]
        default: way.sky
        }
    }

    private func confetti(in size: CGSize) -> some View {
        let hexes = confettiColours
        let out = still || scattered
        return ForEach(Array(Self.pieces.enumerated()), id: \.offset) { index, piece in
            let colour = Color(hexString: hexes[index % hexes.count])
            Group {
                if piece.round { Circle().fill(colour).frame(width: 5, height: 5) }
                else { RoundedRectangle(cornerRadius: 1.5).fill(colour).frame(width: 4, height: 9) }
            }
            .rotationEffect(.degrees(out ? piece.tilt + (settled ? 16 : 0) : 0))
            .position(x: out ? piece.x * size.width : size.width / 2,
                      y: out ? piece.y * size.height + (settled ? 5 : 0) : size.height * 0.62)
            .opacity(out ? (still || settled ? 0.7 : 1) : 0)
        }
    }

    private struct IconArch: Shape {
        var origin: CGPoint
        var k: CGFloat
        func path(in r: CGRect) -> Path {
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: origin.x + x * k, y: origin.y + y * k) }
            var path = Path()
            path.move(to: p(92, 192))
            path.addLine(to: p(92, 108))
            path.addArc(center: p(140, 108), radius: 48 * k, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            path.addLine(to: p(188, 192))
            path.closeSubpath()
            return path
        }
    }
}
