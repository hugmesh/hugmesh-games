#!/usr/bin/env python3
"""
Post-export patch for Godot's generated index.html.

Godot regenerates index.html on every export, erasing custom edits.
This script re-applies three patches after each build:
  1. Adds index.side.wasm to GODOT_CONFIG fileSizes so the progress bar
     stays accurate (the 41 MB Rust WASM is the largest download).
  2. Injects a scene-prefetch script so the JSON is ready in
     window._twSceneConfig before GDScript polls for it (WASM compilation
     takes 30+ seconds, so a 200 ms fetch wins easily).

  3. Inlines scripts/godot-top-level-host.js: the page-level host bridge a bundle needs when it is
     opened as a top-level tab on a mesh (no parent window to answer SD_SSE_SUBSCRIBE / SD_API_REQUEST).

Usage: python3 scripts/patch-godot-html.py <index.html> [<index.side.wasm>]
"""

import re
import os
import sys

PREFETCH = """\

// Prefetch scene JSON early — WASM takes 30s+ to compile, so this data
// is ready long before GDScript polls for window._twSceneReady.
// The !r.ok guard is critical: without it a BFF 500 silently parses
// as the scene config and the world spawns empty.
(function(){
\tvar p = new URLSearchParams(window.location.search);
\tvar chapterId = p.get('chapter_id') || p.get('level_id') || p.get('game_id') || '1';
\t// Relative — nginx (compose) and the dev proxy forward /api; on a mesh (bundle under
\t// /_remotes/) the games BFF is at /games/api.
\tvar apiBase = (window.location.pathname.indexOf('/_remotes/') === 0) ? '/games/api' : '/api';
\tfetch(apiBase + '/chapters/' + chapterId + '/scene')
\t\t.then(function(r) {
\t\t\tif (!r.ok) throw new Error('HTTP ' + r.status);
\t\t\treturn r.json();
\t\t})
\t\t.then(function(scene) {
\t\t\twindow._twSceneConfig = scene;
\t\t\twindow._twSceneReady = true;
\t\t\tconsole.log('[TW] scene prefetched:', scene.name, '—', (scene.elements || []).length, 'elements');
\t\t})
\t\t.catch(function(e) { console.warn('[TW] scene prefetch failed', e); });
})();
"""

def main():
    html_path = sys.argv[1]
    side_wasm_path = sys.argv[2] if len(sys.argv) > 2 else None

    html = open(html_path).read()

    # 1. Add index.side.wasm to fileSizes if present on disk.
    if side_wasm_path and os.path.exists(side_wasm_path):
        size = os.path.getsize(side_wasm_path)
        def add_side_wasm(m):
            body = m.group(1)
            if 'side.wasm' in body:
                return m.group(0)
            return '"fileSizes":{' + body + ',"index.side.wasm":' + str(size) + '}'
        html = re.sub(r'"fileSizes":\{([^}]+)\}', add_side_wasm, html)

    # 2. Inject prefetch immediately after engine construction.
    MARKER = 'const engine = new Engine(GODOT_CONFIG);'
    if '_twSceneReady' not in html and MARKER in html:
        html = html.replace(MARKER, MARKER + PREFETCH, 1)

    # 2b. An already-patched page (an older patch run) still prefetches from the bare /api: upgrade it.
    OLD_FETCH = "fetch('/api/chapters/' + chapterId + '/scene')"
    if OLD_FETCH in html and 'apiBase' not in html:
        html = html.replace(OLD_FETCH, "fetch(((window.location.pathname.indexOf('/_remotes/') === 0) ? '/games/api' : '/api') + '/chapters/' + chapterId + '/scene')", 1)

    # 3. Inline the top-level host bridge (idempotent: guarded by its own marker).
    if '__hugTopLevelHost' not in html and MARKER in html:
        host_js = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'godot-top-level-host.js')).read()
        html = html.replace(MARKER, MARKER + '\n// Top-level host bridge (mesh).\n' + host_js, 1)

    open(html_path, 'w').write(html)
    print('✓ index.html patched')

if __name__ == '__main__':
    main()
