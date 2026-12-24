#!/usr/bin/env node
// Browser probe for the host shell's Content-Security-Policy (games #36,
// decision 023).
//
// Serves the BUILT host + every federated remote through the REAL
// frontend/nginx.conf (only upstream addresses, the html root and the
// listen address are rewritten), with a tiny stand-in for the BFF, then
// loads every host route in headless Chromium once per policy variant:
//
//   baseline        the pre-#36 header (every unsafe token present)
//   -<token>        baseline with ONE token removed, one variant per token
//   shipped         whatever frontend/nginx.conf carries today
//   shipped-<token> the shipped header with one more token removed
//
// For each (variant, route) it records whether the page booted (the
// router reached the route and set its title, app-root rendered) and
// every CSP violation (securitypolicyviolation events in every frame,
// plus "Refused to ..." console lines). A token is NEEDED when removing
// it breaks a route or adds violations that the baseline does not have.
//
// Exit status: non-zero when the SHIPPED header breaks a route that the
// baseline boots, or raises any CSP violation at all. That is the gate
// that keeps the strict header honest.
//
// Usage (CI runs this inside the Playwright image; see ci.yml):
//   node tests/csp/probe-host-csp.mjs --dist frontend/dist --out csp-probe
//
// Needs: nginx on PATH, the built dist/ (host + remotes), and
// playwright-core resolvable from e2e/ (npm ci in e2e/).

import { spawn, execFileSync } from 'node:child_process';
import { createRequire } from 'node:module';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, '..', '..');

// ── args ────────────────────────────────────────────────────────────────
const args = Object.fromEntries(process.argv.slice(2).reduce((acc, a, i, all) => {
  if (a.startsWith('--')) acc.push([a.slice(2), all[i + 1] && !all[i + 1].startsWith('--') ? all[i + 1] : 'true']);
  return acc;
}, []));
const DIST = path.resolve(args.dist ?? path.join(REPO, 'frontend', 'dist'));
const OUT = path.resolve(args.out ?? path.join(REPO, 'csp-probe'));
const CONF = path.resolve(args.conf ?? path.join(REPO, 'frontend', 'nginx.conf'));
const SETTLE_MS = Number(args.settle ?? 3500);
const ONLY = args.variants ? new Set(args.variants.split(',')) : null;

const HOST_PORT = 18080;
const STUB_PORT = 18999;
const REMOTE_BASE_PORT = 19100;

// The header both nginx confs carried before #36. The inventory removes
// one token at a time from THIS, so the table answers "what breaks when
// token X goes" against the policy that was actually shipped.
export const BASELINE_CSP =
  "default-src 'self'; script-src 'self' 'unsafe-eval' 'unsafe-inline' blob:; " +
  "style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self' data:; " +
  "connect-src 'self'; worker-src 'self' blob:; frame-src 'self'; frame-ancestors 'self'; " +
  "form-action 'self'; base-uri 'self'; object-src 'none'; " +
  'report-uri /api/security/csp-report; report-to csp';

// Every remote the host proxies (/_remotes/<name>/ → <name>:8080 in the conf).
const REMOTES = [
  'login', 'admin', 'mod', 'publisher', 'games-rpg-maker', 'games-vn-maker',
  'games-three-wizards', 'games-dodecahedron', 'api-docs', 'registration',
  'banned', 'producer-registration',
];

// Host routes and the title the router sets once the route (and, for a
// remote route, its federated component) has loaded. A remote that fails
// to load leaves the title unset, so the title is the boot signal.
const ROUTES = [
  ['/', 'HugMesh Games'],
  ['/about', 'About — HugMesh Games'],
  ['/dashboard', 'Dashboard — HugMesh Games'],
  ['/friends', 'Friends — HugMesh Games'],
  ['/sessions/log', 'Session log — HugMesh Games'],
  ['/banned', 'Account suspended — HugMesh Games'],
  ['/login', 'Sign in — HugMesh Games', { signedOut: true }],
  ['/admin', 'Admin — HugMesh Games'],
  ['/admin/games', 'Game uploads — HugMesh Games'],
  ['/admin/sessions', 'Live sessions — HugMesh Games'],
  ['/admin/session-log', 'Sessions by game — HugMesh Games'],
  ['/admin/docs', 'API docs — HugMesh Games'],
  ['/mod', 'Moderator — HugMesh Games'],
  ['/publisher', 'Publisher — HugMesh Games'],
  ['/rpg-maker', 'RPG Maker — HugMesh Games'],
  ['/vn-maker', 'Visual Novel Maker — HugMesh Games'],
];

