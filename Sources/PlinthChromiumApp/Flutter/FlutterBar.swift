import AppKit
import SwiftUI
import PlinthModel

// The Flutter bar's own small window. Like the resume card it is a child of the browser window, above the
// pages and below the overlay, exactly the size of what it shows, so every click outside it reaches the page.
// It sits at the bottom left of the page it belongs to (out of the way of a floating action button), and
// its log opens above it.

/// Takes keys only while its log is open (to select and copy lines); otherwise the page keeps the keyboard.
final class FlutterBarWindow: NSWindow {
    var acceptsKey = false
    override var canBecomeKey: Bool { acceptsKey }
    override var canBecomeMain: Bool { false }
}

/// Takes the first click (its window is rarely key) and says when SwiftUI's content changes size.
final class FlutterBarHostingView: NSHostingView<AnyView> {
    var onResize: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        DispatchQueue.main.async { [weak self] in self?.onResize?() }
    }
}

extension FlutterController {
    /// From the page's bottom-left corner to the bar's.
    static let inset: CGFloat = 12

    func barWindow(for window: WindowID) -> NSWindow? { barWindows[window] }

    /// Shows, sizes and places `controller`'s bar for what it shows now, or takes it away.
    func layoutBar(in controller: BrowserWindowController) {
        let id = controller.windowID
        let target = target(for: controller)
        var state = bars[id, default: FlutterBarState()]
        let room = pageRect(for: target, in: controller)
        let maxWidth = max(200, (room?.width ?? 600) - 2 * Self.inset)
        if state.target != target || abs(state.maxWidth - maxWidth) > 0.5 {
            if state.target?.session != target?.session { state.logsOpen = false }
            state.target = target
            state.maxWidth = maxWidth
            bars[id] = state
        }
        guard target != nil, let room, controller.window.isVisible else {
            if let bar = barWindows[id], bar.parent != nil || bar.isVisible {
                bar.parent?.removeChildWindow(bar)
                bar.orderOut(nil)
            }
            return
        }
        let bar = barWindows[id] ?? makeBarWindow(for: controller)
        bar.acceptsKey = state.logsOpen
        place(bar, at: room, in: controller)
    }

    /// The page the bar sits on, in screen coordinates (the page area, before a run's page exists).
    private func pageRect(for target: FlutterBarTarget?, in controller: BrowserWindowController) -> NSRect? {
        guard target != nil else { return nil }
        // A page shown as a device: below the device, in its room.
        if let page = target?.page, let stage = app.devices.stage(for: page, in: controller.windowID) {
            return controller.window.convertToScreen(stage.room)
        }
        if let page = target?.page, let frame = controller.chrome.attached[page] { return controller.window.convertToScreen(frame) }
        let size = controller.window.contentView?.bounds.size ?? controller.window.frame.size
        return controller.window.convertToScreen(controller.geometry.pageFrame(in: size))
    }

    private func place(_ bar: FlutterBarWindow, at page: NSRect, in controller: BrowserWindowController) {
        guard let host = bar.contentView else { return }
        let size = host.fittingSize
        guard size.width > 1, size.height > 1 else { return }
        let frame = NSRect(x: (page.minX + Self.inset).rounded(), y: (page.minY + Self.inset).rounded(),
                           width: size.width.rounded(.up), height: size.height.rounded(.up))
        if bar.frame != frame {
            bar.setFrame(frame, display: true)
            bar.invalidateShadow()
        }
        if bar.parent !== controller.window {
            controller.window.addChildWindow(bar, ordered: .above)
            controller.keepOverlayOnTop()
        }
    }

    private func makeBarWindow(for controller: BrowserWindowController) -> FlutterBarWindow {
        let bar = FlutterBarWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        bar.isOpaque = false
        bar.backgroundColor = .clear
        bar.hasShadow = true
        bar.isReleasedWhenClosed = false
        bar.animationBehavior = .none
        let windowID = controller.windowID
        let host = FlutterBarHostingView(rootView: AnyView(FlutterBarView(flutter: self, windowID: windowID)))
        host.sizingOptions = [.intrinsicContentSize]
        host.onResize = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.layoutBar(in: controller)
        }
        bar.contentView = host
        barWindows[windowID] = bar
        return bar
    }

    /// The window closed.
    func windowClosed(_ id: WindowID) {
        if let bar = barWindows.removeValue(forKey: id) {
            bar.parent?.removeChildWindow(bar)
            bar.orderOut(nil)
        }
        bars[id] = nil
    }
}

