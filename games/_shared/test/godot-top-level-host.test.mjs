// scripts/godot-top-level-host.js is inlined into every Godot export (patch-godot-html.py). It answers a
// bundle's "parent" messages when the bundle is a top-level tab on a mesh. Run against a fake window.
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import vm from 'node:vm';

const here = dirname(fileURLToPath(import.meta.url));
const repo = join(here, '..', '..', '..');
const SRC = readFileSync(join(repo, 'scripts', 'godot-top-level-host.js'), 'utf8');

let pass = 0, fail = 0;
const ok = (c, m) => { if (c) pass++; else { fail++; console.log(`  FAIL  ${m}`); } };

/** A fake page: top-level unless `embedded`. posted = what window.postMessage received. */
function page({ path = '/_remotes/wasm-fragment/cave/index.html', embedded = false, fetchImpl } = {}) {
  const listeners = [], posted = [], sources = [], fetches = [];
  const win = {
    location: { pathname: path },
    addEventListener: (t, fn) => { if (t === 'message') listeners.push(fn); },
    postMessage: (m) => { posted.push(m); },
  };
  win.parent = embedded ? {} : win;
  class ES {
    constructor(url, opts) { this.url = url; this.opts = opts; this.h = {}; this.closed = false; sources.push(this); }
    addEventListener(t, fn) { this.h[t] = fn; }
    close() { this.closed = true; }
  }
  const ctx = vm.createContext({
    window: win, EventSource: ES, encodeURIComponent, JSON, String, Object, RegExp, Promise,
    fetch: (url, init) => { fetches.push({ url, init }); return (fetchImpl || (async () => ({ status: 200, json: async () => ({ ok: true }) })))(url, init); },
  });
  vm.runInContext(SRC, ctx);
  const send = (data, source = win) => listeners.forEach((fn) => fn({ data, source }));
  return { win, send, posted, sources, fetches, listeners };
}
const tick = () => new Promise((r) => setTimeout(r, 10));

// 1. Not a mesh top-level page: no listener at all.
ok(page({ embedded: true }).listeners.length === 0, 'embedded (a parent exists): installs nothing');
ok(page({ path: '/index.html' }).listeners.length === 0, 'standalone path (not under /_remotes/): installs nothing');

// 2. Subscribe opens the session stream with the cookie and relays every channel as SD_SSE_EVENT.
{
  const p = page();
  p.send({ type: 'SD_SSE_SUBSCRIBE', payload: { sessionId: 'S 1' } });
  ok(p.sources.length === 1 && p.sources[0].url === '/games/api/game/stream?sessionId=S%201', 'subscribe: session stream URL');
  ok(p.sources[0].opts && p.sources[0].opts.withCredentials === true, 'subscribe: sends the cookie');
  p.sources[0].h['movement']({ data: '{"slot":1,"x":2}' });
  ok(JSON.stringify(p.posted.at(-1)) === JSON.stringify({ type: 'SD_SSE_EVENT', payload: { type: 'movement', payload: { slot: 1, x: 2 } } }), 'movement relayed with parsed payload');
  p.send({ type: 'SD_SSE_SUBSCRIBE', payload: { sessionId: 'B' } });
  ok(p.sources[0].closed && p.sources.length === 2, 'a second subscribe replaces the stream');
  p.send({ type: 'SD_SSE_UNSUBSCRIBE' });
  ok(p.sources[1].closed, 'unsubscribe closes it');
  const n = page(); n.send({ type: 'SD_SSE_SUBSCRIBE', payload: { sessionId: '' } });
  ok(n.sources.length === 0, 'no session id: no stream');
}

// 3. Messages from elsewhere are ignored.
{
  const p = page();
  p.send({ type: 'SD_SSE_SUBSCRIBE', payload: { sessionId: 'A' } }, {});
  ok(p.sources.length === 0, 'a message whose source is not the page is ignored');
}

