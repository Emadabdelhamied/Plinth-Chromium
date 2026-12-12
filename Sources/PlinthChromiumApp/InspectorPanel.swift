import SwiftUI
import PlinthModel

/// What the window draws for a page's docked Developer Tools: the header with its close button, a
/// hairline round the panel and the edge that resizes it. The tools themselves are Chromium's own
/// window, placed under the header.
struct InspectorPanel: View {
    let controller: BrowserWindowController
    let page: PageID
    let frames: ContentGeometry.InspectorFrames
    let radius: CGFloat
    let palette: ShellPalette
    /// From the window's coordinates (bottom-left) to SwiftUI's (top-left).
    let flip: (CGRect) -> CGRect

    var body: some View {
        let panel = flip(frames.panel), header = flip(frames.header), divider = flip(frames.divider)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(palette.hairline, lineWidth: 1)
                .frame(width: panel.width + 1, height: panel.height + 1)
                .offset(x: panel.minX - 0.5, y: panel.minY - 0.5)
                .allowsHitTesting(false)
            InspectorHeader(palette: palette) { controller.app.pool.existing(page)?.closeInspector() }
                .frame(width: header.width, height: header.height)
                .background(palette.raised, in: UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius,
                                                                       style: .continuous))
                .offset(x: header.minX, y: header.minY)
            InspectorEdge(controller: controller, page: page, dragging: controller.chrome.draggingInspector == page)
                .frame(width: divider.width, height: divider.height)
                .offset(x: divider.minX, y: divider.minY)
        }
    }
}

private struct InspectorHeader: View {
    let palette: ShellPalette
    let close: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Text("Developer Tools").font(Brand.display(12, weight: .medium))
                .foregroundStyle(palette.primary).lineLimit(1)
            Spacer(minLength: 0)
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(hovering ? palette.primary : palette.secondary)
                    .frame(width: 22, height: 22)
                    .background(hovering ? palette.hover : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("Close Developer Tools (⌥⌘I)")
            .accessibilityLabel("Close Developer Tools")
        }
        .padding(.leading, 12).padding(.trailing, 5)
    }
}

/// The gap between the page and the panel. Drag it to resize; double-click for the default width.
private struct InspectorEdge: View {
    let controller: BrowserWindowController
    let page: PageID
    let dragging: Bool
    @State private var hovering = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.clear.contentShape(Rectangle())
                Capsule()
                    .fill(dragging ? Brand.blue : Color.primary.opacity(hovering ? 0.45 : 0.18))
                    .frame(width: dragging || hovering ? 4 : 3, height: min(56, geo.size.height / 4))
                    .animation(.easeOut(duration: 0.15), value: hovering)
                    .animation(.easeOut(duration: 0.15), value: dragging)
            }
            .onHover { inside in
                hovering = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in controller.dragInspectorEdge(of: page, to: value.location.x) }
                    .onEnded { _ in controller.endInspectorDrag() }
            )
            .onTapGesture(count: 2) { controller.resetInspectorWidth() }
            // The panel closing under the pointer must not leave the resize cursor behind.
            .onDisappear { if hovering { NSCursor.pop() } }
        }
    }
}
