import AppKit
import PlinthModel

/// Scripted steps for the command bar (see DebugSteps.swift): location (⌘L) · type <text> · up · down ·
/// return [cmd|option] · head <query> · newwindow · window <n> · minimise <n> · closewindow <n> · tabs ·
/// appearance light|dark
@MainActor
extension DebugSteps {
    /// Runs one step, or returns false if it isn't one of these.
    static func runSearch(_ command: String, _ arg: String, _ app: ChromiumApp) async -> Bool {
        let store = app.store!
        let controller = app.keyController
        // The command bar's text field, while it is open.
        let editor = controller?.overlay.firstResponder as? NSTextView
        let nth = { (n: String) -> WindowID? in
            let index = (Int(n) ?? 1) - 1
            return store.windows.indices.contains(index) ? store.windows[index].id : nil
        }
        switch command {
        case "appearance":
            NSApp.appearance = NSAppearance(named: arg == "dark" ? .darkAqua : .aqua)
        case "location":
            controller?.openCommandBar(newPage: false)
        case "type":
            // One character at a time, as typing would; the first replaces whatever is selected.
            guard let editor else { log("type: no text field"); return true }
            for character in arg {
                editor.insertText(String(character), replacementRange: editor.selectedRange())
                try? await Task.sleep(for: .milliseconds(30))
            }
            try? await Task.sleep(for: .milliseconds(500))
        case "up", "down":
            guard let editor else { log("\(command): no text field"); return true }
            editor.doCommand(by: command == "up" ? #selector(NSResponder.moveUp(_:)) : #selector(NSResponder.moveDown(_:)))
            try? await Task.sleep(for: .milliseconds(300))
        case "return":
            guard let editor, let overlay = controller?.overlay else { log("return: no text field"); return true }
            if arg == "cmd" {
                // ⌘↩ is caught by the field's event monitor, so it has to go through the app's queue.
                if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: overlay.windowNumber,
                                                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
                    NSApp.postEvent(event, atStart: false)
                }
            } else {
                editor.doCommand(by: arg == "option" ? #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))
                                                     : #selector(NSResponder.insertNewline(_:)))
            }
            try? await Task.sleep(for: .milliseconds(600))
        case "head":
            // The rows the command bar would lead with, nearest the field first; * marks what Return does.
            guard let id = controller?.windowID else { return true }
            let results = app.bookmarks.results(for: arg, amid: store.suggestions(for: arg, limit: 7)).filter { !$0.isBookmark }
            let head = store.commandHead(for: arg, results: results, in: id)
            let leading = head.leading.enumerated().map { index, item in
                let text = switch item {
                case .literal: "literal"
                case .action(let action): "\(action.kind) \(action.result.title)"
                case .result(let result): "result \(result.title)"
                }
                return (index == head.selection ? "*" : "") + text
            }
            log("head '\(arg)': \(leading.joined(separator: " | ")) || \(head.rest.map(\.title).joined(separator: " | "))")
        case "newwindow":
            app.newWindow()
            if let id = store.windows.last?.id { app.mainWindowBecameKey(id) }
        case "window":
            if let id = nth(arg), let other = app.controller(for: id) {
                other.window.makeKeyAndOrderFront(nil)
                app.mainWindowBecameKey(id)
            }
        case "minimise":
            if let id = nth(arg) { app.controller(for: id)?.window.miniaturize(nil) }
        case "closewindow":
            if let id = nth(arg) { app.controller(for: id)?.window.close() }
        case "tabs":
            for (index, window) in store.windows.enumerated() {
                let pages = window.sites.flatMap(\.pages).map { ($0.id == window.selectedPageID ? "*" : "") + $0.name }
                let pin = store.pins.first { $0.page.id == window.selectedPageID }.map { " selectedPin=\($0.name)" } ?? ""
                let w = app.controller(for: window.id)?.window
                log("tabs \(index + 1): private=\(window.isPrivate) pages=\(pages)\(pin) current=\(controller?.windowID == window.id) "
                    + "visible=\(w?.isVisible ?? false) minimised=\(w?.isMiniaturized ?? false) order=\(w.flatMap { NSApp.orderedWindows.firstIndex(of: $0) } ?? -1)")
            }
            log("tabs: shelf=\(store.shelf.flatMap { $0.pages.map(\.name) }) panel=\(controller.map { String(describing: $0.chrome.panel) } ?? "-")")
        default:
            return false
        }
        return true
    }
}
