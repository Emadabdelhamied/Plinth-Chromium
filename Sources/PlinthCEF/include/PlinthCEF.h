// The Swift-facing side of the CEF bridge. Plain Objective-C: no CEF or C++ types leak out.
//
// Everything here runs on the main thread, which CEF uses as its UI thread on macOS.
#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// The application class CEF requires on macOS (it implements CefAppProtocol in the .mm).
/// Create it with `PCEFApplication.shared` before anything else touches NSApp.
@interface PCEFApplication : NSApplication
/// Called instead of quitting outright when the user chooses Quit. The handler saves state,
/// closes windows and then calls +[PCEFRuntime quitMessageLoop].
@property (nonatomic, copy, nullable) void (^terminateHandler)(void);
@end

/// A download Chromium is running or has finished, as last reported.
@interface PCEFDownload : NSObject
@property (readonly) uint32_t identifier;
@property (readonly, copy) NSString *url;
@property (readonly, copy) NSString *filename;
/// Where the file is being written ("" until Chromium has decided).
@property (readonly, copy) NSString *path;
@property (readonly) int64_t receivedBytes;
/// -1 when the server did not say.
@property (readonly) int64_t totalBytes;
@property (readonly) int64_t bytesPerSecond;
@property (readonly) BOOL isInProgress;
@property (readonly) BOOL isComplete;
@property (readonly) BOOL isCanceled;
@property (readonly) BOOL isInterrupted;
@end

/// Process-wide CEF lifetime.
@interface PCEFRuntime : NSObject
/// Loads the framework and initializes CEF. `cachePath` is the profile root on disk.
+ (BOOL)startWithCachePath:(NSString *)cachePath mockKeychain:(BOOL)mockKeychain;
/// Chromium sometimes opens a browser of its own: a restored session, or an extension calling
/// chrome.tabs.create / chrome.windows.create. Plinth closes those and gets their address here,
/// with the folder of the profile that opened them, to open as an ordinary page instead.
@property (class, copy, nullable) void (^strayBrowserHandler)(NSString *url, NSString *profilePath);
/// Every download update from any page. Plinth takes downloads over from Chromium's own UI
/// (which is hidden) and saves them into `downloadsDirectory`.
@property (class, copy, nullable) void (^downloadHandler)(PCEFDownload *download);
/// Folder new downloads are saved to (~/Downloads unless set).
@property (class, copy) NSString *downloadsDirectory;
+ (void)cancelDownload:(uint32_t)identifier;
/// Asks where to save each new download. It gets the path Plinth would use and must call `decide` once,
/// on the main thread, with the chosen path, or nil to cancel the download. Nil saves straight away.
@property (class, copy, nullable) void (^saveLocationChooser)(NSString *suggestedPath, void (^decide)(NSString *_Nullable path));
/// Global Privacy Control: sends `Sec-GPC: 1` with every page request and makes
/// `navigator.globalPrivacyControl` true in renderers started from now on.
@property (class) BOOL globalPrivacyControl;
/// Sets one Chromium preference that belongs to the whole browser rather than a profile (Local State),
/// such as browser.confirm_to_quit. `value` as for -[PCEFProfile setPreference:value:]. Returns NO, and
/// logs, when Chromium refuses it. Call after +startWithCachePath:mockKeychain:.
+ (BOOL)setGlobalPreference:(NSString *)name value:(id)value;
/// A global boolean preference, or nil when Chromium has none by that name.
+ (nullable NSNumber *)globalBoolPreference:(NSString *)name;
/// Logs lifecycle steps to stderr when PLINTH_CEF_LOG is set.
+ (void)log:(NSString *)message;
/// Unpacked extension folders to load at startup (Chromium's --load-extension), for development and tests.
/// Set before +startWithCachePath:mockKeychain:.
@property (class, copy) NSArray<NSString *> *unpackedExtensions;
/// Plinth's password script (a function expression taking `post` and `testMode` and returning its fill
/// function). Plinth's renderer helper runs it in every http(s) frame before the page's own scripts,
/// handing it a private `post` that reaches `-browser:passwordMessage:…` and keeping the fill function to
/// itself, so neither is ever reachable from the page. Set before the first browser is made; nil turns it off.
@property (class, copy, nullable) NSString *passwordScript;
/// Lets scripted events stand in for real input (scratch-profile test launches only).
@property (class) BOOL passwordScriptTestMode;
/// Plinth's media script (a function expression taking `post`). The renderer helper runs it in every http(s)
/// frame before the page's own scripts; what it posts reaches `-browser:mediaMessage:frameURL:`. Used to hand
/// videos this build can't decode (H.264, AAC) to macOS's own player. Set before the first browser is made.
@property (class, copy, nullable) NSString *mediaScript;
/// Runs until +quitMessageLoop. Returns after the last browser has closed.
+ (void)runMessageLoop;
+ (void)quitMessageLoop;
/// Quits the message loop once every open browser has finished closing (now, if none are open).
+ (void)quitAfterBrowsersClose;
+ (void)shutdown;
/// The run loop had to be stopped from AppKit because Chromium did not end it; CefShutdown is
/// then skipped (it crashes in that state). Cookies are flushed before quitting either way.
@property (class, readonly) BOOL loopWasForcedToStop;
/// The Chromium version string, for About and diagnostics.
+ (NSString *)chromiumVersion;
@end

