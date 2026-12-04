<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="The Lintel icon: a doorway of two posts under a lintel, with a blue-to-peach sky and a rising sun">
</p>

<h1 align="center">Lintel</h1>

<p align="center">
  <b>A calm, native macOS browser on Chromium, with Chrome extensions, for Apple silicon and Intel Macs.</b><br>
  Pages grouped by website, sites that fade onto a shelf, and on-device AI, in a dock or a sidebar.
</p>

<p align="center">
  <img alt="macOS 26 or later" src="https://img.shields.io/badge/macOS-26%2B-1C1C1A">
  <img alt="Apple silicon and Intel" src="https://img.shields.io/badge/Mac-Apple%20silicon%20%7C%20Intel-1C1C1A">
  <a href="LICENSE"><img alt="License: GPL v3" src="https://img.shields.io/badge/license-GPL%20v3-D9D0BC"></a>
</p>

<p align="center">
  <a href="#build-and-run"><b>Build from source</b></a> ·
  <a href="CONTRIBUTING.md">Contribute</a> ·
  <a href="https://github.com/brandonzalcman/Plinth-Chromium">Plinth Chromium, the original</a>
</p>

<p align="center">
  <img src="docs/images/sidebar.webp" width="860" alt="The browser with its sidebar: the address field at the top, pinned sites on a slab, and site cards with their pages, beside swift.org">
</p>

