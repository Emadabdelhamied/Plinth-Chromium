// The CEF side of the bridge. Compiled with ARC; CEF objects are held in CefRefPtr ivars and the
// C++ handlers point back at their Objective-C owners weakly.
#import "PlinthCEF.h"
#import <objc/runtime.h>

#include <atomic>
#include <crt_externs.h>
#include <map>
#include <vector>
#include <set>
#include <string>

#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_cookie.h"
#include "include/cef_devtools_message_observer.h"
#include "include/cef_download_handler.h"
#include "include/cef_id_mappers.h"
#include "include/cef_parser.h"
#include "include/cef_process_message.h"
#include "include/cef_values.h"
#include "include/cef_request_context.h"
#include "include/cef_resource_request_handler.h"
#include "include/cef_version_info.h"
#include "include/views/cef_box_layout.h"
#include "include/views/cef_browser_view.h"
#include "include/views/cef_fill_layout.h"
#include "include/views/cef_window.h"
#include "include/wrapper/cef_closure_task.h"
#include "include/wrapper/cef_library_loader.h"
#include "include/base/cef_callback.h"

static NSString *NSStringFromCef(const CefString &s) {
    std::string utf8 = s.ToString();
    return [[NSString alloc] initWithBytes:utf8.data() length:utf8.size() encoding:NSUTF8StringEncoding] ?: @"";
}

static CefString CefFromNSString(NSString *s) { return CefString(std::string(s.UTF8String ?: "")); }

static cef_color_t CefColor(NSColor *color) {
    NSColor *c = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace] ?: NSColor.blackColor;
    return CefColorSetARGB((int)lround(c.alphaComponent * 255), (int)lround(c.redComponent * 255),
                           (int)lround(c.greenComponent * 255), (int)lround(c.blueComponent * 255));
}

/// AppKit rects are bottom-left based; CEF screen rects are top-left based on the primary display.
static CefRect CefRectFromScreenRect(NSRect r) {
    CGFloat primaryHeight = NSScreen.screens.firstObject.frame.size.height;
    return CefRect((int)r.origin.x, (int)(primaryHeight - r.origin.y - r.size.height), (int)r.size.width,
                   (int)r.size.height);
}

/// The process messages the renderer helper answers (see PlinthChromiumHelper/main.mm).
static const char *kEvalMessage = "plinth.eval";
static const char *kEvalResultMessage = "plinth.eval.result";
/// The password script's messages, and the fill sent back to it.
static const char *kPasswordMessage = "plinth.pw";
static const char *kPasswordFillMessage = "plinth.pw.fill";
static const char *kMediaMessage = "plinth.media";
/// How long a script's answer is waited for.
static const int64_t kEvalTimeout = 6 * NSEC_PER_SEC;

/// A CefValue from the renderer as Foundation objects.
static id NSObjectFromCefValue(CefRefPtr<CefValue> value, int depth) {
    if (!value || depth > 12) return NSNull.null;
    switch (value->GetType()) {
    case VTYPE_BOOL: return @(value->GetBool());
    case VTYPE_INT: return @(value->GetInt());
    case VTYPE_DOUBLE: return @(value->GetDouble());
    case VTYPE_STRING: return NSStringFromCef(value->GetString());
    case VTYPE_LIST: {
        CefRefPtr<CefListValue> list = value->GetList();
        NSMutableArray *array = [NSMutableArray arrayWithCapacity:list->GetSize()];
        for (size_t i = 0; i < list->GetSize(); i++) [array addObject:NSObjectFromCefValue(list->GetValue(i), depth + 1)];
        return array;
    }
    case VTYPE_DICTIONARY: {
        CefRefPtr<CefDictionaryValue> dict = value->GetDictionary();
        CefDictionaryValue::KeyList keys;
        dict->GetKeys(keys);
        NSMutableDictionary *result = [NSMutableDictionary dictionaryWithCapacity:keys.size()];
        for (const CefString &key : keys) result[NSStringFromCef(key)] = NSObjectFromCefValue(dict->GetValue(key), depth + 1);
        return result;
    }
    default: return NSNull.null;
    }
}

static void PLog(NSString *message) {
    if (getenv("PLINTH_CEF_LOG")) fprintf(stderr, "[cef] %s\n", message.UTF8String);
}

/// Chromium's autofill popup for card fields asks +[WebTextfieldTouchBarController controllerForWindow:]
/// for the window's Touch Bar. That reads the Chrome browser window's native widget, which CEF's own
/// windows don't have, so typing a card number crashed the browser. Only Chromium's own windows
/// (BrowserNativeWidgetWindow) get the real answer; for every other window it is nil, which the popup
/// handles (it then has no Touch Bar).
static void GuardCardTouchBar(void) {
    SEL selector = sel_registerName("controllerForWindow:");
    Method method = class_getClassMethod(objc_getClass("WebTextfieldTouchBarController"), selector);
    if (!method) { PLog(@"no card Touch Bar to guard"); return; }
    Class chromeWindow = objc_getClass("BrowserNativeWidgetWindow");
    auto original = (id (*)(id, SEL, NSWindow *))method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^id(id controllerClass, NSWindow *window) {
        if (chromeWindow && [window isKindOfClass:chromeWindow]) return original(controllerClass, selector, window);
        PLog(@"card suggestions in a CEF window: no Touch Bar");
        return nil;
    }));
}

/// The Plinth window in front: the main window (or the one owning the key window), else the
/// frontmost visible Plinth window, even while Plinth itself is in the background.
static NSWindow *FrontPlinthWindow(void) {
    NSWindow *front = NSApp.mainWindow ?: NSApp.keyWindow;
    while (front.parentWindow) front = front.parentWindow;
    if ([front.identifier isEqualToString:@"plinth.main"]) return front;
    for (NSWindow *w in NSApp.orderedWindows) {
        if (w.isVisible && [w.identifier isEqualToString:@"plinth.main"]) return w;
    }
    return nil;
}

/// A floating window must never go full screen, or tab into a full-screen window: it would take over the
/// screen and leave the browser's own space black. Set before the window is shown.
static void KeepOutOfFullScreen(NSWindow *ns) {
    NSWindowCollectionBehavior behaviour = ns.collectionBehavior;
    behaviour &= ~(NSWindowCollectionBehaviorFullScreenPrimary | NSWindowCollectionBehaviorFullScreenNone);
    ns.collectionBehavior = behaviour | NSWindowCollectionBehaviorFullScreenAuxiliary;
    ns.tabbingMode = NSWindowTabbingModeDisallowed;
}

/// The size a page asked for in window.open(…, "width=…,height=…"), for the popup about to be made.
static CefSize gNextPopupSize(0, 0);

/// Puts a popup window centred over the Plinth window that is in front, as a child so it moves with it
/// and stays above it: a floating sheet, like a sign-in window should be.
static void FloatOverPlinth(CefRefPtr<CefWindow> window, CefSize size) {
    id handle = (__bridge id)window->GetWindowHandle();
    NSWindow *ns = [handle isKindOfClass:NSWindow.class] ? handle : [(NSView *)handle window];
    KeepOutOfFullScreen(ns);
    NSWindow *front = FrontPlinthWindow();
    int w = size.width > 200 ? std::min(size.width, 1000) : 520;
    int h = size.height > 200 ? std::min(size.height, 900) : 680;
    if (front) {
        NSRect f = front.frame;
        NSRect r = NSMakeRect(NSMidX(f) - w / 2.0, NSMidY(f) - h / 2.0 + 20, w, h);
        CGFloat primaryHeight = NSScreen.screens.firstObject.frame.size.height;
        window->SetBounds(CefRect((int)r.origin.x, (int)(primaryHeight - r.origin.y - r.size.height), w, h));
    } else {
        window->CenterWindow(CefSize(w, h));
    }
    window->Show();
    ns.identifier = @"plinth.floating-popup";
    if (front && ns && ns != front) [front addChildWindow:ns ordered:NSWindowAbove];
    [ns makeKeyAndOrderFront:nil];
}

/// Centres a window over the Plinth window in front and makes it a child, so it floats above it and
/// moves with it. Big windows (a whole Chromium tab window) are kept to a comfortable sheet size.
static void FloatWindowOverPlinth(NSWindow *ns, NSSize size) {
    KeepOutOfFullScreen(ns);
    NSWindow *front = FrontPlinthWindow();
    if (!front || front == ns) { [ns makeKeyAndOrderFront:nil]; return; }
    NSRect f = front.frame;
    CGFloat w = MIN(MAX(size.width, 420), MIN(1000, f.size.width - 80));
    CGFloat h = MIN(MAX(size.height, 480), MIN(900, f.size.height - 80));
    [ns setFrame:NSMakeRect(NSMidX(f) - w / 2, NSMidY(f) - h / 2 + 20, w, h) display:YES];
    ns.identifier = @"plinth.floating-popup";
    if (ns.parentWindow != front) [front addChildWindow:ns ordered:NSWindowAbove];
    [ns makeKeyAndOrderFront:nil];
}

static int gLiveBrowsers = 0;
/// Extension browsers Plinth has closed that Chromium hasn't finished with yet.
static NSMutableSet *gClosing;
/// When Chromium started, to tell its own session restore apart from windows opened later.
static CFAbsoluteTime gLaunchTime = 0;
static bool gQuitWhenClosed = false;

/// Ends the run loop. CefQuitMessageLoop alone does not always return from CefRunMessageLoop with the
/// Chrome bootstrap (Chromium may still hold keep-alives), so AppKit's loop is stopped as a fallback.
static bool gForcedStop = false;
/// The persistent profiles besides the default one, for flushing their cookies. Never freed: releasing
/// CEF objects from a static destructor would run after Chromium has gone.
static std::vector<CefRefPtr<CefRequestContext>> *gProfileContexts = new std::vector<CefRefPtr<CefRequestContext>>();

static void QuitLoop() {
    // Write cookies to disk now, in case the loop has to be forced to stop below.
    CefCookieManager::GetGlobalManager(nullptr)->FlushStore(nullptr);
    for (auto &context : *gProfileContexts) context->GetCookieManager(nullptr)->FlushStore(nullptr);
    CefQuitMessageLoop();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        PLog(@"run loop still going; stopping AppKit's loop");
        gForcedStop = true;
        [NSApp stop:nil];
        NSEvent *wake = [NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0
                                          timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0];
        [NSApp postEvent:wake atStart:YES];
    });
}

static void NoteBrowserClosed() {
    gLiveBrowsers = std::max(0, gLiveBrowsers - 1);
    PLog([NSString stringWithFormat:@"browser closed, %d left, quitting=%d", gLiveBrowsers, gQuitWhenClosed]);
    if (gQuitWhenClosed && gLiveBrowsers == 0) QuitLoop();
}

// MARK: - Downloads

@interface PCEFDownload ()
@property (readwrite) uint32_t identifier;
@property (readwrite, copy) NSString *url;
@property (readwrite, copy) NSString *filename;
@property (readwrite, copy) NSString *path;
@property (readwrite) int64_t receivedBytes;
@property (readwrite) int64_t totalBytes;
@property (readwrite) int64_t bytesPerSecond;
@property (readwrite) BOOL isInProgress;
@property (readwrite) BOOL isComplete;
@property (readwrite) BOOL isCanceled;
@property (readwrite) BOOL isInterrupted;
@end

@implementation PCEFDownload
@end

static PCEFDownload *DownloadFrom(CefRefPtr<CefDownloadItem> item) {
    PCEFDownload *d = [PCEFDownload new];
    d.identifier = item->GetId();
    d.url = NSStringFromCef(item->GetURL());
    d.path = NSStringFromCef(item->GetFullPath());
    NSString *name = d.path.length ? d.path.lastPathComponent : NSStringFromCef(item->GetSuggestedFileName());
    d.filename = name.length ? name : @"Download";
    d.receivedBytes = item->GetReceivedBytes();
    d.totalBytes = item->GetTotalBytes() > 0 ? item->GetTotalBytes() : -1;
    d.bytesPerSecond = item->GetCurrentSpeed();
    d.isInProgress = item->IsInProgress();
    d.isComplete = item->IsComplete();
    d.isCanceled = item->IsCanceled();
    d.isInterrupted = item->IsInterrupted();
    return d;
}

/// A file name that doesn't overwrite one already in `folder`: "name (2).ext" and so on.
static NSString *UniquePath(NSString *folder, NSString *name) {
    NSString *base = name.stringByDeletingPathExtension, *ext = name.pathExtension;
    NSString *path = [folder stringByAppendingPathComponent:name];
    for (int n = 2; [NSFileManager.defaultManager fileExistsAtPath:path] && n < 1000; n++) {
        NSString *candidate = [NSString stringWithFormat:@"%@ (%d)", base, n];
        if (ext.length) candidate = [candidate stringByAppendingPathExtension:ext];
        path = [folder stringByAppendingPathComponent:candidate];
    }
    return path;
}