/// A cookie to put into a profile, for importing sign-ins from another browser. Never logged.
@interface PCEFCookie : NSObject
/// With a leading dot for a cookie subdomains share, without for one host only.
@property (copy) NSString *host;
@property (copy) NSString *name;
@property (copy) NSString *value;
@property (copy) NSString *path;
@property BOOL isSecure;
@property BOOL isHTTPOnly;
/// nil for a session cookie.
@property (copy, nullable) NSDate *expires;
/// Chromium's database numbers: -1 unspecified, 0 none, 1 lax, 2 strict.
@property NSInteger sameSite;
/// 0 low, 1 medium, 2 high.
@property NSInteger priority;
@end

/// Which cookie a profile has: host, name and path, never the value.
@interface PCEFCookieKey : NSObject
@property (copy) NSString *host;
@property (copy) NSString *name;
@property (copy) NSString *path;
@end

/// The site permissions and switches Lintel's Site Settings offers (Chromium's content settings).
typedef NS_ENUM(NSInteger, PCEFSiteSetting) {
    PCEFSiteSettingCamera,
    PCEFSiteSettingMicrophone,
    PCEFSiteSettingLocation,
    PCEFSiteSettingNotifications,
    PCEFSiteSettingPopups,
    PCEFSiteSettingAutomaticDownloads,
    PCEFSiteSettingJavaScript,
    PCEFSiteSettingSound,
} NS_SWIFT_NAME(PCEFSiteSetting);

typedef NS_ENUM(NSInteger, PCEFSettingValue) {
    /// Nothing of its own: a site follows the default, and the default is Chromium's.
    PCEFSettingValueDefault,
    PCEFSettingValueAllow,
    PCEFSettingValueBlock,
    PCEFSettingValueAsk,
} NS_SWIFT_NAME(PCEFSettingValue);