// Game remotes are mounted by the home page, not by a route. The probe
// loads each one's exposed module through the host's federation runtime
// (the same call RemoteLoaderService makes) under the policy in force.
const GAME_MODULES = [
  ['games-three-wizards', './GameRoot'],
  ['games-dodecahedron', './GameRoot'],
];

// ── policy helpers ──────────────────────────────────────────────────────
export function parseCsp(value) {
  return value.split(';').map(s => s.trim()).filter(Boolean).map(d => {
    const [name, ...srcs] = d.split(/\s+/);
    return { name, srcs };
  });
}
export function formatCsp(dirs) {
  return dirs.map(d => [d.name, ...d.srcs].join(' ')).join('; ');
}
export function withoutToken(value, directive, token) {
  const dirs = parseCsp(value).map(d => d.name === directive
    ? { name: d.name, srcs: d.srcs.filter(s => s !== token) } : d);
  return formatCsp(dirs);
}
export function unsafeTokens(value) {
  const out = [];
  for (const d of parseCsp(value)) {
    if (!/^(script|style)-src(-elem|-attr)?$/.test(d.name)) continue;
    for (const s of d.srcs) if (s !== "'self'") out.push([d.name, s]);
  }
  return out;
}
export function cspFromConf(text) {
  const m = text.match(/add_header\s+Content-Security-Policy\s+"([^"]+)"/);
  if (!m) throw new Error('no Content-Security-Policy add_header found');
  return m[1].replace(/\s+/g, ' ').trim();
}

// ── nginx config ────────────────────────────────────────────────────────
function buildNginxConf(work, htmlRoot, csp) {
  let conf = fs.readFileSync(CONF, 'utf8');
  const ports = {};
  let next = REMOTE_BASE_PORT;
  conf = conf.replace(/proxy_pass http:\/\/([a-z0-9-]+):8080/g, (_, name) => {
    if (name === 'api' || name === 'rpg-builder' || name === 'vn-builder') {
      return `proxy_pass http://127.0.0.1:${STUB_PORT}`;
    }
    if (!(name in ports)) ports[name] = next++;
    return `proxy_pass http://127.0.0.1:${ports[name]}`;
  });
  conf = conf
    .replace(/^\s*listen\s+\[::\]:8080[^;]*;/m, '')
    .replace(/listen\s+8080[^;]*;/, `listen 127.0.0.1:${HOST_PORT};`)
    .replace(/root\s+\/usr\/share\/nginx\/html;/, `root ${htmlRoot};`)
    .replace(/alias\s+\/usr\/share\/nginx\/docs\/;/, `alias ${path.join(work, 'docs')}/;`);
  if (csp !== null) {
    conf = conf.replace(/(add_header\s+Content-Security-Policy\s+)"[^"]+"/, `$1"${csp}"`);
  }

  const remoteServers = Object.entries(ports).map(([name, port]) => {
    let root;
    if (name === 'wasm-fragment') {
      root = path.join(REPO, 'backend', 'src', 'main', 'resources', 'assets', 'levels');
    } else {
      root = path.join(DIST, name, 'browser');
    }
    return `  server { listen 127.0.0.1:${port}; root ${root}; location / { try_files $uri $uri/ =404; } }`;
  }).join('\n');

  const user = process.getuid && process.getuid() === 0 ? 'user root;' : '';
  const mime = ['/etc/nginx/mime.types', '/usr/local/etc/nginx/mime.types'].find(f => fs.existsSync(f));
  return `${user}
worker_processes 1;
pid ${work}/nginx.pid;
error_log ${work}/error.log warn;
events { worker_connections 1024; }
http {
  ${mime ? `include ${mime};` : ''}
  default_type application/octet-stream;
  access_log off;
  client_body_temp_path ${work}/body;
  proxy_temp_path ${work}/proxy;
  fastcgi_temp_path ${work}/fastcgi;
  uwsgi_temp_path ${work}/uwsgi;
  scgi_temp_path ${work}/scgi;
${conf}
${remoteServers}
}
`;
}

