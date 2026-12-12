# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

This repo is **Lintel**, a fork of Plinth Chromium (`github.com/brandonzalcman/Plinth-Chromium`) that also runs on Intel Macs. Its own name, icon (`LintelMark` in `Brand.swift`) and identifiers (bundle ID `io.github.emadabdelhamied.lintel`, Keychain services under it, iCloud container `iCloud.io.github.emadabdelhamied.Lintel`) replace Plinth's; user-facing text says Lintel, and comments and module names still say Plinth where they mean the upstream code. Plinth Chromium is the Plinth browser (a Swift package, `github.com/brandonzalcman/Plinth`) running on Chromium through CEF, with AppKit for the UI. Behaviour shared with Plinth (naming, pins, folders, groups, fading, the shelf, sync, the AI features) lives in that package, so changes to it belong there, not here. Read its source in `.build/checkouts/Plinth`. `Package.swift` pins it to a branch, and `Package.resolved` records the commit.

## Commands

You need macOS 26 and Xcode 26 (Swift 6.2). If `swift` can't find the SDK, prefix commands with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

```bash
Scripts/fetch-cef.sh          # once: CEF (~140 MB) into Vendor/cef. Build and test both need it (the CEFWrapper target compiles from it)
swift build
swift test                    # every test target; no network, no running browser
swift test --filter SpaceSwipeTests      # one suite (a regex over Target.Suite/test())
swift test --filter PlinthSidebarTests   # one test target
Scripts/bundle.sh             # build/Lintel.app, debug, ad hoc signed (no iCloud, no updates); fetches uBlock Origin Lite into Vendor/ublock once
```

`fetch-cef.sh` picks the CEF build for this Mac's processor (`CEF_ARCH=arm64|x86_64` to override) and replaces `Vendor/cef` when the version or processor changes. `ARCH=arm64|x86_64 Scripts/bundle.sh` (and `release.sh`) cross-builds for the other processor; Intel releases get their own DMG name and `appcast-intel.xml` feed. There is no linter or formatter. CI (`.github/workflows/ci.yml`) runs `swift build`, `swift test` and `Scripts/bundle.sh`. Pushing a `v*.*.*` tag runs `.github/workflows/release.yml`, which runs `release.sh` for both processors with the signing certificate, notarization login and Sparkle key from Actions secrets, and publishes the release (README, "Releasing").

The bare `.build/debug/PlinthChromium` binary can't run on its own: it needs the CEF framework and the five helper apps that `bundle.sh` assembles. Always run the bundled app on a throwaway profile:

```bash
PLINTH_STORAGE=/tmp/lintel-dev "build/Lintel.app/Contents/MacOS/Lintel"
```

Chromium allows one running copy per profile, so give each run its own `PLINTH_STORAGE` folder. The README's "Development switches" table lists the `PLINTH_*` variables. Some useful ones it leaves out: `PLINTH_BACKGROUND=1` keeps a scripted run from taking focus, `PLINTH_AI=fake` stubs the AI, `PLINTH_GROUPS_QUICK=1` makes group suggestions appear without days of use, and `PLINTH_DOWNLOADS=<dir>` sets the downloads folder.

### Scripted checks

`PLINTH_STEPS="wait 3; open https://example.com; state; quit"` drives the running app without clicks and prints `[steps] …` lines to stdout. This is how to check a change in the real app. The commands are listed in the doc comment at the top of `Sources/PlinthChromiumApp/DebugSteps.swift`. Each area has its own `Debug*Steps.swift` (extensions, features, groups, search, welcome/peek, spaces, level-up). When you add a feature, add its steps there and update that list. `swift Scripts/dev/shoot.swift <pid> <out.png>` takes a screenshot of only that app's windows.

## Architecture

### Targets

- **`CEFWrapper`**: CEF's `libcef_dll_wrapper`, compiled from `Vendor/cef`.
- **`PlinthCEF`** (Objective-C++, ARC): the only code that talks to CEF. `include/PlinthCEF.h` is plain Objective-C (`PCEFRuntime`, `PCEFBrowser`, `PCEFProfile`…). Keep CEF and C++ types out of Swift. When Swift needs something new from CEF, add a small Objective-C method to that header.
- **`PlinthChromiumHelper`**: a single executable, which `bundle.sh` copies into five `… Helper (GPU/Renderer/Plugin/Alerts).app` bundles. In renderer processes it also does Plinth's page-side work: it answers `plinth.eval` messages (`-[PCEFBrowser evaluateJavaScript:completion:]`), injects the password script and the native-video media script, and sets Global Privacy Control. Its scripts run in the page's own JavaScript world, not an isolated one.
- **Pure logic, unit-tested, no AppKit**: `PlinthSidebar` (the sidebar model, built from the same `BarInput` as the shared `BarLayoutEngine`), `PlinthExtensions` (installed extensions, pins, popup placement), `PlinthBrowserImport` (Safari, Chromium-family, Firefox-family and Arc import, ported from Plinth's `PlinthImport`).
- **`PlinthChromiumApp`**: the app shell. **`PlinthChromium`** is just `main.swift` plus Sparkle, which starts only when the bundle carries a Sparkle key, so local builds never check for updates.

### How the shell works

`ChromiumApp` is the Chromium counterpart of the Mac app's `AppController`. It owns the shared `BrowserStore`, the `PagePool` (one `PCEFBrowser` per `PageID`, the counterpart of the Mac app's `WebViewPool`), a `BrowserWindowController` per window, and the feature controllers. The store decides and the pool carries it out. `ActionRouter` is a line-for-line port of the Mac app's `AppController.handle(_:in:)`. The dock and the sidebar both send `BarAction`s through it, so keep it in step with upstream rather than special-casing one layout.

