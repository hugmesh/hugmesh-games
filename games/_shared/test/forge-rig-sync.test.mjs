// The 3D chat room and the VN template must use the same engine files as the
// Character Forge; a stale copy means a character looks one way in the maker and
// another where they talk.
import assert from 'node:assert/strict';
import { FILES, stale } from '../../../scripts/sync-forge-rig.mjs';

assert.ok(FILES.length > 10, 'the list of shared files is not empty');
assert.deepEqual(stale(), [], 'run: node scripts/sync-forge-rig.mjs');
console.log(`  PASS  ${FILES.length} forge copies match`);
