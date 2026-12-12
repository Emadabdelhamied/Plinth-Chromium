import AppKit
import Observation
import SwiftUI
import PlinthPanels

// A popup's card: a window of its own, a child of the Lintel window over the page area only (so the
// sidebar and dock stay usable), with the popup's Chromium window placed over the card's body:
//
//   pages · this window (a dimmed backdrop, the card's bar and the buttons) · the popup's own window ·
//   the overlay (which rounds that window's corners)

@MainActor
@Observable
final class PopupCardModel {
    var popup: PopupPage?
    /// The card within this window (origin bottom-left).
    var card: CGRect = .zero
    var backdropRadius: CGFloat = 0
}

/// Escape and the card's buttons; clicks work while the popup's page has the keyboard.
@MainActor
final class PopupCard {
    let window: PeekWindow
    let model = PopupCardModel()
    private unowned let host: BrowserWindowController
    private var keyMonitor: Any?

    var popup: PopupPage? { model.popup }

    init(host: BrowserWindowController) {
        self.host = host
        window = PeekWindow(contentRect: host.window.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.onEscape = { [weak host] in host?.closePopup() }
        let root = FirstClickHostingView(rootView: PopupRoot(model: model, host: host, isPrivate: host.isPrivate))
        root.sizingOptions = []
        window.contentView = root
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  let page = self.popup?.browser.hostWindow, event.window === page || NSApp.keyWindow === page else { return event }
            self.host.closePopup()
            return nil
        }
    }

    /// Places the card over `area` (the page area, in the Lintel window's content coordinates) and the popup's
    /// page over the card. Returns where that page is, in the same coordinates, once it has a window.
    func show(_ popup: PopupPage, over area: CGRect, radius: CGFloat, in parent: NSWindow) -> CGRect? {
        if model.popup !== popup {
            model.popup?.browser.attach(to: nil, frame: .zero, cornerRadius: 0)
            model.popup = popup
        }
        let frame = parent.convertToScreen(area)
        if window.frame != frame { window.setFrame(frame, display: true) }
        let card = PopupLayout.cardFrame(in: area.size)
        if model.card != card { model.card = card }
        if model.backdropRadius != radius { model.backdropRadius = radius }
        if window.parent !== parent { parent.addChildWindow(window, ordered: .above) }
        guard popup.browser.hostWindow != nil else { return nil }
        let page = PopupLayout.pageFrame(inCard: card).offsetBy(dx: area.minX, dy: area.minY)
        popup.browser.attach(to: parent, frame: parent.convertToScreen(page), cornerRadius: PopupLayout.pageRadius)
        return page
    }

    /// Off screen; the popup stays open.
    func hide() {
        model.popup?.browser.attach(to: nil, frame: .zero, cornerRadius: 0)
        model.popup = nil
        window.parent?.removeChildWindow(window)
        window.orderOut(nil)
    }

    func tearDown() {
        hide()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}

// MARK: - Views

private struct PopupRoot: View {
    let model: PopupCardModel
    let host: BrowserWindowController
    let isPrivate: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let card = model.card
            let palette = PanelPalette(isPrivate ? .dark : scheme)
            let flip = { (r: CGRect) in CGRect(x: r.minX, y: geo.size.height - r.maxY, width: r.width, height: r.height) }
            ZStack(alignment: .topLeading) {
                // Not fully clear: the window server sends clicks on clear pixels to the window below.
                RoundedRectangle(cornerRadius: model.backdropRadius, style: .continuous)
                    .fill(Color.black.opacity(0.3))
                    .contentShape(Rectangle())
                    .onTapGesture { host.clickedPopupBackdrop() }
                    .accessibilityLabel("Close popup")
                    .accessibilityAddTraits(.isButton)
                if let popup = model.popup {
                    let r = flip(card)
                    PopupCardBody(popup: popup, palette: palette, accent: host.app.accent(isPrivate ? .dark : scheme))
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                    let buttons = PopupLayout.buttonFrames(beside: card).map(flip)
                    ForEach(Array(zip(PopupButton.allCases, buttons)), id: \.0) { button, frame in
                        PopupRoundButton(button: button, palette: palette) { host.press(button) }
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY)
                    }
                }
            }
        }
        .ignoresSafeArea()
        .preferredColorScheme(isPrivate ? .dark : nil)
    }
}

enum PopupButton: CaseIterable, Hashable {
    case close, expand, split

    var symbol: String {
        switch self {
        case .close: "xmark"
        case .expand: "arrow.up.left.and.arrow.down.right"
        case .split: "rectangle.split.2x1"
        }
    }

    var label: String {
        switch self {
        case .close: "Close popup (esc)"
        case .expand: "Open as Page (⇧⌘↩)"
        case .split: "Open in Split View"
        }
    }
}

private struct PopupRoundButton: View {
    let button: PopupButton
    let palette: PanelPalette
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: button.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(hovering ? palette.fill : palette.surface, in: Circle())
                .overlay(Circle().strokeBorder(palette.border, lineWidth: 1))
                .contentShape(Circle())
                .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(button.label)
        .accessibilityLabel(button.label)
    }
}

/// The card: a thin bar with back, forward, reload and the address. The popup's window covers the rest.
private struct PopupCardBody: View {
    let popup: PopupPage
    let palette: PanelPalette
    let accent: Color

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PopupLayout.cardRadius, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                barButton("chevron.left", "Back", enabled: popup.canGoBack) { popup.browser.goBack() }
                barButton("chevron.right", "Forward", enabled: popup.canGoForward) { popup.browser.goForward() }
                barButton(popup.isLoading ? "xmark" : "arrow.clockwise", popup.isLoading ? "Stop" : "Reload", enabled: true) {
                    if popup.isLoading { popup.browser.stopLoading() } else { popup.browser.reload() }
                }
                Text(popup.url?.absoluteString ?? "")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .center)
                // Balances the three buttons, so the address sits in the middle.
                Color.clear.frame(width: 84, height: 1)
            }
            .padding(.horizontal, 8)
            .frame(height: PopupLayout.barHeight)
            .overlay(alignment: .bottomLeading) {
                GeometryReader { proxy in
                    Rectangle().fill(accent)
                        .frame(width: proxy.size.width * min(max(popup.progress, 0.05), 1), height: 2)
                        .opacity(popup.isLoading ? 1 : 0)
                        .frame(maxHeight: .infinity, alignment: .bottomLeading)
                }
                .allowsHitTesting(false)
            }
            Spacer(minLength: 0)
        }
        .background(palette.inputFill, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(palette.border, lineWidth: 1).allowsHitTesting(false))
        .shadow(color: palette.shadow, radius: 16, y: 8)
        // Clicks on the card must not reach the backdrop under it.
        .contentShape(shape)
        .onTapGesture {}
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Popup")
    }

    private func barButton(_ symbol: String, _ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(enabled ? palette.primary : palette.tertiary.opacity(0.5))
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(label)
    }
}
