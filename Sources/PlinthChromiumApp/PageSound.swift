import AppKit
import PlinthModel

/// Sound: which pages are playing something you can hear, and muting a page or a whole site.
///
/// Chromium knows when a tab is audible, but CEF doesn't pass it on (its audio handler would take the
/// sound away from the speakers), so a small script in each frame says when one of its `<video>` or
/// `<audio>` elements plays with the sound on. Sound made only through Web Audio isn't seen. Muting
/// is Chromium's own tab mute (`-[PCEFBrowser setAudioMuted:]`): the page plays on, silently.
enum PageSoundScript {
    static let source = #"""
(function (post) {
  'use strict';
  if (window.__plinthSound) return;
  try { Object.defineProperty(window, '__plinthSound', { value: true }); } catch (e) { return; }
  var frame = Math.random().toString(36).slice(2), last = false, timer = 0;
  function audible() {
    var list = document.querySelectorAll('video, audio');
    for (var i = 0; i < list.length; i++) {
      var m = list[i];
      if (!m.paused && !m.ended && !m.muted && m.volume > 0) return true;
    }
    return false;
  }
  function tell(on) { if (on !== last) { last = on; post({ type: 'audible', frame: frame, on: on }); } }
  function check() { timer = 0; tell(audible()); }
  function soon() { if (!timer) timer = setTimeout(check, 250); }
  ['play', 'playing', 'pause', 'ended', 'volumechange', 'emptied'].forEach(function (name) {
    document.addEventListener(name, soon, true);
  });
  window.addEventListener('pagehide', function () { tell(false); });
})
"""#

    /// The renderer helper runs one media script per frame: this one and native video's, each with its own `post`.
    static func combined(with other: String) -> String {
        "(function (post) { (\(other))(post); (\(source))(post); })"
    }
}

/// Which frames of each page are playing sound. Pure, so it can be tested.
struct PageAudibility: Equatable {
    private var frames: [PageID: Set<String>] = [:]

    var pages: Set<PageID> { Set(frames.keys) }

    /// Takes one message from the script; true when it was an audible message.
    mutating func take(_ body: [AnyHashable: Any], from page: PageID) -> Bool {
        guard body["type"] as? String == "audible", let frame = body["frame"] as? String else { return false }
        let on = (body["on"] as? NSNumber)?.boolValue ?? false
        var set = frames[page] ?? []
        if on { set.insert(frame) } else { set.remove(frame) }
        frames[page] = set.isEmpty ? nil : set
        return true
    }

    mutating func forget(_ page: PageID) { frames[page] = nil }
}

/// What the sidebar and the menus show for a page's sound.
enum PageSound: Equatable {
    case playing
    case muted
}

extension ChromiumApp {
    /// A page's sound, for its row: muted (by itself or with its site) whether or not it plays, or playing.
    func sound(of page: PageID) -> PageSound? {
        if isMuted(page) { return .muted }
        return soundingPages.contains(page) ? .playing : nil
    }

    func siteKey(ofPage page: PageID) -> SiteKey? {
        store.page(page).map { identity.key(for: $0.url) }
    }

    func isSiteMuted(_ key: SiteKey) -> Bool { prefs.value.mutedSites.contains(key.host) }

    func isMuted(_ page: PageID) -> Bool {
        mutedPages.contains(page) || siteKey(ofPage: page).map(isSiteMuted) == true
    }

    /// Mutes or unmutes one page. A page muted with its whole site is unmuted by unmuting the site.
    func toggleMute(_ page: PageID) {
        if let key = siteKey(ofPage: page), isSiteMuted(key) {
            setSiteMuted(key, false)
            mutedPages.remove(page)
        } else if mutedPages.contains(page) {
            mutedPages.remove(page)
        } else {
            mutedPages.insert(page)
        }
        applyMute(to: page)
    }

    /// Mutes or unmutes every page of a website, now and later; remembered between launches.
    func setSiteMuted(_ key: SiteKey, _ muted: Bool) {
        prefs.update { if muted { $0.mutedSites.insert(key.host) } else { $0.mutedSites.remove(key.host) } }
        if !muted {
            for page in mutedPages where siteKey(ofPage: page) == key { mutedPages.remove(page) }
        }
        pool.loadedPageIDs.forEach(applyMute)
    }

    /// Makes the page's browser match: called when it is made, when it moves to another address, and on a change.
    func applyMute(to page: PageID) {
        guard let browser = pool.existing(page) else { return }
        let muted = isMuted(page)
        if browser.isAudioMuted != muted { browser.isAudioMuted = muted }
    }

    /// A message from a page's script about its sound; true when it was one.
    func takeSoundMessage(_ body: [AnyHashable: Any], from page: PageID) -> Bool {
        guard audibility.take(body, from: page) else { return false }
        let now = audibility.pages
        if soundingPages != now { soundingPages = now }
        return true
    }

    func forgetSound(_ page: PageID) {
        audibility.forget(page)
        mutedPages.remove(page)
        if soundingPages.contains(page) { soundingPages = audibility.pages }
    }

    // MARK: Menus

    private var frontPage: PageID? {
        guard keyMiniWindow == nil, let id = keyWindowID else { return nil }
        return shownSelection(in: id)
    }

    @objc func menuMutePage(_ sender: Any?) { if let page = frontPage { toggleMute(page) } }

    @objc func menuMuteSite(_ sender: Any?) {
        guard let page = frontPage, let key = siteKey(ofPage: page) else { return }
        setSiteMuted(key, !isSiteMuted(key))
    }

    /// Titles that say what the item will do to the page in front.
    func validateSoundItem(_ item: NSMenuItem) -> Bool {
        guard let page = frontPage, let key = siteKey(ofPage: page) else { return false }
        if item.action == #selector(menuMuteSite(_:)) {
            item.title = isSiteMuted(key) ? "Unmute \(key.host)" : "Mute \(key.host)"
        } else {
            item.title = isMuted(page) ? "Unmute Page" : "Mute Page"
        }
        return true
    }
}
