import AppKit
import Observation
import SwiftUI
import PlinthAI
import PlinthCEF
import PlinthExtensions
import PlinthFade
import PlinthLayout
import PlinthModel
import PlinthRules
import PlinthSettings
import PlinthSidebar
import PlinthStore
import PlinthSync

/// Owns the store, the page pool and the windows, and connects them. One per process.
/// The Chromium counterpart of the Mac app's `AppController`: same store, same rules, same actions.
@MainActor
@Observable
public final class ChromiumApp: NSObject, NSApplicationDelegate {
    public private(set) static var shared: ChromiumApp!

    @ObservationIgnored let identity = SiteIdentity()
    @ObservationIgnored var resolver = AddressResolver()
    @ObservationIgnored let layoutEngine = BarLayoutEngine()
    @ObservationIgnored lazy var pinPolicy = PinLinkPolicy(identity: identity)
    @ObservationIgnored private(set) var settings: SettingsStore!
    @ObservationIgnored private(set) var prefs: ShellPreferencesStore!
    @ObservationIgnored private(set) var store: BrowserStore!
    /// Bookmarks and their folders (see Bookmarks.swift).
    @ObservationIgnored private(set) var bookmarks: BookmarkStore!
    /// Permissions and per-site switches, for every profile (SiteSettings.swift).
    @ObservationIgnored private(set) var siteSettings: SiteSettingsStore!
    /// Plinth's own password manager (see Passwords/PasswordsController.swift).
    @ObservationIgnored var passwords: PasswordsController!
    /// iCloud sync, while it is on (see Sync.swift).
    @ObservationIgnored var sync: SyncCoordinator?
    /// The in-memory server a scratch profile syncs with (`PLINTH_SYNC=memory`), for checking the wiring.
    @ObservationIgnored var memorySyncTransport: InMemoryTransport?
    /// Open pages on the user's other devices, from the last sync.
    var otherDevices: [DeviceOpenPages] = []
    /// A scratch profile's sync switch, never saved (PLINTH_SYNC=memory starts it on).
    @ObservationIgnored var scratchSyncSwitch = ProcessInfo.processInfo.environment["PLINTH_SYNC"] == "memory"
    /// Fills "Pages on Other Devices" when it opens.
    @ObservationIgnored lazy var remotePagesMenu = RemotePagesMenu(app: self)
    @ObservationIgnored private(set) var pool: PagePool!
    /// The Chromium profiles behind spaces (Spaces/ProfileRegistry.swift).
    @ObservationIgnored private(set) var profileRegistry: ProfileRegistry!
    @ObservationIgnored lazy var spacesMenu = SpacesMenu(app: self)
    /// The Flutter bar and Lintel's own Flutter runs (Flutter/).
    @ObservationIgnored lazy var flutter = FlutterController(app: self)
    /// Pages shown as a phone, tablet or screen (Devices/).
    @ObservationIgnored lazy var devices = DeviceFrames(app: self)
    /// JSON to Dart, File to Markdown and Request, in a window of their own (Toolbox/).
    @ObservationIgnored lazy var toolbox = ToolboxController(app: self)
    /// Links for another app on the Mac, such as System Settings or Mail: asked about, then opened by macOS.
    @ObservationIgnored lazy var otherApps = OtherApps(app: self)
    /// window.open popups shown as cards over their page (Popups/).
    @ObservationIgnored lazy var popups = PopupCenter(app: self)
    @ObservationIgnored private(set) var extensions: ExtensionsController!
    @ObservationIgnored private(set) var downloads: DownloadsModel!
    @ObservationIgnored private(set) var storageDirectory: URL!
    @ObservationIgnored var settingsWindow: NSWindow?
    @ObservationIgnored var aboutWindow: NSWindow?
    /// Points and levels (see Loyalty.swift).
    @ObservationIgnored var loyalty: LoyaltyController!
    /// On-device AI: resume card summaries and semantic history (see SemanticHistory.swift).
    @ObservationIgnored var ai: AIService!
    /// The local model server Ask and summaries use when Apple's model can't run (LocalModel/).
    /// Nil with PLINTH_AI=fake.
    @ObservationIgnored var localModel: LocalModelSetup?
    /// Looks for pages to put to sleep (PageSleep.swift).
    @ObservationIgnored var sleepTimer: Timer?
    /// Ends the Undo window after "Clear all" on the shelf (ShelfAndSuggestions.swift).
    @ObservationIgnored var shelfUndoTask: Task<Void, Never>?
    /// Pictures of pages for the shelf (Snapshots.swift).
    @ObservationIgnored var snapshots = PageSnapshots(directory: nil)
    /// Videos this build can't decode, drawn by macOS over the page (NativeVideo/).
    @ObservationIgnored let nativeVideo = NativeVideoController()
    /// History entries already sent to the semantic index this run.
    @ObservationIgnored var indexedHistory = Set<UUID>()
    /// Windows for links from other apps (see MiniWindow.swift).
    @ObservationIgnored var miniWindows: [MiniWindowController] = []
    /// The welcome guide, while it is open (see Welcome/WelcomeWindow.swift).
    @ObservationIgnored var welcome: WelcomeWindowController?
    /// Pages and windows closed lately, for ⇧⌘T and File ▸ Recently Closed (RecentlyClosed.swift).
    @ObservationIgnored var recentlyClosed = RecentlyClosedLog()
    /// What each open, non-private page shows, so a closed one can still be named.
    @ObservationIgnored var knownPages: [PageID: ClosedPageInfo] = [:]
    @ObservationIgnored lazy var recentlyClosedMenu = RecentlyClosedMenu(app: self)
    /// Pages playing sound you can hear, and pages muted on their own (PageSound.swift).
    var soundingPages: Set<PageID> = []
    var mutedPages: Set<PageID> = []
    @ObservationIgnored var audibility = PageAudibility()
    /// Videos that float on when their page goes out of sight (AutoPictureInPicture.swift).
    @ObservationIgnored lazy var autoPictureInPicture = AutoPictureInPicture(app: self)
    /// ⌃Tab between the pages used last (TabSwitcher.swift).
    @ObservationIgnored lazy var tabSwitcher = TabSwitcher(app: self)

