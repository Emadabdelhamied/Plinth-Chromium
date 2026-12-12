import AppKit
import SwiftUI

/// When a held ⌘Q quits. Pure.
struct QuitHold {
    static let duration: TimeInterval = 1
    private var start: TimeInterval?

    /// Only the key itself waits: the menu clicked, or picked with Return, quits at once.
    static func waits(setting: Bool, isKeyDown: Bool, commandHeld: Bool) -> Bool { setting && isKeyDown && commandHeld }

    /// True when this press starts a hold. The key repeating doesn't.
    mutating func press(at time: TimeInterval, isRepeat: Bool) -> Bool {
        guard !isRepeat else { return false }
        start = time
        return true
    }

    mutating func release() { start = nil }

    /// At the end of the wait: quit only if the same press is still down.
    mutating func finish(at time: TimeInterval, commandDown: Bool) -> Bool {
        guard let start, time - start >= Self.duration - 0.01 else { return false }
        self.start = nil
        return commandDown
    }
}

/// "Hold ⌘Q to quit". Only the menu item's key comes here; Sparkle's relaunch and logging out call
/// `terminate:` themselves and are never held up.
@MainActor
final class QuitConfirmation {
    private var hold = QuitHold()
    private var monitor: Any?
    private var deadline: DispatchWorkItem?
    private var dismissal: DispatchWorkItem?
    private var panel: NSPanel?
    /// Catches ⌘ let go where no event said so. A scripted check, with no real keyboard, replaces it.
    var commandDown: () -> Bool = { NSEvent.modifierFlags.contains(.command) }
    var isShowingHint: Bool { panel?.isVisible ?? false }

    /// A ⌘Q press; `quit` runs if it is still held after `QuitHold.duration`.
    func keyPressed(_ event: NSEvent, quit: @escaping @MainActor () -> Void) {
        guard hold.press(at: event.timestamp, isRepeat: event.isARepeat) else { return }
        showHint()
        let key = event.keyCode
        stopWatching()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyUp, .flagsChanged]) { [weak self] event in
            MainActor.assumeIsolated {
                if event.type == .keyUp ? event.keyCode == key : !event.modifierFlags.contains(.command) { self?.released() }
            }
            return event
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let quits = self.hold.finish(at: ProcessInfo.processInfo.systemUptime, commandDown: self.commandDown())
                self.released()
                if quits { quit() }
            }
        }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + QuitHold.duration, execute: work)
    }

    private func released() {
        hold.release()
        stopWatching()
        // The hint stays a moment after a tap, long enough to read.
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.panel?.orderOut(nil) } }
        dismissal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    private func stopWatching() {
        deadline?.cancel()
        deadline = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// A window of its own: it has to sit above the page's window, and show when no window is open.
    private func showHint() {
        dismissal?.cancel()
        let panel = panel ?? makePanel()
        self.panel = panel
        if let frame = (NSApp.keyWindow ?? NSApp.mainWindow)?.frame ?? NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.midY - panel.frame.height / 2))
        }
        panel.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let view = NSHostingView(rootView: Text("Hold ⌘Q to quit")
            .font(Brand.display(17))
            .foregroundStyle(Brand.paper)
            .padding(.horizontal, 24).padding(.vertical, 14)
            .background(Capsule().fill(Brand.ink.opacity(0.94)))
            .overlay(Capsule().strokeBorder(Brand.sand.opacity(0.35), lineWidth: 1)))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = view
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.identifier = NSUserInterfaceItemIdentifier("lintel.quit-hint")
        return panel
    }
}