Lintel is a fork of [Plinth Chromium](https://github.com/brandonzalcman/Plinth-Chromium) by Brandon Zalcman, which is [Plinth](https://github.com/brandonzalcman/Plinth) on Chromium's engine. Lintel adds Intel Macs, search by meaning without Apple Intelligence, and a model server for Ask and summaries where Apple's model can't run. Otherwise it is Plinth Chromium under its own name and icon (the screenshots below are Plinth Chromium's).

As in Plinth Chromium, pages are named and grouped by website, sites you stop using fade onto a shelf, and there are pins, pin folders, groups and split view. It adds Chrome extensions, which the WebKit version of Plinth can't run.

## Download

There are no Lintel releases yet: [build it from source](#build-and-run). Releases will be on the [releases page](https://github.com/Emadabdelhamied/Plinth-Chromium/releases), an Intel and an Apple silicon disk image each, and a release build updates itself (**Lintel → Check for Updates**).

It needs macOS 26, on an Apple silicon or Intel Mac.

## What it does

### Your pages, in a dock or a sidebar

<img src="docs/images/dock.webp" width="860" alt="The browser with the bottom dock: back, forward and reload, pinned sites, the pages of each site, the shelf and the search button">

The dock is the Mac app's bar. The sidebar puts the address field at eye level, pins on a slab and sites as cards, and collapses to a rail that flies out on hover. pages are named and grouped by website, and the ones you leave fade gradually. Switch layouts in **Settings → Pages**.

### Split view

<img src="docs/images/split.webp" width="860" alt="Two pages side by side in split view, with the divider between them">

Drag a page onto another to split, drag the divider to resize them, and double-click it to even them out.

### Ask about the page

<img src="docs/images/ask.webp" width="860" alt="The Ask panel answering a question about the swift.org page, with This page and All Swift pages to choose from">

Press ⌘J to ask a question about this page, all of a site's pages, or both sides of a split. Apple's on-device model answers, so nothing leaves the Mac. The same model powers history search by meaning and the "where you left off" card when a site comes back.

On a Mac that can't run Apple's model, such as an Intel Mac, search by meaning still works on the Mac. Ask and the card's summaries use a model server instead: Ollama, llama.cpp or LM Studio on the Mac, or an online service if you allow it in **Settings → On-device AI**. An online service gets the page's text and your question, and the settings say so.

### The shelf

<img src="docs/images/shelf.webp" width="860" alt="The shelf listing pages put away from Apple Developer and MDN, each with a snapshot">

Sites you stop using are put away on the shelf, with a snapshot of each page, so the bar stays short. Search the shelf, bring a site back, or clear it (and undo that for a few seconds).

### Spaces and profiles

Keep Home, Work and Uni apart. Each space has its own pins, pages, shelf, name, icon and colour, and can have its own profile, with separate cookies, sign-ins, history, saved passwords and extensions. Switch with ⌃1–⌃9, ⌥⌘← and ⌥⌘→, or a two-finger swipe over the sidebar or dock. Drag a page onto a space to move it, and choose which websites and apps open in which space.

### And more

- **Chrome extensions** from the Web Store, with pinned buttons, badges and popups in the toolbar.
- **Pins and pin folders**: drag pins together to make a folder, shown as an icon or as a list.
- **Switch to tab** from the command bar: open, pinned and shelved pages come up first.
- **Groups**: Lintel notices sites you move between on several days and, now and then, offers to group them.
- **Import** bookmarks, history and passwords from Safari, Chrome, Firefox and other browsers on the Mac, and Arc's spaces, pins and folders.
- **Ad and tracker blocking**, on from the start: uBlock Origin Lite comes built in, and a site that doesn't work can be let through from its button.
- **Privacy settings**: always use HTTPS, block third-party cookies, and send Global Privacy Control.
- **Sound**: a speaker in the sidebar shows which pages are playing. Click it to mute the page, or mute a whole site from the Site menu or the page's menu.
- **Picture in picture by itself**: leave a page while its video plays with sound, and the video floats in a small window until you go back.
- **⌃Tab** switches between the pages you used last, as ⌘Tab does between apps.
- **Reopen a closed window**: ⇧⌘T brings back the last window you closed with all its pages, and File → Recently Closed lists closed pages and windows.
- **Peek** (⇧-click a link), a mini window for links from other apps, Points & Levels, and a welcome guide.

Not done yet: iCloud sync in released builds and a few extension features. [docs/architecture.md](docs/architecture.md) lists them all.

## How it's built

It's a Swift and AppKit app. It embeds Chromium through the [Chromium Embedded Framework](https://github.com/chromiumembedded/cef) (CEF), in Chrome style so extensions work, behind a small Objective-C++ bridge. Plinth's behaviour for pages (naming, pins, folders, groups, fading, the shelf, sync and the AI features) comes from the public [Plinth](https://github.com/brandonzalcman/Plinth) package's `PlinthCore` and `PlinthMacUI` products. This repo adds the Chromium layer and the shell around it.

| Target | What it is |
| --- | --- |
| `CEFWrapper` | CEF's C++ wrapper library, compiled from `Vendor/cef/libcef_dll` |
| `PlinthCEF` | The Objective-C++ bridge: the runtime, profiles, and Chrome-style browsers in their own windows |
| `PlinthChromiumHelper` | The helper executable for Chromium's GPU, renderer, utility and plugin processes |
| `PlinthSidebar` | Pure logic for the sidebar (its model, the rail, and intents that become bar actions) |
| `PlinthExtensions` | Pure logic for extensions: the installed list, toolbar buttons, pins and popup placement |
| `PlinthBrowserImport` | Bookmark, history and password import from other browsers, and password CSVs |
| `PlinthChromiumApp` | The app shell: store and pages, windows, dock and sidebar, panels, menus, settings |
| `PlinthChromium` | The executable, plus Sparkle for updates |

[docs/architecture.md](docs/architecture.md) explains how pages are shown and why, and [docs/icloud-sync.md](docs/icloud-sync.md) covers iCloud sync, which needs a build signed with an iCloud provisioning profile.

## Build and run

You need macOS 26 and Xcode 26 (Swift 6.2). If `swift` can't find the macOS SDK, set `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

Download CEF once. This is about 140 MB, into `Vendor/cef`, and the download is checked against CEF's published checksum:

```bash
Scripts/fetch-cef.sh
```

Build the app. This makes `build/Lintel.app`, signed to run on your Mac only, with no iCloud and no updates:

```bash
Scripts/bundle.sh
```

It's built for your Mac's processor, Apple silicon or Intel, with the matching CEF. To build for the other one, set `ARCH`. For example, on Apple silicon this makes an Intel app, which can't run there but is built and signed the same way:

```bash
ARCH=x86_64 Scripts/bundle.sh
```

`fetch-cef.sh` swaps in CEF for that processor, and the next build for your own swaps it back. `bundle.sh` also downloads uBlock Origin Lite once into `Vendor/ublock` (`Scripts/fetch-ublock.sh`, checked against its published checksum) and puts it in the app.

Run it on a throwaway profile, so your own browsing data is never touched:

```bash
PLINTH_STORAGE=/tmp/lintel-dev "build/Lintel.app/Contents/MacOS/Lintel"
```

Run the tests. They cover the shared logic and don't need a running browser:

```bash
swift test
```

### Development switches

| Variable | Effect |
| --- | --- |
| `PLINTH_STORAGE=<dir>` | Use a throwaway profile in that folder (and never ask the Keychain) |
| `PLINTH_OPEN=<urls>` | Open these pages, comma-separated |
| `PLINTH_LAYOUT=dock\|sidebar` | Start in that layout |
| `PLINTH_LOAD_EXTENSION=<folder>` | Load an unpacked extension (try `Tests/Fixtures/test-extension`) |
| `PLINTH_IMPORT_HOME=<folder>` | Point import at fixture browser data |
| `PLINTH_SYNC=memory` | Sync with an in-memory server instead of iCloud |
| `PLINTH_LOCAL_MODEL_URL=<url>` | The local model server for Ask and summaries when Apple's model can't run (default `http://localhost:11434/v1`, Ollama) |
| `PLINTH_LOCAL_MODEL=<name>` | The model to ask on that server (default: the first one it lists) |
| `PLINTH_WELCOME=0` | Skip the welcome guide |
| `PLINTH_CEF_LOG=1` | Log CEF's lifecycle |
| `PLINTH_STEPS="wait 3; open https://example.com; state; quit"` | Run scripted steps, logged as `[steps]` lines (see `Sources/PlinthChromiumApp/DebugSteps.swift`) |

`swift Scripts/dev/shoot.swift <pid> <out.png>` captures only that app's windows, for screenshots of a test run.

## Contributing

Bug reports, fixes and ideas are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md). For security problems, see [SECURITY.md](SECURITY.md) and please don't open a public issue.

## Releasing

Maintainers build releases with `Scripts/release.sh <version>`. It makes a Developer ID signed, notarized disk image and a signed [Sparkle](https://sparkle-project.org) update feed in `build/release/`. Both are published in [this repo's releases](https://github.com/Emadabdelhamied/Plinth-Chromium/releases) as release `v<version>`, with notes from `release-notes/<version>.md`. The script needs a Developer ID certificate, a notary profile (`xcrun notarytool store-credentials lintel-notary`) and the Sparkle signing key in the login keychain. None of these are in this repository.

A release is built for one processor at a time, your Mac's unless `ARCH` says otherwise. Apple silicon makes `Lintel-<version>.dmg` and `appcast.xml`. Intel (`ARCH=x86_64 Scripts/release.sh <version>`) makes `Lintel-<version>-Intel.dmg` and `appcast-intel.xml`, the feed Intel builds check, so an Intel Mac is never offered an Apple silicon update. Run it for both and upload all four files to the same release. `RELEASES_REPO=<owner/name>` publishes to another releases repo.

### Releasing from GitHub Actions

Pushing a version tag does all of that on GitHub (`.github/workflows/release.yml`): it builds both processors side by side, signs and notarizes them, and publishes release `v<version>` with the two disk images, the two feeds and the notes from `release-notes/<version>.md`. Write the notes and merge them first, then tag the commit on `main`:

```bash
git tag v0.2.1 && git push origin v0.2.1
```

It needs these Actions secrets (**Settings → Secrets and variables → Actions → New repository secret**). They go into a keychain made for the run, which is deleted when it ends.

| Secret | What it is |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64` | The Developer ID Application certificate with its private key, exported as a `.p12` and base64-encoded |
| `DEVELOPER_ID_P12_PASSWORD` | The password you gave the `.p12` |
| `NOTARY_APPLE_ID` | The Apple ID that notarizes (a member of the team) |
| `NOTARY_PASSWORD` | An app-specific password for that Apple ID, from account.apple.com |
| `NOTARY_TEAM_ID` | The team's ID |
| `SPARKLE_PRIVATE_KEY` | The Sparkle private key, as `generate_keys -x` exports it |

To make the certificate secret, open Keychain Access, find **Developer ID Application: …** under **My Certificates**, choose **Export** and save it as a `.p12` with a password. Then copy it as base64, paste it into the secret, and delete the file:

```bash
base64 -i ~/Desktop/developer-id.p12 | pbcopy
```

The workflow checks that the Sparkle key matches the public key every build carries (`SPARKLE_PUBLIC_KEY_EXPECTED` in the workflow), so builds from Actions and from a Mac update each other. A new key means changing that line too, and copies already installed can't update to builds signed with it.

## License

Lintel is free software under the [GNU General Public License v3](LICENSE), like Plinth Chromium and Plinth, which it is built from. It includes or downloads third-party software under its own licences: Chromium and CEF, Sparkle, and the Space Grotesk font. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

"Plinth" and the Plinth mark are the original project's name and logo, and Lintel's builds don't use them. Lintel's mark (a doorway under a lintel) is drawn in `Sources/PlinthChromiumApp/Brand.swift`, and `Scripts/dev/make-icon.sh` turns it into the app icon.
