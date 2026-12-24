// VR body shim: the JS that games/shadows-of-the-net/scripts/xr_body.gd puts into
// the page to read a headset's body joints, which Godot's web build does not
// pass on. A headless Godot run never executes it, so this takes the real text
// out of the .gd file and runs it against a made-up headset.
//
// Run: node games/_shared/test/vr-body-shim.test.mjs
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const repo = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
const gd = readFileSync(join(repo, 'games/shadows-of-the-net/scripts/xr_body.gd'), 'utf8');

let pass = 0;
let fail = 0;
const ok = (c, m) => { if (c) { pass++; } else { fail++; console.log(`  FAIL  ${m}`); } };

const names = JSON.parse(gd.match(/const JOINT_NAMES := (\[[\s\S]*?\])/)[1]);
const source = gd.match(/JavaScriptBridge\.eval\("""([\s\S]*?)""" % JSON\.stringify\(JOINT_NAMES\)/)[1]
  .replace('%s', JSON.stringify(names));
// The names of the WebXR Body Tracking draft; a typo here would lose a limb.
const known = new Set(['hips', 'spine-lower', 'spine-middle', 'spine-upper', 'chest', 'neck', 'head',
  ...['left', 'right'].flatMap((s) => ['shoulder', 'scapula', 'arm-upper', 'arm-lower', 'hand-wrist-twist', 'hand-wrist',
    'hand-palm', 'upper-leg', 'lower-leg', 'foot-ankle-twist', 'foot-ankle', 'foot-subtalar', 'foot-transverse', 'foot-ball',
    ...['index', 'middle', 'ring', 'little'].map((f) => `hand-${f}-phalanx-proximal`)]
    .map((n) => `${s}-${n}`))]);
ok(names.every((n) => known.has(n)), 'every joint asked for exists in WebXR');
const slots = gd.match(/enum \{(HIPS[\s\S]*?), JOINTS\}/)[1].split(',');
ok(names.length === 21 && slots.length === names.length, 'as many as the reader expects');

function headset() {
  const frames = [];
  const ended = [];
  const session = {
    requestAnimationFrame: (cb) => { frames.push(cb); return frames.length; },
    requestReferenceSpace: async (type) => ({ type }),
    addEventListener: (type, cb) => { if (type === 'end') { ended.push(cb); } },
  };
  const asked = [];
  const window = {};
  const navigator = { xr: { requestSession: async (mode, options) => { asked.push([mode, options]); return session; } } };
  const clock = { now: 1000 };
  const install = () => new Function('window', 'navigator', 'performance', source)(window, navigator, { now: () => clock.now });
  const draw = (frame) => { const due = frames.splice(0); due.forEach((cb) => cb(clock.now, frame)); };
  return { window, navigator, clock, install, draw, frames, asked, end: () => ended.forEach((cb) => cb()) };
}

const body = new Map(names.map((n, i) => [n, { n, i }]));
const spaces = [];
const frameOf = (joints, lost = []) => ({
  body: joints,
  getPose: (joint, space) => {
    spaces.push(space.type);
    return lost.includes(joint.n) ? null : { transform: { position: { x: joint.i, y: 1, z: -joint.i } } };
  },
});

const h = headset();
h.install();
const wrapped = h.navigator.xr.requestSession;
h.install();
ok(h.navigator.xr.requestSession === wrapped, 'a second install changes nothing');
ok(h.window.SotnBody.read() === null, 'nothing to read before VR');

const options = { optionalFeatures: ['body-tracking'] };
const session = await h.navigator.xr.requestSession('immersive-vr', options);
// The game, which asks for the next frame in every frame.
let drawn = 0;
let fresh = null;
const game = (s, w) => s.requestAnimationFrame((t, f) => { drawn++; fresh = w.SotnBody.read(); game(s, w); });
game(session, h.window);
ok(h.asked[0][1] === options, 'the request goes out unchanged');
h.draw(frameOf(body));
ok(h.window.SotnBody.read() === null, 'nor before the floor is known');
await session.requestReferenceSpace('viewer');
await session.requestReferenceSpace('local-floor');
h.draw(frameOf(body, ['left-foot-ball']));
let got = new Float32Array(h.window.SotnBody.read());
ok(fresh !== null, 'the game has the joints of the very frame it draws');
ok(got.length === names.length * 4, 'four numbers a joint');
ok(got[4] === 1 && got[5] === 1 && got[6] === -1 && got[7] === 1, 'place, and that it was seen');
const lost = names.indexOf('left-foot-ball') * 4;
ok([0, 1, 2, 3].every((i) => got[lost + i] === 0), 'a joint that was not seen says so');
ok(spaces.every((s) => s === 'local-floor'), 'measured from the floor, not from the face');
ok(drawn === 2 && h.frames.length === 1, 'the game draws as before, once a frame');

h.clock.now += 400;
ok(h.window.SotnBody.read() === null, 'old joints are not used');
h.draw(frameOf(body));
ok(h.window.SotnBody.read() !== null, 'fresh ones are');
h.end();
ok(h.window.SotnBody.read() === null, 'nothing is left when VR ends');

const plain = headset();
plain.install();
const other = await plain.navigator.xr.requestSession('immersive-vr');
await other.requestReferenceSpace('local-floor');
drawn = 0;
game(other, plain.window);
plain.draw({ getPose: () => null });
plain.draw({ get body() { throw new Error('not allowed'); }, getPose: () => null });
ok(plain.window.SotnBody.read() === null && drawn === 2, 'a headset without body tracking is no trouble');
const flat = headset();
flat.install();
const inline = await flat.navigator.xr.requestSession('inline');
await inline.requestReferenceSpace('local-floor');
game(inline, flat.window);
flat.draw(frameOf(body));
ok(flat.window.SotnBody.read() === null, 'only VR is watched');

console.log(`vr-body-shim: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