    /// Bumped whenever a page's loading state changes, so the chrome redraws its buttons and progress.
    var loadingTick = 0
    /// Windows on Home, each with the selected page Home hides (Home.swift).
    var homeHides: [WindowID: PageID] = [:]
    /// The accent choice, observed so the chrome follows a change in Settings.
    var accentChoice = AccentChoice.blue

    @ObservationIgnored private var controllers: [WindowID: BrowserWindowController] = [:]
    @ObservationIgnored private var privateProfiles: [WindowID: PCEFProfile] = [:]
    @ObservationIgnored private var lastMainWindowID: WindowID?
    @ObservationIgnored private var fadeTimer: Timer?
    @ObservationIgnored private var dwellTimer: Timer?
    @ObservationIgnored private let dwellInterval: TimeInterval = 5
    @ObservationIgnored private var pendingOpenURLs: [(url: URL, sender: String?)] = []
    @ObservationIgnored private var didFinishLaunching = false
    /// Quit has begun: every page's browser is closing, and none may be made again.
    @ObservationIgnored private(set) var isTerminating = false
    @ObservationIgnored let quitConfirmation = QuitConfirmation()

    // MARK: Entry point

    /// Starts Chromium and runs the app. Called from the executable's main.swift.
    /// Set by the app's entry point when the build can update itself (Sparkle); nil otherwise.
    public static var checkForUpdates: (() -> Void)?

    @objc func menuCheckForUpdates(_ sender: Any?) {
        if let sparkle = Self.checkForUpdates { sparkle() } else { GitHubUpdates.checkAndShow() }
    }

    public static func main() {
        let application = PCEFApplication.shared as! PCEFApplication
        Brand.registerFonts()
        let env = ProcessInfo.processInfo.environment
        let support = Self.storageDirectory(env)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        // The developer's unpacked extensions, and the built-in ad blocker when it is on (BuiltInBlocker.swift).
        let blockAds = ShellPreferencesStore(directory: support).value.blockAds
        let blocker = BuiltInBlocker.folder()
        PCEFRuntime.unpackedExtensions = BuiltInBlocker.extensionsToLoad(developer: env["PLINTH_LOAD_EXTENSION"],
                                                                         blockAds: blockAds, blocker: blocker)
        BuiltInBlocker.loadedThisRun = blockAds && blocker != nil
        // Plinth's password script runs in every page from the start (see ChromiumPasswordScript.swift).
        PCEFRuntime.passwordScript = ChromiumPasswordScript.source
        PCEFRuntime.mediaScript = PageSoundScript.combined(with: NativeVideoScript.source)
        PCEFRuntime.passwordScriptTestMode = env["PLINTH_STORAGE"] != nil && env["PLINTH_STEPS"] != nil
        let cefRoot = support.appendingPathComponent("Chromium", isDirectory: true).path
        // Plinth keeps its own session (state.json). Chromium's would reopen its windows behind Plinth's.
        ProfileRegistry.clearSessions(root: URL(fileURLWithPath: cefRoot, isDirectory: true))
        // What "Clear browsing data" left for now, while nothing has the files open.
        ChromiumCleanup.finishPending(storage: support, root: URL(fileURLWithPath: cefRoot, isDirectory: true))
        // Test profiles (PLINTH_STORAGE) skip the Keychain prompt for Chromium's cookie key.
        guard PCEFRuntime.start(withCachePath: cefRoot, mockKeychain: env["PLINTH_STORAGE"] != nil) else {
            let alert = NSAlert()
            alert.messageText = "Lintel couldn’t start Chromium."
            alert.informativeText = "The Chromium Embedded Framework is missing or damaged. Reinstall Lintel."
            alert.runModal()
            exit(1)
        }
        let app = ChromiumApp(storage: support)
        shared = app
        application.delegate = app
        application.terminateHandler = { [weak app] in app?.terminate() }
        PCEFRuntime.strayBrowserHandler = { url, profilePath in
            MainActor.assumeIsolated {
                guard let app = ChromiumApp.shared, app.store != nil, let target = URL(string: url) else { return }
                app.openStray(target, profilePath: profilePath)
            }
        }
        PCEFRuntime.runMessageLoop()
        PCEFRuntime.log("message loop ended")
        if !PCEFRuntime.loopWasForcedToStop { PCEFRuntime.shutdown() }
        exit(0)
    }

