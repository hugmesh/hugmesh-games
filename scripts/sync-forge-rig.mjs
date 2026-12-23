#!/usr/bin/env node
// The 3D chat room builds its people with the Character Forge's own engine, so
// the character somebody made is the one who joins. Visual novels made in the VN
// builder share its talking mouths. Godot projects cannot share a script folder,
// so both carry copies.
//
//   node scripts/sync-forge-rig.mjs           copy forge -> room and VN template
//   node scripts/sync-forge-rig.mjs --check   fail if a copy differs
//
// Edit games/character-forge, never the copies, then run this and export both
// games again.
import { copyFileSync, existsSync, mkdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const vn = 'vn-builder/src/main/resources/godot-template';
const scripts = [
  'char3d_config', 'char_randomizer', 'character_assembler', 'character_life', 'color_blocking', 'face_map',
  'glb_loader', 'house_materials', 'lip_sync', 'mesh_loft', 'model_pose', 'pack_library', 'palette',
  'part_registry', 'proportions',
];
const shaders = [
  'house_toon.gdshader', 'house_toon_trans.gdshader', 'house_toon_core.gdshaderinc',
  'mouth_strip.gdshader', 'outline_hull.gdshader', 'talking_plate.gdshader',
];

/** [source, copy] pairs, relative to the repo. Shaders keep their res:// path. */
export const FILES = [
  ...scripts.map((n) => [`games/character-forge/scripts/${n}.gd`, `games/shadows-of-the-net/forge/${n}.gd`]),
  ...shaders.map((n) => [`games/character-forge/shaders/${n}`, `games/shadows-of-the-net/shaders/${n}`]),
  ['games/character-forge/scripts/face_map.gd', `${vn}/scripts/face_map.gd`],
  ['games/character-forge/shaders/talking_plate.gdshader', `${vn}/shaders/talking_plate.gdshader`],
];

/** The copies that are missing or differ from their source. */
export function stale() {
  return FILES.filter(([from, to]) => !existsSync(join(root, to))
    || !readFileSync(join(root, from)).equals(readFileSync(join(root, to)))).map(([, to]) => to);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  if (process.argv.includes('--check')) {
    const bad = stale();
    if (bad.length) {
      console.error(`Out of date: ${bad.join(', ')}\nRun: node scripts/sync-forge-rig.mjs`);
      process.exit(1);
    }
    console.log(`${FILES.length} forge copies match`);
  } else {
    for (const [from, to] of FILES) {
      mkdirSync(dirname(join(root, to)), { recursive: true });
      copyFileSync(join(root, from), join(root, to));
    }
    console.log(`copied ${FILES.length} files`);
  }
}