// 4. API: allow-listed writes and the one session read are forwarded; everything else is a 403.
{
  const p = page();
  p.send({ type: 'SD_API_REQUEST', payload: { requestId: 1, method: 'POST', path: '/api/controls/5', sessionId: 'S1', body: { action: 'JUMP' } } });
  await tick();
  ok(p.fetches[0].url === '/games/api/controls/5' && p.fetches[0].init.method === 'POST', 'POST controls forwarded to /games/api');
  ok(p.fetches[0].init.headers['X-Session-Id'] === 'S1' && p.fetches[0].init.credentials === 'include', 'session header + cookie');
  ok(p.fetches[0].init.body === '{"action":"JUMP"}', 'body forwarded');
  ok(JSON.stringify(p.posted.at(-1)) === JSON.stringify({ type: 'SD_API_RESPONSE', payload: { requestId: 1, status: 200, body: { ok: true } } }), 'response relayed');
  p.send({ type: 'SD_API_REQUEST', payload: { requestId: 2, method: 'GET', path: '/api/sessions/abc-DEF_9' } });
  await tick();
  ok(p.fetches[1].url === '/games/api/sessions/abc-DEF_9' && p.fetches[1].init.method === 'GET' && !('body' in p.fetches[1].init), 'GET own session forwarded, no body');
  const before = p.fetches.length;
  p.send({ type: 'SD_API_REQUEST', payload: { requestId: 3, method: 'POST', path: '/api/admin/stats', body: {} } });
  p.send({ type: 'SD_API_REQUEST', payload: { requestId: 4, method: 'DELETE', path: '/api/controls/5' } });
  p.send({ type: 'SD_API_REQUEST', payload: { requestId: 5, method: 'GET', path: '/api/users/search' } });
  await tick();
  ok(p.fetches.length === before, 'anything else is not fetched');
  ok(p.posted.filter((m) => m.type === 'SD_API_RESPONSE' && [3, 4, 5].includes(m.payload.requestId)).every((m) => m.payload.status === 403), '... and answered 403');
}
{
  const p = page({ fetchImpl: async () => { throw new Error('offline'); } });
  p.send({ type: 'SD_API_REQUEST', payload: { requestId: 9, method: 'POST', path: '/api/input/3', body: {} } });
  await tick();
  ok(p.posted.at(-1).payload.status === 0, 'a network failure answers status 0');
}

// 5. The patcher inlines it once, and only after the engine line. It is a python3 script: the
// release workflow runs this directory in node:22-alpine, which has no python3, so there the
// section is reported and skipped (the PR checks run it with python3 present).
const HAVE_PYTHON = spawnSync('python3', ['--version']).status === 0;
if (!HAVE_PYTHON) console.log('  note  python3 not available here: skipping the patch-godot-html.py checks (run in the PR checks)');
if (HAVE_PYTHON) {
  const dir = mkdtempSync(join(tmpdir(), 'tlh-'));
  const html = join(dir, 'index.html');
  writeFileSync(html, '<script>\nconst GODOT_CONFIG = {"fileSizes":{"index.pck":1}};\nconst engine = new Engine(GODOT_CONFIG);\nengine.startGame();\n</script>');
  const run = () => spawnSync('python3', [join(repo, 'scripts', 'patch-godot-html.py'), html], { encoding: 'utf8' });
  ok(run().status === 0, 'patcher runs');
  const once = readFileSync(html, 'utf8');
  ok((once.match(/__hugTopLevelHost = true/g) || []).length === 1, 'host bridge inlined');
  ok(once.indexOf('new Engine(GODOT_CONFIG);') < once.indexOf('__hugTopLevelHost'), 'after engine construction');
  ok(/apiBase \+ '\/chapters\/'/.test(once), 'scene prefetch uses the mesh-aware base');
  run();
  ok(readFileSync(html, 'utf8') === once, 'second run changes nothing');
  // a page patched by an older run (bare /api prefetch, no host bridge) is upgraded in place
  writeFileSync(html, "<script>\nconst engine = new Engine(GODOT_CONFIG);\nvar _twSceneReady = 1; fetch('/api/chapters/' + chapterId + '/scene')\n</script>");
  run();
  const up = readFileSync(html, 'utf8');
  ok(!up.includes("fetch('/api/chapters/'") && up.includes('/games/api') && up.includes('__hugTopLevelHost'), 'an old patched page is upgraded');
}

console.log(`godot-top-level-host: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