// MARK: - Application

@interface PCEFApplication () <CefAppProtocol> {
    BOOL _handlingSendEvent;
}
@end

@implementation PCEFApplication
- (BOOL)isHandlingSendEvent { return _handlingSendEvent; }
- (void)setHandlingSendEvent:(BOOL)handlingSendEvent { _handlingSendEvent = handlingSendEvent; }
- (void)sendEvent:(NSEvent *)event {
    CefScopedSendingEvent sendingEventScoper;
    [super sendEvent:event];
}
- (void)terminate:(id)sender {
    // Never let AppKit exit() underneath Chromium: the shell closes everything and quits the loop.
    if (self.terminateHandler) self.terminateHandler();
    else [PCEFRuntime quitAfterBrowsersClose];
}
@end

// MARK: - Runtime

static NSArray<NSString *> *gUnpackedExtensions = @[];
static NSString *gPasswordScript = nil;
static NSString *gMediaScript;
static BOOL gPasswordTestMode = NO;
static void (^gStrayHandler)(NSString *, NSString *) = nil;
static void (^gDownloadHandler)(PCEFDownload *) = nil;
static NSString *gDownloadsDirectory = nil;
static std::map<uint32_t, CefRefPtr<CefDownloadItemCallback>> gDownloadCallbacks;
static void (^gSaveChooser)(NSString *, void (^)(NSString *)) = nil;
/// Read on Chromium's IO and launcher threads too.
static std::atomic<bool> gGlobalPrivacyControl{false};
/// The renderer helper's switch for navigator.globalPrivacyControl (see PlinthChromiumHelper/main.mm).
static const char *kGPCSwitch = "plinth-gpc";
/// The default profile's folder under the root cache path. Spaces on another profile use siblings of it.
static const char *kDefaultProfileFolder = "Default";


/// The folder of the profile a browser belongs to ("" for a private one).
static NSString *ProfilePathOf(CefRefPtr<CefBrowser> browser) {
    std::string path = browser->GetHost()->GetRequestContext()->GetCachePath().ToString();
    return [NSString stringWithUTF8String:path.c_str()] ?: @"";
}

namespace {

/// The client Chromium uses for browsers it opens by itself. Plinth closes them at once and opens
/// their address as a Plinth page instead.
class StrayClient : public CefClient, public CefLifeSpanHandler, public CefDisplayHandler {
public:
    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        // Right after launch, a browser Chromium opens by itself is a leftover from its own session
        // (after a crash, say): Plinth has its own session, so it goes, and its address opens as a page.
        if (CFAbsoluteTimeGetCurrent() - gLaunchTime < 5) {
            PLog(@"closing a browser Chromium restored by itself");
            CefRefPtr<CefBrowser> keep = browser;
            CefPostDelayedTask(TID_UI, base::BindOnce([](CefRefPtr<CefBrowser> b) {
                std::string url = b->GetMainFrame()->GetURL().ToString();
                NSString *address = [NSString stringWithUTF8String:url.c_str()];
                if (gStrayHandler && address.length && ![address hasPrefix:@"chrome://newtab"] &&
                    ![address isEqualToString:@"about:blank"]) {
                    gStrayHandler(address, ProfilePathOf(b));
                }
                b->GetHost()->CloseBrowser(true);
            }, keep), 300);
            return;
        }
        // Later, it is something an extension or page asked for: a sign-in window, a login tab
        // (chrome.windows.create, chrome.tabs.create). It must stay the very browser the extension
        // created, or the extension loses track of it, so it stays and floats over Plinth.
        PLog([NSString stringWithFormat:@"floating a window Chromium opened (popup=%d)", browser->IsPopup()]);
        // Chromium's own windows have no CEF browser view; go through the page's view to its window,
        // once Chromium has put it on screen and the page has an address.
        AdoptOrFloat(browser, 0);
    }

    /// A tab (chrome.tabs.create: Chromium's tabbed browser window) becomes an ordinary Plinth page.
    /// Anything else (a popup or sign-in window) keeps its window, floating over Plinth.
    static void AdoptOrFloat(CefRefPtr<CefBrowser> browser, int attempt) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            id handle = (__bridge id)browser->GetHost()->GetWindowHandle();
            NSWindow *ns = [handle isKindOfClass:NSWindow.class] ? handle : [(NSView *)handle window];
            std::string url = browser->GetMainFrame()->GetURL().ToString();
            NSString *address = [NSString stringWithUTF8String:url.c_str()];
            BOOL known = address.length && ![address isEqualToString:@"about:blank"];
            if (!ns || (!known && attempt < 12)) { AdoptOrFloat(browser, attempt + 1); return; }
            BOOL isTabWindow = [NSStringFromClass(ns.class) containsString:@"BrowserNativeWidgetWindow"] && !browser->IsPopup();
            if (isTabWindow && known && ![address hasPrefix:@"chrome://newtab"]) {
                PLog(@"a tab Chromium opened becomes a Plinth page");
                ns.alphaValue = 0;   // never flash Chrome's own tab strip
                if (gStrayHandler) gStrayHandler(address, ProfilePathOf(browser));
                browser->GetHost()->CloseBrowser(true);
            } else {
                FloatWindowOverPlinth(ns, NSMakeSize(ns.frame.size.width, ns.frame.size.height));
            }
        });
    }
    IMPLEMENT_REFCOUNTING(StrayClient);
};

class PlinthCefApp : public CefApp, public CefBrowserProcessHandler {
public:
    explicit PlinthCefApp(bool mockKeychain) : mockKeychain_(mockKeychain) {}

    CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }
    CefRefPtr<CefClient> GetDefaultClient() override {
        if (!strayClient_) strayClient_ = new StrayClient();
        return strayClient_;
    }

    void OnBeforeCommandLineProcessing(const CefString &processType, CefRefPtr<CefCommandLine> commandLine) override {
        if (!processType.empty()) return;
        // Test runs skip the Keychain prompt for Chromium's cookie encryption key.
        if (mockKeychain_) commandLine->AppendSwitch("use-mock-keychain");
        // Plinth draws its own tab UI; Chrome's first-run and default-browser prompts don't apply.
        commandLine->AppendSwitch("no-first-run");
        commandLine->AppendSwitch("no-default-browser-check");
        // Every Chromium window belongs to a Plinth page; Chromium must not open or restore its own.
        commandLine->AppendSwitch("no-startup-window");
        commandLine->AppendSwitch("disable-session-crashed-bubble");
        commandLine->AppendSwitch("hide-crash-restore-bubble");
        // Chromium starts on the profile used last (Local State's profile.last_used), and CEF makes that
        // the global context whatever CefSettings.cache_path says. After a run that ended in a space on
        // another profile, the default space's pages would open with that space's cookies and sign-ins.
        commandLine->AppendSwitchWithValue("profile-directory", kDefaultProfileFolder);
        // Chrome's own split view draws an outline and shadow around page contents, which shows as a
        // frame inside Plinth's page hole. Plinth has its own split view.
        std::string disabled = commandLine->GetSwitchValue("disable-features").ToString();
        disabled += disabled.empty() ? "SideBySide" : ",SideBySide";
        commandLine->AppendSwitchWithValue("disable-features", disabled);
        if (gUnpackedExtensions.count) {
            commandLine->AppendSwitchWithValue("load-extension",
                                               CefFromNSString([gUnpackedExtensions componentsJoinedByString:@","]));
        }
    }

    // Renderers read this once at start, so a change reaches renderers launched after it.
    void OnBeforeChildProcessLaunch(CefRefPtr<CefCommandLine> commandLine) override {
        if (gGlobalPrivacyControl) commandLine->AppendSwitch(kGPCSwitch);
    }

private:
    bool mockKeychain_;
    CefRefPtr<CefClient> strayClient_;
    IMPLEMENT_REFCOUNTING(PlinthCefApp);
};

CefScopedLibraryLoader *gLoader = nullptr;

} // namespace

static CefRefPtr<CefValue> CefValueFromNSObject(id object);

@implementation PCEFRuntime

+ (BOOL)setGlobalPreference:(NSString *)name value:(id)object {
    CefRefPtr<CefPreferenceManager> manager = CefPreferenceManager::GetGlobalPreferenceManager();
    CefRefPtr<CefValue> value = CefValueFromNSObject(object);
    CefString cefName = CefFromNSString(name), error;
    bool ok = manager && value && manager->CanSetPreference(cefName) && manager->SetPreference(cefName, value, error);
    PLog([NSString stringWithFormat:@"pref %@ = %@ (global): %@%@", name, object, ok ? @"set" : @"refused",
                                    error.empty() ? @"" : [@" " stringByAppendingString:NSStringFromCef(error)]]);
    return ok;
}

+ (nullable NSNumber *)globalBoolPreference:(NSString *)name {
    CefRefPtr<CefPreferenceManager> manager = CefPreferenceManager::GetGlobalPreferenceManager();
    CefString cefName = CefFromNSString(name);
    if (!manager || !manager->HasPreference(cefName)) return nil;
    CefRefPtr<CefValue> value = manager->GetPreference(cefName);
    if (!value || value->GetType() != VTYPE_BOOL) return nil;
    return @(value->GetBool());
}

+ (NSArray<NSString *> *)unpackedExtensions { return gUnpackedExtensions; }
+ (void (^)(NSString *, NSString *))strayBrowserHandler { return gStrayHandler; }
+ (void)setStrayBrowserHandler:(void (^)(NSString *, NSString *))handler { gStrayHandler = [handler copy]; }
+ (void)log:(NSString *)message { PLog(message); }
+ (void (^)(PCEFDownload *))downloadHandler { return gDownloadHandler; }
+ (void)setDownloadHandler:(void (^)(PCEFDownload *))handler { gDownloadHandler = [handler copy]; }
+ (NSString *)downloadsDirectory {
    return gDownloadsDirectory ?: [NSSearchPathForDirectoriesInDomains(NSDownloadsDirectory, NSUserDomainMask, YES) firstObject];
}
+ (void)setDownloadsDirectory:(NSString *)path { gDownloadsDirectory = [path copy]; }
+ (void (^)(NSString *, void (^)(NSString *)))saveLocationChooser { return gSaveChooser; }
+ (void)setSaveLocationChooser:(void (^)(NSString *, void (^)(NSString *)))chooser { gSaveChooser = [chooser copy]; }
+ (BOOL)globalPrivacyControl { return gGlobalPrivacyControl; }
+ (void)setGlobalPrivacyControl:(BOOL)on { gGlobalPrivacyControl = on; }
+ (void)cancelDownload:(uint32_t)identifier {
    auto it = gDownloadCallbacks.find(identifier);
    if (it != gDownloadCallbacks.end()) it->second->Cancel();
}
+ (void)setUnpackedExtensions:(NSArray<NSString *> *)paths { gUnpackedExtensions = [paths copy] ?: @[]; }
+ (NSString *)passwordScript { return gPasswordScript; }
+ (void)setPasswordScript:(NSString *)script { gPasswordScript = [script copy]; }
+ (BOOL)passwordScriptTestMode { return gPasswordTestMode; }
+ (NSString *)mediaScript { return gMediaScript; }
+ (void)setMediaScript:(NSString *)script { gMediaScript = [script copy]; }
+ (void)setPasswordScriptTestMode:(BOOL)on { gPasswordTestMode = on; }

+ (BOOL)startWithCachePath:(NSString *)cachePath mockKeychain:(BOOL)mockKeychain {
    gLoader = new CefScopedLibraryLoader();
    if (!gLoader->LoadInMain()) return NO;
    GuardCardTouchBar();

    CefMainArgs mainArgs(*_NSGetArgc(), *_NSGetArgv());
    CefSettings settings;
    settings.no_sandbox = true;
    settings.persist_session_cookies = true;
    CefString(&settings.root_cache_path) = CefFromNSString(cachePath);
    CefString(&settings.cache_path) = CefFromNSString([cachePath stringByAppendingPathComponent:@(kDefaultProfileFolder)]);
    NSString *locale = NSLocale.preferredLanguages.firstObject;
    if (locale) CefString(&settings.locale) = CefFromNSString(locale);

    gLaunchTime = CFAbsoluteTimeGetCurrent();
    CefRefPtr<PlinthCefApp> app(new PlinthCefApp(mockKeychain));
    return CefInitialize(mainArgs, settings, app, nullptr);
}

+ (void)runMessageLoop { CefRunMessageLoop(); }
+ (void)quitMessageLoop { CefQuitMessageLoop(); }

+ (void)quitAfterBrowsersClose {
    PLog([NSString stringWithFormat:@"quit requested, %d browsers open", gLiveBrowsers]);
    gQuitWhenClosed = true;
    if (gLiveBrowsers == 0) QuitLoop();
}

+ (BOOL)loopWasForcedToStop { return gForcedStop; }

+ (void)shutdown {
    PLog(@"shutting down");
    gProfileContexts->clear();
    CefShutdown();
    PLog(@"shut down");
    delete gLoader;
    gLoader = nullptr;
}

