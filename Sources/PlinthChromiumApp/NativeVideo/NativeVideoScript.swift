import Foundation

/// The page side of native video. Plinth's Chromium is built without H.264 and AAC (CEF's free builds leave
/// out the patent-licensed codecs), so videos in those formats fail with "format not supported". This script
/// finds them and reports each one's file and place on screen; Plinth then draws the video with macOS's own
/// player (AVFoundation) over that spot (NativeVideoController.swift). It does nothing when the engine can
/// play H.264 itself. The renderer helper runs it in every http(s) frame and hands it a private `post`.
enum NativeVideoScript {
    static let source = #"""
(function (post) {
  'use strict';
  // Main frame only: positions are measured against the page's own viewport.
  if (window.top !== window || window.__plinthNativeVideo) return;
  try { Object.defineProperty(window, '__plinthNativeVideo', { value: true }); } catch (e) { return; }
  var Q = String.fromCharCode(34);
  try {
    if (window.MediaSource && MediaSource.isTypeSupported('video/mp4; codecs=' + Q + 'avc1.42E01E' + Q)) return;
  } catch (e) {}
  post({ type: 'reset' });

  // Files the page's own API responses list for its videos (X lists every variant), by media id and by
  // poster image. Ad and website cards keep theirs in a JSON string inside the card ("unified_card").
  var files = new Map();
  var ID = /\/(?:ext_tw_video|amplify_video|ext_tw_video_thumb|amplify_video_thumb)\/(\d+)\//;
  function mediaId(u) { var m = ID.exec(u || ''); return m ? m[1] : null; }
  // A poster's address without its size and format, so the API's and the page's spellings match.
  function posterKey(u) {
    var m = /^https?:\/\/([^?#]+?)(?:\.(?:jpe?g|png|webp))?(?:[?#].*)?$/i.exec(u || '');
    return m ? m[1] : null;
  }
  // Goes up whenever a file or a playlist is learnt: an unmatched video is worth looking up again.
  var learnt = 0;
  var SIZE = /\/(\d{2,4})x(\d{2,4})\//;
  function remember(variants, poster) {
    var mp4 = [], stream = null;
    for (var i = 0; i < variants.length; i++) {
      var v = variants[i];
      if (!v || typeof v.url !== 'string') continue;
      var type = String(v.content_type || v.contentType || '');
      if (type.indexOf('mpegurl') >= 0 || /\.m3u8(\?|$)/.test(v.url)) { stream = stream || v.url; continue; }
      if (type.indexOf('mp4') < 0 && !/\.mp4(\?|$)/.test(v.url)) continue;
      var size = SIZE.exec(v.url);
      mp4.push({ url: v.url, rate: v.bitrate || v.bit_rate || 0, w: size ? +size[1] : 0, h: size ? +size[2] : 0 });
    }
    // macOS plays the HLS stream too, when there's no plain file.
    var first = mp4.length ? mp4[0].url : stream;
    if (!first) return;
    mp4.sort(function (a, b) { return a.rate - b.rate; });
    var entry = { mp4: mp4, stream: stream };
    var id = mediaId(first) || mediaId(poster);
    if (id) files.set(id, entry);
    var key = posterKey(poster);
    if (key) files.set(key, entry);
    learnt++;
  }
  // The smallest file that still fills the video's box in screen pixels: decoding 1080p for a video a few
  // hundred pixels wide is what makes a feed of them stutter. The best one when the sizes aren't known.
  function pick(entry, v) {
    var mp4 = entry.mp4;
    if (!mp4.length) return entry.stream;
    var r = v.getBoundingClientRect(), k = window.devicePixelRatio || 1;
    var w = r.width * k * 0.9, h = r.height * k * 0.9;
    if (w > 0 && h > 0) {
      var cover = getComputedStyle(v).objectFit === 'cover';
      for (var i = 0; i < mp4.length; i++) {
        var a = mp4[i].w >= w, b = mp4[i].h >= h;
        if (cover ? a && b : a || b) return mp4[i].url;
      }
    }
    return mp4[mp4.length - 1].url;
  }
  function walk(o, depth) {
    if (depth > 64) return;
    if (typeof o === 'string') {
      if (o.length > 16 && o.charAt(0) === '{' && o.indexOf('video_info') >= 0) {
        try { walk(JSON.parse(o), depth + 1); } catch (e) {}
      }
      return;
    }
    if (!o || typeof o !== 'object') return;
    if (Array.isArray(o)) { for (var i = 0; i < o.length; i++) walk(o[i], depth + 1); return; }
    if (o.video_info && Array.isArray(o.video_info.variants)) {
      remember(o.video_info.variants, o.media_url_https || o.media_url);
    }
    for (var k in o) {
      if (Object.prototype.hasOwnProperty.call(o, k)) walk(o[k], depth + 1);
    }
  }
  function scan(text) {
    if (typeof text !== 'string' || text.indexOf('video_info') < 0) return;
    try { walk(JSON.parse(text), 0); } catch (e) {}
  }
  // The HLS playlists the site's own player asks for (macOS plays HLS): a second way to find a video's
  // file, since some pages arrive with their data built in rather than from an API call.
  var streams = [];
  // Videos already matched: a playlist asked for later is theirs, not an unmatched video's.
  var claimedIds = {};
  function requested(u) {
    u = String(u || '');
    if (!/^https?:\/\/[^?]+\.m3u8(\?|$)/i.test(u) || /\/pl\/(?:avc1|mp4a|hevc)\//i.test(u)) return;
    var id = mediaId(u);
    if (id && !files.has(id)) files.set(id, { mp4: [], stream: u });
    for (var i = 0; i < streams.length; i++) if (streams[i].url === u) return;
    streams.push({ url: u, id: id, claimed: !!(id && claimedIds[id]) });
    learnt++;
  }
  var originalOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (method, url) {
    try { requested(url); } catch (e) {}
    return originalOpen.apply(this, arguments);
  };
  var originalFetch = window.fetch;
  if (originalFetch) {
    window.fetch = function (input) {
      try { requested(typeof input === 'string' ? input : input && input.url); } catch (e) {}
      var result = originalFetch.apply(this, arguments);
      result.then(function (r) {
        try {
          if ((r.headers.get('content-type') || '').indexOf('json') >= 0) r.clone().text().then(scan, function () {});
        } catch (e) {}
      }, function () {});
      return result;
    };
  }
  var originalSend = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.send = function () {
    this.addEventListener('load', function () {
      try {
        if (this.responseType === '' || this.responseType === 'text') scan(this.responseText);
        else if (this.responseType === 'json') walk(this.response, 0);
      } catch (e) {}
    });
    return originalSend.apply(this, arguments);
  };

  // The video's still image: its poster, or the thumbnail the site lays over it.
  var THUMB = /pbs\.twimg\.com\/(?:media|ext_tw_video_thumb|amplify_video_thumb|tweet_video_thumb)\//;
  function postersFor(v) {
    var out = [];
    if (v.poster) out.push(v.poster);
    var e = v.parentElement;
    for (var i = 0; i < 6 && e && e !== document.body; i++, e = e.parentElement) {
      var imgs = e.getElementsByTagName('img');
      for (var j = 0; j < imgs.length && j < 8; j++) if (THUMB.test(imgs[j].src)) out.push(imgs[j].src);
      if (out.length) break;
    }
    return out;
  }
  // The video's playlist is accounted for too, not only the file picked for it.
  function claim(url) {
    var id = mediaId(url);
    if (id) claimedIds[id] = true;
    for (var i = 0; i < streams.length; i++) {
      if (streams[i].url === url || (id && streams[i].id === id)) streams[i].claimed = true;
    }
    return url;
  }
  function lookUp(v, guess) {
    var posters = postersFor(v);
    for (var i = 0; i < posters.length; i++) {
      var id = mediaId(posters[i]);
      if (id && files.has(id)) return claim(pick(files.get(id), v));
      var key = posterKey(posters[i]);
      if (key && files.has(key)) return claim(pick(files.get(key), v));
    }
    // No way to match it up: only when exactly one playlist is unaccounted for is it surely this video's.
    var open = streams.filter(function (s) { return !s.claimed; });
    return guess && open.length === 1 ? claim(open[0].url) : null;
  }
  // Unmatched videos, so the search for their file isn't repeated every frame.
  var misses = new WeakMap();
  // The file macOS should play for a video this engine can't, or null.
  function fileFor(v) {
    var src = v.currentSrc || v.src || '';
    if (!src) { var s = v.querySelector('source[src]'); if (s) src = s.src; }
    // A stream the page feeds in itself (Media Source), or none because the page gave up on the format.
    if (!src || /^blob:/i.test(src)) {
      var known = tracked.get(v);
      if (known && known.src === src) return known.url;
      // Only a stream the page fed in (Media Source) is surely a failed playlist; no source may be one still loading.
      if (!files.size && !streams.length) return null;
      var miss = misses.get(v), now = Date.now();
      if (miss && miss.src === src && miss.learnt === learnt && now - miss.at < 500) return null;
      var found = lookUp(v, !!src);
      if (!found) misses.set(v, { src: src, learnt: learnt, at: now });
      return found;
    }
    if (!/^https?:/i.test(src)) return null;
    var failed = (v.error && v.error.code === 4) || v.networkState === 3;
    if (!failed) return null;
    // Its playlist is accounted for: it plays this file instead.
    return claim(src);
  }
  // The rounded corners of the box the video sits in.
  function radiusFor(v) {
    var e = v;
    for (var i = 0; i < 8 && e && e !== document.body; i++, e = e.parentElement) {
      var r = parseFloat(getComputedStyle(e).borderTopLeftRadius) || 0;
      if (r > 0) return r;
    }
    return 0;
  }

  // The boxes around the video that cut off what overflows them, like the strip X lays a post's videos out in
  // side by side: without them the videos scrolled out of the strip would show beside the post.
  function clippersFor(v) {
    var out = [];
    var pos = getComputedStyle(v).position;
    for (var e = v.parentElement; e && e !== document.body && e !== document.documentElement; e = e.parentElement) {
      // The viewport alone cuts a fixed box (Plinth does that part).
      if (pos === 'fixed') break;
      var cs = getComputedStyle(e);
      // An absolutely placed box is cut only by the boxes it is placed against.
      if (pos === 'absolute' && cs.position === 'static' && cs.transform === 'none') continue;
      pos = cs.position;
      if (cs.display === 'inline' || cs.display === 'contents') continue;
      var x = cs.overflowX !== 'visible', y = cs.overflowY !== 'visible';
      if (x || y) out.push({ e: e, x: x, y: y });
    }
    return out;
  }
  // The part of the video those boxes leave showing, in the same viewport pixels as its own place. The boxes
  // and the corners are looked up again each second (they cost a style read for every box around the video);
  // where the boxes are is read every time, since the strip scrolls.
  function clipFor(t, v, r) {
    var now = Date.now();
    if (!t.clippers || now - t.clippersAt > 1000) {
      t.clippers = clippersFor(v);
      t.radius = radiusFor(v);
      t.clippersAt = now;
    }
    var l = r.left, top = r.top, right = r.right, bottom = r.bottom;
    for (var i = 0; i < t.clippers.length; i++) {
      var c = t.clippers[i], e = c.e, a = e.getBoundingClientRect();
      var el = a.left + e.clientLeft, et = a.top + e.clientTop;
      if (c.x) { l = Math.max(l, el); right = Math.min(right, el + e.clientWidth); }
      if (c.y) { top = Math.max(top, et); bottom = Math.min(bottom, et + e.clientHeight); }
    }
    return { x: l, y: top, w: Math.max(0, right - l), h: Math.max(0, bottom - top) };
  }

  var tracked = new Map();
  var nextId = 1;
  var autoplaySite = /(^|\.)(x|twitter)\.com$/i.test(location.hostname);
  // Posts what changed; true when something did.
  function report() {
    var changed = false;
    var seen = new Set();
    var videos = document.getElementsByTagName('video');
    var vw = 0, vh = 0;
    var away = document.visibilityState !== 'visible';
    for (var i = 0; i < videos.length; i++) {
      var v = videos[i];
      var url = fileFor(v);
      if (!url) continue;
      seen.add(v);
      var t = tracked.get(v);
      if (!t || t.url !== url) {
        if (t) post({ type: 'gone', id: t.id });
        t = { id: nextId++, url: url, last: '' };
        tracked.set(v, t);
        changed = true;
      }
      t.src = v.currentSrc || v.src || '';
      var r = v.getBoundingClientRect();
      if (!vw) { vw = document.documentElement.clientWidth || innerWidth; vh = innerHeight; }
      var c = null, cs = null;
      if (r.right > 0 && r.left < vw && r.bottom > 0 && r.top < vh) {
        cs = getComputedStyle(v);
        c = clipFor(t, v, r);
      }
      var on = !!c && c.w >= 1 && c.h >= 1;
      // Off screen, only coming near or going far matters: it isn't worth a message for every frame of a scroll.
      var near = r.bottom > -vh / 2 && r.top < vh * 1.5 && r.right > 0 && r.left < vw;
      var key = on
        ? [r.left, r.top, r.width, r.height, c.x, c.y, c.w, c.h, vw, vh, t.radius,
           cs.visibility === 'hidden' || cs.display === 'none'].map(Math.round).join(',') + away
        : (near ? 'near' : 'far') + away;
      if (key === t.last) continue;
      t.last = key;
      changed = true;
      cs = cs || getComputedStyle(v);
      c = c || clipFor(t, v, r);
      post({
        type: 'video', id: t.id, url: url, page: location.href,
        x: r.left, y: r.top, w: r.width, h: r.height,
        cx: c.x, cy: c.y, cw: c.w, ch: c.h,
        vw: vw, vh: vh,
        radius: t.radius, fill: cs.objectFit === 'cover',
        hidden: cs.visibility === 'hidden' || cs.display === 'none', away: away,
        muted: v.muted || autoplaySite, loop: v.loop || /\/tweet_video\//.test(url),
        autoplay: v.autoplay || autoplaySite
      });
    }
    tracked.forEach(function (t, v) {
      if (!seen.has(v)) { post({ type: 'gone', id: t.id }); tracked.delete(v); changed = true; }
    });
    return changed;
  }
  // Every frame while native videos are moving, so they follow scrolling; ten times a second once they have
  // held still for half a second, so a page at rest isn't kept busy; twice a second while there are none.
  var scheduled = false, still = 0, idle = 0;
  function tick() {
    scheduled = false;
    idle = 0;
    var changed = false;
    try { changed = report(); } catch (e) {}
    still = changed ? 0 : still + 1;
    if (!tracked.size) return;
    scheduled = true;
    if (still < 30) requestAnimationFrame(tick); else idle = setTimeout(tick, 100);
  }
  function soon() { if (!scheduled) { scheduled = true; requestAnimationFrame(tick); } }
  // Something may be about to move: back to every frame.
  function wake() {
    still = 0;
    if (idle) { clearTimeout(idle); idle = 0; scheduled = false; soon(); }
  }
  setInterval(soon, 500);
  ['scroll', 'wheel', 'resize', 'pointerdown', 'keydown'].forEach(function (name) {
    addEventListener(name, wake, { capture: true, passive: true });
  });
  document.addEventListener('error', soon, true);
  // A hidden page gets no animation frames, so this is said at once.
  document.addEventListener('visibilitychange', function () {
    try { report(); } catch (e) {}
    wake();
    soon();
  });
  addEventListener('pagehide', function () { tracked.forEach(function (t) { post({ type: 'gone', id: t.id }); }); tracked.clear(); });
})
"""#
}