/// A Chromium profile (CEF request context).
@interface PCEFProfile : NSObject
/// The persistent default profile (cookies, extensions, history).
@property (class, readonly) PCEFProfile *shared;
/// A fresh in-memory profile for a private window. Nothing it stores reaches disk.
+ (PCEFProfile *)makePrivate;
/// A persistent profile beside the default one, with its own cookies, logins, history and extensions,
/// in `path`: a direct child of the root cache path. The same path gives the same object.
+ (PCEFProfile *)persistentProfileAtPath:(NSString *)path NS_SWIFT_NAME(persistent(path:));
/// Runs `block` once the profile can make pages and take preferences (now, if it already can).
- (void)whenReady:(void (^)(void))block;
@property (readonly) BOOL isPrivate;
/// The profile's folder on disk (nil for a private profile).
@property (readonly, nullable) NSString *path;
/// Sets one Chromium preference. `value` is an NSNumber (bool, integer or double), an NSString, or an
/// NSDictionary of those. Returns NO, and logs, when Chromium refuses it.
- (BOOL)setPreference:(NSString *)name value:(id)value;
/// What applies to the page at `url` (the default for nil). Call once the profile is ready.
- (PCEFSettingValue)contentSetting:(PCEFSiteSetting)setting url:(nullable NSString *)url;
/// Sets what applies to the site of `url`, or the default for nil. `PCEFSettingValueDefault` takes a site's
/// own setting away. A private profile takes site settings but no defaults.
- (void)setContentSetting:(PCEFSettingValue)value setting:(PCEFSiteSetting)setting url:(nullable NSString *)url;
/// One preference's current value as Foundation objects, or nil when there is no such preference.
- (nullable id)preferenceValue:(NSString *)name;
/// Empties the profile's whole HTTP cache. `completion` runs once on the main thread; NO if Chromium
/// couldn't be asked or didn't answer within half a minute.
- (void)clearHTTPCache:(void (^)(BOOL cleared))completion NS_SWIFT_NAME(clearHTTPCache(completion:));
/// Deletes every cookie in the profile and writes that to disk. `completion` runs once on the main
/// thread; NO if Chromium couldn't be asked or didn't answer within half a minute.
- (void)deleteAllCookies:(void (^)(BOOL deleted))completion NS_SWIFT_NAME(deleteAllCookies(completion:));
/// Stores cookies, replacing any with the same name, host and path, then writes them to disk.
/// `completion` runs once on the main thread with how many Chromium accepted.
- (void)storeCookies:(NSArray<PCEFCookie *> *)cookies completion:(void (^)(NSInteger stored))completion
    NS_SWIFT_NAME(storeCookies(_:completion:));
/// Which cookies the profile has, without their values. `completion` runs once on the main thread, with
/// nil when Chromium couldn't be asked (a profile that isn't ready, say).
- (void)existingCookieKeys:(void (^)(NSArray<PCEFCookieKey *> * _Nullable keys))completion NS_SWIFT_NAME(existingCookieKeys(completion:));
@end

typedef NS_ENUM(NSInteger, PCEFOpenDisposition) {
    PCEFOpenDispositionCurrentTab,
    PCEFOpenDispositionForegroundTab,
    PCEFOpenDispositionBackgroundTab,
    PCEFOpenDispositionNewWindow,
    PCEFOpenDispositionPopup,
};

@class PCEFBrowser;

@protocol PCEFBrowserDelegate <NSObject>
- (void)browser:(PCEFBrowser *)browser didChangeAddress:(NSString *)address;
- (void)browser:(PCEFBrowser *)browser didChangeTitle:(NSString *)title;
- (void)browser:(PCEFBrowser *)browser didChangeFaviconURL:(nullable NSString *)url;
- (void)browserLoadingStateChanged:(PCEFBrowser *)browser;
- (void)browser:(PCEFBrowser *)browser didChangeProgress:(double)progress;
/// A link wants a new tab or window. Return YES if the shell opened it (CEF then does nothing).
/// Return NO for a scripted popup that should get its own small window.
- (BOOL)browser:(PCEFBrowser *)browser openURL:(NSString *)url disposition:(PCEFOpenDisposition)disposition
    userGesture:(BOOL)userGesture;
- (void)browser:(PCEFBrowser *)browser fullscreenChanged:(BOOL)fullscreen;
/// A main-frame navigation is about to start. Return NO to cancel it (the shell may open it elsewhere).
- (BOOL)browser:(PCEFBrowser *)browser shouldNavigateTo:(NSString *)url linkClick:(BOOL)linkClick
       isRedirect:(BOOL)isRedirect;