+ (NSString *)chromiumVersion {
    return [NSString stringWithFormat:@"%d.%d.%d.%d", cef_version_info(4), cef_version_info(5), cef_version_info(6),
                                      cef_version_info(7)];
}

@end

// MARK: - Profile

@interface PCEFProfile () {
@public
    CefRefPtr<CefRequestContext> _context;
}
@property (readwrite) BOOL isPrivate;
@property (readwrite, nullable) NSString *path;
- (void)_initialized:(CefRefPtr<CefRequestContext>)context;
@end

/// Profile preferences Plinth needs: Chromium's own download pop-up is off (Plinth shows downloads
/// itself), downloads never ask where to save, and Chromium's own password manager is off (Plinth
/// fills and saves logins itself, and two managers would both offer to save every sign-in).
static void ApplyPlinthPreferences(CefRefPtr<CefRequestContext> context) {
    CefString error;
    for (const char *name : {"download_bubble.partial_view_enabled", "download.prompt_for_download",
                             "credentials_enable_service", "credentials_enable_autosignin",
                             "profile.password_manager_enabled"}) {
        CefRefPtr<CefValue> value = CefValue::Create();
        value->SetBool(false);
        if (context->CanSetPreference(name)) context->SetPreference(name, value, error);
    }
}

/// A Foundation value as a CefValue for SetPreference (nil when it has no CEF form).
static CefRefPtr<CefValue> CefValueFromNSObject(id object) {
    CefRefPtr<CefValue> value = CefValue::Create();
    if ([object isKindOfClass:NSNumber.class]) {
        NSNumber *n = object;
        const char *type = n.objCType;
        if (CFGetTypeID((__bridge CFTypeRef)n) == CFBooleanGetTypeID()) value->SetBool(n.boolValue);
        else if (type[0] == 'd' || type[0] == 'f') value->SetDouble(n.doubleValue);
        else value->SetInt(n.intValue);
    } else if ([object isKindOfClass:NSString.class]) {
        value->SetString(CefFromNSString(object));
    } else if ([object isKindOfClass:NSDictionary.class]) {
        CefRefPtr<CefDictionaryValue> dict = CefDictionaryValue::Create();
        for (NSString *key in (NSDictionary *)object) {
            CefRefPtr<CefValue> item = CefValueFromNSObject(((NSDictionary *)object)[key]);
            if (!item || ![key isKindOfClass:NSString.class]) return nullptr;
            dict->SetValue(CefFromNSString(key), item);
        }
        value->SetDictionary(dict);
    } else {
        return nullptr;
    }
    return value;
}

@implementation PCEFCookie
@end

@implementation PCEFCookieKey
@end

namespace {

/// Counts Chromium's answers for one -storeCookies: call. Answers arrive on the UI thread.
class CookieBatch : public CefBaseRefCounted {
public:
    CookieBatch(CefRefPtr<CefCookieManager> manager, size_t count, void (^completion)(NSInteger))
        : manager_(manager), pending_(count), completion_([completion copy]) {}
    void Answer(bool stored) {
        if (stored) ++stored_;
        if (pending_ > 0) --pending_;
        if (pending_ > 0 || !completion_) return;
        void (^completion)(NSInteger) = completion_;
        completion_ = nil;
        manager_->FlushStore(nullptr);
        NSInteger stored_total = stored_;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(stored_total); });
    }
private:
    CefRefPtr<CefCookieManager> manager_;
    size_t pending_;
    NSInteger stored_ = 0;
    void (^completion_)(NSInteger);
    IMPLEMENT_REFCOUNTING(CookieBatch);
};

/// Collects each cookie's host, name and path (never the value). Chromium frees the visitor when it
/// has seen them all, even when there are none, so that is when the answer goes out.
class CookieKeys : public CefCookieVisitor {
public:
    explicit CookieKeys(void (^completion)(NSArray<PCEFCookieKey *> * _Nullable))
        : completion_([completion copy]), keys_([NSMutableArray new]) {}
    ~CookieKeys() override {
        if (refused_) return;
        void (^completion)(NSArray<PCEFCookieKey *> * _Nullable) = completion_;
        NSArray<PCEFCookieKey *> *keys = keys_;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(keys); });
    }
    void Refused() { refused_ = true; }
    bool Visit(const CefCookie &cookie, int, int, bool &) override {
        PCEFCookieKey *key = [PCEFCookieKey new];
        key.host = NSStringFromCef(CefString(&cookie.domain));
        key.name = NSStringFromCef(CefString(&cookie.name));
        key.path = NSStringFromCef(CefString(&cookie.path));
        [keys_ addObject:key];
        return true;
    }
private:
    void (^completion_)(NSArray<PCEFCookieKey *> * _Nullable);
    NSMutableArray<PCEFCookieKey *> *keys_;
    bool refused_ = false;
    IMPLEMENT_REFCOUNTING(CookieKeys);
};

class CookieAnswer : public CefSetCookieCallback {
public:
    explicit CookieAnswer(CefRefPtr<CookieBatch> batch) : batch_(batch) {}
    void OnComplete(bool success) override { batch_->Answer(success); }
private:
    CefRefPtr<CookieBatch> batch_;
    IMPLEMENT_REFCOUNTING(CookieAnswer);
};

}  // namespace

namespace {

/// Passes on a request context call's completion.
class Completion : public CefCompletionCallback {
public:
    explicit Completion(void (^block)(void)) : block_([block copy]) {}
    void OnComplete() override { dispatch_async(dispatch_get_main_queue(), block_); }

private:
    void (^block_)(void);
    IMPLEMENT_REFCOUNTING(Completion);
};

/// Writes the deletion to disk at once, then passes it on.
class CookiesDeleted : public CefDeleteCookiesCallback {
public:
    CookiesDeleted(CefRefPtr<CefCookieManager> manager, void (^block)(void)) : manager_(manager), block_([block copy]) {}
    void OnComplete(int num_deleted) override {
        manager_->FlushStore(nullptr);
        dispatch_async(dispatch_get_main_queue(), block_);
    }

private:
    CefRefPtr<CefCookieManager> manager_;
    void (^block_)(void);
    IMPLEMENT_REFCOUNTING(CookiesDeleted);
};

/// Tells a persistent profile when Chromium has made it. The profile lives as long as the app.
class ProfileHandler : public CefRequestContextHandler {
public:
    explicit ProfileHandler(PCEFProfile *profile) : profile_(profile) {}
    void OnRequestContextInitialized(CefRefPtr<CefRequestContext> context) override { [profile_ _initialized:context]; }

private:
    __weak PCEFProfile *profile_;
    IMPLEMENT_REFCOUNTING(ProfileHandler);
};

} // namespace

@implementation PCEFProfile {
    BOOL _ready;
    NSMutableArray<void (^)(void)> *_waiting;
}

+ (PCEFProfile *)persistentProfileAtPath:(NSString *)path {
    static NSMutableDictionary<NSString *, PCEFProfile *> *made;
    if (!made) made = [NSMutableDictionary new];
    PCEFProfile *profile = made[path];
    if (profile) return profile;
    profile = [PCEFProfile new];
    profile.path = path;
    made[path] = profile;
    CefRequestContextSettings settings;
    settings.persist_session_cookies = true;
    CefString(&settings.cache_path) = CefFromNSString(path);
    CefRefPtr<CefRequestContext> context = CefRequestContext::CreateContext(settings, new ProfileHandler(profile));
    if (!profile->_context) profile->_context = context;
    return profile;
}

- (void)_initialized:(CefRefPtr<CefRequestContext>)context {
    if (_ready) return;
    _context = context;
    _ready = YES;
    ApplyPlinthPreferences(_context);
    gProfileContexts->push_back(_context);
    PLog([NSString stringWithFormat:@"profile ready: %@", self.path.lastPathComponent]);
    NSArray<void (^)(void)> *blocks = [_waiting copy];
    _waiting = nil;
    // Out of Chromium's callback first: a block may make a browser.
    for (void (^block)(void) in blocks) dispatch_async(dispatch_get_main_queue(), block);
}

- (void)whenReady:(void (^)(void))block {
    if (_ready) { block(); return; }
    if (!_waiting) _waiting = [NSMutableArray new];
    [_waiting addObject:[block copy]];
}

- (void)storeCookies:(NSArray<PCEFCookie *> *)cookies completion:(void (^)(NSInteger stored))completion {
    CefRefPtr<CefCookieManager> manager = _context->GetCookieManager(nullptr);
    if (!manager || cookies.count == 0) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(0); });
        return;
    }
    CefRefPtr<CookieBatch> batch = new CookieBatch(manager, cookies.count, completion);
    for (PCEFCookie *source in cookies) {
        CefCookie cookie;
        CefString(&cookie.name) = CefFromNSString(source.name);
        CefString(&cookie.value) = CefFromNSString(source.value);
        CefString(&cookie.path) = CefFromNSString(source.path);
        BOOL shared = [source.host hasPrefix:@"."];
        // An empty domain makes a host-only cookie.
        if (shared) CefString(&cookie.domain) = CefFromNSString(source.host);
        cookie.secure = source.isSecure;
        cookie.httponly = source.isHTTPOnly;
        if (source.expires) {
            cookie.has_expires = true;
            // Microseconds since 1601, as Chromium counts.
            cookie.expires.val = static_cast<int64_t>((source.expires.timeIntervalSince1970 + 11644473600.0) * 1000000.0);
        }
        cookie.same_site = static_cast<cef_cookie_same_site_t>(MIN(MAX(source.sameSite + 1, 0), 3));
        cookie.priority = static_cast<cef_cookie_priority_t>(MIN(MAX(source.priority - 1, -1), 1));
        NSString *url = [NSString stringWithFormat:@"%@://%@%@", source.isSecure ? @"https" : @"http",
                                                   shared ? [source.host substringFromIndex:1] : source.host,
                                                   [source.path hasPrefix:@"/"] ? source.path : @"/"];
        if (!manager->SetCookie(CefFromNSString(url), cookie, new CookieAnswer(batch))) batch->Answer(false);
    }
}

- (void)existingCookieKeys:(void (^)(NSArray<PCEFCookieKey *> * _Nullable))completion {
    CefRefPtr<CefCookieManager> manager = _ready && _context ? _context->GetCookieManager(nullptr) : nullptr;
    CefRefPtr<CookieKeys> visitor = new CookieKeys(completion);
    // nil means "couldn't ask", so the caller stores nothing rather than overwrite.
    if (!manager || !manager->VisitAllCookies(visitor)) {
        visitor->Refused();
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
    }
}

/// A completion that runs once: with what Chromium said, or with NO after half a minute.
static void (^OnceWithin30Seconds(void (^completion)(BOOL)))(BOOL) {
    __block void (^done)(BOOL) = [completion copy];
    void (^once)(BOOL) = ^(BOOL answered) {
        if (!done) return;
        void (^call)(BOOL) = done;
        done = nil;
        call(answered);
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ once(NO); });
    return once;
}

- (void)clearHTTPCache:(void (^)(BOOL))completion {
    void (^once)(BOOL) = OnceWithin30Seconds(completion);
    if (!_ready || !_context) {
        dispatch_async(dispatch_get_main_queue(), ^{ once(NO); });
        return;
    }
    _context->ClearHttpCache(new Completion(^{ once(YES); }));
}

- (void)deleteAllCookies:(void (^)(BOOL))completion {
    void (^once)(BOOL) = OnceWithin30Seconds(completion);
    CefRefPtr<CefCookieManager> manager = _ready && _context ? _context->GetCookieManager(nullptr) : nullptr;
    // An empty address and name mean every cookie.
    if (!manager || !manager->DeleteCookies(CefString(), CefString(), new CookiesDeleted(manager, ^{ once(YES); }))) {
        dispatch_async(dispatch_get_main_queue(), ^{ once(NO); });
    }
}

- (BOOL)setPreference:(NSString *)name value:(id)object {
    CefRefPtr<CefValue> value = CefValueFromNSObject(object);
    CefString cefName = CefFromNSString(name), error;
    bool ok = value && _context->CanSetPreference(cefName) && _context->SetPreference(cefName, value, error);
    PLog([NSString stringWithFormat:@"pref %@ = %@ (%@): %@%@", name, object, self.isPrivate ? @"private" : @"shared",
                                    ok ? @"set" : @"refused", error.empty() ? @"" : [@" " stringByAppendingString:NSStringFromCef(error)]]);
    return ok;
}