async function startNginx(work, confText) {
  fs.writeFileSync(path.join(work, 'nginx.conf'), confText);
  execFileSync('nginx', ['-t', '-q', '-p', work, '-c', path.join(work, 'nginx.conf')], { stdio: 'inherit' });
  const proc = spawn('nginx', ['-p', work, '-c', path.join(work, 'nginx.conf'), '-g', 'daemon off;'], { stdio: 'inherit' });
  for (let i = 0; i < 50; i++) {
    try { await fetchStatus(`http://127.0.0.1:${HOST_PORT}/about`); return proc; } catch { await sleep(100); }
  }
  throw new Error('nginx did not come up; see ' + path.join(work, 'error.log'));
}
async function stopNginx(proc) {
  if (!proc || proc.exitCode !== null) return;
  const done = new Promise(r => proc.once('exit', r));
  proc.kill('SIGQUIT');
  await Promise.race([done, sleep(5000)]);
  if (proc.exitCode === null) proc.kill('SIGKILL');
}

// ── the html root: the built host, post-processed like frontend/Dockerfile ──
function prepareHtml(work) {
  const src = path.join(DIST, 'hugmesh-games-frontend', 'browser');
  if (!fs.existsSync(path.join(src, 'index.html'))) throw new Error(`no built host at ${src}`);
  const dst = path.join(work, 'html');
  fs.cpSync(src, dst, { recursive: true });
  const idx = path.join(dst, 'index.html');
  // Mirrors the `RUN sed -i ...` step in frontend/Dockerfile, so the
  // probe sees the same index.html the image ships.
  const html = fs.readFileSync(idx, 'utf8')
    .replace(/<link rel="modulepreload"[^>]*>/g, '')
    .replace(/<script type="module" src="(polyfills[^"]*)"/g, '<script type="module-shim" src="$1"')
    .replace(/<script type="esms-options">[^<]*<\/script>/g, '');
  fs.writeFileSync(idx, html);
  fs.mkdirSync(path.join(work, 'docs'), { recursive: true });
  return dst;
}

// ── BFF stand-in ────────────────────────────────────────────────────────
function startStub(reports) {
  const manifest = {
    generatedAt: new Date(0).toISOString(),
    remotes: [
      ...['login', 'admin', 'mod', 'publisher', 'games-rpg-maker', 'games-vn-maker', 'api-docs',
        'registration', 'banned', 'producer-registration'].map(slug => ({
        slug, kind: 'remote-shell', remoteEntryUrl: `/_remotes/${slug}/remoteEntry.json`,
      })),
      { slug: 'games-three-wizards', kind: 'remote-game', gameSlug: 'three-wizards',
        remoteEntryUrl: '/_remotes/games-three-wizards/remoteEntry.json', exposedModule: './GameRoot' },
      { slug: 'games-dodecahedron', kind: 'remote-game', gameSlug: 'dodecahedron',
        remoteEntryUrl: '/_remotes/games-dodecahedron/remoteEntry.json', exposedModule: './GameRoot' },
    ],
  };
  const server = http.createServer((req, res) => {
    const url = new URL(req.url, 'http://stub');
    let body = '';
    req.on('data', c => { body += c; });
    req.on('end', () => {
      const json = (code, obj) => { res.writeHead(code, { 'content-type': 'application/json' }); res.end(JSON.stringify(obj)); };
      if (url.pathname === '/api/security/csp-report') { reports.push(body); res.writeHead(204); return res.end(); }
      if (url.pathname === '/api/federation/manifest') return json(200, manifest);
      // The /banned page sends a signed-in user who is NOT banned back to
      // '/', so answer "banned" only to requests made from that page.
      if (url.pathname === '/api/me/ban-status') {
        const from = (() => { try { return new URL(req.headers.referer ?? '').pathname; } catch { return ''; } })();
        return json(200, from === '/banned' ? { banned: true, reason: 'csp probe' } : { banned: false });
      }
      if (url.pathname.includes('/stream')) { res.writeHead(204); return res.end(); }
      // Everything else: an empty, well-formed answer. Pages may show
      // "nothing here yet"; that's fine, the probe is about the policy.
      if (req.method === 'GET') return json(200, []);
      return json(200, {});
    });
  });
  return new Promise(r => server.listen(STUB_PORT, '127.0.0.1', () => r(server)));
}

// ── browser ─────────────────────────────────────────────────────────────
function fakeJwt() {
  const b64 = o => Buffer.from(JSON.stringify(o)).toString('base64url');
  return `${b64({ alg: 'none', typ: 'JWT' })}.${b64({
    sub: 'csp-probe', name: 'csp-probe', exp: 4102444800,
    roles: ['admin', 'games_admin', 'mod', 'publisher'],
  })}.sig`;
}