// MARK: - The view

private enum BarStyle {
    static let height: CGFloat = 38
    static let corner: CGFloat = 12
    static let logHeight: CGFloat = 260
    static let logWidth: CGFloat = 560

    static func surface(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color(hex: 0x24231F) : Brand.paper }
    static func edge(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color.white.opacity(0.12) : Brand.sand }
    static func ink(_ scheme: ColorScheme) -> Color { scheme == .dark ? Brand.paper : Brand.ink }
    static func quiet(_ scheme: ColorScheme) -> Color { ink(scheme).opacity(0.6) }
    static func error(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color(hex: 0xFF8A7A) : Color(hex: 0xC2412D) }
    static func warning(_ scheme: ColorScheme) -> Color { scheme == .dark ? Brand.peach : Color(hex: 0x9A5A12) }
}

struct FlutterBarView: View {
    let flutter: FlutterController
    let windowID: WindowID
    @Environment(\.colorScheme) private var scheme

    private var state: FlutterBarState { flutter.bars[windowID] ?? FlutterBarState() }

    var body: some View {
        if let session = flutter.session(state.target?.session) {
            content(session)
        }
    }

    @ViewBuilder private func content(_ session: FlutterSession) -> some View {
        if state.minimised {
            chip(session)
        } else {
            let compact = state.maxWidth < 600
            let width = state.logsOpen ? min(max(BarStyle.logWidth, 0), state.maxWidth) : nil
            VStack(alignment: .leading, spacing: 8) {
                if state.logsOpen {
                    FlutterLogPanel(session: session, errorsOnly: state.errorsOnly,
                                    onErrorsOnly: { flutter.bars[windowID, default: FlutterBarState()].errorsOnly = $0 },
                                    onClose: { flutter.toggleLogs(in: windowID) })
                        .frame(width: width, height: BarStyle.logHeight)
                        .background(panelBackground)
                }
                bar(session, compact: compact)
                    .frame(width: width)
                    .background(panelBackground)
            }
            .fixedSize(horizontal: width == nil, vertical: true)
        }
    }

    private var panelBackground: some View {
        RoundedRectangle(cornerRadius: BarStyle.corner, style: .continuous)
            .fill(BarStyle.surface(scheme))
            .overlay(RoundedRectangle(cornerRadius: BarStyle.corner, style: .continuous)
                .strokeBorder(BarStyle.edge(scheme), lineWidth: 1))
    }

    // MARK: Bar