// Chromium stops the whole browser (CHECK) on a content setting it doesn't accept, so nothing gets to
// it but a known type, a web address, and a value that type allows. Anything else is ignored here.
static bool ContentType(PCEFSiteSetting setting, cef_content_setting_types_t *type) {
    switch (setting) {
    case PCEFSiteSettingCamera: *type = CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_CAMERA; return true;
    case PCEFSiteSettingMicrophone: *type = CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_MIC; return true;
    case PCEFSiteSettingLocation: *type = CEF_CONTENT_SETTING_TYPE_GEOLOCATION; return true;
    case PCEFSiteSettingNotifications: *type = CEF_CONTENT_SETTING_TYPE_NOTIFICATIONS; return true;
    case PCEFSiteSettingPopups: *type = CEF_CONTENT_SETTING_TYPE_POPUPS; return true;
    case PCEFSiteSettingAutomaticDownloads: *type = CEF_CONTENT_SETTING_TYPE_AUTOMATIC_DOWNLOADS; return true;
    case PCEFSiteSettingJavaScript: *type = CEF_CONTENT_SETTING_TYPE_JAVASCRIPT; return true;
    case PCEFSiteSettingSound: *type = CEF_CONTENT_SETTING_TYPE_SOUND; return true;
    }
    return false;
}

static bool IsAllowedDefault(PCEFSiteSetting setting, PCEFSettingValue value) {
    switch (setting) {
    case PCEFSiteSettingCamera:
    case PCEFSiteSettingMicrophone:
    case PCEFSiteSettingLocation:
    case PCEFSiteSettingNotifications:
        return value == PCEFSettingValueAsk || value == PCEFSettingValueBlock;
    case PCEFSiteSettingPopups:
    case PCEFSiteSettingJavaScript:
    case PCEFSiteSettingSound:
        return value == PCEFSettingValueAllow || value == PCEFSettingValueBlock;
    case PCEFSiteSettingAutomaticDownloads:
        return value == PCEFSettingValueAsk || value == PCEFSettingValueAllow || value == PCEFSettingValueBlock;
    }
    return false;
}

static bool IsWebAddress(NSString *url) {
    CefURLParts parts;
    if (!CefParseURL(CefFromNSString(url), parts)) return false;
    NSString *scheme = NSStringFromCef(CefString(&parts.scheme));
    NSString *host = NSStringFromCef(CefString(&parts.host));
    return ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) && host.length > 0 &&
           ![host containsString:@"*"];
}

- (PCEFSettingValue)contentSetting:(PCEFSiteSetting)setting url:(NSString *)url {
    cef_content_setting_types_t type;
    if (!_ready || !_context || !ContentType(setting, &type) || (url && !IsWebAddress(url))) return PCEFSettingValueDefault;
    CefString address = url ? CefFromNSString(url) : CefString();
    switch (_context->GetContentSetting(address, address, type)) {
    case CEF_CONTENT_SETTING_VALUE_ALLOW: return PCEFSettingValueAllow;
    case CEF_CONTENT_SETTING_VALUE_BLOCK: return PCEFSettingValueBlock;
    case CEF_CONTENT_SETTING_VALUE_ASK: return PCEFSettingValueAsk;
    default: return PCEFSettingValueDefault;
    }
}

- (void)setContentSetting:(PCEFSettingValue)value setting:(PCEFSiteSetting)setting url:(NSString *)url {
    cef_content_setting_types_t type;
    if (!_ready || !_context || !ContentType(setting, &type)) return;
    if (url) {
        // A site's own answer is Allow or Block, or Default to take it away. "Ask" is not one for every type.
        if (!IsWebAddress(url) ||
            (value != PCEFSettingValueDefault && value != PCEFSettingValueAllow && value != PCEFSettingValueBlock)) return;
    } else if (self.isPrivate || !IsAllowedDefault(setting, value)) {
        // Chromium has no defaults for an off-the-record profile.
        return;
    }
    CefString address = url ? CefFromNSString(url) : CefString();
    cef_content_setting_values_t wanted = CEF_CONTENT_SETTING_VALUE_DEFAULT;
    if (value == PCEFSettingValueAllow) wanted = CEF_CONTENT_SETTING_VALUE_ALLOW;
    else if (value == PCEFSettingValueBlock) wanted = CEF_CONTENT_SETTING_VALUE_BLOCK;
    else if (value == PCEFSettingValueAsk) wanted = CEF_CONTENT_SETTING_VALUE_ASK;
    _context->SetContentSetting(address, address, type, wanted);
    PLog([NSString stringWithFormat:@"content setting %d = %d (%@)", (int)setting, (int)value,
                                    self.path.lastPathComponent ?: @"private"]);
}

- (id)preferenceValue:(NSString *)name {
    CefString cefName = CefFromNSString(name);
    if (!_ready || !_context || !_context->HasPreference(cefName)) return nil;
    CefRefPtr<CefValue> value = _context->GetPreference(cefName);
    return value ? NSObjectFromCefValue(value, 0) : nil;
}

+ (PCEFProfile *)shared {
    static PCEFProfile *shared;
    if (!shared) {
        shared = [PCEFProfile new];
        shared->_context = CefRequestContext::GetGlobalContext();
        ApplyPlinthPreferences(shared->_context);
        shared.path = NSStringFromCef(shared->_context->GetCachePath());
        shared->_ready = YES;
        // Another profile here would mix the default space's sign-ins with that space's (see --profile-directory).
        if (![shared.path.lastPathComponent isEqualToString:@(kDefaultProfileFolder)]) {
            NSLog(@"Plinth: Chromium's default profile is %@, not %s", shared.path.lastPathComponent, kDefaultProfileFolder);
        }
    }
    return shared;
}

+ (PCEFProfile *)makePrivate {
    PCEFProfile *profile = [PCEFProfile new];
    CefRequestContextSettings settings;   // empty cache_path: in memory only
    profile->_context = CefRequestContext::CreateContext(settings, nullptr);
    ApplyPlinthPreferences(profile->_context);
    profile.isPrivate = YES;
    profile->_ready = YES;
    return profile;
}

@end

// MARK: - Browser

@interface PCEFBrowser ()
- (void)_created:(CefRefPtr<CefBrowser>)browser;
- (void)_destroyed;
- (CefRefPtr<CefBrowserView>)_view;
- (void)_hostCreated:(CefRefPtr<CefWindow>)window;
- (void)_hostDestroyed;
- (void)_hostActivated;
- (BOOL)_hostCanClose;
- (void)_evaluationFinished:(int)requestID value:(nullable id)value;
- (void)_closesItself;
- (void)_preferredSize:(NSSize)size;
- (BOOL)_docksInspector;
- (void)_inspectorCreated:(CefRefPtr<CefWindow>)window view:(CefRefPtr<CefBrowserView>)view;
- (void)_inspectorDestroyed:(CefRefPtr<CefWindow>)window;
@property (readwrite, copy) NSString *address;
@property (readwrite, copy) NSString *title;
@property (readwrite) BOOL isLoading;
@property (readwrite) BOOL canGoBack;
@property (readwrite) BOOL canGoForward;
/// A popup whose view Chromium makes itself (see -browser:takePopup:).
- (instancetype)initPopupWithURL:(NSString *)url profile:(PCEFProfile *)profile NS_DESIGNATED_INITIALIZER;
- (CefRefPtr<CefClient>)_makePopupClient:(int)popupID opener:(int)opener;
- (BOOL)_isPopupOfClient:(CefRefPtr<CefClient>)client;
- (BOOL)_isPopup:(int)popupID opener:(int)opener;
- (void)_adoptPopupView:(CefRefPtr<CefBrowserView>)view;
@end

/// Popups a shell has taken whose views Chromium hasn't made yet. Holding them here keeps one alive until
/// its browser exists, so one closed meanwhile can still be closed.
static NSMutableArray<PCEFBrowser *> *gPendingPopups;

namespace {

PCEFOpenDisposition DispositionFrom(cef_window_open_disposition_t d) {
    switch (d) {
    case CEF_WOD_NEW_FOREGROUND_TAB: return PCEFOpenDispositionForegroundTab;
    case CEF_WOD_NEW_BACKGROUND_TAB: return PCEFOpenDispositionBackgroundTab;
    case CEF_WOD_NEW_WINDOW: return PCEFOpenDispositionNewWindow;
    case CEF_WOD_NEW_POPUP: return PCEFOpenDispositionPopup;
    default: return PCEFOpenDispositionCurrentTab;
    }
}

/// Chrome commands that would open Chrome's own tabs or windows; Plinth owns those.
const std::set<int> &BlockedChromeCommands() {
    static std::set<int> blocked = [] {
        std::set<int> ids;
        for (const char *name : {"IDC_NEW_TAB", "IDC_NEW_WINDOW", "IDC_NEW_INCOGNITO_WINDOW", "IDC_CLOSE_TAB",
                                 "IDC_CLOSE_WINDOW", "IDC_SELECT_NEXT_TAB", "IDC_SELECT_PREVIOUS_TAB",
                                 "IDC_RESTORE_TAB", "IDC_FOCUS_LOCATION", "IDC_FOCUS_SEARCH", "IDC_SHOW_HISTORY",
                                 "IDC_DUPLICATE_TAB", "IDC_MOVE_TAB_TO_NEW_WINDOW", "IDC_PIN_TARGET_TAB"}) {
            int id = cef_id_for_command_id_name(name);
            if (id > 0) ids.insert(id);
        }
        return ids;
    }();
    return blocked;
}

/// Adds the Global Privacy Control header to requests while it is on.
class PrivacySignalHandler : public CefResourceRequestHandler {
public:
    ReturnValue OnBeforeResourceLoad(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefRequest> request,
                                     CefRefPtr<CefCallback>) override {
        if (gGlobalPrivacyControl) request->SetHeaderByName("Sec-GPC", "1", true);
        return RV_CONTINUE;
    }
    IMPLEMENT_REFCOUNTING(PrivacySignalHandler);
};

/// The handler for a request (called on the IO thread): none while Global Privacy Control is off.
CefRefPtr<CefResourceRequestHandler> PrivacySignals() {
    static CefRefPtr<CefResourceRequestHandler> handler = new PrivacySignalHandler();
    return gGlobalPrivacyControl ? handler : nullptr;
}

// The page's canvas. Chromium leaves a page's base background clear in these views, so wherever the
// page paints nothing, its browser view's colour shows. CEF gives that view the theme's colour, dark in
// dark mode, so a light site that leaves its body clear (App Store Connect) came out as dark text on
// dark. The helper reports each document's colour scheme ("plinth.canvas", PlinthChromiumHelper) and
// the view takes the canvas Chrome would paint: white, or Chromium's dark one for a page that opts into
// dark with `color-scheme`. Until a page's first document commits, the view keeps the theme's colour,
// so a new page in dark mode doesn't flash white before it paints.
static const char *kCanvasMessage = "plinth.canvas";
static const cef_color_t kLightCanvas = CefColorSetARGB(255, 255, 255, 255);
static const cef_color_t kDarkCanvas = CefColorSetARGB(255, 0x12, 0x12, 0x12);
/// Browsers (by identifier) that have committed a document, and those whose document is dark. UI thread only.
static std::set<int> gCommittedCanvases;
static std::set<int> gDarkCanvases;

/// Gives a browser view its page's canvas. Called when the view joins its window and whenever the theme
/// changes, since CEF then resets the colour.
static void PaintCanvas(CefRefPtr<CefView> view) {
    CefRefPtr<CefBrowserView> browserView = view ? view->AsBrowserView() : nullptr;
    CefRefPtr<CefBrowser> browser = browserView ? browserView->GetBrowser() : nullptr;
    if (!browser || !gCommittedCanvases.count(browser->GetIdentifier())) return;
    view->SetBackgroundColor(gDarkCanvases.count(browser->GetIdentifier()) ? kDarkCanvas : kLightCanvas);
}

/// A document committed (light until the helper says otherwise), or the helper reported its scheme.
static void SetCanvas(CefRefPtr<CefBrowser> browser, bool dark) {
    if (!browser) return;
    gCommittedCanvases.insert(browser->GetIdentifier());
    if (dark) gDarkCanvases.insert(browser->GetIdentifier());
    else gDarkCanvases.erase(browser->GetIdentifier());
    if (CefRefPtr<CefBrowserView> view = CefBrowserView::GetForBrowser(browser)) PaintCanvas(view);
}

static void ForgetCanvas(CefRefPtr<CefBrowser> browser) {
    gCommittedCanvases.erase(browser->GetIdentifier());
    gDarkCanvases.erase(browser->GetIdentifier());
}

/// The helper's report of a main frame's colour scheme, from any page's client.
static bool HandleCanvasMessage(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefProcessMessage> message) {
    if (message->GetName().ToString() != kCanvasMessage) return false;
    CefRefPtr<CefListValue> args = message->GetArgumentList();
    if (frame && frame->IsMain() && args->GetSize() >= 1 && args->GetType(0) == VTYPE_BOOL) SetCanvas(browser, args->GetBool(0));
    return true;
}

/// Downloads, shared by pages and by popup windows, which a site may open only to start one.
class DownloadClient : public CefDownloadHandler {
public:
    // Downloads: saved into Plinth's folder (or where the person chose) and reported to the shell.
    bool OnBeforeDownload(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item, const CefString &suggestedName,
                          CefRefPtr<CefBeforeDownloadCallback> callback) override {
        NSString *folder = gDownloadsDirectory.length ? gDownloadsDirectory
            : [NSSearchPathForDirectoriesInDomains(NSDownloadsDirectory, NSUserDomainMask, YES) firstObject];
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *name = NSStringFromCef(suggestedName);
        NSString *path = UniquePath(folder, name.length ? name : @"Download");
        if (gSaveChooser) {
            // Dropping the callback without calling it cancels the download.
            __block CefRefPtr<CefBeforeDownloadCallback> pending = callback;
            gSaveChooser(path, ^(NSString *chosen) {
                if (!pending) return;
                if (chosen.length) pending->Continue(CefFromNSString(chosen), false);
                pending = nullptr;
            });
            return true;
        }
        callback->Continue(CefFromNSString(path), false);
        if (gDownloadHandler) gDownloadHandler(DownloadFrom(item));
        return true;
    }
    void OnDownloadUpdated(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item,
                           CefRefPtr<CefDownloadItemCallback> callback) override {
        if (item->IsInProgress()) gDownloadCallbacks[item->GetId()] = callback;
        else gDownloadCallbacks.erase(item->GetId());
        if (gDownloadHandler) gDownloadHandler(DownloadFrom(item));
    }
};

/// The client for a scripted popup's own window: it counts itself and sends Plinth's privacy signals.
class PopupClient : public CefClient, public CefLifeSpanHandler, public CefRequestHandler, public CefLoadHandler,
                    public DownloadClient {
public:
    CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
    CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
    void OnLoadStart(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, TransitionType) override {
        if (frame->IsMain()) SetCanvas(browser, false);
    }
    bool OnProcessMessageReceived(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefProcessId source,
                                  CefRefPtr<CefProcessMessage> message) override {
        return source == PID_RENDERER && HandleCanvasMessage(browser, frame, message);
    }
    CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                                                                   CefRefPtr<CefRequest>, bool, bool, const CefString &,
                                                                   bool &) override {
        return PrivacySignals();
    }
    void OnAfterCreated(CefRefPtr<CefBrowser>) override { gLiveBrowsers++; }
    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
        ForgetCanvas(browser);
        NoteBrowserClosed();
    }
    IMPLEMENT_REFCOUNTING(PopupClient);
};

