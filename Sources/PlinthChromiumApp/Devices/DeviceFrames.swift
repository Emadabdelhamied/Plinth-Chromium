import AppKit
import Observation
import PlinthCEF
import PlinthModel

/// The device frame (View ▸ Device Frame, ⇧⌘M, or the Flutter bar's phone button): a page shown as a phone,
/// tablet or screen. Its own window shrinks to the device's screen, centred in the page's room, and its
/// DevTools session gets the device's size, pixel ratio, touch, user agent and colour scheme, so the page
/// lays out and behaves as it would there. The toolbar and bezel around it are drawn in Lintel's window
/// (DeviceStage.swift), which the page no longer covers.
@MainActor
@Observable
final class DeviceFrames {
    /// Where a framed page sits in its window, in the window's view coordinates.
    struct Stage: Equatable {
        /// The page's whole room.
        var room: CGRect
        /// The page's own window: the device's screen.
        var screen: CGRect
        var scale: CGFloat
    }

    @ObservationIgnored unowned let app: ChromiumApp
    /// Framed pages, and how.
    private(set) var states: [PageID: DeviceFrameState] = [:]
    /// The framed pages on screen, per window.
    private(set) var stages: [WindowID: [PageID: Stage]] = [:]
    /// What each page's session was last told, and the browser it was told to (a page that slept and woke
    /// has a new one, which knows nothing).
    @ObservationIgnored private var sent: [PageID: (browser: ObjectIdentifier, emulation: DeviceEmulation)] = [:]
    @ObservationIgnored private var wanted: [PageID: DeviceEmulation] = [:]
    @ObservationIgnored private var syncScheduled = false

    init(app: ChromiumApp) { self.app = app }

    func isFramed(_ page: PageID) -> Bool { states[page] != nil }

    func state(of page: PageID) -> DeviceFrameState? { states[page] }

    /// Frames the page as the device last used, or takes the frame away.
    func toggle(_ page: PageID) {
        if states[page] != nil { unframe(page) } else { frame(page, as: nil) }
    }

    func frame(_ page: PageID, as profileID: String?) {
        var state = states[page] ?? DeviceFrameState(profileID: app.toolbox.preferences.device)
        if let profileID {
            state.profileID = profileID
            if profileID != DeviceProfile.customID { app.toolbox.preferences.device = profileID }
        }
        states[page] = state
        relayout(page)
    }

    func unframe(_ page: PageID) {
        guard states.removeValue(forKey: page) != nil else { return }
        wanted[page] = nil
        relayout(page)
        if let (identity, emulation) = sent.removeValue(forKey: page), let browser = app.pool.existing(page),
           ObjectIdentifier(browser) == identity {
            let (calls, reload) = DeviceEmulation.clearing(emulation)
            // After the page's window is back to full size, as when framing.
            DispatchQueue.main.async { [weak self, weak browser] in
                guard let self, let browser else { return }
                self.send(calls, reload: reload, to: browser)
            }
        }
    }

    /// Changes how a framed page is shown.
    func update(_ page: PageID, _ change: (inout DeviceFrameState) -> Void) {
        guard var state = states[page] else { return }
        change(&state)
        state.customWidth = min(max(state.customWidth, 200), 4000)
        state.customHeight = min(max(state.customHeight, 200), 4000)
        guard state != states[page] else { return }
        states[page] = state
        // The next page framed starts as the last device picked from the list (a custom size is for this page).
        if state.profileID != DeviceProfile.customID { app.toolbox.preferences.device = state.profileID }
        relayout(page)
    }

    func pageClosed(_ page: PageID) {
        states[page] = nil
        wanted[page] = nil
        sent[page] = nil
    }

    func stage(for page: PageID, in window: WindowID) -> Stage? { stages[window]?[page] }

    /// The corner radius of a framed page's window.
    func cornerRadius(for page: PageID, in window: WindowID) -> CGFloat? {
        guard let state = states[page], let stage = stages[window]?[page] else { return nil }
        return DeviceStage.screenRadius(state.profile, scale: stage.scale)
    }

    /// Where each shown page's window goes, given the room the window gives it: framed pages get their
    /// device's screen. Called by `refreshContent` every time it lays out the pages.
    func place(_ frames: [CGRect], pages: [PageID], in controller: BrowserWindowController) -> [CGRect] {
        var placed = frames
        var shown: [PageID: Stage] = [:]
        if !controller.chrome.chromeHidden {
            for (n, (page, room)) in zip(pages, frames).enumerated() {
                guard let state = states[page] else { continue }
                let (screen, scale) = DeviceLayout.place(state.profile, in: room)
                shown[page] = Stage(room: room, screen: screen, scale: scale)
                placed[n] = screen
                let emulation = DeviceEmulation(state: state, scale: scale)
                if wanted[page] != emulation { wanted[page] = emulation }
            }
        }
        if stages[controller.windowID] ?? [:] != shown { stages[controller.windowID] = shown.isEmpty ? nil : shown }
        scheduleSync()
        return placed
    }

    func windowClosed(_ window: WindowID) { stages[window] = nil }

    private func relayout(_ page: PageID) {
        for controller in app.allControllers where controller.shown.contains(page) { controller.refreshContent() }
        app.flutter.refreshBars()
    }

    // MARK: Telling Chromium

    private func scheduleSync() {
        guard !syncScheduled else { return }
        syncScheduled = true
        Task { @MainActor in
            self.syncScheduled = false
            self.sync()
        }
    }

    /// Sends each framed page what changed since it was last told, once its browser exists.
    private func sync() {
        for (page, emulation) in wanted where states[page] != nil {
            guard let browser = app.pool.existing(page), browser.hostWindow != nil else { continue }
            let identity = ObjectIdentifier(browser)
            let old = sent[page].flatMap { $0.browser == identity ? $0.emulation : nil }
            guard old != emulation else { continue }
            let (calls, reload) = emulation.calls(from: old)
            sent[page] = (identity, emulation)
            send(calls, reload: reload, to: browser)
        }
    }

    private func send(_ calls: [(String, [String: Any])], reload: Bool, to browser: PCEFBrowser) {
        let logging = ProcessInfo.processInfo.environment["PLINTH_STEPS"] != nil
        // The page starts again as the device only once every override is answered: some answers wait for the next
        // frame, and a reload before them loses them (each call then waits out its timeout).
        let left = Countdown(calls.count) { [weak browser] in if reload { browser?.reload() } }
        // Not longer than a second, though: an answer that never comes mustn't hold the page back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { left.finish() }
        for (method, params) in calls {
            browser.callDevToolsMethod(method, params: params, timeout: 10) { _, error in
                // After a reload Chromium often never answers a metrics or media call, though it has applied it.
                if let error, logging, error != "No answer in time." { print("[steps] device: \(method) failed: \(error)") }
                left.tick()
            }
        }
    }
}

/// Runs `done` once: when it has been ticked `count` times, or when told to finish. Used on the main thread only.
private final class Countdown: @unchecked Sendable {
    private var count: Int
    private var done: (() -> Void)?

    init(_ count: Int, done: @escaping () -> Void) {
        self.count = count
        self.done = done
        if count == 0 { finish() }
    }

    func tick() {
        count -= 1
        if count <= 0 { finish() }
    }

    func finish() {
        let run = done
        done = nil
        run?()
    }
}