    private func bar(_ session: FlutterSession, compact: Bool) -> some View {
        HStack(spacing: 6) {
            FlutterGlyph(size: 18)
                .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 0) {
                Text(session.name)
                    .font(Brand.display(12.5))
                    .foregroundStyle(BarStyle.ink(scheme))
                    .lineLimit(1)
                status(session)
            }
            // The name and status give way first; the buttons keep their size.
            .frame(minWidth: compact ? 70 : 110, maxWidth: compact ? 150 : 250, alignment: .leading)
            .layoutPriority(-1)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            actions(session, compact: compact)
        }
        .padding(.horizontal, 6)
        .frame(height: BarStyle.height)
    }

    private func status(_ session: FlutterSession) -> some View {
        let (text, tint, busy) = statusText(session)
        return HStack(spacing: 4) {
            if busy {
                ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 9, height: 9)
            } else {
                Circle().fill(tint).frame(width: 6, height: 6)
            }
            Text(text)
                .font(.system(size: 10.5))
                .foregroundStyle(session.resultIsError && session.phase == .running ? BarStyle.error(scheme) : BarStyle.quiet(scheme))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .help(session.result ?? text)
    }

    private func statusText(_ session: FlutterSession) -> (String, Color, Bool) {
        switch session.phase {
        case .starting(let what): return (what, Brand.peach, true)
        case .waitingForPage: return ("Waiting for the page…", Brand.peach, true)
        case .connecting: return ("Connecting to flutter run…", Brand.peach, true)
        case .busy(let what): return (what, Brand.peach, true)
        case .running:
            if let result = session.result { return (result, session.resultIsError ? BarStyle.error(scheme) : Brand.blue, false) }
            return (session.kind == .lintel ? "Running" : "Running · started outside Lintel", Brand.blue, false)
        case .unreachable(let why): return (why, BarStyle.warning(scheme), false)
        case .stopped(let why): return (why ?? "Stopped", BarStyle.quiet(scheme), false)
        }
    }

    @ViewBuilder private func actions(_ session: FlutterSession, compact: Bool) -> some View {
        HStack(spacing: 2) {
            switch session.phase {
            case .stopped where session.kind == .lintel:
                if let folder = session.project?.directory {
                    BarButton(icon: "play.fill", label: compact ? nil : "Run Again", prominent: true, help: "Run it again") {
                        flutter.run(projectAt: folder, in: windowID)
                    }
                }
            case .unreachable:
                BarButton(icon: "arrow.triangle.2.circlepath", label: compact ? nil : "Try Again", help: "Look for its flutter run again") {
                    if let origin = session.origin { flutter.discover(session, port: URL(string: origin).flatMap(FlutterAddress.port)) }
                }
            default:
                BarButton(icon: "bolt.fill", label: compact ? nil : "Reload", prominent: true, enabled: session.canReload,
                          help: "Hot reload (⌥⌘R): new code, same state") { session.reload(full: false) }
                BarButton(icon: "arrow.clockwise", label: compact ? nil : "Restart", enabled: session.canReload,
                          help: "Hot restart (⇧⌥⌘R): new code, fresh state") { session.reload(full: true) }
            }
            Divider().frame(height: 18).padding(.horizontal, 3)
            BarButton(icon: "text.alignleft", badge: state.logsOpen ? 0 : session.unreadErrors, selected: state.logsOpen,
                      help: state.logsOpen ? "Hide the log" : "Show the log") { flutter.toggleLogs(in: windowID) }
            if let page = state.target?.page {
                let framed = flutter.app.devices.isFramed(page)
                BarButton(icon: "iphone", selected: framed,
                          help: framed ? "Stop showing the app as a device (⇧⌘M)" : "Show the app as a phone or tablet (⇧⌘M)") {
                    flutter.app.devices.toggle(page)
                }
            }
            // Flutter DevTools, and Lintel's own tools for app work (Toolbox/).
            BarMenu(icon: "gauge.with.dots.needle.33percent", help: "DevTools and tools") {
                Button("Flutter DevTools Beside the App") { flutter.openDevTools(for: session, in: windowID) }
                    .disabled(session.devTools == nil)
                Divider()
                ForEach(ToolboxTool.allCases) { tool in
                    Button(tool.title) { flutter.app.toolbox.open(tool) }
                }
            }
            if session.kind == .lintel, session.isRunningProcess {
                BarButton(icon: "stop.fill", help: "Stop the app (ends flutter run)") { session.stop() }
            }
            BarButton(icon: "chevron.down", help: "Shrink the bar") {
                flutter.bars[windowID, default: FlutterBarState()].minimised = true
                flutter.bars[windowID, default: FlutterBarState()].logsOpen = false
            }
        }
    }

    // MARK: Shrunk

    private func chip(_ session: FlutterSession) -> some View {
        Button {
            flutter.bars[windowID, default: FlutterBarState()].minimised = false
        } label: {
            ZStack(alignment: .topTrailing) {
                FlutterGlyph(size: 18)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(BarStyle.surface(scheme)))
                    .overlay(Circle().strokeBorder(BarStyle.edge(scheme), lineWidth: 1))
                if session.unreadErrors > 0 {
                    Circle().fill(BarStyle.error(scheme)).frame(width: 9, height: 9).offset(x: -1, y: 1)
                }
            }
        }
        .buttonStyle(.plain)
        .help("Show the Flutter bar")
        .accessibilityLabel("Show the Flutter bar")
    }
}