/// The client for a page's Developer Tools. CEF would otherwise give DevTools the page's own client, so
/// the page would take DevTools' address and title for its own, and closing DevTools would close the page.
class DevToolsClient : public CefClient, public CefLifeSpanHandler, public CefDisplayHandler, public CefKeyboardHandler {
public:
    explicit DevToolsClient(PCEFBrowser *owner) : owner_(owner) {}
    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
    CefRefPtr<CefKeyboardHandler> GetKeyboardHandler() override { return this; }
    // Docked, ⌘W, ⌥⌘I and ⌘Q are Lintel's, before Chromium's own accelerators see them. Everything else
    // (⌘F, ⌘[ …) stays Developer Tools' own.
    bool OnPreKeyEvent(CefRefPtr<CefBrowser>, const CefKeyEvent &event, CefEventHandle osEvent, bool *) override {
        if (event.type != KEYEVENT_RAWKEYDOWN && event.type != KEYEVENT_KEYDOWN) return false;
        NSEvent *nsEvent = (__bridge NSEvent *)osEvent;
        PCEFBrowser *owner = owner_;
        // A modifier on its own arrives here too, and asking such an event for its characters throws.
        if (nsEvent.type != NSEventTypeKeyDown) {
            PLog(@"developer tools: not a key press, left alone");
            return false;
        }
        if (!owner.inspectorWindow) return false;
        NSEventModifierFlags flags = nsEvent.modifierFlags &
            (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl | NSEventModifierFlagShift);
        NSString *key = nsEvent.charactersIgnoringModifiers.lowercaseString;
        // 34 is the I key, which Option turns into another character on some layouts.
        BOOL ours = (flags == NSEventModifierFlagCommand && ([key isEqualToString:@"w"] || [key isEqualToString:@"q"])) ||
            (flags == (NSEventModifierFlagCommand | NSEventModifierFlagOption) && ([key isEqualToString:@"i"] || nsEvent.keyCode == 34));
        return ours && [owner.delegate browser:owner handleKeyEquivalent:nsEvent];
    }
    void OnTitleChange(CefRefPtr<CefBrowser> browser, const CefString &title) override {
        CefRefPtr<CefBrowserView> view = CefBrowserView::GetForBrowser(browser);
        if (view && view->GetWindow()) view->GetWindow()->SetTitle(title);
    }
    void OnAfterCreated(CefRefPtr<CefBrowser>) override { gLiveBrowsers++; }
    void OnBeforeClose(CefRefPtr<CefBrowser>) override { NoteBrowserClosed(); }

private:
    __weak PCEFBrowser *owner_;
    IMPLEMENT_REFCOUNTING(DevToolsClient);
};

class BrowserClient : public CefClient,
                      public CefDisplayHandler,
                      public CefLoadHandler,
                      public CefLifeSpanHandler,
                      public CefRequestHandler,
                      public CefKeyboardHandler,
                      public CefCommandHandler,
                      public DownloadClient {
public:
    explicit BrowserClient(PCEFBrowser *owner) : owner_(owner) {}

    CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
    CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
    CefRefPtr<CefKeyboardHandler> GetKeyboardHandler() override { return this; }
    CefRefPtr<CefCommandHandler> GetCommandHandler() override { return this; }
    CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }

    // Display
    void OnAddressChange(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, const CefString &url) override {
        if (!frame->IsMain()) return;
        PCEFBrowser *owner = owner_;
        owner.address = NSStringFromCef(url);
        [owner.delegate browser:owner didChangeAddress:owner.address];
    }
    void OnTitleChange(CefRefPtr<CefBrowser>, const CefString &title) override {
        PCEFBrowser *owner = owner_;
        owner.title = NSStringFromCef(title);
        [owner.delegate browser:owner didChangeTitle:owner.title];
    }
    void OnFaviconURLChange(CefRefPtr<CefBrowser>, const std::vector<CefString> &urls) override {
        PCEFBrowser *owner = owner_;
        [owner.delegate browser:owner didChangeFaviconURL:urls.empty() ? nil : NSStringFromCef(urls.front())];
    }
    void OnFullscreenModeChange(CefRefPtr<CefBrowser>, bool fullscreen) override {
        PCEFBrowser *owner = owner_;
        [owner.delegate browser:owner fullscreenChanged:fullscreen];
    }
    void OnLoadingProgressChange(CefRefPtr<CefBrowser>, double progress) override {
        PCEFBrowser *owner = owner_;
        [owner.delegate browser:owner didChangeProgress:progress];
    }

    // Load
    void OnLoadStart(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, TransitionType) override {
        if (frame->IsMain()) SetCanvas(browser, false);
    }
    void OnLoadingStateChange(CefRefPtr<CefBrowser>, bool isLoading, bool canGoBack, bool canGoForward) override {
        PCEFBrowser *owner = owner_;
        owner.isLoading = isLoading;
        owner.canGoBack = canGoBack;
        owner.canGoForward = canGoForward;
        [owner.delegate browserLoadingStateChanged:owner];
    }

    // Life span
    bool OnBeforePopup(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame>, int popupID, const CefString &targetURL,
                       const CefString &, WindowOpenDisposition disposition, bool userGesture,
                       const CefPopupFeatures &features, CefWindowInfo &, CefRefPtr<CefClient> &client, CefBrowserSettings &,
                       CefRefPtr<CefDictionaryValue> &, bool *) override {
        gNextPopupSize = CefSize(features.widthSet ? features.width : 0, features.heightSet ? features.height : 0);
        PCEFBrowser *owner = owner_;
        BOOL handled = [owner.delegate browser:owner openURL:NSStringFromCef(targetURL)
                                    disposition:DispositionFrom(disposition)
                                    userGesture:userGesture];
        if (handled) return true;
        id<PCEFBrowserDelegate> delegate = owner.delegate;
        if ([delegate respondsToSelector:@selector(browser:takePopup:)]) {
            PCEFBrowser *popup = [[PCEFBrowser alloc] initPopupWithURL:NSStringFromCef(targetURL) profile:owner.profile];
            if ([delegate browser:owner takePopup:popup]) {
                client = [popup _makePopupClient:popupID opener:browser->GetIdentifier()];
                if (!gPendingPopups) gPendingPopups = [NSMutableArray array];
                [gPendingPopups addObject:popup];
                return false;
            }
        }
        client = new PopupClient();   // a popup keeps its own callbacks away from this page
        return false;
    }
    void OnBeforePopupAborted(CefRefPtr<CefBrowser> browser, int popupID) override {
        for (PCEFBrowser *popup in [gPendingPopups copy]) {
            if (![popup _isPopup:popupID opener:browser->GetIdentifier()]) continue;
            [gPendingPopups removeObject:popup];
            [popup.delegate browserDidClose:popup];
        }
    }
    void OnBeforeDevToolsPopup(CefRefPtr<CefBrowser>, CefWindowInfo &, CefRefPtr<CefClient> &client, CefBrowserSettings &,
                               CefRefPtr<CefDictionaryValue> &, bool *) override {
        client = new DevToolsClient(owner_);
    }
    void OnAfterCreated(CefRefPtr<CefBrowser>) override { gLiveBrowsers++; }
    // window.close() in an extension's popup closes it.
    bool DoClose(CefRefPtr<CefBrowser>) override {
        [owner_ _closesItself];
        return false;
    }
    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
        ForgetCanvas(browser);
        [owner_ _destroyed];
        NoteBrowserClosed();
    }
    bool OnAutoResize(CefRefPtr<CefBrowser>, const CefSize &size) override {
        [owner_ _preferredSize:NSMakeSize(size.width, size.height)];
        return true;
    }

    // Request
    CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                                                                   CefRefPtr<CefRequest>, bool, bool, const CefString &,
                                                                   bool &) override {
        return PrivacySignals();
    }
    bool OnBeforeBrowse(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
                        bool userGesture, bool isRedirect) override {
        if (!frame->IsMain()) return false;
        bool linkClick = (request->GetTransitionType() & TT_SOURCE_MASK) == TT_LINK && userGesture;
        PCEFBrowser *owner = owner_;
        BOOL allow = [owner.delegate browser:owner shouldNavigateTo:NSStringFromCef(request->GetURL())
                                    linkClick:linkClick isRedirect:isRedirect];
        return !allow;
    }
    bool OnOpenURLFromTab(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, const CefString &targetURL,
                          WindowOpenDisposition disposition, bool userGesture) override {
        if (disposition == CEF_WOD_CURRENT_TAB) return false;
        PCEFBrowser *owner = owner_;
        return [owner.delegate browser:owner openURL:NSStringFromCef(targetURL)
                            disposition:DispositionFrom(disposition)
                            userGesture:userGesture];
    }

    // Keyboard: Plinth's menu shortcuts win over the page and over Chrome's own accelerators.
    bool OnPreKeyEvent(CefRefPtr<CefBrowser>, const CefKeyEvent &event, CefEventHandle osEvent,
                       bool *) override {
        if (event.type != KEYEVENT_RAWKEYDOWN && event.type != KEYEVENT_KEYDOWN) return false;
        NSEvent *nsEvent = (__bridge NSEvent *)osEvent;
        if (!nsEvent || !(nsEvent.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl))) return false;
        PCEFBrowser *owner = owner_;
        return [owner.delegate browser:owner handleKeyEquivalent:nsEvent];
    }

    // Commands
    bool OnChromeCommand(CefRefPtr<CefBrowser>, int commandID, cef_window_open_disposition_t) override {
        return BlockedChromeCommands().count(commandID) > 0;
    }
    bool IsChromeAppMenuItemVisible(CefRefPtr<CefBrowser>, int commandID) override {
        return BlockedChromeCommands().count(commandID) == 0;
    }

    // Answers from the renderer helper to -evaluateJavaScript:completion:, and the password script's messages.
    bool OnProcessMessageReceived(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefProcessId source,
                                  CefRefPtr<CefProcessMessage> message) override {
        if (source != PID_RENDERER) return false;
        if (HandleCanvasMessage(browser, frame, message)) return true;
        if (message->GetName().ToString() == kPasswordMessage) {
            CefRefPtr<CefListValue> args = message->GetArgumentList();
            PCEFBrowser *owner = owner_;
            id<PCEFBrowserDelegate> delegate = owner.delegate;
            if (!frame || args->GetSize() < 1 || args->GetType(0) != VTYPE_DICTIONARY ||
                ![delegate respondsToSelector:@selector(browser:passwordMessage:frame:frameURL:isMainFrame:)]) return true;
            id body = NSObjectFromCefValue(args->GetValue(0), 0);
            if (![body isKindOfClass:NSDictionary.class]) return true;
            [delegate browser:owner passwordMessage:body frame:NSStringFromCef(frame->GetIdentifier())
                     frameURL:NSStringFromCef(frame->GetURL()) isMainFrame:frame->IsMain()];
            return true;
        }
        if (message->GetName().ToString() == kMediaMessage) {
            CefRefPtr<CefListValue> args = message->GetArgumentList();
            PCEFBrowser *owner = owner_;
            id<PCEFBrowserDelegate> delegate = owner.delegate;
            if (!frame || args->GetSize() < 1 || args->GetType(0) != VTYPE_DICTIONARY ||
                ![delegate respondsToSelector:@selector(browser:mediaMessage:frameURL:)]) return true;
            id body = NSObjectFromCefValue(args->GetValue(0), 0);
            if ([body isKindOfClass:NSDictionary.class]) {
                [delegate browser:owner mediaMessage:body frameURL:NSStringFromCef(frame->GetURL())];
            }
            return true;
        }
        if (message->GetName().ToString() != kEvalResultMessage) return false;
        CefRefPtr<CefListValue> args = message->GetArgumentList();
        if (args->GetSize() < 3) return true;
        int requestID = args->GetInt(0);
        id value = args->GetBool(1) ? NSObjectFromCefValue(args->GetValue(2), 0) : nil;
        [owner_ _evaluationFinished:requestID value:value];
        return true;
    }

