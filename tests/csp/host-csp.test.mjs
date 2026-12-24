// Guard for the host shell's Content-Security-Policy (games #36,
// decision 023). Runs in plain node, no browser:
//
//   node --test tests/csp/
//
// It pins the exact header both frontend nginx confs ship, keeps the
// two confs in lockstep, and fails if an 'unsafe-*' token comes back
// into script-src or style-src. The browser side (does the host still
// boot under this header?) is tests/csp/probe-host-csp.mjs, run by the
// "Host CSP browser probe" CI job.
//
// Changing the header on purpose: update BOTH confs and PINNED below in
// the same PR, and let the probe job show the host still boots.

import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { cspFromConf, parseCsp } from './probe-host-csp.mjs';

const REPO = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..');
const CONFS = ['frontend/nginx.conf', 'frontend/nginx-tls.conf'];
const read = f => fs.readFileSync(path.join(REPO, f), 'utf8');

const PINNED =
  "default-src 'self'; script-src 'self' 'nonce-$cspnonce' blob:; style-src 'self' 'nonce-$cspnonce'; " +
  "style-src-attr 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self' data:; connect-src 'self'; worker-src 'self' blob:; " +
  "frame-src 'self'; frame-ancestors 'self'; form-action 'self'; base-uri 'self'; object-src 'none'; " +
  'report-uri /api/security/csp-report; report-to csp';

// The `location / { ... }` block that serves index.html.
function rootLocation(text) {
  const start = text.search(/\n\s*location \/ \{/);
  assert.ok(start >= 0, 'no `location / {` block');
  let depth = 0;
  for (let i = text.indexOf('{', start); i < text.length; i++) {
    if (text[i] === '{') depth++;
    else if (text[i] === '}' && --depth === 0) return text.slice(start, i + 1);
  }
  throw new Error('unbalanced `location / {` block');
}

for (const conf of CONFS) {
  test(`${conf} ships the pinned Content-Security-Policy`, () => {
    assert.equal(cspFromConf(read(conf)), PINNED);
  });

  test(`${conf} has exactly one Content-Security-Policy header`, () => {
    const n = read(conf).match(/add_header\s+Content-Security-Policy\b/g)?.length ?? 0;
    assert.equal(n, 1);
  });

  test(`${conf} keeps 'unsafe-*' out of script-src and style-src(-elem)`, () => {
    for (const d of parseCsp(cspFromConf(read(conf)))) {
      if (!/^(script|style)-src/.test(d.name)) continue;
      for (const s of d.srcs) {
        // The one allowed exception: inline style ATTRIBUTES, which cannot
        // run script (the api-docs remote sets them; see nginx.conf).
        if (d.name === 'style-src-attr' && s === "'unsafe-inline'") continue;
        assert.ok(!/^'unsafe-/.test(s), `${d.name} carries ${s}`);
        assert.ok(s !== '*' && s !== 'data:' && !/^https?:$/.test(s), `${d.name} carries ${s}`);
      }
    }
  });

  test(`${conf} mints one nonce per request and writes it into index.html`, () => {
    const text = read(conf);
    assert.match(text, /map \$request_id \$cspnonce \{\s*default \$request_id;\s*\}/);
    const loc = rootLocation(text);
    for (const line of [
      'sub_filter_once off;',
      'sub_filter_types text/html;',
      `sub_filter '<script' '<script nonce="$cspnonce"';`,
      `sub_filter '<style' '<style nonce="$cspnonce"';`,
      `sub_filter '<app-root' '<app-root ngCspNonce="$cspnonce"';`,
    ]) assert.ok(loc.includes(line), `location / lacks: ${line}`);
    // sub_filter cannot rewrite a precompressed body; gzip_static would
    // ship un-nonced tags and blank the page.
    assert.doesNotMatch(text, /^\s*gzip_static\s+on/m);
    // The block that carries sub_filter must not set its own add_header:
    // that would drop the server-level CSP for index.html.
    assert.doesNotMatch(loc, /add_header/);
  });
}

test('both confs carry the same CSP and Report-To headers', () => {
  const [a, b] = CONFS.map(read);
  assert.equal(cspFromConf(a), cspFromConf(b));
  const reportTo = t => t.match(/add_header Report-To\s+'([^']+)'/)?.[1];
  assert.ok(reportTo(a));
  assert.equal(reportTo(a), reportTo(b));
});
