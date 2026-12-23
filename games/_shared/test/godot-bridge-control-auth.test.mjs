// Guard: the control POST a Godot bridge sends carries the player's sign-in
// header, and the bridge shipped in the Three Wizards bundles is the one in
// source (hugmesh-games#27).
//
// game_bridge.gd builds the control POST as a JavaScript snippet and hands it
// to JavaScriptBridge.eval. A bridge that reads the token from the wrong store,
// or drops the header, sends POST /api/controls/** with no Authorization
// header. The BFF answers 401, the snippet's fetch swallows it, and nothing in
// the game or the page shows it.
//
// godot-bridge-auth-storage.test.mjs checks the source text. This test RUNS
// the snippet instead, in a sandbox with a fake parent window and a fake
// fetch, and asserts on the request it makes:
//  1. token in the parent's localStorage → `Authorization: Bearer <token>`;
//  2. token only in the parent's sessionStorage (per-tab fallback) → the same;
//  3. no token, or a parent whose storage throws (cross-origin) → the POST
//     still goes out, with no Authorization header and no "Bearer " stub.
//
// It runs the snippet from three places:
//  - games/three-wizards-in-a-trenchcoat/scripts/game_bridge.gd (source);
//  - the rpg-builder template's game_bridge.gd (the bridge every RPG maker
//    export ships);
//  - the compiled scripts/game_bridge.gdc inside the shipped cave and field
//    index.pck bundles. Godot stores the snippet there as a string constant of
//    the zstd-compressed tokenized script, so it is read out byte for byte.
//    It must equal the source snippet: a bundle exported before a bridge
//    change still runs the old code in every browser.
import { readFileSync, existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import vm from 'node:vm';
import zlib from 'node:zlib';
import { readPckDirectory } from '../../../scripts/verify-godot-pck.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const repo = join(here, '..', '..', '..');               // games/_shared/test → repo root
const levels = join(repo, 'backend', 'src', 'main', 'resources', 'assets', 'levels');

let pass = 0, fail = 0;
const ok = (c, m) => { if (c) { pass++; } else { fail++; console.log(`  FAIL  ${m}`); } };

// ── snippet extraction ───────────────────────────────────────────────────────

// The JavaScriptBridge.eval("""…""") block of a .gd source that POSTs to
// /api/controls/. The block holds no backslash, so the triple-quoted literal's
// text is its value as written.
function snippetFromSource(gd) {
  const re = /JavaScriptBridge\.eval\("""([\s\S]*?)"""/g;
  const found = [];
  for (let m; (m = re.exec(gd)); ) if (m[1].includes('/api/controls/')) found.push(m[1]);
  return found;
}

// GDScript tokenized script (.gdc, Godot 4 binary tokenizer): "GDSC", u32
// version, u32 decompressed size, then a zstd frame (size 0 = not compressed).
// A String constant is stored as its UTF-8 bytes after a u32 length, so the
// snippet is found by its first line and read back by that length.
function snippetsFromGdc(gdc) {
  if (gdc.subarray(0, 4).toString('latin1') !== 'GDSC') throw new Error('not a GDSC script');
  const size = gdc.readUInt32LE(8);
  const raw = size === 0 ? gdc.subarray(12) : zlib.zstdDecompressSync(gdc.subarray(12));
  if (size !== 0 && raw.length !== size) throw new Error(`decompressed ${raw.length} B, header says ${size}`);
  const found = [];
  const head = Buffer.from('\n(function(){');
  for (let at = raw.indexOf(head); at >= 0; at = raw.indexOf(head, at + 1)) {
    if (at < 4) continue;
    const len = raw.readUInt32LE(at - 4);
    if (len <= 0 || at + len > raw.length) continue;
    const text = raw.subarray(at, at + len).toString('utf8');
    if (text.includes('/api/controls/')) found.push(text);
  }
  return found;
}

function snippetFromPck(pckPath) {
  const buf = readFileSync(pckPath);
  const dir = readPckDirectory(buf);
  const e = dir.entries.find((x) => x.path === 'scripts/game_bridge.gdc');
  if (!e) throw new Error('no scripts/game_bridge.gdc in the pack');
  return snippetsFromGdc(buf.subarray(e.offset, e.offset + e.size));
}

// GDScript's String % [args] for the %s / %d the snippets use.
function gdFormat(tpl, args) {
  let i = 0;
  const out = tpl.replace(/%([sd%])/g, (_, k) => {
    if (k === '%') return '%';
    if (i >= args.length) throw new Error('not enough format arguments');
    const v = args[i++];
    return k === 'd' ? String(Math.trunc(Number(v))) : String(v);
  });
  if (i !== args.length) throw new Error(`format used ${i} of ${args.length} arguments`);
  return out;
}

// ── sandbox ──────────────────────────────────────────────────────────────────

function store(entries) {
  const m = new Map(Object.entries(entries));
  return { getItem: (k) => (m.has(k) ? m.get(k) : null) };
}
const throwingStore = { getItem() { const e = new Error('Blocked a frame'); e.name = 'SecurityError'; throw e; } };

// Runs one snippet and returns the fetch calls it made.
function run(js, { local = {}, session = {}, storageThrows = false,
                   pathname = '/_remotes/wasm-fragment/cave/index.html', search = '', host = 'games.example' } = {}) {
  const calls = [];
  const parent = {
    localStorage: storageThrows ? throwingStore : store(local),
    sessionStorage: storageThrows ? throwingStore : store(session),
    postMessage() {},
  };
  const ctx = {
    window: { location: { pathname, search, host }, parent },
    URLSearchParams,
    JSON,
    encodeURIComponent,
    console: { warn() {}, log() {} },
    fetch(url, init) {
      calls.push({ url, init });
      return Promise.resolve({ status: 200, ok: true });
    },
  };
  vm.runInNewContext(js, ctx, { timeout: 1000 });
  return calls;
}

const auth = (value) => JSON.stringify({ accessToken: value, refreshToken: 'r' });

function header(init, name) {
  const h = (init && init.headers) || {};
  for (const k of Object.keys(h)) if (k.toLowerCase() === name.toLowerCase()) return h[k];
  return undefined;
}

// The three cases, for one snippet already formatted with its arguments.
function checkSnippet(label, js) {
  const tok = 'eyJ.test-token.sig';

  let calls = run(js, { local: { tw_auth: auth(tok) } });
  ok(calls.length === 1, `${label}: one fetch with the token in localStorage (got ${calls.length})`);
  const c = calls[0] || {};
  ok(/\/api\/controls\//.test(c.url || ''), `${label}: the fetch goes to /api/controls/ (got ${c.url})`);
  ok((c.init || {}).method === 'POST', `${label}: the fetch is a POST`);
  ok(header(c.init, 'Authorization') === `Bearer ${tok}`,
    `${label}: localStorage token → Authorization: Bearer <token> (got ${header(c.init, 'Authorization')})`);

  calls = run(js, { session: { tw_auth: auth(tok) } });
  ok(calls.length === 1 && header(calls[0].init, 'Authorization') === `Bearer ${tok}`,
    `${label}: sessionStorage-only token → Authorization: Bearer <token>`);

  calls = run(js, { local: { tw_auth: auth('from-local') }, session: { tw_auth: auth('from-session') } });
  ok(calls.length === 1 && header(calls[0].init, 'Authorization') === 'Bearer from-local',
    `${label}: localStorage wins over sessionStorage`);

  calls = run(js, {});
  ok(calls.length === 1, `${label}: no token → the POST still goes out`);
  ok(calls.length === 1 && header(calls[0].init, 'Authorization') === undefined,
    `${label}: no token → no Authorization header (got ${calls[0] && header(calls[0].init, 'Authorization')})`);

  calls = run(js, { storageThrows: true });
  ok(calls.length === 1 && header(calls[0].init, 'Authorization') === undefined,
    `${label}: parent storage throws (cross-origin) → POST without Authorization`);
}

const BODY = '{"action":"MOVE_UP","pressed":true,"timestamp":1}';

// ── 1. three-wizards source ──────────────────────────────────────────────────
const twGd = join(repo, 'games', 'three-wizards-in-a-trenchcoat', 'scripts', 'game_bridge.gd');
ok(existsSync(twGd), 'three-wizards game_bridge.gd exists (moved? update this guard)');
const twSnips = existsSync(twGd) ? snippetFromSource(readFileSync(twGd, 'utf8')) : [];
ok(twSnips.length === 1, `three-wizards source has one control-POST snippet (found ${twSnips.length})`);
const twSource = twSnips[0];
if (twSource) {
  checkSnippet('three-wizards source', gdFormat(twSource, [BODY]));
  // Mesh mode: the bundle runs as a top-level page under /_remotes/ and scopes
  // the write to the table session; the sign-in header must ride along.
  const calls = run(gdFormat(twSource, [BODY]), {
    local: { tw_auth: auth('mesh-tok') }, search: '?session_id=s-1&character_id=7',
  });
  const c = calls[0] || {};
  ok(c.url === '/games/api/controls/7', `three-wizards source, mesh mode: POST /games/api/controls/7 (got ${c.url})`);
  ok(header(c.init, 'Authorization') === 'Bearer mesh-tok', 'three-wizards source, mesh mode: Authorization header present');
  ok(header(c.init, 'X-Session-Id') === 's-1', 'three-wizards source, mesh mode: X-Session-Id present');
}

// ── 2. rpg-builder template (every RPG maker export ships it) ────────────────
const tplGd = join(repo, 'rpg-builder', 'src', 'main', 'resources', 'godot-template', 'scripts', 'game_bridge.gd');
ok(existsSync(tplGd), 'rpg-builder template game_bridge.gd exists (moved? update this guard)');
const tplSnips = existsSync(tplGd) ? snippetFromSource(readFileSync(tplGd, 'utf8')) : [];
ok(tplSnips.length === 1, `rpg-builder template has one control-POST snippet (found ${tplSnips.length})`);
if (tplSnips[0]) {
  // % [_session_id, _character_id, body]
  checkSnippet('rpg-builder template', gdFormat(tplSnips[0], ['s-1', 7, BODY]));
}

// ── 3. the shipped cave and field bundles ────────────────────────────────────
for (const slug of ['cave', 'field']) {
  const pck = join(levels, slug, 'index.pck');
  ok(existsSync(pck), `${slug}/index.pck is committed`);
  if (!existsSync(pck)) continue;
  let snips = [];
  try { snips = snippetFromPck(pck); } catch (e) { ok(false, `${slug}/index.pck: ${e.message}`); continue; }
  ok(snips.length === 1, `${slug}/index.pck game_bridge.gdc has one control-POST snippet (found ${snips.length})`);
  if (!snips[0]) continue;
  checkSnippet(`${slug} bundle`, gdFormat(snips[0], [BODY]));
  ok(twSource !== undefined && snips[0] === twSource,
    `${slug}/index.pck ships the source control-POST snippet (re-export with make build-rust && make build-godot)`);
}

// The extractor's own teeth: a .gdc built from the source snippet parses back
// to it, and a pack-level miss is not silent.
if (twSource) {
  const s = Buffer.from(twSource, 'utf8');
  const len = Buffer.alloc(4); len.writeUInt32LE(s.length);
  const body = Buffer.concat([Buffer.from([0, 0, 0, 0, 4, 0, 0, 0]), len, s, Buffer.alloc(4)]);
  const hdr = Buffer.alloc(12); hdr.write('GDSC', 0, 'latin1'); hdr.writeUInt32LE(101, 4); hdr.writeUInt32LE(body.length, 8);
  const gdc = Buffer.concat([hdr, zlib.zstdCompressSync(body)]);
  const back = snippetsFromGdc(gdc);
  ok(back.length === 1 && back[0] === twSource, 'extractor round-trips a snippet through a synthetic .gdc');
  ok(snippetsFromGdc(Buffer.concat([hdr.subarray(0, 8), Buffer.alloc(4), Buffer.from('nothing here')])).length === 0,
    'extractor finds nothing in a .gdc without the snippet');
}

console.log(`${fail ? 'FAIL' : 'ok'} godot-bridge-control-auth: ${pass} passed, ${fail} failed`);
if (fail) process.exit(1);
