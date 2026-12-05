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
  function remember(variants, poster) {
    var best = null, stream = null;
    for (var i = 0; i < variants.length; i++) {
      var v = variants[i];
      if (!v || typeof v.url !== 'string') continue;
      var type = String(v.content_type || v.contentType || '');
      if (type.indexOf('mpegurl') >= 0 || /\.m3u8(\?|$)/.test(v.url)) { stream = stream || v.url; continue; }
      if (type.indexOf('mp4') < 0 && !/\.mp4(\?|$)/.test(v.url)) continue;
      var rate = v.bitrate || v.bit_rate || 0;
      if (!best || rate > best.rate) best = { url: v.url, rate: rate };
    }
    // macOS plays the HLS stream too, when there's no plain file.
    var url = best ? best.url : stream;
    if (!url) return;
    var id = mediaId(url) || mediaId(poster);
    if (id) files.set(id, url);
    var key = posterKey(poster);
    if (key) files.set(key, url);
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
  function requested(u) {
    u = String(u || '');
    if (!/^https?:\/\/[^?]+\.m3u8(\?|$)/i.test(u) || /\/pl\/(?:avc1|mp4a|hevc)\//i.test(u)) return;
    var id = mediaId(u);
    if (id && !files.has(id)) files.set(id, u);
    for (var i = 0; i < streams.length; i++) if (streams[i].url === u) return;
    streams.push({ url: u, id: id, claimed: false });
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
  function claim(url) {
    for (var i = 0; i < streams.length; i++) if (streams[i].url === url) streams[i].claimed = true;
    return url;
  }
  function lookUp(v, guess) {
    var posters = postersFor(v);
    for (var i = 0; i < posters.length; i++) {
      var id = mediaId(posters[i]);
      if (id && files.has(id)) return claim(files.get(id));
      var key = posterKey(posters[i]);
      if (key && files.has(key)) return claim(files.get(key));
    }
    // No way to match it up: only when exactly one playlist is unaccounted for is it surely this video's.
    var open = streams.filter(function (s) { return !s.claimed; });
    return guess && open.length === 1 ? claim(open[0].url) : null;
  }
  // The file macOS should play for a video this engine can't, or null.
  function fileFor(v) {
    var src = v.currentSrc || v.src || '';
    if (!src) { var s = v.querySelector('source[src]'); if (s) src = s.src; }
    // A stream the page feeds in itself (Media Source), or none because the page gave up on the format.
    if (!src || /^blob:/i.test(src)) {
      var known = tracked.get(v);
      if (known && known.src === src) return known.url;
      // Only a stream the page fed in (Media Source) is surely a failed playlist; no source may be one still loading.
      return files.size || streams.length ? lookUp(v, !!src) : null;
    }
    if (!/^https?:/i.test(src)) return null;
    var failed = (v.error && v.error.code === 4) || v.networkState === 3;
    if (!failed) return null;
    // Its playlist is accounted for: it plays this file instead.
    var own = mediaId(src);
    for (var i = 0; i < streams.length; i++) if (own && streams[i].id === own) streams[i].claimed = true;
    return src;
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
  // are looked up again each second; where they are is read every time, since the strip scrolls.
  function clipFor(t, v, r) {
    var now = Date.now();
    if (!t.clippers || now - t.clippersAt > 1000) { t.clippers = clippersFor(v); t.clippersAt = now; }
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
  function report() {
    var seen = new Set();
    var videos = document.getElementsByTagName('video');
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
      }
      t.src = v.currentSrc || v.src || '';
      var r = v.getBoundingClientRect();
      var cs = getComputedStyle(v);
      var hidden = cs.visibility === 'hidden' || cs.display === 'none' || document.visibilityState !== 'visible';
      var c = clipFor(t, v, r);
      var m = {
        type: 'video', id: t.id, url: url, page: location.href,
        x: r.left, y: r.top, w: r.width, h: r.height,
        cx: c.x, cy: c.y, cw: c.w, ch: c.h,
        vw: document.documentElement.clientWidth || innerWidth, vh: innerHeight,
        radius: radiusFor(v), fill: cs.objectFit === 'cover', hidden: hidden,
        muted: v.muted || autoplaySite, loop: v.loop || /\/tweet_video\//.test(url),
        autoplay: v.autoplay || autoplaySite
      };
      var key = [m.x, m.y, m.w, m.h, m.cx, m.cy, m.cw, m.ch, m.vw, m.vh, m.radius, m.hidden].map(Math.round).join(',');
      if (key !== t.last) { t.last = key; post(m); }
    }
    tracked.forEach(function (t, v) {
      if (!seen.has(v)) { post({ type: 'gone', id: t.id }); tracked.delete(v); }
    });
  }
  // Every frame while native videos are on the page, so they follow scrolling; otherwise twice a second.
  var scheduled = false;
  function tick() {
    scheduled = false;
    try { report(); } catch (e) {}
    if (tracked.size) { scheduled = true; requestAnimationFrame(tick); }
  }
  function soon() { if (!scheduled) { scheduled = true; requestAnimationFrame(tick); } }
  setInterval(soon, 500);
  document.addEventListener('error', soon, true);
  document.addEventListener('visibilitychange', soon);
  addEventListener('pagehide', function () { tracked.forEach(function (t) { post({ type: 'gone', id: t.id }); }); tracked.clear(); });
})
"""#
}