private:
    __weak PCEFBrowser *owner_;
    IMPLEMENT_REFCOUNTING(BrowserClient);
};

class BrowserViewDelegate : public CefBrowserViewDelegate {
public:
    BrowserViewDelegate(PCEFBrowser *owner, cef_runtime_style_t style) : owner_(owner), style_(style) {}
    void OnThemeChanged(CefRefPtr<CefView> view) override { PaintCanvas(view); }

    void OnBrowserCreated(CefRefPtr<CefBrowserView>, CefRefPtr<CefBrowser> browser) override {
        [owner_ _created:browser];
    }
    cef_runtime_style_t GetBrowserRuntimeStyle() override { return style_; }
    ChromeToolbarType GetChromeToolbarType(CefRefPtr<CefBrowserView>) override { return CEF_CTT_NONE; }

    CefRefPtr<CefBrowserViewDelegate> GetDelegateForPopupBrowserView(CefRefPtr<CefBrowserView>,
                                                                     const CefBrowserSettings &,
                                                                     CefRefPtr<CefClient>, bool) override;
    bool OnPopupBrowserViewCreated(CefRefPtr<CefBrowserView>, CefRefPtr<CefBrowserView> popup, bool) override;

private:
    __weak PCEFBrowser *owner_;
    cef_runtime_style_t style_;
    IMPLEMENT_REFCOUNTING(BrowserViewDelegate);
};

/// The delegate for the browser view of a popup with a window of its own.
class PopupViewDelegate : public CefBrowserViewDelegate {
public:
    bool OnPopupBrowserViewCreated(CefRefPtr<CefBrowserView>, CefRefPtr<CefBrowserView> popup, bool) override;
    cef_runtime_style_t GetBrowserRuntimeStyle() override { return CEF_RUNTIME_STYLE_CHROME; }
    ChromeToolbarType GetChromeToolbarType(CefRefPtr<CefBrowserView>) override { return CEF_CTT_NONE; }
    void OnThemeChanged(CefRefPtr<CefView> view) override { PaintCanvas(view); }
    IMPLEMENT_REFCOUNTING(PopupViewDelegate);
};

/// A plain window holding one popup browser view.
class PopupWindowDelegate : public CefWindowDelegate {
public:
    explicit PopupWindowDelegate(CefRefPtr<CefBrowserView> view) : view_(view) {}
    void OnWindowCreated(CefRefPtr<CefWindow> window) override {
        window->AddChildView(view_);
        FloatOverPlinth(window, gNextPopupSize);
        gNextPopupSize = CefSize(0, 0);
        view_->RequestFocus();
    }
    void OnWindowDestroyed(CefRefPtr<CefWindow>) override { view_ = nullptr; }
    bool CanClose(CefRefPtr<CefWindow>) override {
        CefRefPtr<CefBrowser> browser = view_ ? view_->GetBrowser() : nullptr;
        return browser ? browser->GetHost()->TryCloseBrowser() : true;
    }
    bool CanMaximize(CefRefPtr<CefWindow>) override { return false; }
    cef_runtime_style_t GetWindowRuntimeStyle() override { return CEF_RUNTIME_STYLE_CHROME; }

private:
    CefRefPtr<CefBrowserView> view_;
    IMPLEMENT_REFCOUNTING(PopupWindowDelegate);
};

bool PopupViewDelegate::OnPopupBrowserViewCreated(CefRefPtr<CefBrowserView>, CefRefPtr<CefBrowserView> popup, bool) {
    CefWindow::CreateTopLevelWindow(new PopupWindowDelegate(popup));
    return true;
}

/// The borderless window that holds a page's docked Developer Tools. The shell places it as a child
/// beside the page and draws the header with the close button above it.
class InspectorWindowDelegate : public CefWindowDelegate {
public:
    InspectorWindowDelegate(PCEFBrowser *owner, CefRefPtr<CefBrowserView> view) : owner_(owner), view_(view) {}
    void OnWindowCreated(CefRefPtr<CefWindow> window) override {
        window->AddChildView(view_);
        [owner_ _inspectorCreated:window view:view_];
    }
    void OnWindowDestroyed(CefRefPtr<CefWindow> window) override {
        view_ = nullptr;
        [owner_ _inspectorDestroyed:window];
    }
    bool CanClose(CefRefPtr<CefWindow>) override {
        CefRefPtr<CefBrowser> browser = view_ ? view_->GetBrowser() : nullptr;
        return browser ? browser->GetHost()->TryCloseBrowser() : true;
    }
    bool IsFrameless(CefRefPtr<CefWindow>) override { return true; }
    bool WithStandardWindowButtons(CefRefPtr<CefWindow>) override { return false; }
    bool CanMaximize(CefRefPtr<CefWindow>) override { return false; }
    bool CanMinimize(CefRefPtr<CefWindow>) override { return false; }
    CefRect GetInitialBounds(CefRefPtr<CefWindow>) override { return CefRect(-20000, -20000, 600, 600); }
    cef_runtime_style_t GetWindowRuntimeStyle() override { return CEF_RUNTIME_STYLE_CHROME; }

private:
    __weak PCEFBrowser *owner_;
    CefRefPtr<CefBrowserView> view_;
    IMPLEMENT_REFCOUNTING(InspectorWindowDelegate);
};

/// Developer Tools of anything but a page in a window (a mini window, a peek) get an ordinary window of their
/// own, as Chrome's undocked DevTools do: beside the Lintel window when the screen has room, else over its
/// right-hand side, and free to move, resize and close.
class DevToolsWindowDelegate : public CefWindowDelegate {
public:
    explicit DevToolsWindowDelegate(CefRefPtr<CefBrowserView> view) : view_(view) {}
    void OnWindowCreated(CefRefPtr<CefWindow> window) override {
        window->AddChildView(view_);
        Place(window);
        window->Show();
        id handle = (__bridge id)window->GetWindowHandle();
        NSWindow *ns = [handle isKindOfClass:NSWindow.class] ? handle : [(NSView *)handle window];
        ns.identifier = @"plinth.devtools";
        view_->RequestFocus();
    }
    void OnWindowDestroyed(CefRefPtr<CefWindow>) override { view_ = nullptr; }
    bool CanClose(CefRefPtr<CefWindow>) override {
        CefRefPtr<CefBrowser> browser = view_ ? view_->GetBrowser() : nullptr;
        return browser ? browser->GetHost()->TryCloseBrowser() : true;
    }
    cef_runtime_style_t GetWindowRuntimeStyle() override { return CEF_RUNTIME_STYLE_CHROME; }

private:
    static void Place(CefRefPtr<CefWindow> window) {
        NSWindow *front = FrontPlinthWindow();
        if (!front) { window->CenterWindow(CefSize(760, 720)); return; }
        NSRect f = front.frame;
        NSRect screen = (front.screen ?: NSScreen.mainScreen).visibleFrame;
        CGFloat w = std::min<CGFloat>(760, std::max<CGFloat>(480, screen.size.width * 0.4));
        CGFloat h = std::min(f.size.height, screen.size.height);
        CGFloat x;
        if (NSMaxX(screen) - NSMaxX(f) >= w + 8) x = NSMaxX(f) + 8;
        else if (NSMinX(f) - NSMinX(screen) >= w + 8) x = NSMinX(f) - 8 - w;
        else x = std::min(NSMaxX(f), NSMaxX(screen)) - w;
        CGFloat y = std::max(NSMinY(screen), NSMaxY(f) - h);
        // CEF counts from the top of the primary screen.
        CGFloat primaryHeight = NSScreen.screens.firstObject.frame.size.height;
        window->SetBounds(CefRect((int)x, (int)(primaryHeight - y - h), (int)w, (int)h));
    }

    CefRefPtr<CefBrowserView> view_;
    IMPLEMENT_REFCOUNTING(DevToolsWindowDelegate);
};

/// Hands the main frame's text to a block (CefFrame::GetText).
class TextVisitor : public CefStringVisitor {
public:
    explicit TextVisitor(void (^done)(NSString *)) : done_([done copy]) {}
    void Visit(const CefString &string) override {
        if (done_) done_(NSStringFromCef(string));
        done_ = nil;
    }

private:
    void (^done_)(NSString *);
    IMPLEMENT_REFCOUNTING(TextVisitor);
};

/// Waits for one DevTools method's result (Page.captureScreenshot) and hands its JSON to a block.
class DevToolsResultObserver : public CefDevToolsMessageObserver {
public:
    explicit DevToolsResultObserver(void (^done)(NSData *)) : done_([done copy]) {}
    int messageID = 0;
    CefRefPtr<CefRegistration> registration;

    void OnDevToolsMethodResult(CefRefPtr<CefBrowser>, int message_id, bool success, const void *result,
                                size_t result_size) override {
        if (message_id != messageID || !done_) return;
        NSData *json = success && result ? [NSData dataWithBytes:result length:result_size] : nil;
        void (^done)(NSData *) = done_;
        done_ = nil;
        dispatch_async(dispatch_get_main_queue(), ^{ done(json); });
        registration = nullptr;   // stop observing; the browser holds no other reference
    }

private:
    void (^done_)(NSData *);
    IMPLEMENT_REFCOUNTING(DevToolsResultObserver);
};

/// Hands each DevTools method result on a browser back to the call that is waiting for it.
class DevToolsCalls : public CefDevToolsMessageObserver {
public:
    std::map<int, void (^)(NSDictionary *, NSString *)> pending;
    void (^events)(NSString *, NSDictionary *) = nil;

    void OnDevToolsEvent(CefRefPtr<CefBrowser>, const CefString &method, const void *params, size_t params_size) override {
        if (!events) return;
        NSData *data = params ? [NSData dataWithBytes:params length:params_size] : nil;
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSDictionary *dictionary = [json isKindOfClass:NSDictionary.class] ? json : @{};
        void (^handler)(NSString *, NSDictionary *) = events;
        NSString *name = NSStringFromCef(method);
        dispatch_async(dispatch_get_main_queue(), ^{ handler(name, dictionary); });
    }

    void OnDevToolsMethodResult(CefRefPtr<CefBrowser>, int message_id, bool success, const void *result,
                                size_t result_size) override {
        if (!pending.count(message_id)) return;
        NSData *data = result ? [NSData dataWithBytes:result length:result_size] : nil;
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSDictionary *dictionary = [json isKindOfClass:NSDictionary.class] ? json : @{};
        NSString *message = [dictionary[@"message"] isKindOfClass:NSString.class] ? dictionary[@"message"] : nil;
        Finish(message_id, success ? dictionary : nil, success ? nil : (message ?: @"The call failed."));
    }

    /// Answers one call, once, on the next turn of the main queue.
    void Finish(int message_id, NSDictionary *result, NSString *error) {
        auto it = pending.find(message_id);
        if (it == pending.end()) return;
        void (^done)(NSDictionary *, NSString *) = it->second;
        pending.erase(it);
        dispatch_async(dispatch_get_main_queue(), ^{ done(result, error); });
    }
    void FailAll() {
        while (!pending.empty()) Finish(pending.begin()->first, nil, @"The page closed.");
    }
    IMPLEMENT_REFCOUNTING(DevToolsCalls);
};

/// The borderless window that holds one page's browser view.
class HostWindowDelegate : public CefWindowDelegate {
public:
    HostWindowDelegate(PCEFBrowser *owner, CefRefPtr<CefBrowserView> view, cef_runtime_style_t style)
        : owner_(owner), view_(view), style_(style) {}

