// A watcher (?watch=1) is read-only: parseFrameParams flags it, mountGame never makes it the
// host, and handleLocalInput neither applies a local move nor relays anything.
import { mkdtempSync, copyFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

// The shared modules are plain ES modules with no package.json beside them, so Node would read
// them as CommonJS. Load a copy from a throw-away directory that declares "type": "module".
const here = dirname(fileURLToPath(import.meta.url));
const tmp = mkdtempSync(join(tmpdir(), 'game-frame-watch-'));
writeFileSync(join(tmp, 'package.json'), '{"type":"module"}');
for (const f of ['game-frame.js', 'wasm-host.js', 'sse-host-client.js']) copyFileSync(join(here, '..', f), join(tmp, f));
const { parseFrameParams } = await import(pathToFileURL(join(tmp, 'game-frame.js')).href);

let pass = 0, fail = 0;
const ok = (c, m) => { if (c) { pass++; } else { fail++; console.log(`  FAIL  ${m}`); } };

ok(parseFrameParams('?session_id=s1&slot_index=1&character_id=3').watching === false, 'a player frame is not watching');
ok(parseFrameParams('').watching === false, 'no params is not watching');
for (const v of ['1', 'true', 'YES']) {
  ok(parseFrameParams(`?session_id=s1&watch=${v}`).watching === true, `watch=${v} is watching`);
}
ok(parseFrameParams('?session_id=s1&watch=0').watching === false, 'watch=0 is not watching');
ok(parseFrameParams('?session_id=s1&watch=1').sessionId === 's1', 'a watcher still carries the session id');

console.log(`game-frame watch: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