    static func storageDirectory(_ env: [String: String]) -> URL {
        if let path = env["PLINTH_STORAGE"] { return URL(fileURLWithPath: path, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Brand.name, isDirectory: true)
    }

    init(storage: URL) {
        storageDirectory = storage
        super.init()
    }

    /// The Chromium profile folder for the shared profile (extensions live here).
    var chromiumProfileDirectory: URL { storageDirectory.appendingPathComponent("Chromium/Default", isDirectory: true) }

    /// The Chromium profile folder behind the pages a window is showing.
    func chromiumProfileDirectory(for window: WindowID) -> URL {
        profileRegistry.directory(store.activeSpace(in: window)?.profile)
    }

    // MARK: Launch

    public func applicationDidFinishLaunching(_ notification: Notification) {
        let env = ProcessInfo.processInfo.environment
        settings = SettingsStore(storageDirectory: storageDirectory)
        prefs = ShellPreferencesStore(directory: storageDirectory)
        if let layout = env["PLINTH_LAYOUT"].flatMap(TabLayout.init(rawValue:)) { prefs.update { $0.tabLayout = layout } }
        NSApp.appearance = Self.appearance(settings.value.appearance)
        resolver.engine = settings.value.searchEngine
        accentChoice = settings.value.accent
        store = BrowserStore(identity: identity, namer: PageNamer(), fader: Self.fader(for: settings.value.fadeBehavior),
                             storageDirectory: storageDirectory, groupPolicy: DebugSteps.groupPolicy(env))
        store.groupSuggestionsEnabled = prefs.value.suggestGroups
        bookmarks = BookmarkStore(storageDirectory: storageDirectory)
        pool = PagePool(siteKey: { [identity] in identity.key(for: $0) })
        profileRegistry = ProfileRegistry(root: storageDirectory.appendingPathComponent("Chromium", isDirectory: true))
        siteSettings = SiteSettingsStore(directory: storageDirectory)
        siteSettings.profiles = { [weak self] in
            guard let self else { return [] }
            return [PCEFProfile.shared] + self.store.profiles.map { self.profileRegistry.profile($0.id) }
        }
        profileRegistry.configure = { [weak self] profile in
            guard let self else { return }
            ChromiumPreferences.apply(self.settings.value, to: profile)
            self.siteSettings.apply(to: profile)
        }
        pool.favicons.cacheDirectory = storageDirectory.appendingPathComponent("Favicons", isDirectory: true)
        snapshots = PageSnapshots(directory: storageDirectory.appendingPathComponent("Snapshots", isDirectory: true))
        extensions = ExtensionsController(app: self)
        downloads = DownloadsModel()
        // A page opened straight onto a file has nothing to show once the file is down: close it then
        // (closing it sooner stops the download), or it would fetch the file again every time it is restored.
        downloads.onStopped = { [weak self] url in
            guard let self else { return }
            for window in self.store.windows {
                for site in window.allSites {
                    for page in site.pages where page.url == url && !self.pool.canGoBack(page.id) {
                        self.store.closePage(page.id)
                    }
                }
            }
        }
        if let folder = env["PLINTH_DOWNLOADS"] ?? settings.value.downloadFolder, !folder.isEmpty {
            PCEFRuntime.downloadsDirectory = folder
        }
        downloads.opensSafeFiles = { [weak self] in self?.settings.value.openSafeFilesAfterDownload ?? false }
        applyChromiumSettings(settings.value, previous: nil)
        siteSettings.apply(to: PCEFProfile.shared)
        setUpSpaces()
        siteSettings.finishRemovals()
        connect()
        setUpPasswords()
        setUpLoyalty()
        setUpAI()
        settings.observe { [weak self] old, new in self?.settingsDidChange(from: old, to: new) }
        schedulePageSleep()
        prefs.observe { [weak self] old, new in
            guard let self else { return }
            self.store.groupSuggestionsEnabled = new.suggestGroups
            if old.sleepAfterMinutes != new.sleepAfterMinutes { self.schedulePageSleep() }
            guard old.tabLayout != new.tabLayout || old.sidebarCollapsed != new.sidebarCollapsed
                    || old.suggestGroups != new.suggestGroups || old.addressOnTop != new.addressOnTop else { return }
            for c in self.controllers.values { c.refreshContent() }
        }
        NSApp.mainMenu = MainMenu.build(app: self)

        setUpHomeAtLaunch(freshStart: settings.value.startup == .startFresh)
        scheduleFade()
        // A profile with no windows yet is a new one: it gets the welcome guide.
        let profileHadWindows = !store.windows.isEmpty
        if store.windows.isEmpty { store.createWindow() }
        if let list = env["PLINTH_OPEN"], let first = store.windows.first?.id {
            for text in list.split(separator: ",") {
                if let url = URL(string: text.trimmingCharacters(in: .whitespaces)) { store.openPage(url: url, in: first) }
            }
        }
        for window in store.windows where !window.isPrivate {
            for page in window.allSites.flatMap(\.pages) {
                knownPages[page.id] = ClosedPageInfo(id: page.id, url: page.url, title: page.rawTitle.isEmpty ? page.name : page.rawTitle)
            }
            showController(for: window.id)
        }
        // Scripted checks run behind whatever the user is doing (PLINTH_BACKGROUND).
        if env["PLINTH_BACKGROUND"] == nil { NSApp.activate() }
        dwellTimer = Timer.scheduledTimer(withTimeInterval: dwellInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.recordDwell() }
        }
        didFinishLaunching = true
        tabSwitcher.start()
        extensions.start()
        startSyncIfConfigured()
        let early = pendingOpenURLs
        pendingOpenURLs = []
        for link in early { openFromOtherApp(link.url, from: link.sender) }
        launchWelcomeIfNeeded(profileHadWindows: profileHadWindows)
        DebugSteps.runIfRequested(self)
    }

