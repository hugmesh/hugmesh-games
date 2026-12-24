# Decision 023 — Content-Security-Policy for the federated host shell

**Status**: Accepted 2026-05-12. Superseded in part 2026-12-24 by the strict, nonce-based policy (games #36): see [Strict policy (games #36)](#strict-policy-games-36). The first-cut sections below are kept as history.

## Context

The repository's list of known gaps said CSP needed "an inventory of the federation runtime's eval / inline-script needs first." This decision records that inventory and the policy built from it.

### What the federation runtime requires

| Surface | Need | Why |
|---|---|---|
| `es-module-shims` in shimMode | `script-src 'unsafe-eval'` | Forced by the options block in [`src/index.html`](../../../frontend/src/index.html) (first an inline `<script type="esms-options">{ "shimMode": true }</script>`, now `assets/esms-init.js`; see Step 1). The shim rewrites bare ESM specifiers (`@angular/core`, `rxjs`, …) against the federation import map with `new Function(...)`. Without `'unsafe-eval'` the host does not boot. |
| The `esms-options` inline block | `script-src 'unsafe-inline'` | The federation runtime read its options from that inline script tag. Step 1 below moved them into `assets/esms-init.js`. The token stays for three other reasons. |
| `es-module-shims` rewritten modules | `script-src blob:` | The shim materialises each rewritten ESM module as a `blob:` script. Without `blob:` the SPA blank-screens at bootstrap (observed in an e2e run on the integration branch, per the `nginx.conf` comment). |
| Angular runtime style injection | `style-src 'unsafe-inline'` | Angular's component encapsulation injects a `<style>` element per component at runtime. A strict CSP needs `ngCspNonce` on every dynamically bootstrapped module, and federated remotes make that hard. Deferred. |
| WASM workers + blob URLs | `worker-src 'self' blob:` | Godot's web build sometimes spawns blob-URL workers for threading. |
| Data + blob images | `img-src 'self' data: blob:` | Inline SVGs in some Angular components. |
| Federated iframe | `frame-src 'self'` | The `/_remotes/wasm-fragment/<slug>/` proxy serves the Godot iframe; same-origin via the host nginx proxy. |

### What `'self'` is sufficient for

| Surface | Note |
|---|---|
| `/api/*` (BFF) | Same-origin behind the host nginx — no external `connect-src` entries needed. |
| `/api/auth/*` (Casdoor reverse-proxy) | Same-origin via the BFF; the browser never talks to Casdoor directly. |
| SSE `EventSource('/api/game/stream')` | Same-origin. |

## Decision

Ship this CSP from both `frontend/nginx.conf` and `frontend/nginx-tls.conf`. Edit them together: both files must carry the same headers, or a feature that works in development breaks under HTTPS.

```
default-src   'self';
script-src    'self' 'unsafe-eval' 'unsafe-inline' blob:;
style-src     'self' 'unsafe-inline';
img-src       'self' data: blob:;
font-src      'self' data:;
connect-src   'self';
worker-src    'self' blob:;
frame-src     'self';
frame-ancestors 'self';
form-action   'self';
base-uri      'self';
object-src    'none';
report-uri    /api/security/csp-report;
report-to     csp
```

The first cut had no `blob:` and no reporting directives. Both came later. The block above is the policy in both nginx files today.

The two `'unsafe-*'` tokens are deliberately retained as load-bearing constraints. Everything else clamps to same-origin, except `blob:` for scripts, images and workers.

The TLS conf had drifted from the plain conf. It lacked `Cross-Origin-Resource-Policy`, `Strict-Transport-Security`, `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy` and `Permissions-Policy`. All seven (the new CSP included) are now in both files.

## Consequences

### Positive

- The browser blocks an injected `<img src=evil.example/track>` or `<iframe src=evil>`, even when the BFF's input sanitisation lets HTML through.
- `object-src 'none'` blocks `<embed>` and `<object>` entirely.
- `base-uri 'self'` stops an injected `<base href>` from re-pointing every relative URL on the page.
- `frame-ancestors 'self'` backs up `X-Frame-Options: DENY` for browsers that prefer the CSP directive.
- The TLS drift is closed. TLS deployments carry the same headers as the plain-HTTP listener.

### Negative

- `script-src` still allows `'unsafe-eval'`. A future XSS that plants attacker-controlled JS can call `eval`. We accept this because:
  - The policy is locked to `'self'`, so the planting still has to clear sanitisation.
  - The federated host needs the token. The alternative (drop es-module-shims, move to another federation runtime) is a multi-week migration.
- `'unsafe-inline'` on script and style is the same trade-off. The path to a strict CSP is below.

### Neutral

- The first cut had no `report-uri` / `report-to` directive. Both have since been added (see Follow-ups).

## Strict policy (games #36)

Both nginx confs now ship:

```
default-src   'self';
script-src    'self' 'nonce-$cspnonce' blob:;
style-src     'self' 'nonce-$cspnonce';
style-src-attr 'unsafe-inline';
img-src       'self' data: blob:;
font-src      'self' data:;
connect-src   'self';
worker-src    'self' blob:;
frame-src     'self';
frame-ancestors 'self';
form-action   'self';
base-uri      'self';
object-src    'none';
report-uri    /api/security/csp-report;
report-to     csp
```

`$cspnonce` is `$request_id`, fresh per response (`map` at the top of each conf, the same mechanism as `games-ui/nginx.conf`). `sub_filter` in `location /` writes it into every `<script>` and `<style>` of `index.html` and onto `<app-root ngCspNonce="…">`, so Angular stamps it on the component styles it injects. Federated remotes share the host's Angular, so their styles carry it too.

### Per-token inventory

From the "Host CSP browser probe" CI job (`tests/csp/probe-host-csp.mjs`), first run 2026-12-24 on games PR #151. It builds the host and all 12 remotes, serves them through the real `frontend/nginx.conf` with a stand-in BFF, and loads 16 host routes plus both game remotes' modules in headless Chromium. Each row removes one token from the old header.

| Token removed from the old header | What broke | Verdict |
|---|---|---|
| `script-src 'unsafe-eval'` | Nothing. Every route booted, no violations. The vendored es-module-shims 2.8 loads modules with `import(blob:)`, not `new Function`. | Dropped. |
| `script-src 'unsafe-inline'` | Every route: the inline scripts in the built `index.html` (beasties' stylesheet media swap among them) were refused and the host did not boot. | Replaced by the nonce. |
| `script-src blob:` | Every route: es-module-shims' `blob:` module URLs were refused and the host did not boot. | Kept. Under the nonce header Chromium booted without it in the probe; kept until that difference is understood, since other browsers may take the blob path. |
| `style-src 'unsafe-inline'` | Every route: the inline critical-CSS `<style>` and Angular's runtime component styles were refused (pages still booted, unstyled). `/admin/docs` also sets inline style attributes. | Replaced by the nonce for `<style>`, plus `style-src-attr 'unsafe-inline'` for attributes. |

Under the new header every route boots with zero violations. Removing `style-src-attr 'unsafe-inline'` brings back the attribute violations on `/admin/docs` (the api-docs remote); fixing those templates would let it go.

The Godot and web-native game documents are not covered by this header: `/_remotes/wasm-fragment/` sets its own headers, so `wasm-fragment/nginx.conf` sends their policy.

### Guards

- `tests/csp/host-csp.test.mjs` (CI job "Host CSP header pinned") pins the header above in both confs, keeps them identical, requires the nonce `map` and `sub_filter` lines, and fails on any `'unsafe-*'` in script-src or style-src (only `style-src-attr 'unsafe-inline'` is allowed).
- `tests/csp/probe-host-csp.mjs` (CI job "Host CSP browser probe") fails if the shipped header breaks a route the old header booted, or raises any violation. Its table lands in the job summary. `node tests/csp/probe-host-csp.mjs --serve` serves the built host under the shipped header on `http://127.0.0.1:18080/` for a manual look.

## Path to strict CSP (follow-up, first cut)

Three steps remove both `'unsafe-eval'` and `'unsafe-inline'`:

### Step 1 — externalise `esms-options`  🟡 PARTIAL (#54 follow-up)

The inline `<script type="esms-options">{ "shimMode": true }</script>` block in `frontend/src/index.html` is now `<script src="assets/esms-init.js"></script>`. The new file sets `window.esmsInitOptions = { shimMode: true }` BEFORE es-module-shims.js loads. es-module-shims accepts both ways of passing options (the inline `type="esms-options"` tag and the global). The native-federation builder also injects an inline `esms-options` block into the body during post-processing. A `sed -e 's|<script type="esms-options">[^<]*</script>||g'` step in `frontend/Dockerfile` strips it after the build.

**However:** the live e2e on that build showed three OTHER inline-script paths still active, so `'unsafe-inline'` could not yet come out of `script-src`. The token is still load-bearing for:

1. **`es-module-shims.js` itself injects inline `<script>` blocks** for each rewritten ESM module. Block inline scripts and the federation runtime can load no remote, so the SPA blank-screens.
2. **Angular's beasties build optimisation** emits `<link rel="stylesheet" href="…" media="print" onload="this.media='all'">`. CSP counts that inline event handler under `script-src 'unsafe-inline'`.
3. **The Godot bundle injects an inline boot script inside an `about:srcdoc` iframe.** The iframe inherits the document CSP.

Each is its own follow-up before the token can go. Move beasties to a runtime stylesheet load. Nonce the dynamic script tags es-module-shims emits, or wait for step 2 to drop shimMode. Override the CSP iframe-side on the wasm-fragment proxy. The `esms-options` move was the cheapest of the four. It remains the cleanest example of the strict-CSP migration.

### Step 2 — disable `shimMode`  ✅ NOT NEEDED for CSP (games #36: shimMode no longer needs `'unsafe-eval'`)

`shimMode: true` is why es-module-shims calls `new Function(...)` (hence `'unsafe-eval'`). To drop it, the `@angular-architects/native-federation` build must emit plain `<script type="module">` tags instead of `<script type="module-shim">`. The builder hardcodes `module-shim`. Native browsers ignore those scripts, and the SPA fails to bootstrap.

Ways forward (each its own PR):
- An upstream patch or option on `@angular-architects/native-federation` to opt out of shimMode.
- Move off native-federation to `@module-federation/runtime` (the Webpack-derived library that emits plain `type="module"`).
- A post-build script that rewrites `type="module-shim"` → `type="module"` after the federation build. This is brittle.

Until one lands, `script-src 'unsafe-eval'` stays. `script-src 'self'` narrows it, so the worst case still needs planted code to clear sanitisation.

### Step 3 — `ngCspNonce`  ✅ DONE (games #36, via nginx `$request_id` + `sub_filter`)

Angular's component encapsulation injects a `<style>` element per component at runtime. That needs either:
- `style-src 'unsafe-inline'` (today), OR
- `style-src 'nonce-<value>'`, with a fresh nonce per request that the server writes into the CSP header AND every injected style tag (through the `CSP_NONCE` provider).

The blocker is the per-request nonce. nginx alone cannot easily generate a unique nonce and inject it into the response body, where `<app-root>`'s `ngCspNonce` attribute lives. Options:
- The BFF (Java) serves `index.html` and templates the nonce in. This moves SPA shell serving off nginx.
- An nginx Lua module (`ngx_http_lua_module`) generates the nonce and `sub_filter`s the body. This adds Lua to the image.
- A dedicated SSR or edge service templates the nonce in.

Each is a large architecture change. Deferred until the platform needs one of them for other reasons.

The steps are independent and each lands as its own PR. Together they give a "strict" CSP with no `'unsafe-*'` tokens.

## Verification

- [x] `frontend/nginx.conf` + `frontend/nginx-tls.conf` both carry the same `Content-Security-Policy` header in lockstep.
- [ ] Boot the stack (`docker compose up -d frontend` or `make lan-up`) and navigate to `/`, `/login`, `/admin`, `/rpg-maker`. No `Refused to ...` CSP violations in the browser console.
- [ ] Confirm `curl -sI http://localhost:8080/ | grep -i content-security-policy` returns the policy verbatim.
- [ ] Confirm same on the TLS listener: `curl -ksI https://localhost:8080/`.

## Follow-ups

- ~~Strict CSP (drop both `'unsafe-*'` tokens) through the three-step plan above.~~ — done in games #36, see [Strict policy (games #36)](#strict-policy-games-36).
- Drop `style-src-attr 'unsafe-inline'` once the api-docs remote stops setting inline style attributes.
- ~~`report-to` / `report-uri` directive + a BFF endpoint that collects + aggregates violations.~~ — done. Both nginx configs ship `report-uri /api/security/csp-report` and a `Report-To: {"group":"csp",...}` header pointing at the same endpoint. `CspReportController` accepts both formats (legacy `application/csp-report`, modern `application/reports+json`) at `/api/security/csp-report` and only logs at WARN. It is allow-listed in `SecurityConfig.PUBLIC_PATHS` (as `/api/security/**`) because browsers POST reports unauthenticated. ClickHouse storage waits until the WARN stream proves useful in aggregate.
- Per-route tightening: `/login` does not need `worker-src blob:`, and `/admin` does not need `frame-src 'self'`. The gain is small until the strict policy lands.
