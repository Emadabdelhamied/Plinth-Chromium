import JavaScriptCore
import Testing
@testable import PlinthChromiumApp

/// Runs the page script in JavaScriptCore against a made-up page.
@Suite struct NativeVideoScriptTests {
    static let page = #"""
var window = this; window.top = this;
var posted = [], frames = [], timers = [], videos = [], handlers = {};
var location = { href: 'https://x.com/home', hostname: 'x.com' };
var innerWidth = 1000, innerHeight = 800, devicePixelRatio = 1;
var document = {
  visibilityState: 'visible', body: {}, documentElement: { clientWidth: 1000 },
  getElementsByTagName: function () { return videos; },
  addEventListener: function (n, f) { handlers[n] = f; }
};
function addEventListener(n, f) { handlers[n] = f; }
function getComputedStyle() { return { visibility: 'visible', display: 'block', objectFit: 'contain', position: 'static', borderTopLeftRadius: '0px' }; }
function requestAnimationFrame(f) { frames.push(f); }
function setTimeout(f) { timers.push(f); return timers.length; }
function clearTimeout() {}
function setInterval(f) { window.interval = f; }
function XMLHttpRequest() {}
XMLHttpRequest.prototype.open = function () {};
XMLHttpRequest.prototype.send = function () {};
XMLHttpRequest.prototype.addEventListener = function (n, f) { f.call(this); };
function video(poster, y) {
  var v = { poster: poster, src: 'blob:https://x.com/' + videos.length, y: y, parentElement: null,
    getBoundingClientRect: function () { return { left: 100, top: this.y, width: 500, height: 281, right: 600, bottom: this.y + 281 }; } };
  videos.push(v); return v;
}
function answer(json) { var x = new XMLHttpRequest(); x.responseType = ''; x.responseText = json; x.send(); }
function asks(url) { new XMLHttpRequest().open('GET', url); }
function frame() { var f = frames; frames = []; f.forEach(function (g) { g(); }); }
function start() { window.interval(); frame(); }
function sent() { return posted.filter(function (m) { return m.type === 'video'; }); }
var listed = JSON.stringify({ media_url_https: 'https://pbs.twimg.com/ext_tw_video_thumb/11/img/a.jpg', video_info: { variants: [
  { content_type: 'video/mp4', bitrate: 10368000, url: 'https://video.twimg.com/ext_tw_video/11/vid/avc1/1920x1080/c.mp4' },
  { content_type: 'video/mp4', bitrate: 832000, url: 'https://video.twimg.com/ext_tw_video/11/vid/avc1/640x360/a.mp4' },
  { content_type: 'video/mp4', bitrate: 2176000, url: 'https://video.twimg.com/ext_tw_video/11/vid/avc1/1280x720/b.mp4' }] } });
var poster = 'https://pbs.twimg.com/ext_tw_video_thumb/11/img/a.jpg';
"""#

    func run(_ steps: String) -> String {
        let context = JSContext()!
        var failure: String?
        context.exceptionHandler = { _, error in failure = error?.toString() }
        context.evaluateScript(Self.page)
        context.evaluateScript("\(NativeVideoScript.source)(function (m) { posted.push(m); });")
        let result = context.evaluateScript(steps)?.toString() ?? ""
        return failure ?? result
    }

    @Test func playsTheFileThatFitsTheBox() {
        let steps = "answer(listed); video(poster, 100); start(); sent()[0].url.split('/')[7]"
        #expect(run(steps) == "640x360")
        #expect(run("devicePixelRatio = 2; " + steps) == "1280x720")
        #expect(run("devicePixelRatio = 3; " + steps) == "1920x1080")
    }

    @Test func aMatchedVideosPlaylistIsNotLeftToAnUnmatchedOne() {
        let result = run("""
        answer(listed);
        asks('https://video.twimg.com/ext_tw_video/11/pl/x.m3u8');
        video(poster, 100); start();
        asks('https://video.twimg.com/ext_tw_video/22/pl/y.m3u8');
        video('', 400); window.interval(); frame(); frame();
        sent().map(function (m) { return m.url.split('/')[4]; }).join()
        """)
        #expect(result == "11,22")
    }

    @Test func anOffScreenVideoReportsOnlyComingNearAndGoingFar() {
        let result = run("""
        answer(listed); var v = video(poster, 900); start();
        for (var y = 901; y < 1100; y += 20) { v.y = y; frame(); }
        var near = sent().length;
        v.y = 2000; frame(); v.y = 2500; frame();
        near + ',' + sent().length
        """)
        #expect(result == "1,2")
    }

    @Test func aPageAtRestIsNotReadEveryFrame() {
        let result = run("""
        answer(listed); video(poster, 100); start();
        for (var i = 0; i < 40; i++) frame();
        var resting = frames.length + ',' + timers.length;
        handlers.wheel();
        resting + ',' + frames.length
        """)
        #expect(result == "0,1,1")
    }

    @Test func aPageGoingOutOfSightSaysSoWithoutWaitingForAFrame() {
        let result = run("""
        answer(listed); video(poster, 100); start();
        document.visibilityState = 'hidden'; handlers.visibilitychange();
        String(sent()[sent().length - 1].away)
        """)
        #expect(result == "true")
    }
}