const INIT_SCRIPT = `
  (() => {
    window.__cspViolations = [];
    document.addEventListener('securitypolicyviolation', e => {
      window.__cspViolations.push({
        directive: e.effectiveDirective || e.violatedDirective,
        blocked: e.blockedURI || '',
        sample: (e.sample || '').slice(0, 80),
        source: (e.sourceFile || '') + (e.lineNumber ? ':' + e.lineNumber : ''),
        doc: location.href,
      });
    }, true);
  })();
`;

async function probeRoute(browser, route, expectTitle, opts, variant) {
  const ctx = await browser.newContext({ serviceWorkers: 'block' });
  await ctx.addInitScript(INIT_SCRIPT);
  if (!opts?.signedOut) {
    const stored = JSON.stringify({ accessToken: fakeJwt(), idToken: '', expiry: 4102444800000 });
    await ctx.addInitScript(`try { localStorage.setItem('tw_auth', ${JSON.stringify(stored)}); } catch {}`);
  }
  const page = await ctx.newPage();
  const refused = [];
  const errors = [];
  page.on('console', m => { const t = m.text(); if (/Refused to|Content Security Policy/i.test(t)) refused.push(t.slice(0, 240)); });
  page.on('pageerror', e => errors.push(String(e.message || e).slice(0, 240)));
  let navError = null;
  try {
    await page.goto(`http://127.0.0.1:${HOST_PORT}${route}`, { waitUntil: 'load', timeout: 30000 });
    await page.waitForFunction(t => document.title === t, expectTitle, { timeout: 15000 }).catch(() => {});
    await sleep(SETTLE_MS);
  } catch (e) { navError = String(e.message || e).slice(0, 240); }

  const state = await page.evaluate(() => ({
    title: document.title,
    rootChildren: document.querySelector('app-root')?.children.length ?? 0,
    shimNonce: !!document.querySelector('script[nonce]'),
  })).catch(() => ({ title: '', rootChildren: 0 }));

  const games = [];
  if (route === '/') {
    for (const [remoteName, exposedModule] of GAME_MODULES) {
      const r = await page.evaluate(async ({ remoteName, exposedModule }) => {
        const fn = globalThis.__HUGMESH_LOAD_REMOTE_MODULE__;
        if (!fn) return { ok: false, error: 'no federation runtime' };
        try { const m = await fn({ remoteName, exposedModule }); return { ok: true, exports: Object.keys(m).length }; }
        catch (e) { return { ok: false, error: String(e && e.message || e).slice(0, 200) }; }
      }, { remoteName, exposedModule }).catch(e => ({ ok: false, error: String(e.message || e) }));
      games.push({ remote: remoteName, ...r });
    }
    await sleep(500);
  }

  const violations = [];
  for (const f of page.frames()) {
    const v = await f.evaluate(() => window.__cspViolations || []).catch(() => []);
    violations.push(...v);
  }
  await ctx.close();

  const booted = !navError && state.title === expectTitle && state.rootChildren > 0
    && games.every(g => g.ok);
  return { variant, route, booted, title: state.title, navError, violations, refused, errors, games };
}

// ── main ────────────────────────────────────────────────────────────────
function variantsFor(shipped) {
  const list = [['baseline', BASELINE_CSP]];
  for (const [dir, tok] of unsafeTokens(BASELINE_CSP)) list.push([`baseline -${dir} ${tok}`, withoutToken(BASELINE_CSP, dir, tok)]);
  list.push(['shipped', shipped]);
  for (const [dir, tok] of unsafeTokens(shipped)) {
    if (tok.startsWith("'nonce-")) continue; // removing the nonce = removing all inline script; not a token to drop
    list.push([`shipped -${dir} ${tok}`, withoutToken(shipped, dir, tok)]);
  }
  return ONLY ? list.filter(([n]) => ONLY.has(n)) : list;
}

function sigOf(v) { return `${v.directive}|${v.blocked}|${v.sample}`; }