/// A key press before the page sees it. Return YES to swallow it (the shell handled a shortcut).
- (BOOL)browser:(PCEFBrowser *)browser handleKeyEquivalent:(NSEvent *)event;
- (void)browserDidClose:(PCEFBrowser *)browser;
/// The page's own window exists (see `hostWindow`).
- (void)browserHostWindowReady:(PCEFBrowser *)browser;
/// The page's window became key: the user clicked into the page.
- (void)browserDidActivate:(PCEFBrowser *)browser;
@optional
/// A message from the password script in one of the page's frames (see `passwordScript`). `message` can
/// hold what was typed into a login form; it must never be logged. `frameURL` is the frame's own address.
- (void)browser:(PCEFBrowser *)browser passwordMessage:(NSDictionary *)message frame:(NSString *)frameID
       frameURL:(NSString *)frameURL isMainFrame:(BOOL)isMainFrame;
/// A message from the media script in one of the page's frames (see `mediaScript`).
- (void)browser:(PCEFBrowser *)browser mediaMessage:(NSDictionary *)message frameURL:(NSString *)frameURL;
/// The size an extension browser's contents want (its popup fits itself to them).
- (void)browser:(PCEFBrowser *)browser preferredSizeChanged:(NSSize)size;
/// The page's Developer Tools opened or closed. A delegate that answers this docks them itself (see
/// `inspectorWindow`); for any other they get a window of their own.
- (void)browserInspectorChanged:(PCEFBrowser *)browser;
/// A scripted popup (window.open) of this page is about to be made. To show it inside the shell, set
/// `popup.delegate`, keep `popup` and return YES: it is the very browser Chromium makes, opener and all,
/// and gets a `hostWindow` as a page does. NO, or not implemented, gives it a window of its own.
- (BOOL)browser:(PCEFBrowser *)browser takePopup:(PCEFBrowser *)popup;
@end

typedef NS_ENUM(NSInteger, PCEFBrowserKind) {
    /// A page: Chrome style, so extensions see it as a tab, in a window of its own.
    PCEFBrowserKindPage,
    /// An extension's own surface (its toolbar popup, or a hidden page Plinth asks things of). Alloy
    /// style, so extensions don't count it as a tab or a window: the page in front stays the active tab
    /// for them, as it does under Chrome's own popup. It reports the size its contents want, and
    /// `window.close()` closes it.
    PCEFBrowserKindExtension,
};

/// One page: a Chrome-style browser in a frameless window of its own.
///
/// CEF allows one Chrome-style browser view per window, and only Chrome style runs extensions, so each
/// page gets its own borderless `hostWindow`. The shell attaches the selected page's host window as a
/// child above its own window, over the space its chrome leaves for the page.
@interface PCEFBrowser : NSObject
- (instancetype)initWithURL:(NSString *)url profile:(PCEFProfile *)profile
                   delegate:(id<PCEFBrowserDelegate>)delegate kind:(PCEFBrowserKind)kind NS_DESIGNATED_INITIALIZER;
/// A page.
- (instancetype)initWithURL:(NSString *)url profile:(PCEFProfile *)profile delegate:(id<PCEFBrowserDelegate>)delegate;
- (instancetype)init NS_UNAVAILABLE;

@property (weak, nullable) id<PCEFBrowserDelegate> delegate;
@property (readonly) PCEFProfile *profile;
/// The page's borderless window, once created (nil before browserHostWindowReady: and after close).
@property (readonly, nullable) NSWindow *hostWindow;
/// True once Chromium has created the browser.
@property (readonly) BOOL isCreated;
@property (readonly, copy) NSString *address;
@property (readonly, copy) NSString *title;
@property (readonly) BOOL isLoading;
@property (readonly) BOOL canGoBack;
@property (readonly) BOOL canGoForward;
@property (nonatomic) double zoomLevel;
/// Chromium's tab mute: the page plays on, silently, and isn't told. Kept until the browser exists.
@property (nonatomic, getter=isAudioMuted) BOOL audioMuted;
/// The profile's default zoom level (0 unless the profile's default zoom was changed).
@property (readonly) double defaultZoomLevel;