    static func fader(for behavior: FadeBehavior) -> FadeEngine {
        FadeEngine(policy: FadePolicy.standard.scaled(by: behavior.lifetimeScale))
    }

    static func appearance(_ choice: AppearanceChoice) -> NSAppearance? {
        switch choice {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    /// A brand colour the current level has not unlocked falls back to blue, as on the Mac.
    func accent(_ scheme: ColorScheme) -> Color {
        let choice = accentChoice.effective(atLevel: loyaltyLevel)
        let c = choice.rgb
        // The deepest brand colours lift a little on a dark surface so the current page still reads.
        let lift = scheme == .dark && (choice == .midnight || choice == .mono) ? 0.35 : 0
        func mix(_ v: Double) -> Double { v / 255 + (1 - v / 255) * lift }
        return Color(red: mix(c.r), green: mix(c.g), blue: mix(c.b))
    }

    private func settingsDidChange(from old: AppSettings, to new: AppSettings) {
        if old.searchEngine != new.searchEngine { resolver.engine = new.searchEngine }
        if old.appearance != new.appearance { NSApp.appearance = Self.appearance(new.appearance) }
        if old.accent != new.accent { accentChoice = new.accent }
        applyAISettings(new)
        applyChromiumSettings(new, previous: old)
        if old.fadeBehavior != new.fadeBehavior {
            store.setFader(Self.fader(for: new.fadeBehavior))
            scheduleFade()
        }
    }

    /// Privacy, page and download settings that Chromium carries out. `previous` is nil at launch.
    private func applyChromiumSettings(_ new: AppSettings, previous old: AppSettings?) {
        if old.map({ ChromiumPreferences.differ($0, new) }) ?? true {
            for profile in profileRegistry.all + Array(privateProfiles.values) {
                profile.whenReady { ChromiumPreferences.apply(new, to: profile) }
            }
        }
        let zoom = ChromiumPreferences.zoomLevel(forFactor: new.defaultZoom)
        if old == nil { pool.defaultZoomLevel = zoom } else { pool.changeDefaultZoom(to: zoom) }
        PCEFRuntime.globalPrivacyControl = new.globalPrivacyControl
        PCEFRuntime.saveLocationChooser = new.askWhereToSave ? { suggested, decide in
            MainActor.assumeIsolated { DownloadsModel.chooseSaveLocation(suggested: suggested, decide: decide) }
        } : nil
        if let old, old.downloadFolder != new.downloadFolder, ProcessInfo.processInfo.environment["PLINTH_DOWNLOADS"] == nil {
            PCEFRuntime.downloadsDirectory = new.downloadFolder.flatMap { $0.isEmpty ? nil : $0 }
                ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].path
        }
    }

    // Closing the last window quits through `closingQuits` instead (BrowserWindowController.windowShouldClose),
    // before the window goes, so its pages stay for next time as they do with ⌘Q.
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Whether closing a browser window should quit instead: the setting is on, nothing is quitting
    /// already, and no other browser window (or mini window) would be left. Pure, so it can be tested.
    nonisolated static func closingQuits(setting: Bool, isTerminating: Bool, otherBrowserWindows: Int, miniWindows: Int) -> Bool {
        setting && !isTerminating && otherBrowserWindows == 0 && miniWindows == 0
    }

    /// Whether closing `window` should quit Lintel.
    func closingQuits(_ window: WindowID) -> Bool {
        Self.closingQuits(setting: prefs.value.quitWhenLastWindowCloses, isTerminating: isTerminating,
                          otherBrowserWindows: controllers.keys.filter { $0 != window }.count,
                          miniWindows: miniWindows.count)
    }

    /// "Close Tab" on a pin (the sidebar's menu, or ⌘W on it): see `ActionRouter.closePinTab`.
    func closePinTab(_ pin: SiteID) {
        ActionRouter.closePinTab(pin, store: store, shown: { [weak self] in self?.shownSelection(in: $0) },
                                 isOpen: { [pool] in pool?.isOpen($0) ?? false },
                                 goHome: { [weak self] in self?.goHome(in: $0) }) { [weak self] page, home in
            self?.nativeVideo.remove(page)
            self?.passwords.pageClosed(page)
            self?.pool.discard(page, reopeningAt: home)
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            if let existing = store.windows.first(where: { controllers[$0.id] == nil && !$0.isPrivate }) {
                showController(for: existing.id)
            } else {
                newWindow()
            }
        }
        return true
    }

    public func applicationDidBecomeActive(_ notification: Notification) {
        guard store != nil else { return }
        scheduleFade()
        loyaltyDidBecomeActive()
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        // Which app asked decides which space the link opens in.
        let sender = Self.linkSender()
        guard didFinishLaunching else { pendingOpenURLs.append(contentsOf: urls.map { ($0, sender) }); return }
        for url in urls { openFromOtherApp(url, from: sender) }
    }

    /// Quit: save, close every page, and let Chromium wind down before the process exits.
    func terminate() {
        PCEFRuntime.log("terminate: \(pool.allBrowsers.count) pages open")
        isTerminating = true
        sleepTimer?.invalidate()
        for c in controllers.values { c.closePeek() }
        popups.closeAll()
        for c in controllers.values { c.saveFrame() }
        saveHomeForNextLaunch()
        store.flush()
        bookmarks.flush()
        ShareCard.removeLeftovers()
        extensions.terminate()
        flutter.terminateAll()
        flushAI()
        for mini in miniWindows { mini.closeBrowser() }
        // Closing for quit keeps every page in the store for next launch.
        pool.closeAll()
        PCEFRuntime.quitAfterBrowsersClose()
    }

    // MARK: Store <-> pages

    private func connect() {
        store.onEvent = { [weak self] event in self?.handle(event) }
        pool.profileForPage = { [weak self] id in
            guard let self else { return .shared }
            guard let window = self.store.windowID(containing: id), self.store.isPrivate(window: window) else {
                return self.profileRegistry.profile(self.store.profileID(ofPage: id))
            }
            if let profile = self.privateProfiles[window] { return profile }
            let profile = PCEFProfile.makePrivate()
            ChromiumPreferences.apply(self.settings.value, to: profile)
            self.siteSettings.apply(to: profile)
            self.privateProfiles[window] = profile
            return profile
        }
        pool.callbacks.didUpdate = { [weak self] id, url, title in
            self?.store.pageDidUpdate(id, url: url, title: title, siteNameHint: nil)
            self?.rememberPage(id)
            // A page that moved to another website follows that site's mute.
            self?.applyMute(to: id)
        }
        pool.callbacks.openRequest = { [weak self] url, opener, background in
            guard let self, let window = self.store.windowID(containing: opener) ?? self.windowShowing(opener) ?? self.keyWindowID
            else { return }
            self.store.openPage(url: url, in: window, select: !background, opener: opener)
        }
        pool.callbacks.popupRequest = { [weak self] popup, opener in self?.popups.take(popup, from: opener) ?? false }
        pool.callbacks.pageClosing = { [weak self] id in self?.popups.openerClosed(id) }
        pool.callbacks.peekRequest = { [weak self] url, opener in
            guard let self, let window = self.windowShowing(opener) ?? self.keyWindowID else { return }
            self.controllers[window]?.showPeek(url)
        }
        pool.callbacks.shouldNavigate = { [weak self] id, url, linkClick in
            guard let self else { return true }
            // A link clicked inside a pin that leaves the pin's site opens as an ordinary page.
            guard linkClick, let pin = self.store.pins.first(where: { $0.page.id == id }),
                  let source = self.store.page(id)?.url,
                  self.pinPolicy.shouldDivert(NavigationRequest(url: url, kind: .linkClick, sourceURL: source), pinKey: pin.key)
            else { return true }
            if let window = self.windowShowing(id) ?? self.keyWindowID {
                self.store.openPage(url: url, in: window, select: true, opener: nil)
            }
            return false
        }
        pool.callbacks.otherAppRequest = { [weak self] url, page in self?.otherApps.request(url, from: page) }
        pool.callbacks.loadingChanged = { [weak self] id in
            guard let self else { return }
            self.loadingTick &+= 1
            self.flutter.pageLoadingChanged(id)
            // A page on screen that just finished loading: picture it for the shelf.
            if let window = self.windowShowing(id), self.controllers[window]?.shown.contains(id) == true,
               let browser = self.pool.existing(id), !browser.isLoading {
                self.snapshots.schedule(id, browser: browser)
            }
        }
        pool.callbacks.fullscreenChanged = { [weak self] id, fullscreen in
            guard let self, let window = self.windowShowing(id) else { return }
            self.controllers[window]?.setChromeHidden(fullscreen)
        }
        pool.callbacks.didClose = { [weak self] id in self?.store.closePage(id) }
        pool.callbacks.inspectorChanged = { [weak self] id in
            for c in self?.controllers.values ?? [:].values { c.inspectorChanged(id) }
        }
        pool.callbacks.hostReady = { [weak self] id in
            for c in self?.controllers.values ?? [:].values { c.hostReady(id) }
            self?.applyMute(to: id)
            self?.extensions.pageAppeared()
        }
        pool.callbacks.activated = { [weak self] id in
            if let window = self?.windowShowing(id) { self?.lastMainWindowID = window }
        }
        pool.callbacks.keyEquivalent = { event in NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false }
        nativeVideo.browser = { [weak self] id in self?.pool.existing(id) }
        nativeVideo.isPageShown = { [weak self] id in self?.controllers.values.contains { $0.shown.contains(id) } ?? false }
        pool.callbacks.mediaMessage = { [weak self] page, body in
            if self?.takeSoundMessage(body, from: page) == true { return }
            guard let message = NativeVideoMessage(body) else { return }
            self?.nativeVideo.handle(message, page: page)
        }
        pool.callbacks.passwordMessage = { [weak self] page, browser, message in
            self?.passwords.handle(message, from: page, browser: browser)
        }
    }

    /// The window whose bar shows this page right now (pins appear in every window).
    func windowShowing(_ page: PageID) -> WindowID? {
        if let id = store.windowID(containing: page) { return id }
        return controllers.first { $0.value.shown.contains(page) }?.key
    }

    private func handle(_ event: StoreEvent) {
        switch event {
        case .pageOpened(let id, _):
            // Pages opened in the background start loading straight away, as on the Mac.
            if let page = store.page(id) { pool.browser(for: page) }
            rememberPage(id)
        case .pageClosed(let id):
            pageDidClose(id)
            forgetSound(id)
            autoPictureInPicture.forget(id)
            flutter.pageClosed(id)
            devices.pageClosed(id)
            nativeVideo.remove(id)
            pool.close(id)
            snapshots.remove(id)
            passwords.pageClosed(id)
        case .pagesShelved(let ids, let key):
            // Shelved pages are the shelf's to bring back, not Recently Closed's.
            for id in ids { knownPages[id] = nil; forgetSound(id) }
            ids.forEach(nativeVideo.remove)
            pool.close(ids)
            // Say where they went: pages that faded away should never just vanish.
            let name = store.shelf.first { $0.key == key }?.name ?? key.host
            let text = ids.count == 1 ? "\(name) put away on the shelf" : "\(ids.count) \(name) pages put away on the shelf"
            for c in controllers.values where !store.isPrivate(window: c.windowID) { c.showNotice(text) }
        case .pagesRestored(let ids, _):
            for id in ids { if let page = store.page(id) { pool.browser(for: page) } }
            ids.forEach(rememberPage)
        case .selectionChanged(let window):
            dropStaleHome(window)
            controllers[window]?.refreshContent()
            extensions.pageSelectionChanged(window)
        case .spaceChanged(let window):
            spaceDidChange(in: window)
        case .pageReset(let id):
            // The page moved to another profile: its browser goes, and one is made when it's next shown.
            nativeVideo.remove(id)
            passwords.pageClosed(id)
            pool.unload(id)
        case .navigate(let id, let url):
            // A pin that isn't open (its tab closed, or not opened yet) only changes where it opens next.
            if store.pins.contains(where: { $0.page.id == id }), !pool.isOpen(id) {
                pool.setReopenAt(url, for: id)
            } else if let page = store.page(id) {
                let existed = pool.existing(id) != nil
                pool.browser(for: page)
                if existed { pool.load(url, in: id) }
            }
        }
    }

    // MARK: Windows

    var keyWindowID: WindowID? {
        if let key = NSApp.keyWindow ?? NSApp.mainWindow {
            let top = key.parent ?? key
            if let match = controllers.first(where: { $0.value.window === top }) { return match.key }
        }
        if let last = lastMainWindowID, controllers[last] != nil { return last }
        return controllers.keys.first
    }

    var keyController: BrowserWindowController? { keyWindowID.flatMap { controllers[$0] } }
    func controller(for id: WindowID) -> BrowserWindowController? { controllers[id] }
    var allControllers: [BrowserWindowController] { Array(controllers.values) }

    func mainWindowBecameKey(_ id: WindowID) {
        lastMainWindowID = id
        extensions.markFrontPage()
    }

    /// `opensNewPage` false for a window that is about to be given something to show.
    func showController(for id: WindowID, opensNewPage: Bool = true) {
        if let existing = controllers[id] { existing.window.makeKeyAndOrderFront(nil); return }
        let controller = BrowserWindowController(app: self, windowID: id)
        controllers[id] = controller
        controller.window.makeKeyAndOrderFront(nil)
        // A new window opens ready to type; at launch, a window with no page just shows Home.
        if opensNewPage, didFinishLaunching, shownSelection(in: id) == nil { controller.openCommandBar(newPage: true) }
    }

    func newWindow(isPrivate: Bool = false) {
        // A new window starts in the space you are in.
        let space = keyWindowID.flatMap { store.window($0)?.spaceID }
        let id = store.createWindow(isPrivate: isPrivate)
        if let space { store.switchSpace(space, in: id) }
        showController(for: id)
    }

    /// Closing the last window keeps its bar for next time; closing one of several puts its sites away.
    /// A private window is always discarded, with its in-memory Chromium profile.
    func windowDidClose(_ id: WindowID) {
        controllers[id] = nil
        if store.isPrivate(window: id) {
            let pages = store.allPages(in: id).map(\.id)
            store.closeWindow(id)
            pool.close(pages)
            privateProfiles[id] = nil
        } else if controllers.keys.contains(where: { !store.isPrivate(window: $0) }) {
            windowWillClose(id)
            store.closeWindow(id)
        }
    }

    /// A tab an extension opened: it belongs in a space on the extension's profile.
    func openStray(_ url: URL, profilePath: String) {
        guard let window = keyWindowID else { return }
        showSpace(onProfileAt: profilePath, in: window)
        openInNewPage(url, in: window)
    }

    func openInNewPage(_ url: URL, in window: WindowID? = nil) {
        guard let id = window ?? keyWindowID else { return }
        store.openPage(url: url, in: id, select: true, opener: nil)
    }

    // MARK: Timers

    func scheduleFade() {
        fadeTimer?.invalidate()
        let next = store.runFade()
        let delay = min(max((next ?? .distantFuture).timeIntervalSinceNow, 30), 15 * 60)
        fadeTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleFade() }
        }
    }

    private func recordDwell() {
        guard NSApp.isActive else { return }
        store.noteCoOpen(seconds: dwellInterval)
        noteGroupSuggestionOnScreen(seconds: dwellInterval)
        loyaltyTick()
        guard let id = keyWindowID, let window = store.window(id) else { return }
        // Not a pin hidden by Home.
        let shown = controllers[id]?.shown ?? []
        for page in window.visiblePageIDs where shown.contains(page) {
            store.recordDwell(page, seconds: dwellInterval)
            indexForMeaningIfNeeded(page)
        }
    }

    // MARK: Bar and sidebar actions

    func handle(_ action: BarAction, in windowID: WindowID) {
        guard let controller = controllers[windowID] else { return }
        ActionRouter.handle(action, in: windowID, store: store, pages: pool, panels: controller)
        controller.refreshContent()
    }

    // MARK: Menu actions

    private func withSelectedPage(_ body: (PageID) -> Void) {
        // A mini window in front has no page in the store; never reach through to a main window behind it.
        guard keyMiniWindow == nil, let id = keyWindowID, let page = shownSelection(in: id) else { return }
        body(page)
    }

    private func withSelectedSite(_ body: (SiteID) -> Void) {
        guard let id = keyWindowID, let window = store.window(id), let page = shownSelection(in: id),
              let site = window.site(containing: page) else { return }
        body(site.id)
    }

    @objc func menuQuit(_ sender: Any?) {
        guard !isTerminating, let event = NSApp.currentEvent,
              QuitHold.waits(setting: prefs.value.warnBeforeQuitting, isKeyDown: event.type == .keyDown,
                             commandHeld: event.modifierFlags.contains(.command))
        else { NSApp.terminate(nil); return }
        quitConfirmation.keyPressed(event) { NSApp.terminate(nil) }
    }
    @objc func menuSettings(_ sender: Any?) { showSettings() }
    @objc func menuNewWindow(_ sender: Any?) { newWindow() }
    @objc func menuNewPrivateWindow(_ sender: Any?) { newWindow(isPrivate: true) }
    @objc func menuNewPage(_ sender: Any?) { keyController?.openCommandBar(newPage: true) }
    @objc func menuOpenLocation(_ sender: Any?) { keyController?.openCommandBar(newPage: false) }
    @objc func menuShelf(_ sender: Any?) { keyController?.toggleShelf() }
    @objc func menuFind(_ sender: Any?) { keyController?.openFind() }
    @objc func menuAsk(_ sender: Any?) { if keyMiniWindow == nil { keyController?.openAsk() } }
    /// The browser whose docked Developer Tools have the keyboard: ⌘W and ⌥⌘I close those.
    private var keyInspected: PCEFBrowser? {
        NSApp.keyWindow.flatMap(pool.pageInspected(by:)).flatMap(pool.existing)
    }

    /// A Developer Tools window of its own, when it has the keyboard: ⌘W closes it, not a page behind it.
    private var keyDevToolsWindow: NSWindow? {
        NSApp.keyWindow.flatMap { $0.identifier?.rawValue == "plinth.devtools" ? $0 : nil }
    }

    @objc func menuClosePage(_ sender: Any?) {
        if let mini = keyMiniWindow { mini.window.performClose(nil); return }
        if let inspected = keyInspected { inspected.closeInspector(); return }
        if let tools = keyDevToolsWindow { tools.performClose(nil); return }
        guard let id = keyWindowID, let controller = controllers[id] else { NSApp.keyWindow?.performClose(nil); return }
        if controller.dismissPanel() || controller.closePeek() || controller.closePopup() { return }
        if let page = shownSelection(in: id), store.window(id)?.page(page) != nil {
            ActionRouter.closePage(page, in: id, store: store, pages: pool, panels: controller)
        } else if let page = shownSelection(in: id), let pin = store.pins(in: id).first(where: { $0.page.id == page }) {
            closePinTab(pin.id)
        } else {
            // Home: nothing to close but the window.
            controller.window.performClose(nil)
        }
    }
    @objc func menuCloseWindow(_ sender: Any?) {
        if let mini = keyMiniWindow { mini.window.performClose(nil); return }
        if let tools = keyDevToolsWindow { tools.performClose(nil); return }
        keyController?.window.performClose(nil)
    }
    @objc func menuReopen(_ sender: Any?) { if let id = keyWindowID { reopenNewest(in: id) } }
    @objc func menuNextPage(_ sender: Any?) { if let id = keyWindowID { selectAdjacent(offset: 1, in: id) } }
    @objc func menuPreviousPage(_ sender: Any?) { if let id = keyWindowID { selectAdjacent(offset: -1, in: id) } }
    @objc func menuSelectNumbered(_ sender: NSMenuItem) {
        guard let id = keyWindowID else { return }
        let order = BarOrder.pageOrder(pins: store.pins(in: id), sites: store.visibleSites(in: id))
        guard sender.tag >= 1, sender.tag <= order.count else { return }
        choose(order[sender.tag - 1], in: id)
    }

    /// The next or previous page; from Home, the first or the last.
    private func selectAdjacent(offset: Int, in id: WindowID) {
        guard isOnHome(id) else { store.selectAdjacent(offset: offset, in: id); return }
        let order = BarOrder.pageOrder(pins: store.pins(in: id), sites: store.visibleSites(in: id))
        if let page = offset > 0 ? order.first : order.last { choose(page, in: id) }
    }

    /// Selects a page chosen from the menu or the keyboard, leaving Home even for the page it hides.
    func choose(_ page: PageID, in id: WindowID) {
        store.select(page, in: id)
        if isOnHome(id), store.window(id)?.selectedPageID == page { leaveHome(id) }
    }
    /// The popup with the keyboard: page commands are for it, not the page behind.
    private var keyPopup: PCEFBrowser? {
        keyController.flatMap { $0.popupHasKeyboard ? $0.popupCard?.popup?.browser : nil }
    }

    @objc func menuReload(_ sender: Any?) {
        if let mini = keyMiniWindow { mini.browser?.reload(); return }
        if let popup = keyPopup { popup.reload(); return }
        withSelectedPage { pool.reload($0) }
    }
    @objc func menuBack(_ sender: Any?) {
        if let mini = keyMiniWindow { mini.browser?.goBack(); return }
        if let popup = keyPopup { popup.goBack(); return }
        withSelectedPage { pool.goBack($0) }
    }
    @objc func menuForward(_ sender: Any?) {
        if let mini = keyMiniWindow { mini.browser?.goForward(); return }
        if let popup = keyPopup { popup.goForward(); return }
        withSelectedPage { pool.goForward($0) }
    }
    @objc func menuZoomIn(_ sender: Any?) { withSelectedPage { pool.zoom($0, by: 0.5) } }
    @objc func menuZoomOut(_ sender: Any?) { withSelectedPage { pool.zoom($0, by: -0.5) } }
    @objc func menuZoomReset(_ sender: Any?) { withSelectedPage { pool.resetZoom($0) } }
    @objc func menuKeepSite(_ sender: Any?) {
        guard let id = keyWindowID, let window = store.window(id), let page = shownSelection(in: id),
              let site = window.site(containing: page) else { return }
        store.setKept(site.id, !site.isKept)
    }
    @objc func menuPinSite(_ sender: Any?) { withSelectedSite { store.pin(site: $0) } }
    @objc func menuPutAway(_ sender: Any?) { withSelectedSite { store.shelve(site: $0) } }
    @objc func menuSplitWithNext(_ sender: Any?) {
        guard let id = keyWindowID, let window = store.window(id), let page = shownSelection(in: id) else { return }
        let order = BarOrder.pageOrder(pins: store.pins(in: id), sites: window.sites)
        guard let i = order.firstIndex(of: page), order.count > 1 else { return }
        store.split(page, with: order[(i + 1) % order.count], in: id)
    }
    @objc func menuEndSplit(_ sender: Any?) { if let id = keyWindowID { store.endSplit(in: id) } }
    @objc func menuUseDock(_ sender: Any?) { prefs.update { $0.tabLayout = .dock } }
    @objc func menuUseSidebar(_ sender: Any?) { prefs.update { $0.tabLayout = .sidebar } }
    @objc func menuToggleSidebar(_ sender: Any?) {
        if prefs.value.tabLayout == .dock { prefs.update { $0.tabLayout = .sidebar; $0.sidebarCollapsed = false } }
        else { prefs.update { $0.sidebarCollapsed.toggle() } }
    }
    @objc func menuManageExtensions(_ sender: Any?) { openInNewPage(URL(string: "chrome://extensions")!) }
    @objc func menuGetExtensions(_ sender: Any?) { openInNewPage(URL(string: "https://chromewebstore.google.com/category/extensions")!) }
    @objc func menuDownloads(_ sender: Any?) { keyController?.toggleDownloads() }
    @objc func menuHistory(_ sender: Any?) { keyController?.toggleHistory() }
    /// Opens the selected page's Developer Tools, or closes them.
    @objc func menuDevTools(_ sender: Any?) {
        // In a split, the panel with the keyboard may not be the selected page's.
        if let inspected = keyInspected { inspected.closeInspector(); return }
        if let popup = keyPopup { popup.openInspector(); return }
        withSelectedPage { id in
            guard let browser = pool.existing(id) else { return }
            if browser.inspectorWindow != nil { browser.closeInspector() }
            else { browser.openInspector() }
        }
    }
}

