// scripts/godot-top-level-host.js — inlined into every Godot export's index.html by patch-godot-html.py.
//
// A Godot bundle talks to its host with window.parent.postMessage: it asks for the session event stream
// (SD_SSE_SUBSCRIBE) and sends its writes and reads as SD_API_REQUEST. Inside an iframe the shell answers.
// Godot bundles need cross-origin isolation, so on a mesh they open as a TOP-LEVEL tab, where
// window.parent === window: those messages land on the page itself and nobody answers.
//
// This is that answer. It runs only for a top-level page served under /_remotes/ (the mesh's bundle path);
// embedded (the shell, or the standalone app's host) and the standalone paths are untouched. It does what the
// shell's bridge does: one EventSource for the session, every channel relayed back as SD_SSE_EVENT, and a
// small allow-list of API calls forwarded to the games BFF at /games/api with the member's cookie.
(function () {
  'use strict';
  if (window.__hugTopLevelHost) return;
  if (window.parent !== window) return;
  if (window.location.pathname.indexOf('/_remotes/') !== 0) return;
  window.__hugTopLevelHost = true;

  var BASE = '/games';
  var CHANNELS = ['movement', 'world', 'character', 'time', 'scene', 'input', 'audio', 'wasm-console', 'session-control'];
  var ALLOWED_POST = /^\/api\/(controls|input)\/\d+$|^\/api\/view$/;
  var ALLOWED_GET = /^\/api\/sessions\/[\w-]+$/;
  var source = null;

  function reply(msg) { window.postMessage(msg, '*'); }
  function respond(requestId, status, body) {
    reply({ type: 'SD_API_RESPONSE', payload: { requestId: requestId, status: status, body: body } });
  }

  function closeStream() { if (source) { source.close(); source = null; } }

  function subscribe(sessionId) {
    closeStream();
    if (!sessionId) return; // a session stream needs a session
    var es = new EventSource(BASE + '/api/game/stream?sessionId=' + encodeURIComponent(sessionId), { withCredentials: true });
    CHANNELS.forEach(function (ch) {
      es.addEventListener(ch, function (e) {
        var payload;
        try { payload = JSON.parse(e.data); } catch (_) { payload = e.data; }
        reply({ type: 'SD_SSE_EVENT', payload: { type: ch, payload: payload } });
      });
    });
    source = es;
  }

  function apiRequest(p) {
    var requestId = p.requestId, path = p.path;
    if (typeof requestId !== 'number' || typeof path !== 'string') return;
    var method = String(p.method || 'POST').toUpperCase();
    var allowed = method === 'POST' ? ALLOWED_POST.test(path) : (method === 'GET' && ALLOWED_GET.test(path));
    if (!allowed) { respond(requestId, 403, null); return; }
    var headers = { 'Content-Type': 'application/json', Accept: 'application/json' };
    if (typeof p.sessionId === 'string' && p.sessionId) headers['X-Session-Id'] = p.sessionId;
    var init = { method: method, headers: headers, credentials: 'include' };
    if (method === 'POST') init.body = JSON.stringify(p.body == null ? null : p.body);
    fetch(BASE + path, init)
      .then(function (res) {
        return res.json().then(function (b) { respond(requestId, res.status, b); },
                               function () { respond(requestId, res.status, null); });
      })
      .catch(function () { respond(requestId, 0, null); });
  }

  window.addEventListener('message', function (ev) {
    if (ev.source !== window) return; // only the page's own messages (what a bundle posts to "its parent")
    var d = ev.data;
    if (!d || typeof d !== 'object') return;
    if (d.type === 'SD_SSE_SUBSCRIBE') subscribe(String((d.payload && d.payload.sessionId) || ''));
    else if (d.type === 'SD_SSE_UNSUBSCRIBE') closeStream();
    else if (d.type === 'SD_API_REQUEST' && d.payload) apiRequest(d.payload);
  });
})();