- (void)loadURL:(NSString *)url;
- (void)goBack;
- (void)goForward;
- (void)reload;
- (void)stopLoading;
- (void)find:(NSString *)text forward:(BOOL)forward;
- (void)stopFinding;
/// Runs a Chrome command by its IDC_ name, e.g. "IDC_MANAGE_EXTENSIONS". Returns NO if unknown or disabled.
- (BOOL)executeChromeCommand:(NSString *)name;
/// Runs JavaScript in the main frame (fire and forget).
- (void)executeJavaScript:(NSString *)script;
/// Evaluates `expression` in the main frame (in Plinth's renderer helper, through a process message)
/// and hands back its value as Foundation objects: NSString, NSNumber, NSNull, NSArray and
/// NSDictionary. Promises and functions are not followed. `completion` runs once on the main
/// thread, with nil if the page has no browser yet, the script threw, or no answer came within a
/// few seconds (the page navigated or its renderer went away).
- (void)evaluateJavaScript:(NSString *)expression completion:(void (^)(id _Nullable result))completion;
/// Hands a saved login to the password script's fill function in one frame (`frameID` from
/// `-browser:passwordMessage:…`). An empty password fills the user name alone. Fire and forget.
- (void)fillPasswordInFrame:(NSString *)frameID token:(NSInteger)token username:(NSString *)username
                   password:(NSString *)password;
/// Scrolls the page as a wheel at `point` (the page view's points, top-left origin) would.
- (void)sendScrollAt:(NSPoint)point deltaX:(CGFloat)deltaX deltaY:(CGFloat)deltaY;
/// The main frame's plain text (Chromium's own text dump, no structure), or nil.
- (void)readPlainText:(void (^)(NSString *_Nullable text))completion;
/// Calls one DevTools protocol method on this page's own session (no debugging port is involved).
/// `completion` runs once on the main thread with the method's result, or with nil and why it failed
/// (also when the page goes away, or no answer comes within `timeout` seconds).
- (void)callDevToolsMethod:(NSString *)method params:(nullable NSDictionary *)params timeout:(NSTimeInterval)timeout
                completion:(void (^)(NSDictionary *_Nullable result, NSString *_Nullable error))completion;
/// Events that session sends (after a call above has started it), on the main thread.
@property (nonatomic, copy, nullable) void (^devToolsEventHandler)(NSString *method, NSDictionary *params);
/// A JPEG of what the page shows (Chromium's DevTools screenshot), or nil if it can't be taken.
- (void)captureSnapshot:(void (^)(NSData *_Nullable jpeg))completion;
/// The colour the page's view shows wherever the page paints nothing: white, Chromium's dark canvas for a
/// page in its dark colour scheme, or the theme's backdrop before the first document commits. For checks.
@property (nonatomic, readonly, nullable) NSColor *canvasColor;
/// Shows the page's window as a child above `parent`, filling `frame` (screen coordinates) with its
/// corners rounded to `cornerRadius`, or hides it when `parent` is nil. Pages sit above Plinth's
/// window so they get clicks and keys directly.
- (void)attachTo:(nullable NSWindow *)parent frame:(NSRect)frame cornerRadius:(CGFloat)cornerRadius;
/// Gives the page keyboard focus.
- (void)focus;
/// The frameless window holding the page's docked Developer Tools, while they are open (nil otherwise).
@property (nonatomic, readonly, nullable) NSWindow *inspectorWindow;
/// Like -attachTo:frame:cornerRadius:, for that window. Hiding the page hides it too.
- (void)attachInspectorTo:(nullable NSWindow *)parent frame:(NSRect)frame;
/// Opens Developer Tools, as View → Developer Tools does; if the docked ones are still closing, once they have.
- (void)openInspector;
/// Gives the docked Developer Tools the keyboard.
- (void)focusInspector;
/// Closes the docked Developer Tools. The page stays as it is.
- (void)closeInspector;
/// Makes Chromium treat this page's window as the active one, whichever window has the keyboard, so
/// extensions' "the active tab" is this page. NO gives that up, but it stays the one last active.
/// Passing NO right after YES just records which page is in front.
- (void)setActsAsActiveWindow:(BOOL)active;
/// Closes the browser for good. The delegate gets browserDidClose: when Chromium is done.
- (void)close;
@end

NS_ASSUME_NONNULL_END