### Windows

Two CEF limits on macOS shape the windows. A browser hosted in our own `NSView` is always Alloy style, and Alloy doesn't run Chrome extensions. And a Chrome-style `CefWindow` can hold only one browser view. So **each page is its own frameless Chrome-style CEF window**, attached as a child window *above* Plinth's `NSWindow`. Split view attaches two. Anything that floats over a page has to be a child window too, not an `NSView`:

- the `OverlayWindow`, which holds the command bar, shelf, downloads, find and the sidebar flyout, and ignores the mouse when empty;
- the peek card, the resume card and the welcome guide;
- native video for H.264/AAC, which CEF's builds can't decode; `NativeVideo/` plays it with AVFoundation in a child window.

Visibility goes through CEF Views (`Show`/`Hide`) so Chromium knows when a page is hidden.

### Extensions

Chromium's toolbar is hidden, and its toolbar actions can't be driven, because CEF pages are "popup" windows to Chromium. So `Extensions.swift` and `ExtensionToolbar.swift` re-implement the toolbar:

- Popups open in an Alloy-style "extension browser".
- `action.onClicked` is sent over the DevTools protocol of a hidden page.
- Badges are polled from hidden pages.
- Enabling and removing extensions go through a chrome://extensions page opened out of sight.

### Profiles and spaces

Each space can have its own Chromium profile: a CEF request context in `Chromium/Profile-<id>` beside `Default`. Profiles are created asynchronously. Pages of inactive spaces are parked in `window.parked`, so everything that works on `window.sites` keeps working unchanged. See `docs/spaces.md`.

State lives in `~/Library/Application Support/Lintel/` (`state.json` plus `Chromium/`), or under `PLINTH_STORAGE`, which also stubs the Keychain.

### AI

AI uses Foundation Models. Semantic history needs only NaturalLanguage's embedder. Where Apple's model can't run (Intel Macs, or Apple Intelligence off), Ask and the summaries use a local OpenAI-compatible server through `LocalModel/`. By default it is localhost only, so page text never leaves the Mac. A server outside the Mac needs the person's say-so, https and an API key (in the Keychain, or in memory on a scratch profile), and resume card summaries go there only if allowed separately. AI features must respect the on-device AI switch and degrade quietly when no model is available.

Read `docs/architecture.md` (especially "Known gaps") before trying to fix something that may be a known CEF limitation. iCloud sync is covered in `docs/icloud-sync.md`: ad hoc builds have no iCloud, and `PLINTH_SYNC=memory` checks the sync wiring.

## Conventions

- App targets use Swift 5 language mode (`ui` settings in `Package.swift`), and the C++ standard is C++20.
- Tests use Swift Testing (`import Testing`, `@Suite`, `@Test`, `#expect`). They must not touch the network, the real profile or the Keychain. Shell logic is tested through protocols with fakes (for example `PageNavigating`, `WindowPanels` in `ActionRouter.swift`). Extension fixtures are in `Tests/Fixtures`.
- The UI follows `Brand.swift`: ink, paper, sand, Plinth blue and peach, the sky gradient, and Space Grotesk for names and headings. Check light and dark.
- Comments are short and say *why*. Docs and UI text use British spelling ("colour", "favourites") and plain, short sentences.
- Never log what the password script sends, because it can contain what the person typed. Never commit signing identities, Team IDs, profiles or keys. `Vendor/`, `build/` and `.build/` stay out of git.
- Commit subjects are a plain sentence about the user-visible change, often followed by a colon and the specifics. Example: "Build on Intel Macs: fetch CEF for this Mac's processor, link the helper with libobjc".
- Releases (`Scripts/release.sh <version>`, notes in `release-notes/<version>.md`) need maintainer-only keys. Don't run it.

## How work is split

The main session (Opus) plans, decides, reviews and commits; the `implementer` agent (`.claude/agents/implementer.md`, Sonnet) builds.

- The main session breaks each phase into tasks and writes each task's brief: files, closest example, design, contract (the APIs and values it relies on) and decisions already taken. It hands the task to `implementer`, reviews the diff, settles whatever the agent stopped on, checks the change in the bundled app, and commits following the git rules below.
- Small fixes (a one-line change, a review note, a typo) are done directly in the main session.
- Tasks that touch the same files run one after another, never at once.
- Effort: high for planning hard phases and for anything the agent stops on; medium for reviews.

# Git rules
- Do not add Co-Authored-By, "Generated with Claude Code", or any Claude attribution to commit messages or PR descriptions.