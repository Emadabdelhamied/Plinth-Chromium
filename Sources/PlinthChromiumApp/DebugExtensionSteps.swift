import AppKit
import PlinthCEF
import PlinthExtensions

/// Scripted checks for extensions (see DebugSteps.swift). Extensions are named by any part of their name.
/// A script can be given as `@/path/to/file.js`, since steps are split on ";".
///
/// extensions · extpin <name> · extunpin <name> · extclick <name> · extstate · extdisable <name> ·
/// extenable <name> · extremove <name> · extoptions <name> · extmenu show|hide · popupstate · popupjs <js> ·
/// popupeval <js> · popupshot <file> · popupclose · tool <name> <url> · toolclose <name> · tooleval <name> <js> ·
/// pageeval <js> · cdp <name|page|popup> <method> [json] · activepage · snap <file> [window] · axwindows ·
/// axpress <button label> · newwindow · winclick <x> <y> · lookas light|dark
///
/// They only run on a scratch profile (PLINTH_STORAGE): they can remove extensions and answer permission
/// prompts.
extension DebugSteps {
    private static var tools: [String: PCEFBrowser] = [:]
    private static let toolDelegate = DebugToolDelegate()

    static func runExtensions(_ command: String, _ arg: String, _ app: ChromiumApp) async -> Bool {
        let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
        let first = parts.first ?? ""
        let rest = parts.count > 1 ? parts[1] : ""
        let window = app.keyWindowID
        let state = window.flatMap { app.extensions.profile(for: $0) }
        func page() -> PCEFBrowser? {
            window.flatMap { app.store.window($0)?.selectedPageID }.flatMap { app.pool.existing($0) }
        }
        func found(_ name: String) -> InstalledExtension? {
            let item = state?.items.first { $0.name.localizedCaseInsensitiveContains(name) || $0.id == name }
            if item == nil { log("\(command): no extension like \(name)") }
            return item
        }
        func script(_ text: String) -> String {
            guard text.hasPrefix("@") else { return text }
            return (try? String(contentsOfFile: String(text.dropFirst()), encoding: .utf8)) ?? ""
        }
        guard ProcessInfo.processInfo.environment["PLINTH_STORAGE"] != nil else { return false }
        switch command {
        case "extensions":
            if let state { await app.extensions.refresh(state) }
            log("extensions (profile \(state?.directory.lastPathComponent ?? "none")): " + (state?.items ?? []).map { item in
                "\(item.name) [\(item.id)] \(item.isEnabled ? "on" : "off")\(state?.pins.isPinned(item.id) == true ? " pinned" : "")"
                    + " action=\(item.hasAction) popup=\(item.popupPath ?? "-") options=\(item.optionsURL?.lastPathComponent ?? "-")"
                    + " icon=\(item.iconFile?.lastPathComponent ?? "-") permissions=\(item.permissions)"
            }.joined(separator: " | "))
        case "extpin", "extunpin":
            if let window, let item = found(arg) { app.extensions.setPinned(item.id, command == "extpin", in: window) }
        case "extclick":
            if let window, let item = found(arg), let c = app.keyController {
                // Where the dock's strip puts the first button.
                let frame = c.window.frame
                app.extensions.activate(item.id, in: window,
                                        anchor: NSRect(x: frame.maxX - 70, y: frame.maxY - 32, width: 28, height: 28))
            }
        case "extstate":
            guard let window, let state else { log("extstate: no profile"); return true }
            log("extstate: " + state.toolbar.map { item in
                let s = app.extensions.state(of: item.id, in: window)
                return "\(item.name): badge='\(s?.badgeText ?? "-")' bg=\(s.map { "\($0.background.red),\($0.background.green),\($0.background.blue)" } ?? "-")"
                    + " title='\(ToolbarClick.tooltip(item, state: s).replacingOccurrences(of: "\n", with: " / "))'"
                    + " enabled=\(s.map { String($0.isEnabled) } ?? "-") popup=\(s?.popupAddress ?? "-")"
            }.joined(separator: " | "))
        case "extdisable", "extenable":
            if let window, let item = found(arg) { app.extensions.setEnabled(item.id, command == "extenable", in: window) }
        case "extremove":
            if let window, let item = found(arg) { app.extensions.remove(item.id, in: window, confirmed: true) }
        case "extoptions":
            if let window, let item = found(arg) { app.extensions.openOptions(item.id, in: window) }
        case "extmenu":
            if let window { app.extensions.menuRequest = .init(window: window, show: arg != "hide") }
        case "popupstate":
            let browser = app.extensions.popupBrowser
            let host = browser?.hostWindow
            log("popupstate: id=\(app.extensions.openPopupID ?? "-") address=\(browser?.address ?? "-") title=\(browser?.title ?? "-") "
                + "frame=\(host.map { NSStringFromRect($0.frame) } ?? "-") visible=\(host?.isVisible ?? false) alpha=\(host?.alphaValue ?? 0)")
        case "popupjs":
            app.extensions.popupBrowser?.executeJavaScript(arg)
        case "popupeval":
            guard let browser = app.extensions.popupBrowser else { log("popupeval: no popup"); return true }
            await evaluate(script(arg), in: browser, label: "popup")
        case "popupclose":
            app.extensions.closePopup()
        case "tool":
            // A hidden browser of our own, for asking an extension page things.
            tools[first]?.close()
            tools[first] = PCEFBrowser(url: rest, profile: .shared, delegate: toolDelegate,
                                       kind: rest.hasPrefix("chrome-extension:") ? .extension : .page)
        case "toolclose":
            tools.removeValue(forKey: first)?.close()
        case "tooleval":
            guard let browser = tools[first] else { log("tooleval: no tool \(first)"); return true }
            await evaluate(script(rest), in: browser, label: first)
        case "pageeval":
            guard let browser = page() else { log("pageeval: no page"); return true }
            await evaluate(script(arg), in: browser, label: "page")
        case "cdp":
            let more = rest.split(separator: " ", maxSplits: 1).map(String.init)
            let target = first == "page" ? page() : first == "popup" ? app.extensions.popupBrowser : tools[first]
            guard let target, let method = more.first else { log("cdp: no target"); return true }
            let params = more.count > 1
                ? (try? JSONSerialization.jsonObject(with: Data(script(more[1]).utf8))) as? [AnyHashable: Any] : nil
            let text: String = await withCheckedContinuation { done in
                target.callDevToolsMethod(method, params: params, timeout: 10) { result, error in
                    done.resume(returning: error.map { "error: \($0)" } ?? DebugSteps.json(result ?? [:]))
                }
            }
            log("cdp \(method): \(text.prefix(6000))")
        case "popupshot":
            // popupshot <file.jpg>: the popup as Chromium draws it.
            guard let browser = app.extensions.popupBrowser else { log("popupshot: no popup"); return true }
            let image: Data? = await withCheckedContinuation { done in browser.captureSnapshot { done.resume(returning: $0) } }
            try? image?.write(to: URL(fileURLWithPath: arg))
            log("popupshot: \(image?.count ?? 0) bytes")
        case "snap":
            // snap <file.png> [part of a window's class or id]: Plinth's own drawing of one of its windows
            // (not the pages'), which works with the display asleep.
            let match = rest.isEmpty ? "plinth.main" : rest
            guard let target = NSApp.windows.last(where: { w in
                      w.isVisible && "\(type(of: w)) \(w.identifier?.rawValue ?? "-")".contains(match)
                  }), let view = target.contentView?.superview ?? target.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                log("snap: no window like \(match)")
                return true
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: first))
            log("snap: \(type(of: target)) \(NSStringFromRect(target.frame))")
        case "axwindows", "axpress":
            // Reads Chromium's own dialogs (the Web Store's permission prompt) through accessibility, and
            // `axpress <label>` presses one of their buttons.
            for w in NSApp.windows where w.isVisible && w.frame.minX > -10000 {
                var found: [(text: String, element: NSObject)] = []
                if let view = w.contentView { walk(view, depth: 0, into: &found) }
                if command == "axpress" {
                    guard let button = found.first(where: { $0.text == "Button:\(arg)" })?.element else { continue }
                    press(button)
                    log("axpress \(arg): pressed in \(type(of: w))")
                    return true
                }
                let order = NSApp.orderedWindows.firstIndex(of: w).map(String.init) ?? "-"
                log("axwindow \(type(of: w)) \(NSStringFromRect(w.frame)) parent=\(w.parent.map { String(describing: type(of: $0)) } ?? "-") "
                    + "sheetParent=\(w.sheetParent.map { String(describing: type(of: $0)) } ?? "-") "
                    + "level=\(w.level.rawValue) order=\(order) key=\(w.isKeyWindow): \(found.map(\.text).joined(separator: " | "))")
            }
            if command == "axpress" { log("axpress \(arg): no such button") }
        case "lookas":
            // lookas light|dark: the app's appearance for this run, for pictures of both.
            NSApp.appearance = NSAppearance(named: arg == "light" ? .aqua : .darkAqua)
        case "newwindow":
            app.newWindow()
        case "winclick":
            // winclick <x> <y>: a click in the key window, in points from its top left, through AppKit.
            let words = arg.split(separator: " ").compactMap { Double($0) }
            guard words.count == 2, let target = app.keyController?.window else { log("winclick: x y"); return true }
            let point = NSPoint(x: words[0], y: target.frame.height - words[1])
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: target.windowNumber, context: nil, eventNumber: 0,
                                                  clickCount: 1, pressure: 1) {
                    target.sendEvent(event)
                }
                try? await Task.sleep(for: .milliseconds(120))
            }
        case "activepage":
            // Tells Chromium the page's window has the keyboard, as in a front app, without taking the screen.
            page()?.setActsAsActiveWindow(true)
        default:
            return false
        }
        return true
    }

    /// Labelled accessibility elements under `element`.
    private static func walk(_ element: NSObject, depth: Int, into found: inout [(text: String, element: NSObject)]) {
        guard depth < 14, found.count < 60 else { return }
        func value(_ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
        }
        let role = (value("accessibilityRole") as? String ?? "").replacingOccurrences(of: "AX", with: "")
        let label = ["accessibilityTitle", "accessibilityLabel", "accessibilityValue"]
            .compactMap { value($0) as? String }.first { !$0.isEmpty }
        if let label { found.append(("\(role):\(label)", element)) }
        for case let child as NSObject in value("accessibilityChildren") as? [Any] ?? [] {
            walk(child, depth: depth + 1, into: &found)
        }
    }

    private static func press(_ element: NSObject) {
        let modern = NSSelectorFromString("accessibilityPerformPress")
        let classic = NSSelectorFromString("accessibilityPerformAction:")
        if element.responds(to: classic) { element.perform(classic, with: NSAccessibility.Action.press.rawValue) }
        else if element.responds(to: modern) { element.perform(modern) }
    }

    private static func evaluate(_ expression: String, in browser: PCEFBrowser, label: String) async {
        let params: [AnyHashable: Any] = ["expression": expression, "awaitPromise": true, "returnByValue": true,
                                          "userGesture": true]
        let text: String = await withCheckedContinuation { done in
            browser.callDevToolsMethod("Runtime.evaluate", params: params, timeout: 20) { result, error in
                if let error { done.resume(returning: "error: \(error)"); return }
                if let exception = result?["exceptionDetails"] {
                    done.resume(returning: "exception: \(DebugSteps.json(exception))")
                    return
                }
                let value = (result?["result"] as? [AnyHashable: Any])?["value"]
                done.resume(returning: value.map { DebugSteps.json($0) } ?? "undefined")
            }
        }
        log("eval \(label): \(text.prefix(8000))")
    }

    nonisolated static func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]) else {
            return String(describing: value)
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// A hidden debug browser needs a delegate; it logs what it opens and otherwise stays quiet.
@MainActor
private final class DebugToolDelegate: NSObject, PCEFBrowserDelegate {
    func browser(_ browser: PCEFBrowser, didChangeAddress address: String) { DebugSteps.log("tool address \(address)") }
    func browser(_ browser: PCEFBrowser, didChangeTitle title: String) {}
    func browser(_ browser: PCEFBrowser, didChangeFaviconURL url: String?) {}
    func browserLoadingStateChanged(_ browser: PCEFBrowser) {}
    func browser(_ browser: PCEFBrowser, didChangeProgress progress: Double) {}
    func browser(_ browser: PCEFBrowser, openURL url: String, disposition: PCEFOpenDisposition, userGesture: Bool) -> Bool { true }
    func browser(_ browser: PCEFBrowser, fullscreenChanged fullscreen: Bool) {}
    func browser(_ browser: PCEFBrowser, shouldNavigateTo url: String, linkClick: Bool, isRedirect: Bool) -> Bool { true }
    func browser(_ browser: PCEFBrowser, handleKeyEquivalent event: NSEvent) -> Bool { false }
    func browserDidClose(_ browser: PCEFBrowser) {}
    func browserHostWindowReady(_ browser: PCEFBrowser) {}
    func browserDidActivate(_ browser: PCEFBrowser) {}
}