    void OnWindowCreated(CefRefPtr<CefWindow> window) override {
        window->AddChildView(view_);
        [owner_ _hostCreated:window];
    }
    void OnWindowDestroyed(CefRefPtr<CefWindow>) override {
        view_ = nullptr;
        [owner_ _hostDestroyed];
    }
    void OnWindowActivationChanged(CefRefPtr<CefWindow>, bool active) override {
        if (active) [owner_ _hostActivated];
    }
    bool CanClose(CefRefPtr<CefWindow>) override { return [owner_ _hostCanClose]; }
    bool IsFrameless(CefRefPtr<CefWindow>) override { return true; }
    bool WithStandardWindowButtons(CefRefPtr<CefWindow>) override { return false; }
    bool CanMaximize(CefRefPtr<CefWindow>) override { return false; }
    bool CanMinimize(CefRefPtr<CefWindow>) override { return false; }
    CefRect GetInitialBounds(CefRefPtr<CefWindow>) override { return CefRect(-20000, -20000, 800, 600); }
    cef_runtime_style_t GetWindowRuntimeStyle() override { return style_; }

private:
    __weak PCEFBrowser *owner_;
    CefRefPtr<CefBrowserView> view_;
    cef_runtime_style_t style_;
    IMPLEMENT_REFCOUNTING(HostWindowDelegate);
};

CefRefPtr<CefBrowserViewDelegate> BrowserViewDelegate::GetDelegateForPopupBrowserView(
    CefRefPtr<CefBrowserView>, const CefBrowserSettings &, CefRefPtr<CefClient> client, bool) {
    for (PCEFBrowser *popup in gPendingPopups) {
        if ([popup _isPopupOfClient:client]) return new BrowserViewDelegate(popup, CEF_RUNTIME_STYLE_CHROME);
    }
    return new PopupViewDelegate();
}

bool BrowserViewDelegate::OnPopupBrowserViewCreated(CefRefPtr<CefBrowserView>, CefRefPtr<CefBrowserView> popup,
                                                    bool isDevTools) {
    PCEFBrowser *owner = owner_;
    if (!isDevTools) {
        CefRefPtr<CefBrowser> browser = popup->GetBrowser();
        // Matched by client: the popup's view delegate hears of its browser only after this call.
        CefRefPtr<CefClient> client = browser ? browser->GetHost()->GetClient() : nullptr;
        for (PCEFBrowser *taken in [gPendingPopups copy]) {
            if (![taken _isPopupOfClient:client]) continue;
            [gPendingPopups removeObject:taken];
            [taken _adoptPopupView:popup];
            return true;
        }
    }
    if (isDevTools && [owner _docksInspector]) CefWindow::CreateTopLevelWindow(new InspectorWindowDelegate(owner, popup));
    else if (isDevTools) CefWindow::CreateTopLevelWindow(new DevToolsWindowDelegate(popup));
    else CefWindow::CreateTopLevelWindow(new PopupWindowDelegate(popup));
    return true;
}

} // namespace

@implementation PCEFBrowser {
    CefRefPtr<BrowserClient> _client;
    CefRefPtr<CefBrowserView> _browserView;
    CefRefPtr<CefBrowser> _browser;
    CefRefPtr<CefWindow> _host;
    NSString *_pendingURL;
    BOOL _closed;
    double _pendingZoom;
    BOOL _pendingMute;
    /// Scripts sent to the renderer and waiting for an answer, by request number.
    NSMutableDictionary<NSNumber *, void (^)(id)> *_evaluations;
    CefRefPtr<DevToolsCalls> _devTools;
    CefRefPtr<CefRegistration> _devToolsRegistration;
    PCEFBrowserKind _kind;
    /// An extension browser's page called window.close(): its window may close.
    BOOL _closingItself;
    /// Set while Chromium is told about a key window that isn't one (setActsAsActiveWindow:).
    BOOL _pretendingKey;
    /// The docked Developer Tools: their window, its NSWindow and view.
    CefRefPtr<CefWindow> _inspector;
    CefRefPtr<CefBrowserView> _inspectorView;
    NSWindow *_inspectorHostWindow;
    BOOL _inspectorClosing;
    BOOL _inspectorReopens;
    /// Made by window.open: it may close itself, and Chromium made its view.
    BOOL _isPopup;
    int _popupID;
    int _openerID;
}

static int gNextEvaluationID = 1;
/// Well above the numbers CEF hands out itself, so a screenshot's automatic id never collides.
static int gNextDevToolsMessageID = 1000000;

- (instancetype)initWithURL:(NSString *)url profile:(PCEFProfile *)profile delegate:(id<PCEFBrowserDelegate>)delegate {
    return [self initWithURL:url profile:profile delegate:delegate kind:PCEFBrowserKindPage];
}

- (instancetype)initWithURL:(NSString *)url profile:(PCEFProfile *)profile delegate:(id<PCEFBrowserDelegate>)delegate
                       kind:(PCEFBrowserKind)kind {
    if ((self = [super init])) {
        _kind = kind;
        _profile = profile;
        _delegate = delegate;
        _address = [url copy];
        _title = @"";
        // A profile Chromium is still making can't hold a page yet; the page is made when it can.
        __weak PCEFBrowser *weakSelf = self;
        [profile whenReady:^{ [weakSelf _makeView]; }];
    }
    return self;
}

- (instancetype)initPopupWithURL:(NSString *)url profile:(PCEFProfile *)profile {
    if ((self = [super init])) {
        _kind = PCEFBrowserKindPage;
        _isPopup = YES;
        _profile = profile;
        _address = [url copy];
        _title = @"";
    }
    return self;
}

- (CefRefPtr<CefClient>)_makePopupClient:(int)popupID opener:(int)opener {
    _popupID = popupID;
    _openerID = opener;
    _client = new BrowserClient(self);
    return _client;
}
- (BOOL)_isPopupOfClient:(CefRefPtr<CefClient>)client { return _client && client.get() == _client.get(); }
- (BOOL)_isPopup:(int)popupID opener:(int)opener { return !_browser && _popupID == popupID && _openerID == opener; }

/// The popup's view gets a window like a page's, hidden until the shell attaches it.
- (void)_adoptPopupView:(CefRefPtr<CefBrowserView>)view {
    _browserView = view;
    CefWindow::CreateTopLevelWindow(new HostWindowDelegate(self, view, CEF_RUNTIME_STYLE_CHROME));
}

- (void)_makeView {
    // A popup's view is Chromium's to make.
    if (_closed || _browserView || _isPopup) return;
    _client = new BrowserClient(self);
    CefBrowserSettings settings;
    // The renderer helper reads the password and media scripts from here (OnBrowserCreated's extra_info).
    CefRefPtr<CefDictionaryValue> extra = nullptr;
    BOOL scripted = _kind == PCEFBrowserKindPage;
    if (scripted && (gPasswordScript.length || gMediaScript.length)) extra = CefDictionaryValue::Create();
    if (extra && gPasswordScript.length) {
        extra->SetString("plinth.passwords", CefFromNSString(gPasswordScript));
        extra->SetBool("plinth.passwords.test", gPasswordTestMode);
    }
    if (extra && gMediaScript.length) extra->SetString("plinth.media", CefFromNSString(gMediaScript));
    if (_kind == PCEFBrowserKindExtension) {
        extra = CefDictionaryValue::Create();
        extra->SetBool("plinth.extension", true);   // see PlinthChromiumHelper/main.mm
    }
    cef_runtime_style_t style = _kind == PCEFBrowserKindExtension ? CEF_RUNTIME_STYLE_ALLOY : CEF_RUNTIME_STYLE_CHROME;
    // `address` is what was asked for last, which may have changed while the profile was being made.
    NSString *url = _pendingURL ?: _address;
    _pendingURL = nil;
    _browserView = CefBrowserView::CreateBrowserView(_client, CefFromNSString(url), settings, extra,
                                                     _profile->_context, new BrowserViewDelegate(self, style));
    CefWindow::CreateTopLevelWindow(new HostWindowDelegate(self, _browserView, style));
}

- (void)_hostCreated:(CefRefPtr<CefWindow>)window {
    _host = window;
    id handle = (__bridge id)window->GetWindowHandle();
    NSWindow *ns = [handle isKindOfClass:NSWindow.class] ? handle : [(NSView *)handle window];
    ns.excludedFromWindowsMenu = YES;
    ns.hasShadow = NO;
    ns.identifier = _kind == PCEFBrowserKindExtension ? @"plinth.extension" : @"plinth.page";
    _hostWindow = ns;
    [self.delegate browserHostWindowReady:self];
}

- (void)_hostDestroyed {
    _host = nullptr;
    _hostWindow = nil;
}

- (void)_hostActivated { if (!_pretendingKey) [self.delegate browserDidActivate:self]; }

- (BOOL)_hostCanClose {
    // Only Plinth closes a page's window, and only through -close (which then closes the browser too).
    // An extension's popup, and a page made by window.open, may also close itself.
    return _closed || _closingItself;
}

- (void)_closesItself {
    if (_kind == PCEFBrowserKindExtension || _isPopup) _closingItself = YES;
}

- (void)_sized {
    if (_browser && _kind == PCEFBrowserKindExtension) {
        // Chrome's own limits for a toolbar popup.
        _browser->GetHost()->SetAutoResizeEnabled(true, CefSize(25, 25), CefSize(800, 600));
    }
}

- (void)_preferredSize:(NSSize)size {
    if ([self.delegate respondsToSelector:@selector(browser:preferredSizeChanged:)]) {
        [self.delegate browser:self preferredSizeChanged:size];
    }
}

- (void)setActsAsActiveWindow:(BOOL)active {
    NSWindow *ns = _hostWindow;
    // A window that really has the keyboard is active, and must not be told otherwise. (Saying again
    // that it is active does no harm, and puts it back as the one last active.)
    if (!ns || _closed || (!active && ns.isKeyWindow)) return;
    // Views learns of activation from its window's delegate; the same calls AppKit would make.
    id<NSWindowDelegate> delegate = ns.delegate;
    NSNotification *note = [NSNotification
        notificationWithName:active ? NSWindowDidBecomeKeyNotification : NSWindowDidResignKeyNotification object:ns];
    NSWindow *keyboard = NSApp.keyWindow;
    _pretendingKey = YES;
    if (active && [delegate respondsToSelector:@selector(windowDidBecomeKey:)]) [delegate windowDidBecomeKey:note];
    if (!active && [delegate respondsToSelector:@selector(windowDidResignKey:)]) [delegate windowDidResignKey:note];
    _pretendingKey = NO;
    // The keyboard stays where it was.
    if (keyboard && NSApp.keyWindow != keyboard) [keyboard makeKeyWindow];
}

- (NSWindow *)inspectorWindow { return _inspectorClosing ? nil : _inspectorHostWindow; }

- (BOOL)_docksInspector {
    return _kind == PCEFBrowserKindPage && !_closed && [self.delegate respondsToSelector:@selector(browserInspectorChanged:)];
}

- (void)_inspectorCreated:(CefRefPtr<CefWindow>)window view:(CefRefPtr<CefBrowserView>)view {
    _inspector = window;
    _inspectorView = view;
    _inspectorClosing = NO;
    id handle = (__bridge id)window->GetWindowHandle();
    NSWindow *ns = [handle isKindOfClass:NSWindow.class] ? handle : [(NSView *)handle window];
    ns.excludedFromWindowsMenu = YES;
    ns.hasShadow = NO;
    ns.identifier = @"plinth.devtools.panel";
    _inspectorHostWindow = ns;
    [self _inspectorChanged];
}

- (void)_inspectorDestroyed:(CefRefPtr<CefWindow>)window {
    // An older one finishing to close must not take the one opened since.
    if (!_inspector || !_inspector->IsSame(window)) return;
    _inspector = nullptr;
    _inspectorView = nullptr;
    _inspectorHostWindow = nil;
    _inspectorClosing = NO;
    [self _inspectorChanged];
    if (!_inspectorReopens) return;
    _inspectorReopens = NO;
    // Chromium still counts the old ones until this turn is over.
    dispatch_async(dispatch_get_main_queue(), ^{ [self openInspector]; });
}

- (void)openInspector {
    if (_closed) return;
    if (_inspectorClosing) _inspectorReopens = YES;
    else [self executeChromeCommand:@"IDC_DEV_TOOLS"];
}

/// On the next turn: CEF may be in the middle of making or closing the window.
- (void)_inspectorChanged {
    dispatch_async(dispatch_get_main_queue(), ^{
        id<PCEFBrowserDelegate> delegate = self.delegate;
        if ([delegate respondsToSelector:@selector(browserInspectorChanged:)]) [delegate browserInspectorChanged:self];
    });
}

