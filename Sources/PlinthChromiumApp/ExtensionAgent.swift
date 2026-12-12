import AppKit
import PlinthCEF
import PlinthExtensions

/// A hidden browser Plinth asks things of: Chromium's chrome://extensions (the list, turning extensions on
/// and off), its chrome://settings (clearing data), or a page of one extension (its toolbar button's state). Questions go over the page's own
/// DevTools session, inside the process: no debugging port is ever opened.
@MainActor
final class ExtensionAgent: NSObject, PCEFBrowserDelegate {
    private var browser: PCEFBrowser?
    private let ready: String
    private let address: String
    private var isReady = false
    /// Something the hidden page asked to open (an extension's page, say): an ordinary page instead.
    var open: (URL) -> Void = { _ in }
    var didClose: () -> Void = {}

    /// The profile's chrome://extensions. A Chromium page, so it is a window to extensions while it
    /// exists: it is closed as soon as it isn't needed.
    static func manager(profile: PCEFProfile) -> ExtensionAgent {
        ExtensionAgent(url: "chrome://extensions/", ready: ExtensionScripts.managerReady, profile: profile, kind: .page)
    }

    /// The profile's chrome://settings, for what only Chromium's own settings can do (clearing cookies and site data).
    static func settings(profile: PCEFProfile) -> ExtensionAgent {
        ExtensionAgent(url: "chrome://settings/clearBrowserData",
                       ready: "location.protocol === 'chrome:' && document.readyState === 'complete'",
                       profile: profile, kind: .page)
    }

    /// A page of the extension, which extensions don't count as a tab.
    static func probe(_ id: String, profile: PCEFProfile) -> ExtensionAgent {
        ExtensionAgent(url: ExtensionScripts.probeURL(id), ready: ExtensionScripts.extensionPageReady, profile: profile,
                       kind: .extension)
    }

    private init(url: String, ready: String, profile: PCEFProfile, kind: PCEFBrowserKind) {
        self.ready = ready
        address = url
        super.init()
        browser = PCEFBrowser(url: url, profile: profile, delegate: self, kind: kind)
    }

    var isClosed: Bool { browser == nil }

    func close() {
        browser?.close()
        browser = nil
    }

    // MARK: Asking

    /// One DevTools method on the hidden page; nil if it failed.
    private func call(_ method: String, _ params: [AnyHashable: Any]? = nil, timeout: TimeInterval = 8) async -> [AnyHashable: Any]? {
        guard let browser else { return nil }
        return await withCheckedContinuation { done in
            browser.callDevToolsMethod(method, params: params, timeout: timeout) { result, error in
                if let error { PCEFRuntime.log("extensions: \(method): \(error)") }
                done.resume(returning: result)
            }
        }
    }

    private func run(_ expression: String, gesture: Bool = false, timeout: TimeInterval) async -> Any? {
        let result = await call("Runtime.evaluate", ["expression": expression, "awaitPromise": true, "returnByValue": true,
                                                     "userGesture": gesture], timeout: timeout)
        if let problem = result?["exceptionDetails"] as? [AnyHashable: Any] {
            let exception = problem["exception"] as? [AnyHashable: Any]
            PCEFRuntime.log("extensions: script failed: \(exception?["description"] as? String ?? "unknown")")
            return nil
        }
        return (result?["result"] as? [AnyHashable: Any])?["value"]
    }

