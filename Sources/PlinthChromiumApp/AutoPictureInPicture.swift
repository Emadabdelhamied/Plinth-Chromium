import Foundation
import PlinthCEF
import PlinthModel

/// Automatic picture in picture: going to another page or space while a video plays with its sound on
/// puts the video in a small floating window, and going back to its page puts it back. Videos that are
/// muted (autoplaying ads, say), pages muted in Lintel, and sites that turn picture in picture off are
/// left alone. Videos macOS draws for this build (NativeVideo/) aren't covered.
@MainActor
final class AutoPictureInPicture {
    private unowned let app: ChromiumApp
    /// Pages whose video Lintel put in picture in picture, to bring back when the page is shown again.
    private(set) var floated = Set<PageID>()

    init(app: ChromiumApp) { self.app = app }

    private var isOn: Bool { app.prefs.value.autoPictureInPicture }

    /// Picks the largest video playing with sound and asks for picture in picture. Chromium allows it only
    /// with a user gesture, so it goes over the page's DevTools session, which can say there was one.
    static let enterScript = #"""
(function () {
  if (!document.pictureInPictureEnabled || document.pictureInPictureElement) return Promise.resolve(false);
  var best = null, area = 0;
  document.querySelectorAll('video').forEach(function (v) {
    if (v.paused || v.ended || v.muted || v.volume === 0 || v.disablePictureInPicture || v.readyState < 2) return;
    var r = v.getBoundingClientRect(), a = r.width * r.height;
    if (a > area) { area = a; best = v; }
  });
  if (!best) return Promise.resolve(false);
  return best.requestPictureInPicture().then(function () { return true; }, function () { return false; });
})()
"""#

    /// Leaves picture in picture if it is still on (the person may have closed the window already).
    static let exitScript = #"""
(function () {
  if (!document.pictureInPictureElement) return Promise.resolve(false);
  return document.exitPictureInPicture().then(function () { return true; }, function () { return false; });
})()
"""#

    /// Pages that just went out of sight in a window, before their windows are hidden.
    func pagesLeft(_ pages: [PageID]) {
        guard isOn else { return }
        for page in pages where !app.isMuted(page) && app.soundingPages.contains(page) && !floated.contains(page) {
            guard let browser = app.pool.existing(page) else { continue }
            Self.run(Self.enterScript, in: browser) { [weak self] entered in
                if entered { self?.floated.insert(page) }
            }
        }
    }

    /// Pages that came back into sight: their videos go back into the page.
    func pagesArrived(_ pages: [PageID]) {
        for page in pages where floated.contains(page) {
            floated.remove(page)
            guard let browser = app.pool.existing(page) else { continue }
            Self.run(Self.exitScript, in: browser) { _ in }
        }
    }

    func forget(_ page: PageID) { floated.remove(page) }

    private static func run(_ script: String, in browser: PCEFBrowser, done: @escaping (Bool) -> Void) {
        let params: [String: Any] = ["expression": script, "awaitPromise": true, "returnByValue": true, "userGesture": true]
        browser.callDevToolsMethod("Runtime.evaluate", params: params, timeout: 5) { result, _ in
            let value = (result?["result"] as? [String: Any])?["value"] as? Bool
            MainActor.assumeIsolated { done(value ?? false) }
        }
    }
}
