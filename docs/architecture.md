# Architecture

## Engine: Swift/AppKit + CEF (Chrome style)

Chosen over Electron (would mean rewriting Plinth's UI and logic in JavaScript) and a full Chromium
fork (100 GB checkouts, hours-long builds, a rebase every four weeks). The deciding need was Chrome
extensions, which CEF supports only in **Chrome style**. If CEF ever blocks something, the next step
is building CEF from source with patches — effectively a fork — without throwing away this app.

| | CEF (this app) | Electron | Chromium fork |
| --- | --- | --- | --- |
| Shared Plinth logic | Reused as is (Swift package) | Rewritten in JS | Rewritten in C++ or bridged |
| Chrome extensions | Chrome's own extension system (Chrome style) | Partial `chrome.*` support | Full |
| Signing / notarization | Sign the framework, 5 helper apps, then the app; hardened runtime needs `allow-jit` and `allow-unsigned-executable-memory` for the renderer | electron-builder does it | Same as Chrome |
| Auto-update | Sparkle, like the Mac app | electron-updater | Your own updater (Omaha/Sparkle) |
| Build | Minutes; CEF is a prebuilt download | Minutes | Hours, ~100 GB |

## How a page is shown

CEF has two hard limits on macOS that shape everything:

1. A browser hosted in our own `NSView` (`CefWindowInfo.parent_view`) is always **Alloy** style, and
   Alloy doesn't run Chrome extensions. Chrome style needs CEF's Views framework (`CefWindow` +
   `CefBrowserView`).
2. A Chrome-style `CefWindow` can hold **one** Chrome-style `CefBrowserView`, ever ("Cannot add
   multiple Chrome style BrowserViews"), so tabs can't be swapped inside one CEF window.

So each Plinth page is a Chrome-style browser in its **own frameless CEF window**
(`PCEFBrowser.hostWindow`), clipped to rounded corners and attached as a child window *above* Plinth's
own `NSWindow`, over the space the chrome leaves for it. Plinth's window draws the surface and the dock
or sidebar; pages sit on top, so they get clicks and keys directly. (A first version put pages *below*
a transparent hole in Plinth's window; macOS doesn't pass clicks through to them, so that was dropped.)

What has to float over the page — the command bar, shelf, downloads tray, find bar and the collapsed
sidebar's hover flyout — lives in a clear `OverlayWindow`, the topmost child, which ignores the mouse
whenever nothing is showing in it. It starts below the title strip so the traffic lights stay usable.
Switching pages attaches a different child window; split view attaches two.

Visibility goes through Views (`CefWindow::Show/Hide`) so Chromium knows when a page is hidden.

## Shared logic

`BrowserStore`, `BarLayoutEngine`, `BottomBarView`, the panels, fading, groups, pins and pin folders,
search and suggestions all come from the public Plinth package. `ActionRouter` is a line-for-line port
of the Mac app's `AppController.handle(_:in:)`; the dock and the sidebar both send `BarAction`s
through it, so the two layouts can't drift apart. `PlinthSidebar` builds its model from the same
`BarInput` the bar's layout engine takes, and its tests check it agrees with the engine on current
pages, pin order and ⌘-number shortcuts.

## The sidebar

Plinth's own design rather than a tab list: pins stand on a raised slab at the top (the plinth), each
website is a quiet card with its pages listed by name under a thin guide line, the current page gets
the accent, pages about to fade go faint behind the bar's dashed outline, and the whole column folds
to a 60-point rail of icons. Group chips filter it like the bar's group focus.

## Extensions

Chromium's toolbar is hidden, so Plinth draws its own: pinned buttons with badges and a puzzle-piece
menu, along the top in the dock layout and under the address (or in the rail) in the sidebar. Chrome's
own toolbar actions can't be driven: CEF's page browsers are Chromium "popup" windows, for which
`chrome.action.openPopup` answers "Browser window has no toolbar" (even with a Chrome toolbar type
set), and a shortcut assigned to `_execute_action` does nothing. So Plinth runs each click itself
(`Extensions.swift`):

- **Popups** open under the button in an *extension browser* (`PCEFBrowserKindExtension`): an Alloy-style
  browser, which has the extension APIs but isn't a tab or window to them. Before it opens, the page's
  window is told it is active (`setActsAsActiveWindow:`), so `tabs.query({active, currentWindow})` and
  `lastFocusedWindow` find the page. It sizes itself to its content, closes on `window.close()`, a click
  outside or Esc, and its renderer makes `tabs.getCurrent` answer as under Chrome's popup.
- **Buttons without a popup** fire `action.onClicked`: Plinth wakes the service worker and dispatches the
  event there, over the DevTools protocol of one of its own hidden pages. No debugging port is opened.
- **Badges, titles, greyed buttons and popup changes** are read once a second from a hidden page
  (`manifest.json`, so none of its code runs) of each pinned extension, because only an extension may read
  its own `chrome.action`. The hidden pages close after five minutes in the background, which lets
  Chromium install waiting updates.
- **The list, turning on and off** come from `chrome.developerPrivate` and `chrome.management` in a
  chrome://extensions page opened out of sight for a few seconds. Removing asks in Plinth, then the
  extension removes itself. At launch, until Chromium answers, the list is read from the profile
  (`Secure Preferences` and each `manifest.json`).
- **Pins** are per Chromium profile (`Plinth Extensions.json` in the profile folder). A newly installed
  extension is pinned. Private windows show no extensions.

Installing from the Chrome Web Store uses Chromium's own permission prompt, shown on the page. Content
scripts, extension pages and extension items in the page's right-click menu are Chromium's. Browsers
Chromium opens by itself (session restore, `chrome.tabs.create`) go through CEF's default client,
which closes them and opens their address as a Plinth page.

## Profile and session

Lintel's state lives in `~/Library/Application Support/Lintel/state.json` (the shared store's
format); Chromium's profile is in `…/Chromium`. Chromium's own `Sessions` folder is cleared at launch
so it never reopens its windows behind Plinth's. Private windows get an in-memory CEF request context
each, dropped when the window closes.

Spaces ([spaces.md](spaces.md)) add more profiles: each is a CEF request context with its own folder,
`Chromium/Profile-<id>`, beside `Default`. Chromium makes a new profile asynchronously, so a page asked
for before then is made once it's ready. Every profile's cookies are flushed on quit, and a deleted
profile's folder goes at the next launch.

## Bookmarks, history, import, passwords and iCloud

Bookmarks (`BookmarkStore`, ⌘D card, ⌥⌘B panel, command-bar results) and the history panel (⌘Y) are the
shared Plinth pieces, drawn in the overlay like the other panels. Import (`PlinthBrowserImport`, ported
from the Plinth package's `PlinthImport`, which isn't in `PlinthCore`) reads Safari, the Chromium family
(Chrome, Edge, Brave, Arc, Vivaldi, Opera, Chromium; every profile) and the Firefox family (Firefox, Zen;
the profile last used), and password CSVs from any of them, Apple Passwords, 1Password or Bitwarden.

Arc has an import of its own. `ArcImport.read` gives its sidebar (spaces, favourites, pinned and open
tabs, folders), profiles, extensions and search engine. `ArcSidebarImport` walks that and places it
through the `ArcDestination` protocol (`ArcDestination.swift`); today's implementation puts everything on
the one bar. Saved passwords (on by default) and, optionally, cookies are decrypted with Arc's Keychain key,
asked for once per import (`RememberingSafeStorage`). Passwords go to the vault of the profile each Arc
profile became (`PasswordImporting`, shared with Settings ▸ Passwords); cookies are stored through CEF.

Passwords are Plinth's own (`PlinthPasswords`, Keychain service `io.github.emadabdelhamied.lintel.passwords`);
Chromium's password manager is switched off. The Mac's page script is adapted in
`ChromiumPasswordScript`: the renderer helper runs it in each http(s) frame when the frame's script
context is created, gives it a private `post` (a V8 function that sends a process message) and keeps the
fill function it returns, so neither is reachable from the page. Unlike WebKit's content world, the script
shares the page's DOM and built-ins. Scripted popups (sign-in windows) don't get it.

iCloud sync is `PlinthSync` on the Mac app's container, gated by `SyncGate`: see
[icloud-sync.md](icloud-sync.md).

## Known gaps

- **Extensions that only look for "normal" windows don't see Plinth's pages**, which are "popup"
  windows to Chromium (CEF offers no other kind for a hosted view). Dark Reader's popup says the page is
  protected, so its per-site switches don't work; its on/off switch and darkening do.
- **A toolbar click doesn't grant `activeTab`.** Extensions with no access to sites of their own can't
  read or change the page from their popup or `onClicked`.
- **Toolbar icons are the manifest's**: icons changed at run time (`action.setIcon`) can't be read.
  A blocker's per-page blocked count isn't shown (Chromium keeps it to its own toolbar). Extension
  keyboard shortcuts for the toolbar button, `action.openPopup`, items extensions add to the button's
  menu, the side panel and the omnibox keyword aren't supported.
- **The Web Store shows "Switch to Chrome"** above its pages (the browser doesn't claim to be Google
  Chrome); "Add to Chrome" works.
- **Quit doesn't end Chromium cleanly.** `CefQuitMessageLoop` doesn't return from the run loop with
  the Chrome bootstrap; Plinth flushes cookies, stops AppKit's loop and skips `CefShutdown` (which
  crashes in that state). Chromium may treat the next launch as after a crash.
