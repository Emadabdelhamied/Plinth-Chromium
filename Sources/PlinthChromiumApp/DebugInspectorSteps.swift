import AppKit
import PlinthCEF
import PlinthModel

extension DebugSteps {
    /// inspect [state|close|width <points>|key w|i|mod]: Developer Tools (see the list in DebugSteps.swift).
    static func runInspect(_ arg: String, _ app: ChromiumApp, _ wid: WindowID) async {
        func log(_ text: String) { print("[steps] \(text)"); fflush(stdout) }
        guard let controller = app.controller(for: wid) else { log("inspect: no window"); return }
        let selected = app.store.window(wid)?.selectedPageID
        // The selected page's panel, else (a split) any that shows.
        let inspected = selected.flatMap { controller.chrome.inspectors[$0] == nil ? nil : $0 } ?? controller.chrome.inspectors.keys.first
        let words = arg.split(separator: " ").map(String.init)
        switch words.first {
        case nil:
            app.menuDevTools(nil)
            try? await Task.sleep(for: .milliseconds(300))
            log("inspect: toggled")
        case "state":
            var lines = app.pool.loadedPageIDs.compactMap { id -> String? in
                guard let browser = app.pool.existing(id), let tools = browser.inspectorWindow else { return nil }
                let panel = controller.chrome.inspectors[id].map {
                    "panel=\(NSStringFromRect($0.panel)) page=\(NSStringFromRect($0.page))"
                } ?? "panel=-"
                return "docked \(app.store.page(id)?.name ?? "-") \(panel) window=\(NSStringFromRect(tools.frame)) "
                    + "visible=\(tools.isVisible) child=\(tools.parent != nil) key=\(tools.isKeyWindow)"
            }
            lines += NSApp.windows.filter { $0.isVisible && ["plinth.devtools", "plinth.floating-popup"].contains($0.identifier?.rawValue ?? "") }
                .map { "window \($0.identifier?.rawValue ?? "-") \(NSStringFromRect($0.frame)) title=\($0.title)" }
            log("inspect: " + (lines.isEmpty ? "none" : lines.joined(separator: "; "))
                + " | url=\(selected.flatMap { app.store.page($0)?.url.absoluteString } ?? "-") "
                + "attached=\(controller.chrome.attached.values.map { NSStringFromRect($0) }) "
                + "saved=\(app.prefs.value.inspectorWidth.map { "\($0)" } ?? "-")")
        case "close":
            let id = inspected
            id.flatMap { app.pool.existing($0) }?.closeInspector()
            log("inspect: closing \(id == nil ? 0 : 1)")
        case "width":
            guard let id = inspected, let frames = controller.chrome.inspectors[id], words.count == 2,
                  let width = Double(words[1]) else { log("inspect: no panel"); return }
            controller.dragInspectorEdge(of: id, to: frames.room.maxX - width - ContentGeometry.margin / 2)
            controller.endInspectorDrag()
            log("inspect: width \(controller.chrome.inspectors[id].map { "\($0.panel.width)" } ?? "-")")
        case "key":
            guard let id = inspected, let tools = app.pool.existing(id)?.inspectorWindow, words.count == 2 else {
                log("inspect: no panel"); return
            }
            app.pool.existing(id)?.focusInspector()
            try? await Task.sleep(for: .milliseconds(200))
            let wasKey = tools.isKeyWindow
            // mod: ⌘ pressed and let go by itself.
            let presses: [(NSEvent.EventType, NSEvent.ModifierFlags, String, UInt16)] = switch words[1] {
            case "i": [(.keyDown, [.command, .option], "i", 34)]
            case "mod": [(.flagsChanged, [.command], "", 55), (.flagsChanged, [], "", 55)]
            default: [(.keyDown, [.command], "w", 13)]
            }
            for (type, flags, characters, code) in presses {
                if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: tools.windowNumber,
                                                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                                isARepeat: false, keyCode: code) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
            log("inspect: key \(words[1]) (panel was key: \(wasKey))")
        default:
            log("inspect: unknown \(arg)")
        }
    }
}