async function main() {
  const shipped = cspFromConf(fs.readFileSync(CONF, 'utf8'));
  const work = fs.mkdtempSync(path.join(process.env.CSP_PROBE_TMP || os.tmpdir(), 'csp-probe-'));
  for (const d of ['body', 'proxy', 'fastcgi', 'uwsgi', 'scgi']) fs.mkdirSync(path.join(work, d));
  const htmlRoot = prepareHtml(work);
  const reports = [];
  const stub = await startStub(reports);

  // --serve: bring up the shipped config + stub and stay up, so a person
  // can open http://127.0.0.1:18080/ in their own browser. No probing.
  if (args.serve) {
    await startNginx(work, buildNginxConf(work, htmlRoot, null));
    console.log(`serving the shipped header on http://127.0.0.1:${HOST_PORT}/ (work dir ${work}); Ctrl+C to stop`);
    return;
  }

  const require = createRequire(path.join(REPO, 'e2e', 'package.json'));
  const { chromium } = require('playwright-core');
  const browser = await chromium.launch({ headless: true });

  const results = [];
  const variants = variantsFor(shipped);
  try {
    for (const [name, csp] of variants) {
      const ng = await startNginx(work, buildNginxConf(work, htmlRoot, csp));
      try {
        const hdr = await fetchHeader(`http://127.0.0.1:${HOST_PORT}/`, 'content-security-policy');
        console.log(`\n== ${name}\n   ${hdr}`);
        for (const [route, title, opts] of ROUTES) {
          const r = await probeRoute(browser, route, title, opts, name);
          r.csp = csp;
          results.push(r);
          console.log(`   ${r.booted ? 'ok  ' : 'FAIL'} ${route.padEnd(20)} violations=${r.violations.length}` +
            (r.booted ? '' : `  title="${r.title}" ${r.navError ?? ''} ${r.games.filter(g => !g.ok).map(g => g.remote + ': ' + g.error).join('; ')}`));
          for (const v of dedupe(r.violations)) console.log(`        ${v.directive}  ${v.blocked}  ${v.sample}  ${v.source}`);
        }
      } finally { await stopNginx(ng); }
    }
  } finally {
    await browser.close();
    stub.close();
  }

  fs.mkdirSync(OUT, { recursive: true });
  fs.writeFileSync(path.join(OUT, 'results.json'), JSON.stringify({ shipped, baseline: BASELINE_CSP, results, reports: reports.length }, null, 2));
  const md = summarise(results, variants);
  fs.writeFileSync(path.join(OUT, 'inventory.md'), md);
  console.log('\n' + md);
  if (process.env.GITHUB_STEP_SUMMARY) fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY, md + '\n');

  // Gate: the shipped header must boot every route the baseline boots,
  // with zero violations.
  const base = new Map(results.filter(r => r.variant === 'baseline').map(r => [r.route, r]));
  const bad = results.filter(r => r.variant === 'shipped'
    && ((base.get(r.route)?.booted && !r.booted) || r.violations.length > 0));
  if (variants.some(([n]) => n === 'shipped') && bad.length) {
    console.error(`\nFAIL: the shipped header breaks or raises violations on: ${bad.map(r => r.route).join(', ')}`);
    process.exit(1);
  }
}

function dedupe(vs) {
  const seen = new Set();
  return vs.filter(v => { const k = sigOf(v); if (seen.has(k)) return false; seen.add(k); return true; });
}

function summarise(results, variants) {
  const base = new Map(results.filter(r => r.variant === 'baseline').map(r => [r.route, r]));
  const lines = ['## Host CSP probe', '', '| Policy | Routes broken | New violations | Needed? |', '|---|---|---|---|'];
  for (const [name] of variants) {
    const rows = results.filter(r => r.variant === name);
    const broken = rows.filter(r => base.get(r.route)?.booted && !r.booted).map(r => r.route);
    const fresh = new Map();
    for (const r of rows) {
      const baseSigs = new Set((base.get(r.route)?.violations ?? []).map(sigOf));
      for (const v of r.violations) if (!baseSigs.has(sigOf(v))) {
        const k = `${v.directive} ${v.blocked || v.sample}`.trim();
        fresh.set(k, (fresh.get(k) ?? new Set()).add(r.route));
      }
    }
    const freshTxt = [...fresh].map(([k, rs]) => `${k} (${[...rs].join(' ')})`).join('<br>') || '—';
    const needed = name === 'baseline' || name === 'shipped' ? '' : (broken.length || fresh.size ? 'yes' : 'no');
    lines.push(`| ${name} | ${broken.join(' ') || '—'} | ${freshTxt} | ${needed} |`);
  }
  return lines.join('\n') + '\n';
}

// ── tiny utils ──────────────────────────────────────────────────────────
function sleep(ms) { return new Promise(r => setTimeout(r, ms)); }
function fetchStatus(url) {
  return new Promise((resolve, reject) => {
    http.get(url, res => { res.resume(); resolve(res.statusCode); }).on('error', reject);
  });
}
function fetchHeader(url, name) {
  return new Promise((resolve, reject) => {
    http.get(url, res => { res.resume(); resolve(res.headers[name] ?? ''); }).on('error', reject);
  });
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  main().catch(e => { console.error(e); process.exit(1); });
}