- (void)attachInspectorTo:(NSWindow *)parent frame:(NSRect)frame {
    NSWindow *ns = _inspectorHostWindow;
    if (!_inspector || !ns) return;
    if (!parent || _inspectorClosing) {
        if (ns.parentWindow) [ns.parentWindow removeChildWindow:ns];
        _inspector->Hide();
        return;
    }
    if (ns.parentWindow && ns.parentWindow != parent) [ns.parentWindow removeChildWindow:ns];
    _inspector->SetBounds(CefRectFromScreenRect(frame));
    if (!_inspector->IsVisible()) _inspector->Show();
    if (ns.parentWindow != parent) [parent addChildWindow:ns ordered:NSWindowAbove];
}

- (void)focusInspector {
    if (!self.inspectorWindow) return;
    [_inspectorHostWindow makeKeyWindow];
    if (_inspectorView) _inspectorView->RequestFocus();
}

- (void)closeInspector {
    _inspectorReopens = NO;
    if (!_inspector || _inspectorClosing) return;
    // Out of sight at once; Chromium takes its time closing it.
    [self attachInspectorTo:nil frame:NSZeroRect];
    _inspectorClosing = YES;
    if (_browser) _browser->GetHost()->CloseDevTools();
    else _inspector->Close();
    [self _inspectorChanged];
}

- (void)attachTo:(NSWindow *)parent frame:(NSRect)frame cornerRadius:(CGFloat)cornerRadius {
    if (!parent) [self attachInspectorTo:nil frame:NSZeroRect];
    if (!_host || !_hostWindow) return;
    NSWindow *ns = _hostWindow;
    if (!parent) {
        if (ns.parentWindow) [ns.parentWindow removeChildWindow:ns];
        // Hide through Views so Chromium knows the page is hidden (it throttles hidden pages).
        _host->Hide();
        return;
    }
    if (ns.parentWindow && ns.parentWindow != parent) [ns.parentWindow removeChildWindow:ns];
    // Corners are rounded by the shell drawing over them: clipping Chromium's own layers here stops
    // the page repainting when it is resized.
    (void)cornerRadius;
    _host->SetBounds(CefRectFromScreenRect(frame));
    if (!_host->IsVisible()) _host->Show();
    if (ns.parentWindow != parent) [parent addChildWindow:ns ordered:NSWindowAbove];
}

- (void)focus {
    if (_browserView) _browserView->RequestFocus();
}

- (CefRefPtr<CefBrowserView>)_view { return _browserView; }

- (void)_created:(CefRefPtr<CefBrowser>)browser {
    _browser = browser;
    if (_closed) {   // closed before Chromium had made it
        browser->GetHost()->CloseBrowser(true);
        return;
    }
    if (_pendingURL) {
        browser->GetMainFrame()->LoadURL(CefFromNSString(_pendingURL));
        _pendingURL = nil;
    }
    if (_pendingZoom != 0) browser->GetHost()->SetZoomLevel(_pendingZoom);
    if (_pendingMute) browser->GetHost()->SetAudioMuted(true);
    [self _sized];
}

- (void)_destroyed {
    [self _failEvaluations];
    [self _endDevToolsCalls];
    _browser = nullptr;
    _client = nullptr;
    if (_inspector) {
        [self attachInspectorTo:nil frame:NSZeroRect];
        _inspector->Close();
    }
    if (_isPopup) _closingItself = YES;
    if (_host) _host->Close();
    _browserView = nullptr;
    [self.delegate browserDidClose:self];
    PCEFBrowser *keep = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [gClosing removeObject:keep]; });
}

- (BOOL)isCreated { return _browser != nullptr; }

- (void)loadURL:(NSString *)url {
    self.address = url;
    if (_browser) _browser->GetMainFrame()->LoadURL(CefFromNSString(url));
    else _pendingURL = [url copy];
}

- (void)goBack { if (_browser) _browser->GoBack(); }
- (void)goForward { if (_browser) _browser->GoForward(); }
- (void)reload { if (_browser) _browser->Reload(); }
- (void)stopLoading { if (_browser) _browser->StopLoad(); }

- (double)defaultZoomLevel { return _browser ? _browser->GetHost()->GetDefaultZoomLevel() : 0; }
- (double)zoomLevel { return _browser ? _browser->GetHost()->GetZoomLevel() : _pendingZoom; }
- (void)setZoomLevel:(double)zoomLevel {
    _pendingZoom = zoomLevel;
    if (_browser) _browser->GetHost()->SetZoomLevel(zoomLevel);
}

- (BOOL)isAudioMuted { return _browser ? _browser->GetHost()->IsAudioMuted() : _pendingMute; }
- (void)setAudioMuted:(BOOL)audioMuted {
    _pendingMute = audioMuted;
    if (_browser) _browser->GetHost()->SetAudioMuted(audioMuted);
}

- (void)find:(NSString *)text forward:(BOOL)forward {
    if (_browser && text.length) _browser->GetHost()->Find(CefFromNSString(text), forward, false, true);
}
- (void)stopFinding { if (_browser) _browser->GetHost()->StopFinding(true); }

- (BOOL)executeChromeCommand:(NSString *)name {
    if (!_browser) return NO;
    int commandID = cef_id_for_command_id_name(name.UTF8String);
    if (commandID <= 0 || !_browser->GetHost()->CanExecuteChromeCommand(commandID)) return NO;
    _browser->GetHost()->ExecuteChromeCommand(commandID, CEF_WOD_CURRENT_TAB);
    return YES;
}

- (void)executeJavaScript:(NSString *)script {
    if (_browser) _browser->GetMainFrame()->ExecuteJavaScript(CefFromNSString(script), "", 0);
}

- (void)evaluateJavaScript:(NSString *)expression completion:(void (^)(id))completion {
    void (^done)(id) = [completion copy];
    if (!_browser || _closed) {
        dispatch_async(dispatch_get_main_queue(), ^{ done(nil); });
        return;
    }
    int requestID = gNextEvaluationID++;
    if (!_evaluations) _evaluations = [NSMutableDictionary dictionary];
    _evaluations[@(requestID)] = done;
    CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create(kEvalMessage);
    message->GetArgumentList()->SetInt(0, requestID);
    message->GetArgumentList()->SetString(1, CefFromNSString(expression));
    _browser->GetMainFrame()->SendProcessMessage(PID_RENDERER, message);
    // The renderer can go away mid-navigation without answering.
    __weak PCEFBrowser *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kEvalTimeout), dispatch_get_main_queue(), ^{
        [weakSelf _evaluationFinished:requestID value:nil];
    });
}

- (void)_evaluationFinished:(int)requestID value:(id)value {
    void (^done)(id) = _evaluations[@(requestID)];
    if (!done) return;
    [_evaluations removeObjectForKey:@(requestID)];
    done(value);
}

- (void)_failEvaluations {
    NSDictionary<NSNumber *, void (^)(id)> *pending = [_evaluations copy];
    [_evaluations removeAllObjects];
    for (NSNumber *key in pending) pending[key](nil);
}

- (void)fillPasswordInFrame:(NSString *)frameID token:(NSInteger)token username:(NSString *)username
                   password:(NSString *)password {
    if (!_browser || _closed) return;
    CefRefPtr<CefFrame> frame = _browser->GetFrameByIdentifier(CefFromNSString(frameID));
    if (!frame) return;
    CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create(kPasswordFillMessage);
    CefRefPtr<CefListValue> args = message->GetArgumentList();
    args->SetInt(0, (int)token);
    args->SetString(1, CefFromNSString(username));
    args->SetString(2, CefFromNSString(password));
    frame->SendProcessMessage(PID_RENDERER, message);
}

- (void)sendScrollAt:(NSPoint)point deltaX:(CGFloat)deltaX deltaY:(CGFloat)deltaY {
    if (!_browser || _closed) return;
    CefMouseEvent event;
    event.x = (int)point.x;
    event.y = (int)point.y;
    event.modifiers = 0;
    _browser->GetHost()->SendMouseWheelEvent(event, (int)deltaX, (int)deltaY);
}

- (void)readPlainText:(void (^)(NSString *))completion {
    __block void (^done)(NSString *) = [completion copy];
    if (!_browser || _closed) {
        dispatch_async(dispatch_get_main_queue(), ^{ done(nil); });
        return;
    }
    void (^once)(NSString *) = ^(NSString *text) {
        if (!done) return;
        void (^call)(NSString *) = done;
        done = nil;
        call(text);
    };
    _browser->GetMainFrame()->GetText(new TextVisitor(once));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kEvalTimeout), dispatch_get_main_queue(), ^{ once(nil); });
}

- (void)callDevToolsMethod:(NSString *)method params:(NSDictionary *)params timeout:(NSTimeInterval)timeout
                completion:(void (^)(NSDictionary *, NSString *))completion {
    void (^done)(NSDictionary *, NSString *) = [completion copy];
    CefRefPtr<CefDictionaryValue> arguments = nullptr;
    if (params && [NSJSONSerialization isValidJSONObject:params]) {
        NSData *json = [NSJSONSerialization dataWithJSONObject:params options:0 error:nil];
        CefRefPtr<CefValue> value = json ? CefParseJSON(json.bytes, json.length, JSON_PARSER_RFC) : nullptr;
        if (value && value->GetType() == VTYPE_DICTIONARY) arguments = value->GetDictionary();
    }
    if (!_browser || _closed || (params && !arguments)) {
        dispatch_async(dispatch_get_main_queue(), ^{ done(nil, @"The page isn't ready."); });
        return;
    }
    [self _observeDevTools];
    int messageID = gNextDevToolsMessageID++;
    CefRefPtr<DevToolsCalls> calls = _devTools;
    calls->pending[messageID] = done;
    if (_browser->GetHost()->ExecuteDevToolsMethod(messageID, CefFromNSString(method), arguments) == 0) {
        calls->Finish(messageID, nil, @"The call was refused.");
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        calls->Finish(messageID, nil, @"No answer in time.");
    });
}

- (void)_observeDevTools {
    if (_devTools || !_browser) return;
    _devTools = new DevToolsCalls();
    _devTools->events = _devToolsEventHandler;
    _devToolsRegistration = _browser->GetHost()->AddDevToolsMessageObserver(_devTools);
}

- (void)setDevToolsEventHandler:(void (^)(NSString *, NSDictionary *))handler {
    _devToolsEventHandler = [handler copy];
    if (_devTools) _devTools->events = _devToolsEventHandler;
}

- (void)_endDevToolsCalls {
    CefRefPtr<DevToolsCalls> calls = _devTools;
    _devToolsRegistration = nullptr;
    _devTools = nullptr;
    if (calls) calls->FailAll();
}

- (NSColor *)canvasColor {
    if (!_browserView) return nil;
    cef_color_t c = _browserView->GetBackgroundColor();
    return [NSColor colorWithSRGBRed:CefColorGetR(c) / 255.0 green:CefColorGetG(c) / 255.0 blue:CefColorGetB(c) / 255.0
                               alpha:CefColorGetA(c) / 255.0];
}

- (void)captureSnapshot:(void (^)(NSData *))completion {
    __block void (^done)(NSData *) = [completion copy];
    if (!_browser || _closed) {
        dispatch_async(dispatch_get_main_queue(), ^{ done(nil); });
        return;
    }
    void (^once)(NSData *) = ^(NSData *json) {
        if (!done) return;
        void (^call)(NSData *) = done;
        done = nil;
        NSData *image = nil;
        if (json) {
            NSDictionary *result = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
            NSString *base64 = [result isKindOfClass:[NSDictionary class]] ? result[@"data"] : nil;
            if ([base64 isKindOfClass:[NSString class]]) image = [[NSData alloc] initWithBase64EncodedString:base64 options:0];
        }
        call(image);
    };
    CefRefPtr<DevToolsResultObserver> observer = new DevToolsResultObserver(once);
    CefRefPtr<CefBrowserHost> host = _browser->GetHost();
    observer->registration = host->AddDevToolsMessageObserver(observer);
    CefRefPtr<CefDictionaryValue> params = CefDictionaryValue::Create();
    params->SetString("format", "jpeg");
    params->SetInt("quality", 70);
    observer->messageID = host->ExecuteDevToolsMethod(0, "Page.captureScreenshot", params);
    if (observer->messageID == 0) { once(nil); return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kEvalTimeout), dispatch_get_main_queue(), ^{
        observer->registration = nullptr;
        once(nil);
    });
}

- (void)close {
    if (_closed) return;
    _closed = YES;
    PLog([NSString stringWithFormat:@"close browser created=%d host=%d", _browser != nullptr, _host != nullptr]);
    // An extension browser's window asks its owner before it closes, so the owner must outlive the
    // shell letting go. (Chromium closes a page's window without asking.)
    if (_kind == PCEFBrowserKindExtension) {
        if (!gClosing) gClosing = [NSMutableSet set];
        [gClosing addObject:self];
    }
    if (_browser) {
        [self closeInspector];
        _browser->GetHost()->CloseBrowser(true);
    } else {
        // Chromium never started it: closing its window is enough.
        _client = nullptr;
        if (_host) _host->Close();
        _browserView = nullptr;
        [self.delegate browserDidClose:self];
    }
}

@end