extension ChromiumApp: NSMenuItemValidation {
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(menuUseDock(_:)): item.state = prefs.value.tabLayout == .dock ? .on : .off
        case #selector(menuUseSidebar(_:)): item.state = prefs.value.tabLayout == .sidebar ? .on : .off
        case #selector(menuToggleAI(_:)): item.state = ai.isEnabled ? .on : .off
        case #selector(menuPromoteMini(_:)): return keyMiniWindow != nil || keyController?.isPeeking == true || keyController?.popupCard?.popup != nil
        case #selector(menuToggleSync(_:)): item.state = sync != nil ? .on : .off
        case #selector(menuNewSpace(_:)), #selector(menuEditSpace(_:)), #selector(menuDeleteSpace(_:)),
             #selector(menuNextSpace(_:)), #selector(menuPreviousSpace(_:)), #selector(menuSpaceNumbered(_:)),
             #selector(menuMovePageToSpace(_:)), #selector(menuMoveSiteToSpace(_:)):
            return canUseSpaceMenu(item)
        case #selector(menuMutePage(_:)), #selector(menuMuteSite(_:)):
            return validateSoundItem(item)
        case #selector(menuReopen(_:)):
            if case .window = recentlyClosed.newest { item.title = "Reopen Closed Window" } else { item.title = "Reopen Closed Page" }
        case #selector(menuBookmarkPage(_:)):
            return keyMiniWindow == nil && keyWindowID.flatMap { shownSelection(in: $0) } != nil
        default: break
        }
        return true
    }
}