/// A small mark for the bar: two chevrons in Flutter's blues (not Flutter's logo).
struct FlutterGlyph: View {
    var size: CGFloat
    var body: some View {
        Canvas { context, canvas in
            let s = canvas.width
            var top = Path()
            top.move(to: CGPoint(x: s * 0.62, y: s * 0.08))
            top.addLine(to: CGPoint(x: s * 0.84, y: s * 0.08))
            top.addLine(to: CGPoint(x: s * 0.36, y: s * 0.56))
            top.addLine(to: CGPoint(x: s * 0.25, y: s * 0.45))
            top.closeSubpath()
            var bottom = Path()
            bottom.move(to: CGPoint(x: s * 0.62, y: s * 0.48))
            bottom.addLine(to: CGPoint(x: s * 0.84, y: s * 0.48))
            bottom.addLine(to: CGPoint(x: s * 0.58, y: s * 0.74))
            bottom.addLine(to: CGPoint(x: s * 0.84, y: s * 0.98))
            bottom.addLine(to: CGPoint(x: s * 0.62, y: s * 0.98))
            bottom.addLine(to: CGPoint(x: s * 0.36, y: s * 0.74))
            bottom.closeSubpath()
            context.fill(top, with: .color(Color(hex: 0x42A5F5)))
            context.fill(bottom, with: .color(Color(hex: 0x1565C0)))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct BarButton: View {
    var icon: String
    var label: String?
    var prominent = false
    var enabled = true
    var badge = 0
    var selected = false
    var help: String
    var action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                if let label { Text(label).font(.system(size: 11.5, weight: .medium)).lineLimit(1) }
            }
            .fixedSize()
            .foregroundStyle(foreground)
            .padding(.horizontal, label == nil ? 0 : 9)
            .frame(minWidth: 28, minHeight: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(background))
            .overlay(alignment: .topTrailing) {
                if badge > 0 {
                    Text(badge > 99 ? "99+" : "\(badge)")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3.5)
                        .frame(minWidth: 13, minHeight: 13)
                        .background(Capsule().fill(BarStyle.error(scheme)))
                        .offset(x: 4, y: -3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(label ?? help)
    }

    private var foreground: Color {
        prominent ? .white : BarStyle.ink(scheme)
    }

    private var background: Color {
        if prominent { return Brand.blue.opacity(hovering && enabled ? 0.85 : 1) }
        if selected { return BarStyle.ink(scheme).opacity(0.12) }
        return hovering && enabled ? BarStyle.ink(scheme).opacity(0.08) : .clear
    }
}

/// A bar button that opens a menu.
private struct BarMenu<Items: View>: View {
    var icon: String
    var help: String
    @ViewBuilder var items: Items
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        Menu {
            items
        } label: {
            HStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).opacity(0.7)
            }
            .foregroundStyle(BarStyle.ink(scheme))
            .padding(.horizontal, 6)
            .frame(minWidth: 28, minHeight: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? BarStyle.ink(scheme).opacity(0.08) : .clear))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - The log

private struct FlutterLogPanel: View {
    let session: FlutterSession
    let errorsOnly: Bool
    let onErrorsOnly: (Bool) -> Void
    let onClose: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var lines: [FlutterLogLine] {
        errorsOnly ? session.log.lines.filter { $0.level == .error || $0.level == .warning } : session.log.lines
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Log").font(Brand.display(12.5)).foregroundStyle(BarStyle.ink(scheme))
                Picker("", selection: Binding(get: { errorsOnly }, set: onErrorsOnly)) {
                    Text("All").tag(false)
                    Text("Problems").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 140)
                Spacer()
                LogTextButton(title: "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(session.log.text, forType: .string)
                }
                LogTextButton(title: "Clear") {
                    session.log.clear()
                    session.seenErrors = 0
                }
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(BarStyle.quiet(scheme))
                        .frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Hide the log")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider().opacity(0.6)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(lines) { line in
                            LogRow(line: line).id(line.id)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .textSelection(.enabled)
                }
                .overlay {
                    if lines.isEmpty {
                        Text(errorsOnly ? "No problems." : "Nothing logged yet. What the app prints shows here.")
                            .font(.system(size: 11)).foregroundStyle(BarStyle.quiet(scheme))
                    }
                }
                .onAppear { if let last = lines.last { reader.scrollTo(last.id, anchor: .bottom) } }
                .onChange(of: lines.last?.id) { _, last in
                    if let last { reader.scrollTo(last, anchor: .bottom) }
                }
            }
        }
    }
}

private struct LogRow: View {
    let line: FlutterLogLine
    @Environment(\.colorScheme) private var scheme
    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(Self.time.string(from: line.date))
                .foregroundStyle(BarStyle.quiet(scheme).opacity(0.8))
            Text(line.text)
                .foregroundStyle(colour)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 11, design: .monospaced))
    }

    private var colour: Color {
        switch line.level {
        case .info: BarStyle.ink(scheme)
        case .warning: BarStyle.warning(scheme)
        case .error: BarStyle.error(scheme)
        case .tool: BarStyle.quiet(scheme)
        }
    }
}

private struct LogTextButton: View {
    let title: String
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Brand.blue)
        }
        .buttonStyle(.plain)
    }
}