    /// Waits until the page has loaded and has its APIs.
    private func waitUntilReady() async -> Bool {
        if isReady { return browser != nil }
        for _ in 0..<80 {
            guard let browser else { return false }
            if browser.isCreated, !browser.isLoading, await run(ready, timeout: 3) as? Bool == true {
                isReady = true
                return true
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// The value of `expression` (promises are waited for), or nil if it threw or the page never came up.
    /// `gesture` is for what the person has just asked for, which Chromium only does on a click.
    func evaluate(_ expression: String, gesture: Bool = false, timeout: TimeInterval = 8) async -> Any? {
        guard await waitUntilReady() else { return nil }
        return await run(expression, gesture: gesture, timeout: timeout)
    }

    /// Runs `expression` in the extension's service worker (waking it first) and returns its value, as
    /// part of a click.
    func evaluateInWorker(of id: String, _ expression: String) async -> Any? {
        guard await waitUntilReady() else { return nil }
        // The same extension can be in several profiles: only this one's worker will do.
        let context = (await call("Target.getTargetInfo")?["targetInfo"] as? [AnyHashable: Any])?["browserContextId"] as? String
        _ = await call("ServiceWorker.enable")
        _ = await call("ServiceWorker.startWorker", ["scopeURL": "chrome-extension://\(id)/"])
        var target: String?
        for _ in 0..<30 where target == nil {
            let targets = await call("Target.getTargets")?["targetInfos"] as? [[AnyHashable: Any]] ?? []
            target = targets.first { info in
                ["service_worker", "background_page"].contains(info["type"] as? String ?? "")
                    && (info["url"] as? String)?.hasPrefix("chrome-extension://\(id)/") == true
                    && info["browserContextId"] as? String == context
            }?["targetId"] as? String
            if target == nil { try? await Task.sleep(for: .milliseconds(100)) }
        }
        _ = await call("ServiceWorker.disable")
        guard let target,
              let session = await call("Target.attachToTarget", ["targetId": target, "flatten": false])?["sessionId"] as? String
        else { return nil }
        let value = await send(expression, toSession: session)
        browser?.devToolsEventHandler = nil
        _ = await call("Target.detachFromTarget", ["sessionId": session])
        return value
    }

    /// Evaluates in an attached target: the answer comes back as an event of this session.
    private func send(_ expression: String, toSession session: String) async -> Any? {
        let message: [String: Any] = ["id": 1, "method": "Runtime.evaluate",
                                      "params": ["expression": expression, "awaitPromise": true, "returnByValue": true,
                                                 "userGesture": true]]
        guard let browser, let data = try? JSONSerialization.data(withJSONObject: message) else { return nil }
        let waiting = OneAnswer()
        return await withCheckedContinuation { done in
            waiting.continuation = done
            browser.devToolsEventHandler = { method, params in
                guard method == "Target.receivedMessageFromTarget", params["sessionId"] as? String == session,
                      let text = params["message"] as? String,
                      let reply = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                      (reply["id"] as? Int) == 1 else { return }
                let result = (reply["result"] as? [String: Any])?["result"] as? [String: Any]
                waiting.finish(result?["value"])
            }
            let params: [AnyHashable: Any] = ["sessionId": session, "message": String(decoding: data, as: UTF8.self)]
            browser.callDevToolsMethod("Target.sendMessageToTarget", params: params, timeout: 6) { _, error in
                if error != nil { MainActor.assumeIsolated { waiting.finish(nil) } }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { waiting.finish(nil) }
        }
    }

    // MARK: PCEFBrowserDelegate

    func browser(_ browser: PCEFBrowser, openURL url: String, disposition: PCEFOpenDisposition, userGesture: Bool) -> Bool {
        if let url = URL(string: url) { open(url) }
        return true
    }
    // The hidden page stays where Plinth put it.
    func browser(_ browser: PCEFBrowser, shouldNavigateTo url: String, linkClick: Bool, isRedirect: Bool) -> Bool {
        url.hasPrefix(address)
    }
    func browserDidClose(_ browser: PCEFBrowser) {
        self.browser = nil
        didClose()
    }
    func browser(_ browser: PCEFBrowser, didChangeAddress address: String) {}
    func browser(_ browser: PCEFBrowser, didChangeTitle title: String) {}
    func browser(_ browser: PCEFBrowser, didChangeFaviconURL url: String?) {}
    func browserLoadingStateChanged(_ browser: PCEFBrowser) {}
    func browser(_ browser: PCEFBrowser, didChangeProgress progress: Double) {}
    func browser(_ browser: PCEFBrowser, fullscreenChanged fullscreen: Bool) {}
    func browser(_ browser: PCEFBrowser, handleKeyEquivalent event: NSEvent) -> Bool { false }
    func browserHostWindowReady(_ browser: PCEFBrowser) {}
    func browserDidActivate(_ browser: PCEFBrowser) {}
}

/// A continuation that is resumed once, by whichever answer comes first.
@MainActor
private final class OneAnswer {
    var continuation: CheckedContinuation<Any?, Never>?
    func finish(_ value: Any?) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