- **Background pages restored from the last session load only when first shown.**
- **Card autofill suggestions don't appear on the Touch Bar.** Chromium's card popup looks up the Touch Bar
  through the Chrome browser window's native widget, which CEF's windows don't have, and crashed. PlinthCEF
  (`GuardCardTouchBar`) answers nil for every window but Chromium's own, so the popup works without it.
- Downloads are Plinth's own (saved to the Downloads folder or the one in Settings, or where a save
  panel says when "Ask where to save" is on; shown in the dock's downloads button, the sidebar and the
  shared downloads tray); Chromium's download bubble is off. Risky file types are never opened
  automatically, but the shared downloads tray has no warning row for them yet.
- **Chromium reads the default page zoom (`partition.default_zoom_level`) only at startup.** After a
  change, the pool sets the new level itself on open pages, and on later ones as they finish loading, so
  they may jump once. A site you zoomed to exactly the old default follows too.
- **Global Privacy Control's `navigator.globalPrivacyControl` follows the switch only in renderers
  started after a change** (the `Sec-GPC` header follows it at once). `profile.block_third_party_cookies`
  no longer exists in Chromium 158; `profile.cookie_controls_mode` is used instead.
- **No H.264 or AAC in the engine.** CEF's published builds leave out the patent-licensed codecs, so
  `<video>`, Media Source and WebCodecs all refuse them. Plinth hands those videos to macOS: the media script
  (NativeVideo/NativeVideoScript.swift, run by the renderer helper in the main frame) reports each video that
  fails with "format not supported", with its file and its place on screen, every frame while it moves (ten times a second once it holds still, and only when it comes near or goes far while
  off screen). Where the page lists several files, the smallest that fills the video's box is played. For a
  video the page streams in itself (Media Source), the file comes from the page's API responses (X lists every
  variant, including inside the JSON string of ad and website cards), matched by media id or poster image, or
  else from the HLS playlist the site's player asked for, which macOS plays too. NativeVideoController draws it with AVFoundation in a borderless child window of
  the page's window, cut to the visible part with the page's rounded corners (the viewport, and any box around
  the video that hides what overflows it, like the strip X lays a post's videos out in), with macOS's floating controls;
  it autoplays muted where the site does (X), pauses off screen and hands scrolling back to the page. Players are
  made only for videos on screen or within half a screen of it, and only two paused off-screen ones are kept. A
  streamed video with no match and more than one unclaimed playlist still doesn't play. Compiling CEF with `proprietary_codecs` would make
  all of this unnecessary.
- **Content blocking is uBlock Origin Lite**, not the Mac app's own blocker. `Scripts/fetch-ublock.sh` downloads
  it (with a key added to its manifest, so its id stays the same) and `bundle.sh` puts it in the app, which
  loads it as an unpacked extension in every profile (BuiltInBlocker.swift). Chromium reads `--load-extension`
  only at launch, so turning the switch on in a run that started with it off takes effect at the next launch.
  A bare `swift build` has no blocker.
- **Sound is seen only from `<video>` and `<audio>`.** CEF doesn't pass on Chromium's audible state (its audio
  handler would take the sound from the speakers), so a script in each frame reports it (PageSound.swift).
  Sound made only with Web Audio doesn't show the speaker. Muting is Chromium's own and covers all of it.
- **Automatic picture in picture** asks over the page's DevTools session, which can claim a user gesture
  (AutoPictureInPicture.swift). Videos macOS plays for this build (NativeVideo/) don't float.
- **Developer Tools are docked beside their page, in a window of their own.** Chromium can't dock them into a
  CEF page, so PlinthCEF puts them in a second frameless child window (`InspectorWindowDelegate`), and the shell
  takes its room from the right of the page and draws the header and the edge that resizes it
  (InspectorPanel.swift, `ContentGeometry.inspectorFrames`). CEF would give them the page's own client, so the
  page took DevTools' address for its own and closing DevTools dropped the page: PlinthCEF gives them their own
  (`DevToolsClient`, `OnBeforeDevToolsPopup`). Those of a mini window or a peek still get a separate window.
  A page with them open doesn't sleep.
- Not ported yet from the Mac app: drag-and-drop between windows.
- Shelf snapshots come from Chromium's DevTools screenshot (`Page.captureScreenshot`), which can't
  picture a hidden page, so the page on screen is pictured shortly after it's shown or finishes loading
  (Snapshots.swift). A page that was never on screen has no snapshot.
- **No Chromium sandbox** (`no_sandbox`). Releases (`Scripts/release.sh`) are Developer ID signed with the
  hardened runtime, notarized, and update with Sparkle from this repo's releases (Emadabdelhamied/Plinth-Chromium), one feed per processor.
- On-device AI (Foundation Models, as on the Mac) drives semantic history and the resume card's summary.
  Semantic history needs only NaturalLanguage's sentence embedder, so it also works where Apple's model can't
  run (Intel Macs, or Apple Intelligence off). There, Ask and the summaries use a model server that speaks
  the OpenAI chat API (`LocalModel/`, Settings → On-device AI). By default only a server on this Mac is used
  (Ollama, llama.cpp's server, LM Studio), so page text never leaves it. A service outside this Mac needs the
  person to allow it, an https address and an API key (kept in the Keychain), and nothing is sent to it until
  all three are there. Ask then sends the page's text there, and the settings page says so. Resume card
  summaries go there only if the person allows that too, since they are made without being asked.
  Page text comes from the shared reader script, evaluated in the page's main frame by Plinth's renderer
  helper (`-[PCEFBrowser evaluateJavaScript:completion:]`, a process message to `PlinthChromiumHelper`),
  with Chromium's plain text as a fallback. Unlike WebKit's isolated content world, it runs in the page's
  own JavaScript world, so a page that rewrites built-ins can affect what is read.
- Peek (⇧-click a link) arrives from Chromium as a "new window" disposition with a user gesture. The card is a
  child window above the pages (backdrop and the shared `PeekCardView`), the previewed page is its own
  `PCEFBrowser` placed over the card's body, and the overlay rounds its corners. Open as Page hands the same
  browser to the pool. The backdrop leaves the title strip clear, so the traffic lights stay usable.
- Scripted popups (`window.open`, blank windows the page fills in, sign-in windows) show as a card over the
  page area (`Popups/`), with the same window stacking as Peek. The popup is the very browser Chromium makes, so
  its opener, `postMessage` and `window.close()` work: `OnBeforePopup` hands the shell a `PCEFBrowser` for it
  (`-browser:takePopup:`), which gets a page's kind of window once Chromium has made its view. Open as Page and
  Open in Split View give that same browser to the pool. A popup belongs to its page and closes with it; a popup
  of a popup stacks on top. The size and position a page asks for are ignored. Popups of anything else (a peek,
  a mini window, an extension) still get a window of their own, which is kept out of full screen. Those still
  open at quit are not closed by the shell, so Chromium keeps the app running until they are.
- The welcome guide is this build's own (Welcome/), shown on a new profile's first launch as a child window
  of the browser window, above its overlay.
- The resume card floats in a small child window of its own, above the pages and below the overlay, so its
  × button gets clicks while the rest of the page still does.
- Chromium's own "Delete browsing data" (the remover behind chrome://settings) can stop the whole browser on a
  check inside Chromium when driven from a hidden page, so "Clear browsing data" doesn't use it. Cookies and the
  HTTP cache go through CEF at once; history, site data and the cache folders go at the next launch
  (`ChromiumCleanup`), before Chromium opens them. Site data and cache are cleared whole, whatever the range.
- Chromium only writes preferences some seconds after a change, and quitting here skips `CefShutdown`, so Site
  Settings keeps its own record (`site-settings.json`) and applies it to every profile at each launch.
