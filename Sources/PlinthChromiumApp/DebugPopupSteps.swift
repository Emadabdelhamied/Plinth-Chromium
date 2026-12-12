import AppKit
import PlinthCEF
import PlinthModel

extension DebugSteps {
    /// popup state|close|expand|split|back|reload|clickout|escape|cmdw|eval <js>|click <css>: the popup card
    /// (see the list in DebugSteps.swift).
    static func runPopup(_ arg: String, _ app: ChromiumApp, _ wid: WindowID) async {
        guard let controller = app.controller(for: wid) else { log("popup: no window"); return }
        let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
        let card = controller.popupCard
        let popup = card?.popup
        switch parts.first ?? "state" {
        case "state":
            let host = popup?.browser.hostWindow
            log("popup: showing=\(popup != nil) open=\(app.popups.stacks.all.count) url=\(popup?.url?.absoluteString ?? "-") "
                + "loading=\(popup?.isLoading ?? false) attached=\(host?.parent === controller.window) "
                + "frame=\(host.map { NSStringFromRect($0.frame) } ?? "-") window=\(NSStringFromRect(controller.window.frame)) "
                + "fullScreen=\(controller.window.styleMask.contains(.fullScreen)) key=\(controller.popupHasKeyboard) "
                + "topLevel=\(NSApp.windows.filter { $0.isVisible && $0.parent == nil }.map { $0.identifier?.rawValue ?? String(describing: type(of: $0)) }) "
                + "downloads=\(app.downloads.list.items.map(\.filename))")
        case "close": log("popup: close \(controller.closePopup())")
        case "expand", "split":
            let browser = popup?.browser
            controller.expandPopup(split: parts[0] == "split")
            let page = app.store.window(wid)?.selectedPageID
            log("popup: \(parts[0]) sameBrowser=\(browser != nil && page.flatMap { app.pool.existing($0) } === browser) "
                + "split=\(app.store.window(wid)?.split != nil) shown=\(controller.shown.compactMap { app.store.page($0)?.name })")
        case "back": popup?.browser.goBack()
        case "reload": app.menuReload(nil)
        case "clickout":
            guard let window = card?.window, popup != nil else { log("popup: none"); return }
            post(.leftMouseDown, at: NSPoint(x: 4, y: 4), in: window)
            post(.leftMouseUp, at: NSPoint(x: 4, y: 4), in: window)
            try? await Task.sleep(for: .milliseconds(400))
            log("popup: clickout showing=\(controller.popupCard?.popup != nil)")
        case "button":
            // button <n>: a real click on the n-th round button (0 close, 1 open as page, 2 split).
            guard let card, popup != nil, parts.count > 1, let n = Int(parts[1]), (0..<3).contains(n) else { log("popup: none"); return }
            let frame = PopupLayout.buttonFrames(beside: card.model.card)[n]
            let point = NSPoint(x: frame.midX, y: frame.midY)
            post(.leftMouseDown, at: point, in: card.window)
            post(.leftMouseUp, at: point, in: card.window)
            try? await Task.sleep(for: .milliseconds(600))
            log("popup: button \(n) showing=\(controller.popupCard?.popup != nil) pages=\(app.store.window(wid)?.sites.flatMap(\.pages).count ?? 0) split=\(app.store.window(wid)?.split != nil)")
        case "escape", "cmdw":
            guard let host = popup?.browser.hostWindow else { log("popup: none"); return }
            host.makeKey()
            popup?.browser.focus()
            try? await Task.sleep(for: .milliseconds(300))
            let command = parts[0] == "cmdw"
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: command ? [.command] : [],
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber,
                                            context: nil, characters: command ? "w" : "\u{1B}",
                                            charactersIgnoringModifiers: command ? "w" : "\u{1B}", isARepeat: false,
                                            keyCode: command ? 13 : 53) {
                NSApp.postEvent(event, atStart: false)
            }
            try? await Task.sleep(for: .milliseconds(500))
            log("popup: \(parts[0]) showing=\(controller.popupCard?.popup != nil)")
        case "eval":
            guard let browser = popup?.browser, parts.count > 1 else { log("popup: none"); return }
            let value: Any? = await withCheckedContinuation { done in browser.evaluateJavaScript(parts[1]) { done.resume(returning: $0) } }
            log("popup eval: \(value.map { String(describing: $0) } ?? "nil")")
        case "click":
            guard let browser = popup?.browser, let host = browser.hostWindow, parts.count > 1 else { log("popup: none"); return }
            guard let point = await elementCentre(parts[1], in: browser, window: host) else { log("popup: \(parts[1]) not found"); return }
            host.makeKey()
            browser.focus()
            try? await Task.sleep(for: .milliseconds(200))
            post(.leftMouseDown, at: point, in: host)
            try? await Task.sleep(for: .milliseconds(60))
            post(.leftMouseUp, at: point, in: host)
            try? await Task.sleep(for: .milliseconds(500))
            log("popup: clicked \(parts[1])")
        default:
            log("popup: unknown \(arg)")
        }
    }

    private static func post(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) {
        if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
            NSApp.postEvent(event, atStart: false)
        }
    }
}
