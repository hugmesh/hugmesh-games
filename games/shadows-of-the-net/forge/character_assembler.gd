class_name CharacterAssembler
extends Node3D

# =============================================================================
# CANONICAL COPY — hugmesh-character-forge-bff-api
#   godot/character-forge/scripts/character_assembler.gd
#
# This file is THE shared 3D character assembler for the HugMesh platform
# (DESIGN §2). Other repos (e.g. hugmesh.games games/shadows-of-the-net)
# vendor byte-copies of it with a provenance header pointing back here.
# Change HERE first, then re-sync the vendored copies.
# =============================================================================
#
# Builds a stylized Node3D rig from a Char3DConfig v1 dictionary using ONLY
# parameterized primitive meshes (Capsule/Sphere/Cylinder/Box/Prism/Torus) —
# fleet precedent: zero glTF assets exist; all existing 3D is primitives.
#
# Rig shape:   root -> Rig -> Body -> Chest -> Neck -> Head -> Jaw
# with attachment points EarL/EarR, HornMount, FeatureMount, HairMount on the
# head and TailMount / WingMount / AccessoryMount on the body. Each of the 29
# head families produces a VISUALLY DISTINCT head via its `_head_spec` row;
# the 7 part slots (tail/wings/ears/feature/accessory/markings/hair) become
# attachment assemblies keyword-matched off the VN partId.
#
# Expressions are the canonical 10-label vocabulary applied as pose/scale
# presets; mouth `openness` 0..1 (the platform amplitude contract) drives the
# jaw through CharForgeLipSync.
#
# =============================== ASSEMBLER V2 ================================
# Four indirections were added on top of the original primitive assembler, all
# of them ADDITIVE — with nothing registered and the v2 proportion presets not
# selected, every family renders exactly as it did before:
#
#  1. MATERIALS ride CharForgeMaterials: one house-toon ShaderMaterial per
#     palette region, all sharing ONE runtime 8x8 palette texture per avatar
#     (technique.md's palette-strip verdict). Recolouring is a 64-pixel image
#     rebuild that touches no material at all. The inverted-hull outline is a
#     shared next_pass behind a quality toggle that DEFAULTS OFF.
#  2. BASIS registry (CharForgeRegistry): every head family / body archetype
#     resolves to basis "procedural" (the code below) or "mesh" (a GLB loaded
#     at runtime through CharForgeGlbLoader with a declared rig type and
#     material-slot map). The shipped registry is all-procedural; a mesh basis
#     is REJECTED unless it carries complete CC0/CC-BY/MIT provenance.
#  3. PROPORTIONS (CharForgeProportions): the kemono.md / jrpg-bases.md numeric
#     tables. Kemono families and humanoids get lofted, correctly-proportioned
#     heads; every other family stays on the `legacy` preset whose numbers
#     reproduce the pre-v2 output exactly.
#  4. LIP-SYNC (CharForgeLipSync): jaw as the mandatory channel, with the
#     mouth-strip and VRM-viseme channels available for imported rigs.
#  5. COLOUR BLOCKING (CharForgeBlocking): the jrpg-bases.md 60/30/10 garment
#     split + 15-25% bare skin, and the kemono.md coat/sock/countershade colour
#     blocks, realized by re-regioning body parts per lane. Legacy families have
#     no plan and keep _body_region() everywhere. blocking_report() grades the
#     assembled rig against its own lane.
#
# register_part_builder() additionally lets a part library override any single
# slot's builder without touching the assembly logic.

signal rebuilt(config: Dictionary)

## Emitted when the resolved basis for the head or body is "mesh": the caller
## owns fetching the bytes and driving CharForgeGlbLoader (the loader is async
## and this class is synchronous). The procedural rig is built and shown in the
## meantime, so a slow/failed fetch degrades to the parametric avatar rather
## than to nothing. `kind` is "head" or "body".
signal mesh_basis_required(kind: String, entry: Dictionary)

## Sanitized Char3DConfig currently realized (never assign directly — use apply_config).
var config: Dictionary = Char3DConfig.defaults()
var expression: String = "neutral"
var openness: float = 0.0

## The resolved proportion row for `config` (CharForgeProportions.for_config).
var proportions: Dictionary = CharForgeProportions.PRESETS["legacy"].duplicate()

# =============================================================================
# PROPORTION AXES — Char3DConfig body.legs / body.arms / body.limb.
#
# `legs` and `arms` are limb LENGTH; `limb` is limb GIRTH. With the existing
# height/build/curve/top that is the whole shape surface, and every axis is
# centred at 0.5 — so the DEFAULT body is androgynous by construction rather
# than by picking a neutral preset, and there is no gendered starting point.
#
# MIGRATION CONTRACT (identical to curve/top): every band below is centred on
# the pre-axis literal, so 0.5 rebuilds today's silhouette EXACTLY — lerpf(lo,
# hi, 0.5) lands on 1.0 and _hip_lift lands on 0.0 to the last float32 bit.
# Every stored definition predates these keys and the BFF has no migration
# mechanism (Liquibase 001, definition is jsonb), so absent -> 0.5 MUST be a
# no-op. run_tests.gd asserts it family by family.
#
# WHY THE BANDS DIFFER BY FAMILY — "reasonable constraints for humanoid or
# furry type" is not decoration. A plantigrade leg is ONE capsule and tolerates
# a wide stretch. A digitigrade leg (kemono.md) is a THREE-segment chain of
# raked thigh/shin/ankle whose angles only read as digitigrade near their
# authored proportions; stretching it as hard as a humanoid leg straightens the
# rake into a stilt. So the furry lane gets the tighter band, and it is tighter
# by measurement of what the pose survives, not by taste.
const LEG_LEN_BAND := Vector2(0.80, 1.20)              # plantigrade / humanoid
const LEG_LEN_BAND_DIGITIGRADE := Vector2(0.88, 1.12)  # kemono three-segment leg
const ARM_LEN_BAND := Vector2(0.85, 1.15)
const LIMB_GIRTH_BAND := Vector2(0.75, 1.25)
## The plantigrade leg capsule the default branch builds, at scale 1. Used to
## convert a leg-length multiplier into the hip lift that keeps feet on the floor.
const NOMINAL_LEG_HEIGHT := 0.5
## The digitigrade chain at scale 1, paw (0.035) to thigh top (0.48 + 0.13).
const NOMINAL_DIGITIGRADE_LEG_HEIGHT := 0.6
## Families whose legs end in a hoof — never digitigrade, so they keep the wide band.
const HOOFED_FAMILIES := ["equine", "cervine", "bovine", "caprine", "suid"]

## Resolved per rebuild by _resolve_proportion_axes(). 1.0 / 0.0 == the
## pre-axis silhouette.
var _leg_len := 1.0
var _arm_len := 1.0
var _limb_girth := 1.0
## How far the hips (and EVERYTHING above them) rise so a longer leg makes a
## taller character instead of one sunk through the floor.
var _hip_lift := 0.0
## Basis registry consulted on every rebuild. Swap in a populated one to route
## families through the GLB loader.
var registry: CharForgeRegistry = CharForgeRegistry.default_registry()
## The avatar's material set (palette texture + per-region house materials).
var materials: CharForgeMaterials = null
## Mouth driver — bound to the procedural Jaw node on every rebuild.
var lip_sync: CharForgeLipSync = CharForgeLipSync.new()

var _mats: Dictionary = {}
var _refs: Dictionary = {}
## Each rig joint's position/scale as BUILT (before expression + rig), so a rig
## adjustment composes on top of the family's placement instead of drifting.
var _rig_base: Dictionary = {}
var _extra_builders: Array = []
var _white_mat: Material = null
var _blush_mat: Material = null

# Expression presets: pose/scale deltas applied to the named rig refs.
#   jaw_base   0..1 extra jaw drop baked into the expression
#   eye_open   eyelid scale (1 = wide open), eye_l/eye_r override per side
#   brow_tilt  degrees, + = inner ends up (sad), - = inner ends down (angry)
#   brow_raise vertical offset in head-local units
#   ear_pitch  degrees, + = drooped back, - = perked forward
#   head_tilt  degrees around z
#   blush      show the cheek blush discs
#   brow_asym  raise only the right brow (thinking/smug)
#   lid_delta  degrees ADDED to the neutral upper-lid droop (kemono.md calls
#              the upper-lid angle "THE expression driver"; + = heavier lid,
#              - = wider-open eye). Only v2 heads have real lid nodes; on
#              legacy heads this key is inert.
#   lid_tilt   degrees, + = outer corners down (sad), - = inner corners down (angry)
#   closed     "smile" or "rest": which arc a shut eye draws
#   mouth      -1 (frown) .. 1 (smile), the curve of the closed mouth
#   mouth_w    mouth width multiplier; mouth_skew lifts one corner (smirk);
#   mouth_wave wobbles the line (flustered)
const EXPRESSION_PRESETS := {
	"neutral": {"mouth": 0.3},
	"happy": {"jaw_base": 0.6, "brow_raise": 0.012, "ear_pitch": -14.0, "lid_delta": -4.0, "mouth": 1.0, "mouth_w": 1.25},
	"sad": {"brow_tilt": 20.0, "brow_raise": 0.006, "ear_pitch": 24.0, "eye_open": 0.85, "head_tilt": -4.0, "lid_delta": 14.0, "lid_tilt": 16.0, "mouth": -1.0, "mouth_w": 0.9},
	"angry": {"brow_tilt": -26.0, "brow_raise": -0.012, "eye_open": 0.9, "jaw_base": 0.2, "ear_pitch": 12.0, "lid_delta": 20.0, "lid_tilt": -20.0, "mouth": -0.9},
	"surprised": {"brow_raise": 0.03, "eye_open": 1.3, "jaw_base": 1.0, "ear_pitch": -20.0, "lid_delta": -14.0, "mouth": 0.0, "mouth_w": 0.55},
	"embarrassed": {"blush": true, "eye_open": 0.9, "head_tilt": 6.0, "brow_tilt": 16.0, "lid_delta": 10.0, "lid_tilt": 8.0, "mouth": 0.0, "mouth_w": 0.8, "mouth_wave": 1.0},
	"thinking": {"brow_asym": true, "eye_open": 0.95, "head_tilt": 8.0, "lid_delta": 9.0, "mouth": -0.3, "mouth_w": 0.6, "mouth_skew": 0.35},
	"wink": {"eye_l": 0.08, "closed": "smile", "jaw_base": 0.45, "ear_pitch": -10.0, "lid_delta": 0.0, "mouth": 1.0, "mouth_w": 1.1},
	"sleepy": {"eye_open": 0.1, "closed": "rest", "head_tilt": -6.0, "jaw_base": 0.25, "ear_pitch": 20.0, "lid_delta": 26.0, "mouth": 0.0, "mouth_w": 0.5},
	"smug": {"brow_asym": true, "eye_open": 0.9, "head_tilt": -5.0, "lid_delta": 24.0, "mouth": 0.7, "mouth_skew": 0.6},
}


func _ready() -> void:
	if get_child_count() == 0:
		rebuild()


## Sanitizes and realizes a Char3DConfig (any Dictionary is safe to pass).
func apply_config(cfg: Dictionary) -> void:
	config = Char3DConfig.sanitize(cfg)
	rebuild()


## The label a user-made expression poses under. It is a preview state only:
## nothing stores it on the config, whose vocabulary stays the canonical ten.
const CUSTOM_EXPRESSION := "custom"
## The pose keys a user-made expression may set, and the range of each number.
## Same keys as EXPRESSION_PRESETS, so a maker can start from a preset.
const POSE_RANGES := {
	"brow_tilt": [-35.0, 35.0], "brow_raise": [-0.03, 0.04],
	"eye_open": [0.0, 1.5], "eye_l": [0.0, 1.5], "eye_r": [0.0, 1.5],
	"lid_delta": [-20.0, 40.0], "lid_tilt": [-25.0, 25.0],
	"mouth": [-1.0, 1.0], "mouth_w": [0.4, 1.5], "mouth_skew": [-1.0, 1.0],
	"mouth_wave": [0.0, 1.0], "jaw_base": [0.0, 1.0],
	"head_tilt": [-15.0, 15.0], "ear_pitch": [-25.0, 30.0],
}
var expression_pose: Dictionary = {}


## Poses the face from a user-made expression. Unknown keys are dropped and
## numbers clamped: this arrives from a web page.
func set_expression_pose(pose: Dictionary) -> void:
	var clean := {}
	for key in POSE_RANGES:
		var v: Variant = pose.get(key)
		if (v is float or v is int) and is_finite(float(v)):
			clean[key] = clampf(float(v), POSE_RANGES[key][0], POSE_RANGES[key][1])
	for key in ["blush", "brow_asym"]:
		if pose.get(key) is bool:
			clean[key] = pose[key]
	if pose.get("closed") in ["smile", "rest"]:
		clean["closed"] = pose["closed"]
	expression_pose = clean
	expression = CUSTOM_EXPRESSION
	_apply_expression()


func set_expression(label: String) -> void:
	if label in Char3DConfig.EXPRESSIONS:
		expression = label
		_apply_expression()


## Mouth openness 0..1 (amplitude contract) -> jaw pitch.
func set_openness(v: float) -> void:
	openness = clampf(v, 0.0, 1.0)
	_apply_jaw()


## Where each live-face score sits in the 52-score vector a webcam sends: the
## MediaPipe FaceLandmarker order, `_neutral` first. Left and right are the
## WEARER's own, which is also what eye_l and eye_r mean here.
const FACE_SCORES := {
	"browDownLeft": 1, "browDownRight": 2, "browInnerUp": 3,
	"browOuterUpLeft": 4, "browOuterUpRight": 5,
	"eyeBlinkLeft": 9, "eyeBlinkRight": 10,
	"eyeLookDownLeft": 11, "eyeLookDownRight": 12,
	"eyeLookInLeft": 13, "eyeLookInRight": 14,
	"eyeLookOutLeft": 15, "eyeLookOutRight": 16,
	"eyeLookUpLeft": 17, "eyeLookUpRight": 18,
	"eyeWideLeft": 21, "eyeWideRight": 22,
	"jawOpen": 25, "mouthClose": 27,
	"mouthFrownLeft": 30, "mouthFrownRight": 31, "mouthFunnel": 32,
	"mouthPucker": 38, "mouthSmileLeft": 44, "mouthSmileRight": 45,
	"mouthStretchLeft": 46, "mouthStretchRight": 47,
}
const FACE_SCORE_COUNT := 52
## What the wearer's face adds to the current expression ({} = no camera).
var live_face: Dictionary = {}
## How far the lids are shut by a blink that is not coming from a camera, 0..1.
var blink := 0.0


## Drives the whole face from one frame of webcam scores (0..255 each): lips,
## smile, frown, pucker, jaw, lids, gaze and brows. It adds to the expression, so
## a sad character still smiles when the wearer does. A wrong-sized vector is
## ignored; an empty one lets go of the face.
func set_face_weights(weights: PackedByteArray) -> void:
	if weights.is_empty():
		if not live_face.is_empty():
			live_face = {}
			_apply_expression()
		return
	if weights.size() != FACE_SCORE_COUNT:
		return
	var s := {}
	for key in FACE_SCORES:
		s[key] = weights[FACE_SCORES[key]] / 255.0
	var smile_l: float = s.mouthSmileLeft
	var smile_r: float = s.mouthSmileRight
	var narrow := maxf(s.mouthPucker, s.mouthFunnel)
	var up: float = maxf(s.browInnerUp, (s.browOuterUpLeft + s.browOuterUpRight) * 0.5)
	live_face = {
		"mouth": (smile_l + smile_r) * 0.6 - (s.mouthFrownLeft + s.mouthFrownRight) * 0.7,
		"mouth_w": 1.0 + (smile_l + smile_r) * 0.12
				+ (s.mouthStretchLeft + s.mouthStretchRight) * 0.12 - narrow * 0.5,
		"mouth_skew": (smile_l - smile_r) * 0.9,
		"brow_l": up * 0.028 - s.browDownLeft * 0.018,
		"brow_r": up * 0.028 - s.browDownRight * 0.018,
		"brow_tilt": s.browInnerUp * 12.0 - (s.browDownLeft + s.browDownRight) * 11.0,
		"eye_l": (1.0 - s.eyeBlinkLeft) * (1.0 + s.eyeWideLeft * 0.3),
		"eye_r": (1.0 - s.eyeBlinkRight) * (1.0 + s.eyeWideRight * 0.3),
		"gaze": Vector2(
				(s.eyeLookOutLeft + s.eyeLookInRight - s.eyeLookInLeft - s.eyeLookOutRight) * 0.5,
				(s.eyeLookUpLeft + s.eyeLookUpRight - s.eyeLookDownLeft - s.eyeLookDownRight) * 0.5),
	}
	openness = clampf((s.jawOpen - s.mouthClose * 0.5) * 1.3, 0.0, 1.0)
	_apply_expression()


## Where the mouth and eyes are in the picture `camera` takes, as the note that
## CharForgeFaceMap writes into it. {} when the face is turned away, out of the
## frame, or has no drawn mouth (a beak or a grille).
func face_in_view(camera: Camera3D) -> Dictionary:
	var head := rig_ref("head")
	var line := find_child("Line", true, false) as MeshInstance3D
	if head == null or line == null or line.mesh == null:
		return {}
	var towards := (camera.global_position - head.global_position).normalized()
	if head.global_basis.z.normalized().dot(towards) < 0.45:
		return {}
	var face := {"v": 1, "mouth": _box_in_view(line, camera), "eyes": [],
			"line": "#" + Color.from_string(config.materials.line, Color.BLACK).to_html(false),
			"skin": "#" + CharForgePalette.region_color(config, _body_region()).to_html(false)}
	for key in ["eye_l", "eye_r"]:
		var eye := rig_ref(key)
		var sclera := eye.get_node_or_null("Sclera") as MeshInstance3D if eye != null and eye.visible else null
		if sclera != null:
			face.eyes.append(_box_in_view(sclera, camera))
	return face if not CharForgeFaceMap.clean(face).is_empty() else {}


## A mesh's box in a picture: [left, top, width, height] as fractions of it.
func _box_in_view(mesh: MeshInstance3D, camera: Camera3D) -> Array:
	var view := camera.get_viewport().get_visible_rect().size
	var aabb := mesh.mesh.get_aabb()
	var box := Rect2()
	for i in 8:
		var at := camera.unproject_position(mesh.global_transform * aabb.get_endpoint(i)) / view
		box = Rect2(at, Vector2.ZERO) if i == 0 else box.expand(at)
	return [box.position.x, box.position.y, box.size.x, box.size.y].map(
			func(v: float) -> float: return snappedf(v, 0.0001))


## Shuts the lids by `amount` (0..1) on top of everything else.
func set_blink(amount: float) -> void:
	var was := blink
	blink = clampf(amount, 0.0, 1.0)
	if blink != was:
		_apply_expression()


## Replace the rig adjustments and re-pose — NO rebuild, so a slider drag is a
## per-frame-cheap edit the host sees live. The stored config carries the
## sanitized rig (sparse; `{}` drops the key), exactly what a save persists.
func set_rig(rig: Dictionary) -> void:
	var clean: Dictionary = Char3DConfig.sanitize_rig(rig)
	if clean.is_empty():
		config.erase("rig")
	else:
		config["rig"] = clean
	_apply_expression()


## A rig fitted to the head this family actually built: eyes on the upper third
## and a fixed span apart, brows a step above them, the jaw on the lower third,
## ears at the top corners — each expressed as an OFFSET from the family's own
## placement, so "auto" is a starting point the user can still nudge. Nothing
## is rebuilt: the head's mesh bounds are measured and the config updated.
func auto_adjust_rig() -> Dictionary:
	var head: Node3D = _refs.get("head")
	if head == null:
		return {}
	var box: AABB = _head_bounds(head)
	if box.size == Vector3.ZERO:
		return {}
	var c: Vector3 = box.get_center()
	var h: float = box.size.y
	var w: float = box.size.x
	var eye_x := 0.24 * w
	var eye_y := c.y - 0.06 * h
	var brow_y := c.y + 0.2 * h
	var targets: Dictionary = {
		"eye_l": Vector3(eye_x, eye_y, _face_z(eye_x, eye_y)),
		"eye_r": Vector3(-eye_x, eye_y, _face_z(-eye_x, eye_y)),
		"brow_l": Vector3(eye_x, brow_y, _face_z(eye_x, brow_y) + 0.004),
		"brow_r": Vector3(-eye_x, brow_y, _face_z(-eye_x, brow_y) + 0.004),
		"ear_l": Vector3(c.x + 0.42 * w, c.y + 0.40 * h, c.z),
		"ear_r": Vector3(c.x - 0.42 * w, c.y + 0.40 * h, c.z),
	}
	var rig: Dictionary = {}
	for joint in targets:
		var base: Variant = _rig_base.get(joint)
		if base == null:
			continue
		var delta: Vector3 = targets[joint] - base.pos
		delta = delta.clamp(-Vector3.ONE * Char3DConfig.RIG_OFFSET_MAX,
				Vector3.ONE * Char3DConfig.RIG_OFFSET_MAX)
		if delta.length() < 0.0005:
			continue
		rig[joint] = {"offset": [snappedf(delta.x, 0.001), snappedf(delta.y, 0.001), snappedf(delta.z, 0.001)]}
	set_rig(rig)
	return config.get("rig", {})


## Union AABB of the head's own meshes in the HEAD's space (mounted parts such as
## ears/hair hang off anchors and are excluded, so a hat cannot move the eyes).
func _head_bounds(head: Node3D) -> AABB:
	var box := AABB()
	var first := true
	for child in head.get_children():
		if child is MeshInstance3D and child.mesh != null and String(child.name) == "Skull":
			var mi: MeshInstance3D = child
			var local: AABB = mi.transform * mi.mesh.get_aabb()
			if first:
				box = local
				first = false
			else:
				box = box.merge(local)
	return box


func _remember_rig_bases() -> void:
	_rig_base.clear()
	for joint in Char3DConfig.RIG_JOINTS:
		var n: Node3D = _refs.get(joint)
		if n != null:
			_rig_base[joint] = {"pos": n.position, "scale": n.scale}


## Fold config.rig onto the posed joints. Runs LAST in _apply_expression, so an
## expression writes its absolute pose first and the user's nudge rides on top.
func _apply_rig() -> void:
	var rig: Variant = config.get("rig")
	if not (rig is Dictionary):
		return
	for joint in rig:
		var n: Node3D = _refs.get(joint)
		var base: Variant = _rig_base.get(joint)
		if n == null or base == null:
			continue
		var entry: Dictionary = rig[joint]
		var off: Variant = entry.get("offset")
		if off is Array and off.size() == 3:
			var from: Vector3 = n.position
			n.position += Vector3(float(off[0]), float(off[1]), float(off[2]))
			if String(joint).begins_with("eye_") or String(joint).begins_with("brow_"):
				# Slide OVER the face: moving an eye sideways used to leave it
				# hanging in front of the cheek or sunk into it.
				n.position.z += _face_z(n.position.x, n.position.y) - _face_z(from.x, from.y)
		var scl: Variant = entry.get("scale")
		if scl is Array and scl.size() == 3:
			n.scale *= Vector3(float(scl[0]), float(scl[1]), float(scl[2]))


## Recolour without rebuilding geometry: rewrites the shared 64-pixel palette
## in place (technique.md's whole point — no material is reassigned). Returns
## false when the change is structural and a full rebuild is required.
func recolor(new_materials: Dictionary) -> bool:
	if materials == null:
		return false
	var next: Dictionary = config.duplicate(true)
	for region in new_materials:
		if region in Char3DConfig.ALL_MATERIAL_REGIONS \
				and new_materials[region] is String \
				and Char3DConfig.valid_hex(new_materials[region]):
			next.materials[region] = new_materials[region]
	config = next
	materials.recolor(config)
	return true


## Inverted-hull outline quality toggle (fleet-wide; DEFAULTS OFF). Rebuilds so
## the shared next_pass is applied/removed on every material at once.
func set_outline_enabled(enabled: bool) -> void:
	if CharForgeMaterials.outline_enabled == enabled:
		return
	CharForgeMaterials.outline_enabled = enabled
	rebuild()


## GLB-library indirection: builders registered here take priority over the
## built-in procedural ones. matcher: func(part_id: String) -> bool;
## builder: func(assembler: CharacterAssembler, part_id: String) -> Node3D.
func register_part_builder(slot: String, matcher: Callable, builder: Callable) -> void:
	_extra_builders.push_front({"slot": slot, "matcher": matcher, "builder": builder})


## Tears down and re-assembles the whole rig from `config`.
func rebuild() -> void:
	for child in get_children():
		remove_child(child)
		child.free()
	_refs.clear()
	proportions = CharForgeProportions.for_config(config)
	_mats = _make_materials()

	var family: String = config.head.family
	var archetype: String = config.body.archetype
	var rig := Node3D.new()
	rig.name = "Rig"
	add_child(rig)
	var width := lerpf(0.78, 1.32, config.body.build)
	rig.scale = Vector3(width, config.body.height, width)
	_refs["rig"] = rig

	_build_body(rig, family)
	_build_head(_refs["neck_top"], family)
	_build_slot_parts(family)
	_build_v2_blocking()
	_remember_rig_bases()
	_apply_expression()

	# Basis indirection: the procedural rig above is ALWAYS built; when a
	# family is registered as a mesh basis the caller is told to fetch it and
	# swap it in on top (the loader is asynchronous — see the signal docs).
	var head_entry := registry.resolve_head(family)
	if head_entry.basis == CharForgeRegistry.BASIS_MESH:
		mesh_basis_required.emit("head", head_entry)
	var body_entry := registry.resolve_body(archetype)
	if body_entry.basis == CharForgeRegistry.BASIS_MESH:
		mesh_basis_required.emit("body", body_entry)

	rebuilt.emit(config)


## The resolved basis for the current config: {"head": ..., "body": ...}.
func resolved_bases() -> Dictionary:
	return {
		"head": registry.resolve_head(config.head.family),
		"body": registry.resolve_body(config.body.archetype),
	}


## A named node of the rig just built ("rig", "body", "head", "jaw",
## "neck_top", the *_mount anchors …), or null when this config has none.
##
## Read-only accessor for the mesh-basis mount (scripts/pack_mount.gd), which
## has to hide the procedural rig and re-parent the procedural head onto a
## loaded skeleton. Every ref is rebuilt by rebuild(), so a caller must never
## cache what it gets back across a config change.
func rig_ref(ref_name: String) -> Node3D:
	var node: Variant = _refs.get(ref_name)
	return node as Node3D if node is Node3D else null


# =============================================================================
# Materials — the 11 palette regions -> house toon ShaderMaterials sharing one
# runtime palette texture (CharForgeMaterials). Slime/robot/synth express
# their look through shader-uniform variants rather than a different material
# class, so every avatar surface stays on the one shared shader.
# =============================================================================

func _make_materials() -> Dictionary:
	var family: String = config.head.family
	materials = CharForgeMaterials.for_config(config)
	var mats := {}
	for region in Char3DConfig.ALL_MATERIAL_REGIONS:
		mats[region] = materials.region(region)
	if family == "slime":
		mats["fur"] = materials.variant("fur", {"alpha": 0.78, "rim_strength": 0.8})
	elif family == "robot" or family == "synth":
		# Hard 3-band ramp + a strong rim reads as a machined surface under the
		# toon shader; there is no metallic term to reach for (and PBR metal
		# would look wrong next to the flat coat blocks anyway).
		for region in ["fur", "detail"]:
			mats[region] = materials.variant(region, {"band_cuts": 2.0, "shadow_tone": 0.4,
					"rim_strength": 0.9, "rim_power": 2.0})
		mats["iris"] = materials.variant("iris", {"emission": 1.4})
	_white_mat = materials.flat(Color(0.97, 0.96, 0.98))
	_blush_mat = materials.flat(Color(1.0, 0.45, 0.55), 0.85)
	return mats


func _mat(region: String) -> Material:
	if _mats.has(region):
		return _mats[region]
	return _mats["fur"]


## The body-surface region: humanoid maps to skin (anime pack precedent),
## everything else to fur.
func _body_region() -> String:
	return "skin" if config.head.family == "humanoid" else "fur"


# =============================================================================
# PROCEDURAL V2 — COLOUR BLOCKING
#
# jrpg-bases.md: "60/30/10 color blocking (fur/accent/detail), skin 15-25%
# visible, line = darkest + outline color".
# kemono.md: "color blocks: base coat, lighter inner-muzzle+chest/belly,
# socks/gloves (forearm/paw + shin/foot), inner-ear, tail tip, hair tuft, iris".
#
# Realized by RE-REGIONING body parts, not by layering garments over a bare
# body. Layering could not work: the skin under an added tunic stays in the
# mesh (and in the measurement — CharForgeBlocking.measure ignores occlusion by
# design), so the skin share could only ever grow. Low-poly avatars are built
# the same way for the same reason — you do not model a torso under a shirt.
#
# Only the two v2 lanes are blocked. Every `legacy`-preset family keeps
# _body_region() everywhere, so this stays additive for them exactly like the
# rest of v2. CharForgeBlocking.check_jrpg / check_kemono grade the result and
# tests/run_tests.gd asserts each lane passes its own grader.
# =============================================================================

## Body part -> palette region, JRPG lane: a sleeved tunic over hips and torso
## (fur, the 60), trousers and sleeves (accent, the 30), boots plus the belt and
## collar trim built by _build_v2_blocking (detail, the 10). Head, neck and
## hands are absent on purpose — they fall through to _body_region() and are the
## bare skin the 15-25% rule is about.
const JRPG_BLOCK_PLAN := {
	"hips": "fur", "belly": "fur", "chest": "fur",
	"leg": "accent", "arm": "accent", "foot": "detail", "forearm": "skin",
}

## kemono lane: the base coat stays _body_region() over the whole body; only the
## sock/glove extremities are their own block ("forearm/paw + shin/foot").
const KEMONO_BLOCK_PLAN := {
	"ankle": "socks", "paw": "socks", "hand": "socks", "foot": "socks",
	"fetlock": "socks",
}


## The palette region a named body part renders as under the active blocking
## plan (falls through to _body_region() for unblocked parts and legacy rigs).
func _block_region(part: String) -> String:
	if _is_v2():
		var preset := String(proportions.get("preset", "legacy"))
		var plan: Dictionary = JRPG_BLOCK_PLAN if preset.ends_with("jrpg") else KEMONO_BLOCK_PLAN
		if plan.has(part):
			return plan[part]
	return _body_region()


func _block_mat(part: String) -> Material:
	return _mat(_block_region(part))


## True when the current rig takes the JRPG (clothed hero) blocking lane rather
## than the kemono (coat + socks) one.
func _is_jrpg_lane() -> bool:
	return _is_v2() and String(proportions.get("preset", "legacy")).ends_with("jrpg")


## The colour blocks that are geometry of their own rather than a re-regioned
## body part: the JRPG detail trim, and the kemono chest/belly countershading.
## Runs after the slot parts so a marking can still layer on top.
func _build_v2_blocking() -> void:
	if not _is_v2():
		return
	var body: Node3D = _refs["body"]
	if _is_jrpg_lane():
		# The "10" of 60/30/10 is trim, not a fourth garment: a belt at the
		# tunic waist and a collar at the neck, both in `detail`. Both are cut
		# from the torso profile, so they fit it at every slider setting.
		_m(body, "Belt", _torso_loft(0.775, 0.83, 0.8, "detail", 1.075, 2), _mat("detail"),
				Vector3(0, 0.8 + _hip_lift, 0))
		_m(body, "Collar", _torso_loft(1.20, 1.252, 1.25, "detail", 1.1, 4), _mat("detail"),
				Vector3(0, 1.25 + _hip_lift, 0))
	else:
		# kemono.md's lighter block is "inner-muzzle + chest/belly" — the same
		# region on both, which is why the muzzle and this share a palette cell.
		_m(body, "Countershade", _belly_patch("innerMuzzle"), _mat("innerMuzzle"),
				Vector3(0, _hip_lift, 0))


## The light chest-and-belly patch: the front of the torso surface itself, a
## hair proud of it, with an oval outline.
func _belly_patch(region: String) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(0)
	var rows := 12
	var cols := 8
	var grid: Array = []
	for i in range(rows + 1):
		var y := lerpf(0.60, 1.17, float(i) / float(rows))
		var r := _torso_ring(y)
		var half := 0.92 * sqrt(maxf(1.0 - pow((y - 0.885) / 0.286, 2.0), 0.0))
		var line: Array = []
		for j in range(cols + 1):
			var ang := lerpf(-half, half, float(j) / float(cols))
			line.append(Vector3(sin(ang) * r.rx * 1.025, y, r.fwd + cos(ang) * r.rz * 1.03))
		grid.append(line)
	var uv := CharForgePalette.region_uv(region)
	var color := CharForgePalette.region_color(config, region)
	for i in range(rows):
		for j in range(cols):
			CharForgeLoft.quad(st, uv, color, grid[i][j], grid[i][j + 1], grid[i + 1][j + 1], grid[i + 1][j])
	st.generate_normals()
	return st.commit()


## Grades the CURRENTLY ASSEMBLED rig against its lane's colour-blocking rules.
## The scoping the two rule sets need is applied here, where the head node is
## known: the JRPG costume rules are measured over the body alone, the kemono
## coat/colour-block rules over the whole avatar (see CharForgeBlocking's
## SKIN_VISIBLE_BAND note). Returns {} for legacy families, which the research
## states no blocking rule for.
##   -> {"lane", "shares", "bodyShares", "check": {ok, reasons, ...}, "ok"}
func blocking_report() -> Dictionary:
	if not _is_v2() or not _refs.has("head"):
		return {}
	var shares := CharForgeBlocking.measure(self)
	var body_shares := CharForgeBlocking.measure(self, [_refs["head"]])
	var lane := "jrpg" if _is_jrpg_lane() else "kemono"
	var check: Dictionary = CharForgeBlocking.check_jrpg(body_shares) if lane == "jrpg" \
			else CharForgeBlocking.check_kemono(shares)
	return {"lane": lane, "shares": shares, "bodyShares": body_shares,
			"check": check, "ok": bool(check.ok)}


# =============================================================================
# Mesh helpers
# =============================================================================

func _m(parent: Node3D, mesh_name: String, mesh: Mesh, mat: Material, pos: Vector3,
		rot_deg: Vector3 = Vector3.ZERO, scl: Vector3 = Vector3.ONE) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.name = mesh_name
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = pos
	mi.rotation_degrees = rot_deg
	mi.scale = scl
	parent.add_child(mi)
	return mi


# --- LOW-POLY TESSELLATION ---------------------------------------------------
# Godot's primitive meshes default to 64 radial segments x 32 rings, which is
# ~4k triangles for a single SphereMesh. An avatar is 40-60 primitives, so the
# defaults put a fully-loaded character near 150k triangles — an order of
# magnitude over technique.md's ~5-15k Quest-3-browser budget for a WHOLE
# avatar, on a single-threaded WASM renderer with no LOD.
#
# These counts are chosen for a stylized toon look where the silhouette is
# carried by shape and the shading is banded (a 12-segment sphere reads as
# round under a 2-band ramp; it would not under PBR). tests/run_tests.gd
# asserts the resulting budget so this cannot silently regress.
const SPHERE_RADIAL := 12
const SPHERE_RINGS := 6
const CAPSULE_RADIAL := 12
const CAPSULE_RINGS := 4
const CYLINDER_RADIAL := 12
const TORUS_RINGS := 12
const TORUS_RING_SEGMENTS := 6


func _capsule(radius: float, height: float) -> CapsuleMesh:
	var c := CapsuleMesh.new()
	c.radius = radius
	c.height = height
	c.radial_segments = CAPSULE_RADIAL
	c.rings = CAPSULE_RINGS
	return c


func _sphere(radius: float) -> SphereMesh:
	return sphere(radius)


static func sphere(radius: float) -> SphereMesh:
	var s := SphereMesh.new()
	s.radius = radius
	s.height = radius * 2.0
	s.radial_segments = SPHERE_RADIAL
	s.rings = SPHERE_RINGS
	return s


func _cyl(top: float, bottom: float, height: float) -> CylinderMesh:
	var c := CylinderMesh.new()
	c.top_radius = top
	c.bottom_radius = bottom
	c.height = height
	c.radial_segments = CYLINDER_RADIAL
	c.rings = 1
	return c


func _box(size: Vector3) -> BoxMesh:
	var b := BoxMesh.new()
	b.size = size
	return b


func _prism(size: Vector3) -> PrismMesh:
	var p := PrismMesh.new()
	p.size = size
	return p


func _torus(inner: float, outer: float) -> TorusMesh:
	var t := TorusMesh.new()
	t.inner_radius = inner
	t.outer_radius = outer
	t.rings = TORUS_RINGS
	t.ring_segments = TORUS_RING_SEGMENTS
	return t


func _anchor(parent: Node3D, anchor_name: String, pos: Vector3) -> Node3D:
	var n := Node3D.new()
	n.name = anchor_name
	n.position = pos
	parent.add_child(n)
	return n


## Deterministic 0..1 pseudo-random derived from a part id + salt, so the same
## partId always yields the same shape variance.
func _hash01(text: String, salt: int = 0) -> float:
	var h: int = abs((text + str(salt)).hash())
	return float(h % 10000) / 10000.0


# =============================================================================
# Body
# =============================================================================

## Resolve the three proportion axes into the multipliers the builders use.
## MUST run before _build_body, and must be re-run per rebuild because the band
## depends on the resolved preset (digitigrade or not), which depends on family.
##
## `slime` gets NO hip lift: it has no legs to lengthen, so lifting its body
## would just detach the blob from the floor. Its length axes are inert by
## anatomy rather than by oversight, and the editor disables them for it — the
## curve/top round shipped two silently-inert families and that is the mistake
## being avoided here.
func _resolve_proportion_axes(family: String) -> void:
	var body_cfg: Variant = config.get("body")
	var b: Dictionary = body_cfg if body_cfg is Dictionary else {}
	var legs := clampf(_axis(b, "legs"), 0.0, 1.0)
	var arms := clampf(_axis(b, "arms"), 0.0, 1.0)
	var limb := clampf(_axis(b, "limb"), 0.0, 1.0)

	var digitigrade: bool = bool(proportions.get("digitigrade", false)) \
			and family not in HOOFED_FAMILIES
	var band := LEG_LEN_BAND_DIGITIGRADE if digitigrade else LEG_LEN_BAND

	_leg_len = lerpf(band.x, band.y, legs)
	_arm_len = lerpf(ARM_LEN_BAND.x, ARM_LEN_BAND.y, arms)
	_limb_girth = lerpf(LIMB_GIRTH_BAND.x, LIMB_GIRTH_BAND.y, limb)
	# The lift must match the leg the family ACTUALLY builds, not one nominal for
	# everyone: the digitigrade chain stands ~0.60 tall (paw 0.035 to thigh top
	# 0.61) against the plantigrade capsule's 0.50. Using 0.50 for both
	# under-lifts a stretched digitigrade leg and floats the paws off the floor —
	# the exact bug the fixed-foot construction exists to prevent.
	var nominal := NOMINAL_DIGITIGRADE_LEG_HEIGHT if digitigrade else NOMINAL_LEG_HEIGHT
	_hip_lift = 0.0 if family == "slime" else nominal * (_leg_len - 1.0)


## One shape axis, tolerating a config that predates it (absent -> the centred
## 0.5, which every band maps to the pre-axis value).
static func _axis(body: Dictionary, key: String) -> float:
	var v: Variant = body.get(key)
	if v is float or v is int:
		return float(v)
	return 0.5


func _build_body(rig: Node3D, family: String) -> void:
	_resolve_proportion_axes(family)
	var body := _anchor(rig, "Body", Vector3.ZERO)
	_refs["body"] = body
	var bm := _mat(_body_region())

	# SHAPE AXES (Char3DConfig body.curve / body.top). Deliberately not mesh
	# morphs: a scoping pass found ZERO body morph targets across all 75
	# vendored models (the 11 that have any are .vrm and all FACIAL —
	# base_a.vrm carries 56, every one of them on "Face.baked", while
	# "Body.baked" has none), so a morph slider would need asset authoring. The
	# procedural assembler is the one route that always exists, and it already
	# scales its primitives.
	#
	# Read HERE, above the match, because EVERY branch owes the sliders an
	# answer. They first landed inside the default branch only, which left the
	# two families that build their own primitives — slime and robot — silently
	# inert: 2 of the 29 selectable families where dragging Curve or Top did
	# nothing at all, with no UI affordance saying so. Both have a plain reading
	# of the axes (below), so they are DRIVEN rather than disabled; a slider that
	# is present and does nothing is the worse of the two honest options.
	#
	# Orthogonal to `build`: build scales the WHOLE rig (rebuild() writes
	# rig.scale from it), while these re-proportion the torso blocks that are
	# already here. No primitive is added in any branch, so the colour-blocking
	# region map and the Quest-3 triangle budget are untouched, and
	# proportions.gd's shoulder widths stay build's job.
	#
	# Every band is CENTRED on the pre-axis literal, so 0.5 rebuilds today's
	# silhouette EXACTLY — in all three branches. That is the whole migration
	# story: every stored definition predates these keys, the BFF has no
	# migration mechanism (Liquibase 001, definition is jsonb), so absent -> 0.5
	# must be a no-op. It is byte-identical, not merely close — each midpoint
	# below rounds to the same float32 the old literal did, and run_tests.gd
	# asserts it family by family.
	var curve: float = config.body.curve
	var top: float = config.body.top

	match family:
		"slime":
			# A slime is TWO blobs, so each axis owns one: the Base is its hips,
			# the Torso is its top, and what reads on screen is the ratio between
			# their widths. Nothing narrows a waist here because there is no
			# third block to narrow — the Torso is waist and chest at once, and
			# driving it from both axes would make each slider's effect depend on
			# where the other one is parked.
			_m(body, "Base", _sphere(0.34), bm, Vector3(0, 0.3, 0), Vector3.ZERO,
					Vector3(lerpf(1.00, 1.30, curve), 0.75, lerpf(0.95, 1.15, curve)))
			_m(body, "Torso", _sphere(0.26), bm, Vector3(0, 0.75, 0), Vector3.ZERO,
					Vector3(lerpf(0.90, 1.10, top), 1.1, lerpf(0.87, 1.03, top)))
			_m(body, "Core", _sphere(0.09), _mat("accent"), Vector3(0, 0.75, 0.05))
		"robot":
			# A robot is a chassis: `curve` widens the pelvis block, `top` widens
			# the torso block, both in X *and* Z for the same reason the default
			# branch does — a shape that only changes head-on reads as a bug from
			# the side. These two primitives carried NO scale argument before the
			# axes existed, so their bands are centred on 1.0 rather than on a
			# literal, and the centred stop must come out exactly Vector3.ONE.
			var chassis_scale := Vector3(lerpf(0.85, 1.15, curve), 1.0, lerpf(0.92, 1.08, curve))
			var torso_scale := Vector3(lerpf(0.88, 1.12, top), 1.0, lerpf(0.92, 1.08, top))
			var torso_z := lerpf(-0.012, 0.012, top)
			# The robot owes the proportion axes an answer too: its legs are a
			# strut pair, so length stretches the strut from the fixed foot and
			# girth thickens it, exactly as the default branch does. Leaving this
			# branch out is how curve/top shipped two silently-inert families.
			_m(body, "Hips", _box(Vector3(0.34, 0.18, 0.24)), bm, Vector3(0, 0.6 + _hip_lift, 0),
					Vector3.ZERO, chassis_scale)
			_m(body, "LegL", _cyl(0.07 * _limb_girth, 0.08 * _limb_girth, 0.5 * _leg_len),
					_mat("detail"), Vector3(0.12, 0.05 + 0.25 * _leg_len, 0))
			_m(body, "LegR", _cyl(0.07 * _limb_girth, 0.08 * _limb_girth, 0.5 * _leg_len),
					_mat("detail"), Vector3(-0.12, 0.05 + 0.25 * _leg_len, 0))
			_m(body, "FootL", _box(Vector3(0.14, 0.07, 0.2)), bm, Vector3(0.12, 0.045, 0.03))
			_m(body, "FootR", _box(Vector3(0.14, 0.07, 0.2)), bm, Vector3(-0.12, 0.045, 0.03))
			_m(body, "Torso", _box(Vector3(0.42, 0.4, 0.28)), bm, Vector3(0, 0.98 + _hip_lift, torso_z),
					Vector3.ZERO, torso_scale)
			# The panel is surface DETAIL, so it rides on the chassis face instead
			# of sitting at a fixed z: half the torso depth (0.28 / 2), scaled,
			# plus the 0.005 it always stood proud. A fixed z would sink into the
			# chest at top 1.0 and float off it at top 0.0. At the centred stop
			# that expression is the original 0.145 to the last float32 bit.
			_m(body, "Panel", _box(Vector3(0.2, 0.16, 0.02)), _mat("accent"),
					Vector3(0, 1.0 + _hip_lift, torso_z + 0.14 * torso_scale.z + 0.005))
			# The waist joins the two chassis blocks (they used to float apart).
			_m(body, "Waist", _cyl(0.09, 0.09, 0.2), _mat("detail"), Vector3(0, 0.735 + _hip_lift, 0))
			_arm(body, 1.0, family)
			_arm(body, -1.0, family)
		_:
			# ONE continuous profile, cut into three blocks. The torso used to be
			# three overlapping balls, which read as a snowman from every angle;
			# the blocks survive because colour blocking assigns regions to them.
			_build_torso(body, curve, top)
			_leg(body, 1.0, family)
			_leg(body, -1.0, family)
			_arm(body, 1.0, family)
			_arm(body, -1.0, family)

	# Every mount above the hips rides the same lift as the torso, or a longer
	# leg would leave the head, tail, wings and accessory floating at the old
	# height while the body moved out from under them.
	var neck_y := 1.28 + _hip_lift
	if family == "slime":
		neck_y = 0.95
	else:
		_m(body, "Neck", _cyl(0.058, 0.07, 0.16), bm, Vector3(0, neck_y + 0.02, 0.005))
	# A big (chibi) head needs its chin lifted clear of the chest; a head at
	# scale 1 sits directly on the neck.
	var chin_lift: float = maxf(float(proportions.get("headScale", 1.0)) - 1.0, 0.0) * 0.06
	_refs["neck_top"] = _anchor(body, "NeckTop", Vector3(0, neck_y + 0.10 + chin_lift, 0.015))
	_refs["tail_mount"] = _anchor(body, "TailMount", Vector3(0, 0.62 + _hip_lift, -0.12))
	_refs["wing_mount"] = _anchor(body, "WingMount", Vector3(0, 1.1 + _hip_lift, -0.11))
	_refs["accessory_mount"] = _anchor(body, "AccessoryMount", Vector3(0, neck_y, 0))
	_refs["chest_front"] = _anchor(body, "ChestFront", Vector3(0, 1.02 + _hip_lift, _torso_z(0.0, 1.02)))


## The torso silhouette: height, half-width, half-depth, forward offset, from
## the crotch to the base of the neck. Every surface that has to SIT on the body
## (belly patch, belt, markings) reads this through _torso_ring(), so nothing
## floats in front of it or sinks into it when a slider moves.
const TORSO_PROFILE := [
	[0.46, 0.070, 0.070, 0.0], [0.50, 0.128, 0.108, 0.0],
	[0.58, 0.172, 0.142, -0.004], [0.66, 0.178, 0.144, -0.004],
	[0.74, 0.158, 0.130, 0.0], [0.84, 0.137, 0.114, 0.004],
	[0.94, 0.146, 0.121, 0.009], [1.04, 0.166, 0.133, 0.012],
	[1.12, 0.170, 0.124, 0.006], [1.19, 0.143, 0.101, 0.0],
	[1.24, 0.092, 0.078, 0.0], [1.28, 0.045, 0.045, 0.0],
]
## Where the profile is cut: hips | belly | chest.
const TORSO_CUTS := [0.46, 0.74, 0.94, 1.28]


## The torso cross-section at height `y` (before the hip lift) under the current
## curve / top / shoulder settings: {rx, rz, fwd}.
func _torso_ring(y: float) -> Dictionary:
	var row: Array = TORSO_PROFILE[0]
	for i in range(TORSO_PROFILE.size() - 1):
		var lo: Array = TORSO_PROFILE[i]
		var hi: Array = TORSO_PROFILE[i + 1]
		row = hi
		if y <= hi[0]:
			var t := clampf(inverse_lerp(lo[0], hi[0], y), 0.0, 1.0)
			row = [y, lerpf(lo[1], hi[1], t), lerpf(lo[2], hi[2], t), lerpf(lo[3], hi[3], t)]
			break
	# -1..1, centred: 0 leaves the profile above untouched.
	var c: float = config.body.curve * 2.0 - 1.0
	var t2: float = config.body.top * 2.0 - 1.0
	var hip := exp(-pow((y - 0.63) / 0.10, 2.0))
	var waist := exp(-pow((y - 0.85) / 0.08, 2.0))
	var chest := exp(-pow((y - 1.06) / 0.10, 2.0))
	var shoulder: float = lerpf(1.0, clampf(float(proportions.get("shoulderHeadWidths", 1.0)), 0.8, 1.8), 0.22)
	var broad := lerpf(1.0, shoulder, smoothstep(0.90, 1.08, y) * (1.0 - smoothstep(1.20, 1.28, y)))
	return {
		"rx": row[1] * broad * (1.0 + c * (0.15 * hip - 0.10 * waist) + t2 * 0.08 * chest),
		"rz": row[2] * (1.0 + c * (0.12 * hip - 0.05 * waist) + t2 * 0.13 * chest),
		"fwd": row[3] + t2 * 0.018 * chest,
	}


## Front surface of the torso at (x, y), before the hip lift.
func _torso_z(x: float, y: float) -> float:
	var r := _torso_ring(y)
	var k := clampf(x / maxf(r.rx, 0.001), -0.98, 0.98)
	return r.fwd + r.rz * sqrt(1.0 - k * k)


func _torso_loft(from_y: float, to_y: float, origin_y: float, region: String,
		grow: float = 1.0, steps: int = 6, cap: bool = false) -> ArrayMesh:
	var sections: Array = []
	for i in range(steps + 1):
		var y := lerpf(from_y, to_y, float(i) / float(steps))
		var r := _torso_ring(y)
		sections.append({"z": y - origin_y, "y": -r.fwd, "rx": r.rx * grow, "ry": r.rz * grow})
	return CharForgeLoft.column(sections, CharForgePalette.region_uv(region),
			CharForgePalette.region_color(config, region), TORSO_SEGMENTS, cap)


const TORSO_SEGMENTS := 20


func _build_torso(body: Node3D, _curve: float, _top: float) -> void:
	var blocks := [["Hips", "hips", 0.62], ["Belly", "belly", 0.85], ["Chest", "chest", 1.08]]
	for i in range(blocks.size()):
		var region := _block_region(blocks[i][1])
		_m(body, blocks[i][0],
				_torso_loft(TORSO_CUTS[i], TORSO_CUTS[i + 1], blocks[i][2], region, 1.0, 6, i == 0),
				_mat(region), Vector3(0, blocks[i][2] + _hip_lift, 0))
	if _is_jrpg_lane():
		# The tunic hangs over the trousers, so the garment reads as clothing.
		var hem_uv := CharForgePalette.region_uv("fur")
		var hem_color := CharForgePalette.region_color(config, "fur")
		var hip := _torso_ring(0.66)
		_m(body, "Hem", CharForgeLoft.column([
				{"z": -0.20, "rx": hip.rx * 1.22, "ry": hip.rz * 1.28},
				{"z": -0.10, "rx": hip.rx * 1.12, "ry": hip.rz * 1.15},
				{"z": 0.0, "rx": hip.rx * 1.0, "ry": hip.rz * 1.0}], hem_uv, hem_color, TORSO_SEGMENTS, true),
				_mat("fur"), Vector3(0, 0.66 + _hip_lift, 0))


## A tapered limb segment from `a` to `b` (radius ra -> rb). Segments share their
## end points and a joint ball covers each one, so a limb cannot come apart: the
## old arm placed every piece from its own literals, and the pieces drifted.
func _segment(parent: Node3D, seg_name: String, a: Vector3, b: Vector3,
		ra: float, rb: float, mat: Material) -> MeshInstance3D:
	var mi := _m(parent, seg_name, _cyl(ra, rb, a.distance_to(b)), mat, (a + b) * 0.5)
	mi.quaternion = Quaternion(Vector3.UP, (a - b).normalized())
	return mi


## Half the distance between the feet, shared by legs, hooves, cuffs and socks.
const LEG_X := 0.092


func _leg(body: Node3D, side: float, family: String) -> void:
	var suffix := "L" if side > 0.0 else "R"
	if bool(proportions.get("digitigrade", false)) and family not in HOOFED_FAMILIES:
		_build_digitigrade_leg(body, side, suffix, _mat(_body_region()))
		return
	# The leg grows from a FIXED FOOT upward (its bottom stays at 0.07), and its
	# top always ends inside the hips. Girth scales the radius only.
	_m(body, "Leg" + suffix, _cyl(0.088 * _limb_girth, 0.052 * _limb_girth, NOMINAL_LEG_HEIGHT * _leg_len),
			_block_mat("leg"), Vector3(side * LEG_X, 0.07 + 0.25 * _leg_len, 0))
	if family in HOOFED_FAMILIES:
		# A hoof is never a sock, so a hoofed kemono gets its sock block as a
		# real fetlock cuff above the hoof rather than by recolouring it.
		if _is_v2() and not _is_jrpg_lane():
			_m(body, "Fetlock" + suffix, _cyl(0.062, 0.078, 0.12), _block_mat("fetlock"),
					Vector3(side * LEG_X, 0.135, 0.002))
		_m(body, "Hoof" + suffix, _cyl(0.062, 0.078, 0.09), _mat("line"), Vector3(side * LEG_X, 0.045, 0.012))
	else:
		_m(body, "Foot" + suffix, _sphere(0.072), _block_mat("foot"), Vector3(side * LEG_X, 0.045, 0.035),
				Vector3.ZERO, Vector3(0.95, 0.62, 1.55))


## DIGITIGRADE leg (kemono.md: "limbs taper, mitt hands, DIGITIGRADE legs"): a
## forward-raked thigh, a back-raked shin and a raised hock standing on the toes.
## One joint chain, so every length keeps the segments connected.
func _build_digitigrade_leg(body: Node3D, side: float, suffix: String, bm: Material) -> void:
	var x := side * LEG_X
	var l := _leg_len
	var g := _limb_girth
	var hip := Vector3(x, 0.10 + 0.48 * l, 0.0)
	var knee := Vector3(x * 1.08, 0.10 + 0.24 * l, 0.062)
	var hock := Vector3(x * 1.08, 0.05 + 0.12 * l, -0.055)
	var toes := Vector3(x * 1.08, 0.045, 0.02)
	var sock := _block_mat("ankle")
	_m(body, "Hip" + suffix, _sphere(0.088 * g), bm, hip)
	_segment(body, "Thigh" + suffix, hip, knee, 0.088 * g, 0.060 * g, bm)
	_m(body, "Knee" + suffix, _sphere(0.060 * g), bm, knee)
	_segment(body, "Shin" + suffix, knee, hock, 0.060 * g, 0.040 * g, bm)
	_m(body, "Hock" + suffix, _sphere(0.041 * g), sock, hock)
	_segment(body, "Ankle" + suffix, hock, toes, 0.041 * g, 0.044 * g, sock)
	# The paw: a short pad standing on the toes rather than a flat foot.
	_m(body, "Paw" + suffix, _sphere(0.064), _block_mat("paw"),
			Vector3(x * 1.08, 0.036, 0.058), Vector3.ZERO, Vector3(1.0, 0.58, 1.45))


## The arm: shoulder -> elbow -> wrist -> hand, one chain in a relaxed A-pose.
##
## It hangs from a FIXED shoulder set into the chest, so length reaches further
## down and never lifts the arm out of its socket. The previous version rotated
## the sleeve with its lower end INWARD while placing the forearm and hand
## OUTWARD, which is why every character had detached, broken-looking arms.
func _arm(body: Node3D, side: float, family: String) -> void:
	var suffix := "L" if side > 0.0 else "R"
	var is_robot := family == "robot"
	var upper_mat := _mat("detail") if is_robot else _block_mat("arm")
	var lower_mat := _mat("detail") if is_robot else _block_mat("forearm")
	var taper: float = clampf(float(proportions.get("limbTaper", 1.0)), 0.3, 1.0)
	var shoulder: float = lerpf(1.0, clampf(float(proportions.get("shoulderHeadWidths", 1.0)), 0.8, 1.8), 0.22)
	var a := _arm_len
	var g := _limb_girth
	var r_shoulder := 0.060 * g
	var r_elbow := 0.050 * lerpf(1.0, taper, 0.3) * g
	var r_wrist := 0.044 * lerpf(1.0, taper, 0.4) * g

	var root := Vector3(side * (0.262 if is_robot else 0.150 * shoulder), 1.118 + _hip_lift, 0.0)
	var elbow := root + Vector3(side * 0.056, -0.205, -0.012) * a
	var wrist := elbow + Vector3(side * 0.030, -0.200, 0.045) * a
	if config.get("life", {}).has("holding"):
		# Both hands on whatever it carries (CharForgeLife puts it there).
		wrist = Vector3(side * 0.135, 0.965 + _hip_lift, _torso_z(0.0, 1.02) + CharForgeLife.HELD_REACH * 0.62)
		var reach := wrist - root
		var bone := 0.21 * a
		var out := maxf(bone * bone - reach.length_squared() * 0.25, 0.0004)
		elbow = root + reach * 0.5 + Vector3(side * 0.72, -0.62, -0.30).normalized() * sqrt(out)
	_m(body, "Shoulder" + suffix, _sphere(r_shoulder), upper_mat, root)
	_segment(body, "Arm" + suffix, root, elbow, r_shoulder, r_elbow, upper_mat)
	_m(body, "Elbow" + suffix, _sphere(r_elbow), lower_mat, elbow)
	_segment(body, "Forearm" + suffix, elbow, wrist, r_elbow, r_wrist, lower_mat)

	# jrpg-bases.md hands 1.4-1.6x; kemono "mitt hands" land on the same knob. The
	# hand keeps its OWN size (handScale): limb girth is arms and legs, so a
	# thick-limbed character does not get balloon hands.
	var hand_scale: float = clampf(float(proportions.get("handScale", 1.0)), 0.9, 1.6)
	var hand_r := 0.047 * hand_scale
	var along := (wrist - elbow).normalized()
	var hand_pos := wrist + along * hand_r * 0.72
	var hand := _m(body, "Hand" + suffix, _sphere(hand_r), _block_mat("hand"), hand_pos,
			Vector3.ZERO, Vector3(0.78, 1.18, 0.98))
	hand.quaternion = Quaternion(Vector3.DOWN, along)
	hand.scale = Vector3(0.78, 1.18, 0.98)
	_m(body, "Thumb" + suffix, _sphere(hand_r * 0.42), _block_mat("hand"),
			hand_pos + Vector3(-side * hand_r * 0.25, hand_r * 0.15, hand_r * 0.85),
			Vector3(28.0, 0, 0), Vector3(0.85, 1.35, 0.85))


# =============================================================================
# Head — per-family construction (all 29 families visually distinct)
# =============================================================================

# Spec keys: skull ("sphere"/"box"/"dome"/"blob"), skull_s Vector3,
# muzzle ("box"/"cyl"/"cone"/"beak"/"flat"/"wide"/"none"), mlen/mwide base
# multipliers, ears (default style), eyes ("front"/"side"), eye_s, horns
# (default style), extras (Array of tokens realized by _build_extra).
func _head_spec(family: String) -> Dictionary:
	match family:
		"canid":
			return {"skull": "sphere", "skull_s": Vector3(1, 0.96, 1.02), "muzzle": "box", "mlen": 1.0, "mwide": 0.9, "ears": "pointy", "eyes": "front", "eye_s": 1.0, "horns": "none", "extras": ["nose"]}
		"felid":
			return {"skull": "sphere", "skull_s": Vector3(1.04, 0.98, 0.98), "muzzle": "box", "mlen": 0.45, "mwide": 1.0, "ears": "pointy_wide", "eyes": "front", "eye_s": 1.15, "horns": "none", "extras": ["nose", "whiskers"]}
		"avian":
			return {"skull": "dome", "skull_s": Vector3(0.95, 1.0, 0.95), "muzzle": "beak", "mlen": 0.9, "mwide": 0.7, "ears": "none", "eyes": "side", "eye_s": 1.0, "horns": "none", "extras": ["crest"]}
		"reptile":
			return {"skull": "sphere", "skull_s": Vector3(0.98, 0.8, 1.1), "muzzle": "cyl", "mlen": 1.2, "mwide": 0.85, "ears": "none", "eyes": "side", "eye_s": 0.95, "horns": "none", "extras": ["brow_ridge", "spikes"]}
		"dragon":
			return {"skull": "sphere", "skull_s": Vector3(1.05, 0.92, 1.12), "muzzle": "box", "mlen": 1.25, "mwide": 1.0, "ears": "fin", "eyes": "front", "eye_s": 1.0, "horns": "curved", "extras": ["nose", "brow_ridge", "spikes"]}
		"dino":
			return {"skull": "sphere", "skull_s": Vector3(1.0, 0.9, 1.16), "muzzle": "wide", "mlen": 1.35, "mwide": 1.15, "ears": "none", "eyes": "front", "eye_s": 0.8, "horns": "none", "extras": ["brow_ridge", "teeth"]}
		"kobold":
			return {"skull": "sphere", "skull_s": Vector3(0.88, 0.85, 0.9), "muzzle": "box", "mlen": 0.65, "mwide": 0.85, "ears": "big", "eyes": "front", "eye_s": 1.3, "horns": "stubs", "extras": ["nose"]}
		"gryphon":
			return {"skull": "dome", "skull_s": Vector3(1.0, 1.0, 1.0), "muzzle": "beak", "mlen": 1.0, "mwide": 0.8, "ears": "tuft", "eyes": "front", "eye_s": 1.05, "horns": "none", "extras": ["crest"]}
		"equine":
			return {"skull": "sphere", "skull_s": Vector3(0.92, 1.0, 1.1), "muzzle": "cyl", "mlen": 1.45, "mwide": 1.0, "ears": "pointy", "eyes": "side", "eye_s": 0.95, "horns": "none", "extras": ["nose", "forelock"]}
		"cervine":
			return {"skull": "sphere", "skull_s": Vector3(0.9, 0.98, 1.05), "muzzle": "cyl", "mlen": 1.2, "mwide": 0.85, "ears": "round_big", "eyes": "side", "eye_s": 1.0, "horns": "antler", "extras": ["nose"]}
		"bovine":
			return {"skull": "sphere", "skull_s": Vector3(1.08, 0.95, 1.05), "muzzle": "wide", "mlen": 1.0, "mwide": 1.3, "ears": "droop", "eyes": "side", "eye_s": 0.9, "horns": "straight_out", "extras": ["nose_plate"]}
		"caprine":
			return {"skull": "sphere", "skull_s": Vector3(0.94, 0.96, 1.02), "muzzle": "cyl", "mlen": 0.95, "mwide": 0.8, "ears": "droop", "eyes": "side", "eye_s": 0.95, "horns": "ram", "extras": ["nose", "goatee"]}
		"suid":
			return {"skull": "sphere", "skull_s": Vector3(1.05, 0.95, 1.0), "muzzle": "flat", "mlen": 0.7, "mwide": 1.1, "ears": "droop_big", "eyes": "front", "eye_s": 0.85, "horns": "none", "extras": ["tusks", "snout_disc"]}
		"hyena":
			return {"skull": "sphere", "skull_s": Vector3(1.02, 1.0, 1.04), "muzzle": "box", "mlen": 0.9, "mwide": 1.05, "ears": "round_big", "eyes": "front", "eye_s": 1.0, "horns": "none", "extras": ["nose", "teeth"]}
		"lapine":
			return {"skull": "sphere", "skull_s": Vector3(0.98, 1.02, 0.95), "muzzle": "box", "mlen": 0.3, "mwide": 0.8, "ears": "long", "eyes": "front", "eye_s": 1.2, "horns": "none", "extras": ["nose", "buck_teeth"]}
		"rodent":
			return {"skull": "sphere", "skull_s": Vector3(0.95, 0.95, 1.0), "muzzle": "cone", "mlen": 0.6, "mwide": 0.7, "ears": "round", "eyes": "front", "eye_s": 1.15, "horns": "none", "extras": ["nose", "whiskers", "buck_teeth"]}
		"macropod":
			return {"skull": "sphere", "skull_s": Vector3(0.9, 0.98, 1.08), "muzzle": "cyl", "mlen": 1.1, "mwide": 0.8, "ears": "long_angled", "eyes": "side", "eye_s": 1.0, "horns": "none", "extras": ["nose"]}
		"moth":
			return {"skull": "sphere", "skull_s": Vector3(1.05, 1.0, 0.95), "muzzle": "none", "mlen": 0.0, "mwide": 0.0, "ears": "none", "eyes": "front", "eye_s": 1.5, "horns": "none", "extras": ["antennae_feather", "fuzz_ruff"]}
		"insect":
			return {"skull": "dome", "skull_s": Vector3(1.0, 0.95, 0.95), "muzzle": "none", "mlen": 0.0, "mwide": 0.0, "ears": "none", "eyes": "compound", "eye_s": 1.4, "horns": "none", "extras": ["antennae", "mandibles"]}
		"bat":
			return {"skull": "sphere", "skull_s": Vector3(0.98, 0.98, 0.95), "muzzle": "box", "mlen": 0.4, "mwide": 0.85, "ears": "huge", "eyes": "front", "eye_s": 1.2, "horns": "none", "extras": ["nose", "fangs"]}
		"ursine":
			return {"skull": "sphere", "skull_s": Vector3(1.1, 1.0, 1.05), "muzzle": "box", "mlen": 0.75, "mwide": 1.1, "ears": "round", "eyes": "front", "eye_s": 0.9, "horns": "none", "extras": ["nose"]}
		"mustelid":
			return {"skull": "sphere", "skull_s": Vector3(0.9, 0.88, 1.05), "muzzle": "box", "mlen": 0.55, "mwide": 0.8, "ears": "round", "eyes": "front", "eye_s": 1.05, "horns": "none", "extras": ["nose", "whiskers"]}
		"procyonid":
			return {"skull": "sphere", "skull_s": Vector3(1.0, 0.96, 1.0), "muzzle": "box", "mlen": 0.7, "mwide": 0.9, "ears": "round", "eyes": "front", "eye_s": 1.05, "horns": "none", "extras": ["nose", "eye_mask"]}
		"amphibian":
			return {"skull": "sphere", "skull_s": Vector3(1.2, 0.75, 1.05), "muzzle": "none", "mlen": 0.0, "mwide": 0.0, "ears": "none", "eyes": "top", "eye_s": 1.3, "horns": "none", "extras": ["wide_mouth"]}
		"aquatic":
			return {"skull": "sphere", "skull_s": Vector3(0.95, 0.9, 1.15), "muzzle": "cyl", "mlen": 1.0, "mwide": 0.95, "ears": "fin", "eyes": "side", "eye_s": 0.95, "horns": "none", "extras": ["dorsal_fin"]}
		"slime":
			return {"skull": "blob", "skull_s": Vector3(1.1, 0.95, 1.05), "muzzle": "none", "mlen": 0.0, "mwide": 0.0, "ears": "none", "eyes": "front", "eye_s": 1.1, "horns": "none", "extras": ["drips"]}
		"robot":
			return {"skull": "box", "skull_s": Vector3(1.0, 0.95, 0.95), "muzzle": "grille", "mlen": 0.5, "mwide": 1.0, "ears": "none", "eyes": "visor_dots", "eye_s": 1.0, "horns": "none", "extras": ["antenna_bolt"]}
		"synth":
			return {"skull": "dome", "skull_s": Vector3(1.02, 1.0, 1.0), "muzzle": "box", "mlen": 0.6, "mwide": 0.9, "ears": "fin", "eyes": "visor", "eye_s": 1.0, "horns": "none", "extras": ["seams"]}
		_:
			# humanoid
			return {"skull": "sphere", "skull_s": Vector3(0.98, 1.05, 0.98), "muzzle": "none", "mlen": 0.0, "mwide": 0.0, "ears": "human", "eyes": "front", "eye_s": 1.1, "horns": "none", "extras": ["nose_small"]}


## Head-local geometry constants the proportion ratios are expressed against
## (the primitive skull is a 0.17-radius sphere centred at y = 0.08).
const SKULL_RADIUS := 0.17
const HEAD_DEPTH := SKULL_RADIUS * 2.0
const HEAD_CROWN_Y := 0.25


## True when this config takes the v2 (kemono / JRPG) proportion treatment
## rather than the pre-v2 primitives.
func _is_v2() -> bool:
	return String(proportions.get("preset", "legacy")) != "legacy"


func _build_head(neck_top: Node3D, family: String) -> void:
	var spec := _head_spec(family)
	var head := _anchor(neck_top, "Head", Vector3.ZERO)
	_refs["head"] = head
	# V2: the head is sized from the preset's heads-tall figure (chibi kemono
	# 2.5-3, standard kemono 4.5-5.5, heroic JRPG 6-7). The `legacy` preset's
	# headScale is exactly 1.0, so untouched families keep the old anime bump.
	var head_scale: float = float(proportions.get("headScale", 1.0))
	if not _is_v2() and config.style == "anime":
		head_scale *= 1.12
	head.scale = Vector3.ONE * head_scale

	# Deterministic per-variant jitter so two variants of one family differ.
	var jitter := _hash01(config.head.variant, 7)
	var skull_s: Vector3 = spec.skull_s * (0.95 + 0.1 * jitter)
	var head_mat := _mat(_body_region())

	match spec.skull:
		"box":
			_m(head, "Skull", _box(Vector3(0.32, 0.28, 0.3)), head_mat, Vector3(0, 0.08, 0), Vector3.ZERO, skull_s)
		"dome":
			_m(head, "Skull", _sphere(0.17), head_mat, Vector3(0, 0.08, 0), Vector3.ZERO, skull_s * Vector3(1.0, 1.15, 1.0))
		"blob":
			var blob := _m(head, "Skull", _sphere(0.19), head_mat, Vector3(0, 0.07, 0), Vector3.ZERO, skull_s)
			_m(head, "Drip", _sphere(0.05), head_mat, Vector3(0.1, -0.04, 0.1))
			blob.scale.y *= 0.9
		_:
			_m(head, "Skull", _sphere(0.17), head_mat, Vector3(0, 0.08, 0), Vector3.ZERO, skull_s)

	_build_muzzle(head, spec, family)
	_collect_face_surface(head)
	_build_jaw(head, spec, family)
	_build_eyes(head, spec)
	_build_brows(head, spec)

	# Ears: config earStyle / parts.ears override the family default.
	var ear_style := _ear_style_for(spec)
	if ear_style != "none":
		_build_ear(head, ear_style, 1.0)
		_build_ear(head, ear_style, -1.0)

	# Horns: config hornStyle overrides the family default.
	var horn_style: String = spec.horns
	if config.head.hornStyle != null:
		horn_style = _keyword_horn_style(String(config.head.hornStyle))
	if horn_style != "none":
		_build_horn(head, horn_style)

	for extra in spec.extras:
		_build_extra(head, extra, spec)

	# Blush — hidden except for the embarrassed expression.
	var blush := _anchor(head, "Blush", Vector3.ZERO)
	var eye_ref: Node3D = _refs.get("eye_l")
	var blush_x := 0.1
	var blush_y := 0.0
	if eye_ref != null and eye_ref != _refs.get("eye_r"):
		blush_x = clampf(absf(eye_ref.position.x) * 1.12, 0.07, 0.115)
		blush_y = eye_ref.position.y - 0.062
	_m(blush, "BlushL", _face_patch(blush_x, blush_y, 0.032, 0.017, 0.006), _blush_mat, Vector3.ZERO)
	_m(blush, "BlushR", _face_patch(-blush_x, blush_y, 0.032, 0.017, 0.006), _blush_mat, Vector3.ZERO)
	blush.visible = false
	_refs["blush"] = blush

	_refs["feature_mount"] = _anchor(head, "FeatureMount", Vector3(0, 0.14, -0.02))
	_refs["hair_mount"] = _anchor(head, "HairMount", Vector3(0, 0.16, -0.01))


func _muzzle_len(spec: Dictionary) -> float:
	var l: float = spec.mlen * lerpf(0.45, 1.6, config.head.snoutLength)
	if config.style == "anime":
		l *= 0.7
	return l


## V2 muzzle depth in head-local units.
##
## kemono.md gives the muzzle as 15-25% of head depth; that band is the row's
## `muzzleDepthRatio` and describes a family whose head-spec length multiplier
## (`mlen`) is 1.0. Species with genuinely longer or shorter faces (equine 1.45,
## lapine 0.3) scale that base by their own multiplier, clamped so no kemono
## face degenerates into either a pug or a crocodile.
func _v2_muzzle_depth(spec: Dictionary) -> float:
	var base: float = HEAD_DEPTH * float(proportions.get("muzzleDepthRatio", 0.19))
	var family_scale: float = clampf(float(spec.mlen), 0.45, 1.6)
	# snoutLength already swept the ratio across its band inside
	# CharForgeProportions; here it only nudges the family multiplier so the
	# slider still reads as "longer snout" within a species.
	return base * family_scale * lerpf(0.85, 1.15, config.head.snoutLength)


## The plush lofted muzzle: a wide-rounded ring-loft that tapers into the
## cheeks, never a cone (CharForgeLoft.MIN_TIP_FRACTION floors the tip ring),
## with a lighter inner-muzzle block underneath — the kemono.md colour rule
## "lighter inner-muzzle + chest/belly", which is why `innerMuzzle` derives
## from `fur` lightened.
func _build_v2_muzzle(head: Node3D, spec: Dictionary) -> void:
	var depth := _v2_muzzle_depth(spec)
	var width_ratio: float = float(proportions.get("muzzleWidthRatio", 0.56))
	var half_width: float = SKULL_RADIUS * width_ratio * float(spec.mwide)
	var half_height: float = half_width * 0.74
	var taper: float = float(proportions.get("muzzleTaper", 0.4))
	# The whole muzzle is the light block. As a small lump under a coat-coloured
	# muzzle it read as a stray tooth and hid the mouth line on dark coats.
	var region := "innerMuzzle"

	var mesh := CharForgeLoft.muzzle(depth + SKULL_RADIUS * 0.22, half_width, half_height, taper,
			CharForgePalette.region_uv(region), CharForgePalette.region_color(config, region))
	# Rooted well inside the skull, so the cheeks swallow its open back edge.
	var muzzle := _m(head, "Muzzle", mesh, _mat(region), Vector3(0, -0.012, SKULL_RADIUS * 0.5))
	_refs["muzzle"] = muzzle
	_refs["muzzle_half"] = Vector2(half_width, half_height)

	var inner := CharForgeLoft.muzzle(depth * 0.92, half_width * 0.62, half_height * 0.42,
			taper, CharForgePalette.region_uv("innerMuzzle"),
			CharForgePalette.region_color(config, "innerMuzzle"))
	_m(head, "InnerMuzzle", inner, _mat("innerMuzzle"),
			Vector3(0, -0.012 - half_height * 0.62, SKULL_RADIUS * 0.72 - 0.012))


func _build_muzzle(head: Node3D, spec: Dictionary, family: String) -> void:
	var bm := _mat(_body_region())
	var length := _muzzle_len(spec)
	var wide: float = spec.mwide
	# V2 replaces the crude box/cylinder/cone muzzles with a lofted one. Beaks,
	# grilles and muzzle-less faces keep their bespoke geometry.
	if _is_v2() and spec.muzzle in ["box", "cyl", "cone", "wide", "flat"]:
		_build_v2_muzzle(head, spec)
		return
	match spec.muzzle:
		"box", "wide", "flat", "cyl", "cone":
			# Same plush loft as the v2 heads, at this family's own length.
			var round_snout: bool = spec.muzzle in ["cyl", "cone"]
			var half := Vector2(0.088 * wide, 0.058) if not round_snout else Vector2(0.078 * wide, 0.062)
			if spec.muzzle == "wide":
				half.y = 0.066
			var region := _body_region()
			_m(head, "Muzzle", CharForgeLoft.muzzle(0.055 + 0.13 * length, half.x, half.y,
					0.42 if round_snout else 0.26, CharForgePalette.region_uv(region),
					CharForgePalette.region_color(config, region)), bm, Vector3(0, -0.012, SKULL_RADIUS * 0.68))
			_refs["muzzle_half"] = half
		"beak":
			_m(head, "Beak", _cyl(0.004, 0.062 * wide, 0.16 * length), _mat("detail"),
					Vector3(0, 0.0, 0.135 + 0.075 * length), Vector3(98, 0, 0), Vector3(1.0, 1.0, 0.8))
		"grille":
			_m(head, "Grille", _box(Vector3(0.16, 0.07, 0.05)), _mat("line"), Vector3(0, -0.06, 0.15))
		_:
			pass


# --- FACE SURFACE ------------------------------------------------------------
# Every facial feature is placed by casting a ray at the head that was actually
# built, never from a literal z. The literals only fitted one head shape: on
# every other one the nose hung in front of the muzzle, the brows were slabs
# beside the temples, and the mouth was a box under the chin.

var _face_shapes: Array = []


func _collect_face_surface(head: Node3D) -> void:
	_face_shapes.clear()
	for child in head.get_children():
		if child is MeshInstance3D and (child as MeshInstance3D).mesh != null:
			var tri := (child as MeshInstance3D).mesh.generate_triangle_mesh()
			if tri != null:
				_face_shapes.append([tri, (child as MeshInstance3D).transform])


## The front-most z of the head at (x, y), in head space.
func _face_z(x: float, y: float) -> float:
	var best := -INF
	for shape in _face_shapes:
		var inv: Transform3D = (shape[1] as Transform3D).affine_inverse()
		var hit: Dictionary = (shape[0] as TriangleMesh).intersect_ray(
				inv * Vector3(x, y, 1.0), (inv.basis * Vector3(0, 0, -1)).normalized())
		if not hit.is_empty():
			best = maxf(best, ((shape[1] as Transform3D) * (hit.position as Vector3)).z)
	return best if best > -INF else 0.03


## The top of the head above `x`, in head space.
func _head_top(x: float) -> float:
	var best := -INF
	for shape in _face_shapes:
		var inv: Transform3D = (shape[1] as Transform3D).affine_inverse()
		var hit: Dictionary = (shape[0] as TriangleMesh).intersect_ray(
				inv * Vector3(x, 1.0, 0.0), (inv.basis * Vector3.DOWN).normalized())
		if not hit.is_empty():
			best = maxf(best, ((shape[1] as Transform3D) * (hit.position as Vector3)).y)
	return best if best > -INF else 0.17


## The smoothed outward direction of the face at (x, y).
func _face_normal(x: float, y: float) -> Vector3:
	var e := 0.022
	return Vector3((_face_z(x - e, y) - _face_z(x + e, y)) / (2.0 * e),
			(_face_z(x, y - e) - _face_z(x, y + e)) / (2.0 * e), 1.0).normalized()


## An oval patch of the face surface itself, `lift` proud of it: blush, eye
## masks and anything else that is painted on rather than stuck on.
func _face_patch(cx: float, cy: float, rx: float, ry: float, lift: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(0)
	var rings := 5
	var segs := 18
	var center := Vector3(cx, cy, _face_z(cx, cy) + lift)
	var prev: Array = []
	for r in range(1, rings + 1):
		var ring: Array = []
		for i in range(segs):
			var a := TAU * float(i) / float(segs)
			var k := float(r) / float(rings)
			var x := cx + cos(a) * rx * k
			var y := cy + sin(a) * ry * k
			ring.append(Vector3(x, y, _face_z(x, y) + lift))
		for i in range(segs):
			var n := (i + 1) % segs
			if prev.is_empty():
				CharForgeLoft.triangle(st, Vector2.ZERO, Color.WHITE, center, ring[i], ring[n])
			else:
				CharForgeLoft.quad(st, Vector2.ZERO, Color.WHITE, prev[i], ring[i], ring[n], prev[n])
		prev = ring
	st.generate_normals()
	return st.commit()


## A flat ribbon through `points` (left to right), `widths` thick, facing +Z.
func _ribbon(points: Array, widths: Array) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in range(points.size() - 1):
		var up0 := Vector3(0, widths[i] * 0.5, 0)
		var up1 := Vector3(0, widths[i + 1] * 0.5, 0)
		CharForgeLoft.quad(st, Vector2.ZERO, Color.WHITE,
				points[i] - up0, points[i + 1] - up1, points[i + 1] + up1, points[i] + up0)
	st.generate_normals()
	return st.commit()


func _build_jaw(head: Node3D, spec: Dictionary, family: String) -> void:
	var jaw := _anchor(head, "Jaw", Vector3(0, -0.07, 0.02))
	_refs["jaw"] = jaw
	var length := maxf(_muzzle_len(spec), 0.3)
	match spec.muzzle:
		"beak":
			_m(jaw, "LowerBeak", _cyl(0.004, 0.034, 0.1 * length), _mat("detail"),
					Vector3(0, 0.03, 0.12 + 0.045 * length), Vector3(92, 0, 0), Vector3(1.0, 1.0, 0.6))
			return
		"grille":
			_m(jaw, "LowerJaw", _box(Vector3(0.15, 0.03, 0.05)), _mat("detail"), Vector3(0, -0.02, 0.115))
			return
	# Every other head gets its chin from the mouth itself, see _draw_mouth.
	_build_mouth(head, spec)


const MOUTH_COLS := 22
const MOUTH_ROWS := 12
## How proud of the skin the mouth is drawn; clears the facets between samples.
const MOUTH_LIFT := 0.005


## The mouth: one shape drawn on the face, with a curve (smile / frown) from the
## expression and an opening from the lip-sync amplitude. The face heights under
## it are sampled once here, so redrawing it while someone talks is cheap.
func _build_mouth(head: Node3D, spec: Dictionary) -> void:
	var half_w := 0.046
	var y := -0.022
	if "wide_mouth" in spec.extras:
		half_w = 0.105
		y = 0.0
	elif _refs.has("muzzle_half"):
		var half: Vector2 = _refs["muzzle_half"]
		half_w = clampf(half.x * 0.6, 0.032, 0.07)
		y = -0.012 - half.y * 0.32
	elif spec.muzzle != "none":
		half_w = 0.045 * clampf(float(spec.mwide), 0.8, 1.3)
		y = -0.032
	var span := Vector2(half_w * 2.2, 0.075)
	var grid := PackedFloat32Array()
	for r in range(MOUTH_ROWS + 1):
		for c in range(MOUTH_COLS + 1):
			grid.append(_face_z(lerpf(-span.x, span.x, float(c) / MOUTH_COLS),
					y + lerpf(-span.y, span.y * 0.6, float(r) / MOUTH_ROWS)))
	var mouth := _anchor(head, "Mouth", Vector3(0, y, 0))
	_m(mouth, "Line", ArrayMesh.new(), _mat("line"), Vector3.ZERO)
	_m(mouth, "Tongue", ArrayMesh.new(), _blush_mat, Vector3.ZERO)
	_m(mouth, "Chin", ArrayMesh.new(), _mat(_mouth_region(spec)), Vector3.ZERO)
	_refs["mouth"] = mouth
	_refs["mouth_shape"] = {"y": y, "half_w": half_w, "span": span, "grid": grid,
			"cat": spec.muzzle not in ["none", "beak", "grille"],
			"shift": Vector2.ZERO, "scale": Vector2.ONE}


## How far back the open lower lip leans per unit it drops. A snout ends just
## under its mouth, so an open one hangs a jaw there instead of following the
## skin round and out of sight.
const JAW_LEAN := 0.55


## The coat the lower jaw wears: the same one as the skin around the mouth.
func _mouth_region(spec: Dictionary) -> String:
	return "innerMuzzle" if _is_v2() and spec.muzzle not in ["none", "beak", "grille"] \
			else _body_region()


## The face height under a point of the mouth, with the wearer's own mouth
## adjustment already applied to that point.
func _mouth_z(shape: Dictionary, x: float, y: float) -> float:
	x += shape.shift.x
	y += shape.shift.y
	var span: Vector2 = shape.span
	var fx := clampf(inverse_lerp(-span.x, span.x, x), 0.0, 1.0) * MOUTH_COLS
	var fy := clampf(inverse_lerp(-span.y, span.y * 0.6, y), 0.0, 1.0) * MOUTH_ROWS
	var c := mini(int(fx), MOUTH_COLS - 1)
	var r := mini(int(fy), MOUTH_ROWS - 1)
	var g: PackedFloat32Array = shape.grid
	var w := MOUTH_COLS + 1
	return lerpf(lerpf(g[r * w + c], g[r * w + c + 1], fx - c),
			lerpf(g[(r + 1) * w + c], g[(r + 1) * w + c + 1], fx - c), fy - r)


## Redraws the mouth for the current expression and openness.
func _draw_mouth() -> void:
	var mouth: Node3D = _refs.get("mouth")
	if mouth == null:
		return
	var shape: Dictionary = _refs["mouth_shape"]
	var curve: float = clampf(float(_expr("mouth", 0.0)) + float(live_face.get("mouth", 0.0)), -1.2, 1.2)
	var wave: float = _expr("mouth_wave", 0.0)
	var skew: float = float(_expr("mouth_skew", 0.0)) + float(live_face.get("mouth_skew", 0.0))
	var half_w: float = shape.half_w * clampf(
			float(_expr("mouth_w", 1.0)) * float(live_face.get("mouth_w", 1.0)), 0.35, 1.45) \
			* shape.scale.x
	var tall: float = shape.scale.y
	var open := clampf(openness * 0.9 + float(_expr("jaw_base", 0.0)) * 0.55, 0.0, 1.0)
	var thick := 0.0075
	var steps := 18
	var top: Array = []
	var low: Array = []
	var tongue: Array = []
	var chin := [[], [], []]
	var hang := 0.0
	for i in range(steps + 1):
		var u := lerpf(-1.0, 1.0, float(i) / steps)
		var x := u * half_w
		var y := (curve * 0.017 * (absf(u) ** 1.8 - 0.45) + skew * 0.012 * u
				+ wave * 0.005 * sin(u * 9.0)) * tall
		if bool(shape.cat) and curve > -0.2 and wave == 0.0:
			# The little dip under the nose that makes an animal mouth.
			y += 0.006 * exp(-pow(u / 0.2, 2.0)) * (1.0 - open)
		var round_off := sqrt(maxf(1.0 - u * u, 0.0))
		var drop := (thick * (0.45 + 0.55 * round_off) + open * 0.046 * round_off) * tall
		var y_low := y - drop
		var z := _mouth_z(shape, x, y) + MOUTH_LIFT
		var skin := _mouth_z(shape, x, y_low) + MOUTH_LIFT
		var z_low := maxf(skin, z - (drop + 0.004) * JAW_LEAN)
		hang = maxf(hang, z_low - skin)
		top.append(Vector3(x, y, z))
		low.append(Vector3(x, y_low, z_low))
		var y_t := y_low + open * 0.02 * round_off * tall
		tongue.append(Vector3(x * 0.72, y_t, lerpf(z_low, z, (y_t - y_low) / maxf(drop, 0.0001)) + 0.003))
		chin[0].append(Vector3(x * 1.06, y_low - 0.013 * round_off, z_low - 0.004))
		chin[1].append(Vector3(x * 1.02, y_low - 0.016 * round_off, z_low - 0.045))
		chin[2].append(Vector3(x, y + 0.004, z - 0.09))
	(mouth.get_node("Line") as MeshInstance3D).mesh = _strip(low, top)
	var tongue_mesh := mouth.get_node("Tongue") as MeshInstance3D
	tongue_mesh.visible = open > 0.22
	if tongue_mesh.visible:
		var under: Array = []
		for i in range(steps + 1):
			var x2: float = tongue[i].x
			var y2: float = lerpf(low[i].y, tongue[i].y, 0.12)
			under.append(Vector3(x2, y2, lerpf(low[i].z, tongue[i].z, 0.12) + 0.003))
		tongue_mesh.mesh = _strip(under, tongue)
	var chin_mesh := mouth.get_node("Chin") as MeshInstance3D
	chin_mesh.visible = hang > 0.004
	if chin_mesh.visible:
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		var upper: Array = low
		for row in chin:
			for i in range(steps):
				CharForgeLoft.quad(st, Vector2.ZERO, Color.WHITE, row[i], row[i + 1], upper[i + 1], upper[i])
			upper = row
		st.generate_normals()
		chin_mesh.mesh = st.commit()


## Surface between two left-to-right point rows, subdivided so it follows the
## face instead of cutting through it.
func _strip(low: Array, top: Array) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in range(low.size() - 1):
		var mid0: Vector3 = (low[i] + top[i]) * 0.5
		var mid1: Vector3 = (low[i + 1] + top[i + 1]) * 0.5
		if _refs.has("mouth_shape"):
			mid0.z = maxf(mid0.z, _mouth_z(_refs["mouth_shape"], mid0.x, mid0.y) + MOUTH_LIFT)
			mid1.z = maxf(mid1.z, _mouth_z(_refs["mouth_shape"], mid1.x, mid1.y) + MOUTH_LIFT)
		CharForgeLoft.quad(st, Vector2.ZERO, Color.WHITE, low[i], low[i + 1], mid1, mid0)
		CharForgeLoft.quad(st, Vector2.ZERO, Color.WHITE, mid0, mid1, top[i + 1], top[i])
	st.generate_normals()
	return st.commit()


## V2 eyes: sized and placed from the proportion row rather than from a fixed
## radius. kemono.md — each eye 0.28-0.35 of face width, 0.8-1.2 eye-widths
## apart, LOW on the face, slight inward tilt, iris fills the eye. The upper
## lid is a real node with a neutral droop of 10-15 degrees, because kemono.md
## calls the UPPER-LID ANGLE "THE expression driver".
func _build_v2_eyes(head: Node3D, spec: Dictionary) -> void:
	var layout := CharForgeProportions.eye_layout(proportions, SKULL_RADIUS)
	var half_width: float = float(layout.halfWidth)
	var center_x: float = float(layout.centerX)
	var eye_y: float = HEAD_CROWN_Y - float(proportions.get("eyeLineRatio", 0.56)) * HEAD_DEPTH
	var tilt: float = float(proportions.get("eyeTiltDeg", 6.0))
	var iris_fill: float = float(proportions.get("irisFill", 0.85))
	var lid_angle: float = float(proportions.get("upperLidAngleDeg", 12.0))

	for side in [1.0, -1.0]:
		var suffix := "L" if side > 0.0 else "R"
		var eye := _fitted_eye(head, side, center_x, eye_y, half_width, tilt, iris_fill)
		# The upper lid is a cap over the eyeball, hinged at its corners, with the
		# lash line on its edge: turning it is what narrows the eye.
		var frame := _anchor(eye, "LidFrame", Vector3.ZERO)
		frame.scale = Vector3(1.0, 1.12, 0.5)
		var lid := _anchor(frame, "UpperLid", Vector3.ZERO)
		lid.rotation_degrees.x = lid_angle
		var pose := _anchor(lid, "Pose", Vector3.ZERO)
		pose.rotation_degrees.x = LID_REST_DEG
		var cap := _sphere(half_width * 1.05)
		cap.is_hemisphere = true
		cap.height = half_width * 1.05
		_m(pose, "Mesh", cap, _mat(_body_region()), Vector3.ZERO)
		_m(pose, "Lash", _torus(half_width * 0.96, half_width * 1.17), _mat("line"), Vector3.ZERO)
		_refs["lid_" + suffix.to_lower()] = lid
	_refs["lid_neutral"] = lid_angle


func _build_eyes(head: Node3D, spec: Dictionary) -> void:
	# V2 faces get proportion-driven eyes; non-face eye kinds (visors, compound
	# clusters) keep their bespoke geometry even under a v2 preset.
	#
	# DELIBERATE: a v2 head places eyes frontally even for families whose
	# head-spec says "side" (equine, cervine, bovine, caprine, macropod). That
	# is the kemono convention — kemono.md's whole eye rule set (0.28-0.35 face
	# width, low-set, inward tilt, iris filling the eye, upper-lid droop as the
	# expression driver) presupposes a forward-facing face, and side-mounted
	# prey eyes cannot carry expression. Those families keep their side eyes on
	# the `legacy` preset.
	if _is_v2() and spec.eyes in ["front", "side", "top"]:
		_build_v2_eyes(head, spec)
		return
	var eye_scale: float = spec.eye_s
	if config.style == "anime":
		eye_scale *= 1.35
	match spec.eyes:
		"visor":
			var visor := _m(head, "Visor", _box(Vector3(0.26, 0.06, 0.04)), _mat("iris"), Vector3(0, 0.05, 0.15))
			_refs["eye_l"] = visor
			_refs["eye_r"] = visor
		"visor_dots":
			_refs["eye_l"] = _m(head, "EyeL", _box(Vector3(0.05, 0.05, 0.02)), _mat("iris"), Vector3(0.08, 0.05, 0.16))
			_refs["eye_r"] = _m(head, "EyeR", _box(Vector3(0.05, 0.05, 0.02)), _mat("iris"), Vector3(-0.08, 0.05, 0.16))
		"compound":
			_refs["eye_l"] = _m(head, "EyeL", _sphere(0.07 * eye_scale), _mat("iris"), Vector3(0.11, 0.06, 0.09), Vector3.ZERO, Vector3(0.9, 1.1, 0.9))
			_refs["eye_r"] = _m(head, "EyeR", _sphere(0.07 * eye_scale), _mat("iris"), Vector3(-0.11, 0.06, 0.09), Vector3.ZERO, Vector3(0.9, 1.1, 0.9))
		"top":
			for side in [1.0, -1.0]:
				# Frog eyes: a bump on top of the head carries each one.
				_m(head, "EyeBump" + ("L" if side > 0.0 else "R"), _sphere(0.06 * eye_scale),
						_mat(_body_region()), Vector3(side * 0.1, 0.165, 0.045))
			_collect_face_surface(head)
			for side in [1.0, -1.0]:
				_fitted_eye(head, side, 0.1, 0.172, 0.042 * eye_scale, 0.0, 0.85)
		"side":
			for side in [1.0, -1.0]:
				_fitted_eye(head, side, 0.108, 0.075, 0.042 * eye_scale, 4.0, 0.88)
		_:
			for side in [1.0, -1.0]:
				_fitted_eye(head, side, 0.078, 0.07, 0.04 * eye_scale, 4.0, 0.88)


## Eyes are what people look at, so they get a rounder outline than the body.
func _eye_sphere(radius: float) -> SphereMesh:
	var s := _sphere(radius)
	s.radial_segments = 20
	s.rings = 8
	return s


## Where the lid cap rests before the proportion row's droop is added.
const LID_REST_DEG := -62.0


## One eye lying in the face surface: white, iris, pupil and two highlights,
## plus the arc that replaces it while it is shut.
func _fitted_eye(head: Node3D, side: float, x: float, y: float, half_width: float,
		tilt: float, iris_fill: float) -> Node3D:
	var suffix := "L" if side > 0.0 else "R"
	var normal := _face_normal(side * x, y)
	var eye := _anchor(head, "Eye" + suffix,
			Vector3(side * x, y, _face_z(side * x, y)) - normal * half_width * 0.06)
	# Follow the face sideways, but keep looking ahead rather than up or down.
	eye.rotation_degrees = Vector3(-rad_to_deg(asin(normal.y)) * 0.6,
			rad_to_deg(atan2(normal.x, normal.z)) * 0.88, side * tilt)
	_m(eye, "Sclera", _eye_sphere(half_width), _white_mat, Vector3.ZERO,
			Vector3.ZERO, Vector3(1.0, 1.12, 0.42))
	# Each layer is lifted until its RIM clears the one below; a fixed lift let the
	# white show through a small iris in jagged teeth.
	var k := clampf(iris_fill * 0.92, 0.5, 0.88)
	var iris_z := 0.42 * sqrt(1.0 - k * k) + 0.03
	var pupil_z := iris_z + 0.3 * k * 0.87 + 0.015
	var shine_z := pupil_z + 0.09
	_m(eye, "Iris", _eye_sphere(half_width * k), _mat("iris"),
			Vector3(0, 0, half_width * iris_z), Vector3.ZERO, Vector3(1.0, 1.1, 0.3))
	_m(eye, "Pupil", _eye_sphere(half_width * k * 0.5), _mat("line"),
			Vector3(0, 0, half_width * pupil_z), Vector3.ZERO, Vector3(0.9, 1.25, 0.16))
	_m(eye, "Highlight", _sphere(half_width * 0.21), _white_mat,
			Vector3(half_width * 0.27, half_width * 0.36, half_width * shine_z),
			Vector3.ZERO, Vector3(1.0, 1.15, 0.2))
	_m(eye, "Glint", _sphere(half_width * 0.1), _white_mat,
			Vector3(-half_width * 0.27, -half_width * 0.36, half_width * shine_z),
			Vector3.ZERO, Vector3(1.0, 1.0, 0.2))

	var points: Array = []
	var widths: Array = []
	for i in range(13):
		var u := lerpf(-1.0, 1.0, float(i) / 12.0)
		points.append(Vector3(u * half_width, half_width * 0.5 * (0.6 - u * u),
				half_width * (0.16 + 0.22 * (1.0 - u * u))))
		widths.append(half_width * lerpf(0.12, 0.26, 1.0 - u * u))
	var shut := _m(head, "Shut" + suffix, _ribbon(points, widths), _mat("line"), eye.position)
	shut.rotation = eye.rotation
	shut.visible = false
	_refs["eye_" + suffix.to_lower()] = eye
	_refs["shut_" + suffix.to_lower()] = shut
	return eye


func _build_brows(head: Node3D, spec: Dictionary) -> void:
	var eye: Node3D = _refs.get("eye_l")
	if spec.eyes == "visor" or spec.eyes == "compound" or eye == null:
		# Visored/compound faces express through the visor scale instead.
		_refs["brow_l"] = _anchor(head, "BrowL", Vector3(0.085, 0.11, 0.13))
		_refs["brow_r"] = _anchor(head, "BrowR", Vector3(-0.085, 0.11, 0.13))
		return
	# A brow sits clear above the eye it belongs to, on the forehead surface.
	var half_width := 0.04
	var sclera := eye.get_node_or_null("Sclera") as MeshInstance3D
	if sclera != null:
		half_width = (sclera.mesh as SphereMesh).radius
	var x := absf(eye.position.x)
	var y := eye.position.y + half_width * 1.12 + 0.022
	for side in [1.0, -1.0]:
		var suffix := "L" if side > 0.0 else "R"
		var normal := _face_normal(side * x, y)
		var brow := _anchor(head, "Brow" + suffix, Vector3(side * x, y, _face_z(side * x, y) + 0.004))
		var mesh := _m(brow, "Mesh", _sphere(half_width * 0.82), _mat("line"), Vector3.ZERO,
				Vector3.ZERO, Vector3(1.0, 0.24, 0.24))
		mesh.rotation = Vector3(0, atan2(normal.x, normal.z), 0)
		_refs["brow_" + suffix.to_lower()] = brow


func _ear_style_for(spec: Dictionary) -> String:
	if config.head.earStyle != null:
		return _keyword_ear_style(String(config.head.earStyle))
	var part: Variant = config.parts.get("ears")
	if part != null:
		return _keyword_ear_style(String(part))
	# V2 kemono heads take the large, high, rounded-triangular ear as the
	# family default — kemono.md is explicit that ears carry species identity
	# and that the inner ear is its own colour block. An explicit earStyle or
	# ears partId (handled above) still wins.
	if _is_v2() and String(proportions.get("earStyleHint", "")) == "rounded_tri" \
			and spec.ears != "none":
		return "rounded_tri"
	return spec.ears


func _keyword_ear_style(id_text: String) -> String:
	var t := id_text.to_lower()
	if t.contains("lop") or t.contains("droop"):
		return "droop"
	if t.contains("goo") or t.contains("slime"):
		return "goo"
	if t.contains("long") or t.contains("rabbit") or t.contains("bunny"):
		return "long"
	if t.contains("fin"):
		return "fin"
	if t.contains("big") or t.contains("bat") or t.contains("fennec"):
		return "huge"
	if t.contains("round"):
		return "round"
	if t.contains("tuft"):
		return "tuft"
	if t.contains("human"):
		return "human"
	if t.contains("none"):
		return "none"
	return "pointy"


func _keyword_horn_style(id_text: String) -> String:
	var t := id_text.to_lower()
	if t.contains("ram") or t.contains("curl"):
		return "ram"
	if t.contains("antler"):
		return "antler"
	if t.contains("unicorn"):
		return "unicorn"
	if t.contains("bull") or t.contains("out"):
		return "straight_out"
	if t.contains("stub"):
		return "stubs"
	if t.contains("none"):
		return "none"
	return "curved"


func _build_ear(head: Node3D, style: String, side: float) -> void:
	var suffix := "L" if side > 0.0 else "R"
	var bm := _mat(_body_region())
	# Inner ear is its OWN palette region (kemono.md colour block). It derives
	# from `skin` when a config supplies no explicit hex, so every pre-existing
	# character keeps exactly the colour it had before the region existed.
	var inner := _mat("innerEar")
	var ear_scale: float = float(proportions.get("earScale", 1.0))
	var mount_y: float = 0.17
	if _is_v2():
		mount_y = lerpf(0.17, HEAD_CROWN_Y - 0.02, clampf(
				float(proportions.get("earHeightRatio", 0.9)), 0.0, 1.0))
	# Seated on the skull of THIS family; a fixed height left them hovering.
	mount_y = minf(mount_y, _head_top(side * 0.11) - 0.012)
	var mount := _anchor(head, "Ear" + suffix, Vector3(side * 0.11, mount_y, 0.0))
	_refs["ear_" + suffix.to_lower()] = mount
	match style:
		"rounded_tri":
			# Large, high, rounded-triangular — lofted, not a prism, so the
			# silhouette curves the way a plush kemono ear does.
			var height := 0.17 * ear_scale
			var half_width := 0.055 * ear_scale
			var outer := CharForgeLoft.rounded_tri_ear(height, half_width, 0.018,
					CharForgePalette.region_uv(_body_region()),
					CharForgePalette.region_color(config, _body_region()))
			_m(mount, "Ear", outer, bm, Vector3(0, 0.01, 0), Vector3(-8.0, 0, side * -13.0))
			var inner_mesh := CharForgeLoft.rounded_tri_ear(height * 0.74, half_width * 0.6,
					0.010, CharForgePalette.region_uv("innerEar"),
					CharForgePalette.region_color(config, "innerEar"))
			_m(mount, "Inner", inner_mesh, inner,
					Vector3(0, 0.012, 0.012), Vector3(-8.0, 0, side * -13.0))
		"pointy":
			_m(mount, "Ear", _prism(Vector3(0.09, 0.14, 0.04)), bm, Vector3(0, 0.06, 0), Vector3(0, 0, side * -8.0))
			_m(mount, "Inner", _prism(Vector3(0.045, 0.08, 0.02)), inner, Vector3(0, 0.05, 0.015), Vector3(0, 0, side * -8.0))
		"pointy_wide":
			_m(mount, "Ear", _prism(Vector3(0.13, 0.13, 0.04)), bm, Vector3(0, 0.055, 0), Vector3(0, 0, side * -14.0))
			_m(mount, "Inner", _prism(Vector3(0.07, 0.075, 0.02)), inner, Vector3(0, 0.045, 0.015), Vector3(0, 0, side * -14.0))
		"long":
			_m(mount, "Ear", _capsule(0.035, 0.3), bm, Vector3(0, 0.16, -0.01), Vector3(side * -4.0, 0, side * -7.0))
			_m(mount, "Inner", _capsule(0.018, 0.22), inner, Vector3(0, 0.15, 0.012), Vector3(side * -4.0, 0, side * -7.0))
		"long_angled":
			_m(mount, "Ear", _capsule(0.04, 0.24), bm, Vector3(0, 0.13, -0.03), Vector3(-24.0, 0, side * -16.0))
		"droop":
			_m(mount, "Ear", _capsule(0.035, 0.17), bm, Vector3(side * 0.045, -0.03, 0), Vector3(0, 0, side * 118.0))
		"droop_big":
			_m(mount, "Ear", _prism(Vector3(0.1, 0.15, 0.03)), bm, Vector3(side * 0.05, -0.02, 0), Vector3(0, 0, side * 145.0))
		"round":
			_m(mount, "Ear", _sphere(0.055), bm, Vector3(0, 0.03, 0), Vector3.ZERO, Vector3(1.0, 1.0, 0.5))
			_m(mount, "Inner", _sphere(0.032), inner, Vector3(0, 0.03, 0.02), Vector3.ZERO, Vector3(1.0, 1.0, 0.4))
		"round_big":
			_m(mount, "Ear", _sphere(0.075), bm, Vector3(side * 0.02, 0.045, -0.01), Vector3.ZERO, Vector3(0.9, 1.15, 0.45))
			_m(mount, "Inner", _sphere(0.045), inner, Vector3(side * 0.02, 0.045, 0.015), Vector3.ZERO, Vector3(0.85, 1.1, 0.4))
		"huge":
			_m(mount, "Ear", _prism(Vector3(0.13, 0.2, 0.035)), bm, Vector3(side * 0.01, 0.1, -0.01), Vector3(-6.0, 0, side * -16.0))
			_m(mount, "Inner", _prism(Vector3(0.08, 0.13, 0.018)), inner, Vector3(side * 0.01, 0.09, 0.006), Vector3(-6.0, 0, side * -16.0))
		"big":
			_m(mount, "Ear", _prism(Vector3(0.11, 0.16, 0.035)), bm, Vector3(0, 0.08, -0.005), Vector3(0, 0, side * -20.0))
		"tuft":
			_m(mount, "Ear", _prism(Vector3(0.09, 0.12, 0.04)), bm, Vector3(0, 0.055, 0), Vector3(0, 0, side * -10.0))
			_m(mount, "Tuft", _prism(Vector3(0.03, 0.07, 0.02)), _mat("accent"), Vector3(0, 0.13, 0), Vector3(0, 0, side * -14.0))
		"fin":
			_m(mount, "Fin", _prism(Vector3(0.05, 0.12, 0.09)), _mat("accent"), Vector3(0, 0.045, -0.02), Vector3(30.0, side * 20.0, side * -18.0))
		"goo":
			var goo := _m(mount, "Ear", _sphere(0.05), bm, Vector3(0, 0.04, 0), Vector3.ZERO, Vector3(0.8, 1.3, 0.7))
			goo.rotation_degrees.z = side * -12.0
		"human":
			_m(mount, "Ear", _sphere(0.035), inner, Vector3(side * 0.05, -0.1, 0.0), Vector3.ZERO, Vector3(0.5, 1.0, 0.8))
		_:
			pass


func _build_horn(head: Node3D, style: String) -> void:
	var hm := _mat("detail")
	var mount := _anchor(head, "HornMount", Vector3(0, 0.16, 0.02))
	match style:
		"curved":
			for side in [1.0, -1.0]:
				var suffix := "L" if side > 0.0 else "R"
				_m(mount, "Horn" + suffix + "a", _cyl(0.02, 0.035, 0.12), hm, Vector3(side * 0.08, 0.04, -0.02), Vector3(-35.0, 0, side * -18.0))
				_m(mount, "Horn" + suffix + "b", _cyl(0.008, 0.02, 0.1), hm, Vector3(side * 0.11, 0.1, -0.08), Vector3(-65.0, 0, side * -14.0))
		"straight_out":
			for side in [1.0, -1.0]:
				var suffix := "L" if side > 0.0 else "R"
				_m(mount, "Horn" + suffix, _cyl(0.012, 0.03, 0.16), hm, Vector3(side * 0.14, 0.0, 0), Vector3(0, 0, side * -75.0))
		"ram":
			for side in [1.0, -1.0]:
				var suffix := "L" if side > 0.0 else "R"
				_m(mount, "Horn" + suffix, _torus(0.022, 0.07), hm, Vector3(side * 0.11, 0.0, -0.01), Vector3(0, side * 12.0, 90.0))
		"antler":
			for side in [1.0, -1.0]:
				var suffix := "L" if side > 0.0 else "R"
				_m(mount, "Antler" + suffix + "a", _cyl(0.012, 0.018, 0.18), hm, Vector3(side * 0.07, 0.08, 0), Vector3(-15.0, 0, side * -25.0))
				_m(mount, "Antler" + suffix + "b", _cyl(0.006, 0.011, 0.1), hm, Vector3(side * 0.1, 0.14, 0.02), Vector3(25.0, 0, side * -50.0))
				_m(mount, "Antler" + suffix + "c", _cyl(0.005, 0.01, 0.08), hm, Vector3(side * 0.13, 0.16, -0.03), Vector3(-45.0, 0, side * -65.0))
		"unicorn":
			_m(mount, "Horn", _cyl(0.004, 0.028, 0.17), _mat("accent"), Vector3(0, 0.07, 0.05), Vector3(-20.0, 0, 0))
		"stubs":
			for side in [1.0, -1.0]:
				var suffix := "L" if side > 0.0 else "R"
				_m(mount, "Stub" + suffix, _cyl(0.012, 0.026, 0.05), hm, Vector3(side * 0.07, 0.03, 0), Vector3(-15.0, 0, side * -20.0))
		_:
			pass


## A point on the face just below the mouth line, `u` of the way to its corner.
func _under_mouth(u: float) -> Vector3:
	var shape: Dictionary = _refs.get("mouth_shape", {"y": -0.05, "half_w": 0.045})
	var x: float = u * shape.half_w
	var y: float = shape.y - 0.014
	return Vector3(x, y, _face_z(x, y) + 0.004)


func _nostrils(head: Node3D, x: float, y: float) -> void:
	for side in [1.0, -1.0]:
		_m(head, "Nostril" + ("L" if side > 0.0 else "R"), _sphere(0.008), _mat("line"),
				Vector3(side * x, y, _face_z(0.0, y) + 0.016), Vector3.ZERO, Vector3(0.8, 1.2, 0.5))


## A coloured patch around each eye.
func _eye_mask(head: Node3D, mask_name: String, mat: Material) -> void:
	var eye: Node3D = _refs.get("eye_l")
	var x := 0.08 if eye == null else absf(eye.position.x)
	var y := 0.06 if eye == null else eye.position.y
	for side in [1.0, -1.0]:
		_m(head, mask_name + ("L" if side > 0.0 else "R"),
				_face_patch(side * minf(x, 0.095), y - 0.004, 0.06, 0.068, 0.009), mat, Vector3.ZERO)


func _build_extra(head: Node3D, extra: String, spec: Dictionary) -> void:
	var length := _muzzle_len(spec)
	match extra:
		"nose":
			var nose_y := 0.018
			if _refs.has("muzzle_half"):
				nose_y = -0.012 + (_refs["muzzle_half"] as Vector2).y * 0.42
			_m(head, "Nose", _sphere(0.027), _mat("line"), Vector3(0, nose_y, _face_z(0.0, nose_y) + 0.002),
					Vector3.ZERO, Vector3(1.2, 0.85, 0.7))
		"nose_small":
			_m(head, "Nose", _sphere(0.017), _mat("skin"), Vector3(0, 0.018, _face_z(0.0, 0.018)), Vector3.ZERO, Vector3(0.8, 1.0, 0.9))
		"nose_plate":
			_m(head, "NosePlate", _sphere(0.05), _mat("skin"), Vector3(0, 0.012, _face_z(0.0, 0.012) - 0.004),
					Vector3.ZERO, Vector3(1.15, 0.6, 0.45))
			_nostrils(head, 0.026, 0.014)
		"snout_disc":
			_m(head, "SnoutDisc", _cyl(0.04, 0.043, 0.024), _mat("skin"), Vector3(0, 0.012, _face_z(0.0, 0.012) + 0.004), Vector3(90, 0, 0))
			_nostrils(head, 0.014, 0.013)
		"whiskers":
			for side in [1.0, -1.0]:
				var suffix := "L" if side > 0.0 else "R"
				_m(head, "Whisker" + suffix + "a", _cyl(0.002, 0.002, 0.14), _white_mat, Vector3(side * 0.135, -0.005, _face_z(side * 0.07, -0.01) - 0.012), Vector3(0, side * 25.0, side * -82.0))
				_m(head, "Whisker" + suffix + "b", _cyl(0.002, 0.002, 0.12), _white_mat, Vector3(side * 0.128, -0.03, _face_z(side * 0.07, -0.03) - 0.012), Vector3(0, side * 25.0, side * -97.0))
		"crest":
			_m(head, "Crest", _prism(Vector3(0.05, 0.14, 0.16)), _mat("accent"), Vector3(0, 0.18, -0.03), Vector3(-25.0, 0, 0))
		"forelock":
			_m(head, "Forelock", _box(Vector3(0.07, 0.1, 0.05)), _mat("hair"), Vector3(0, 0.17, 0.07), Vector3(-15.0, 0, 0))
		"brow_ridge":
			for side in [1.0, -1.0]:
				var brow: Node3D = _refs["brow_l" if side > 0.0 else "brow_r"]
				var at := brow.position + Vector3(0, 0.02, 0)
				var ridge := _m(head, "BrowRidge" + ("L" if side > 0.0 else "R"), _sphere(0.036), _mat("detail"),
						Vector3(at.x, at.y, _face_z(at.x, at.y) - 0.006), Vector3.ZERO, Vector3(1.1, 0.45, 0.6))
				ridge.rotation.y = side * 0.55
		"spikes":
			for i in range(3):
				_m(head, "Spike%d" % i, _prism(Vector3(0.04, 0.06, 0.03)), _mat("detail"),
						Vector3(0, 0.19 - 0.05 * i, -0.05 - 0.06 * i), Vector3(-30.0 - 12.0 * i, 0, 0))
		"teeth":
			for side in [1.0, -1.0]:
				var suffix := "L" if side > 0.0 else "R"
				_m(head, "Tooth" + suffix, _prism(Vector3(0.02, 0.03, 0.015)), _white_mat,
						_under_mouth(side * 0.62), Vector3(180.0, 0, 0))
		"fangs":
			for side in [1.0, -1.0]:
				var suffix := "L" if side > 0.0 else "R"
				_m(head, "Fang" + suffix, _prism(Vector3(0.014, 0.03, 0.012)), _white_mat,
						_under_mouth(side * 0.5), Vector3(180.0, 0, 0))
		"buck_teeth":
			_m(head, "BuckTeeth", _box(Vector3(0.024, 0.02, 0.01)), _white_mat, _under_mouth(0.0))
		"tusks":
			for side in [1.0, -1.0]:
				var suffix := "L" if side > 0.0 else "R"
				_m(head, "Tusk" + suffix, _cyl(0.008, 0.018, 0.07), _white_mat,
						Vector3(side * 0.08, -0.05, 0.14), Vector3(-25.0, 0, side * 20.0))
		"goatee":
			_m(head, "Goatee", _prism(Vector3(0.04, 0.08, 0.03)), _mat("hair"), Vector3(0, -0.13, 0.1), Vector3(180.0, 0, 0))
		"eye_mask":
			_eye_mask(head, "EyeMask", _mat("accent"))
		"antennae":
			for side in [1.0, -1.0]:
				var suffix := "L" if side > 0.0 else "R"
				_m(head, "Antenna" + suffix, _cyl(0.005, 0.008, 0.2), _mat("line"), Vector3(side * 0.07, 0.24, 0.02), Vector3(-20.0, 0, side * -18.0))
				_m(head, "AntennaTip" + suffix, _sphere(0.016), _mat("accent"), Vector3(side * 0.1, 0.33, 0.06))
		"antennae_feather":
			for side in [1.0, -1.0]:
				var suffix := "L" if side > 0.0 else "R"
				_m(head, "Antenna" + suffix, _prism(Vector3(0.045, 0.2, 0.012)), _mat("accent"),
						Vector3(side * 0.07, 0.26, 0.0), Vector3(-15.0, 0, side * -22.0))
		"fuzz_ruff":
			_m(head, "Ruff", _torus(0.045, 0.16), _mat("detail"), Vector3(0, -0.1, 0), Vector3(12.0, 0, 0))
		"mandibles":
			for side in [1.0, -1.0]:
				var suffix := "L" if side > 0.0 else "R"
				_m(head, "Mandible" + suffix, _prism(Vector3(0.025, 0.06, 0.02)), _mat("line"),
						Vector3(side * 0.05, -0.08, 0.13), Vector3(160.0, 0, side * 25.0))
		"wide_mouth":
			pass  # a wider _build_mouth()
		"dorsal_fin":
			_m(head, "HeadFin", _prism(Vector3(0.04, 0.1, 0.14)), _mat("accent"), Vector3(0, 0.2, -0.04), Vector3(-30.0, 0, 0))
		"drips":
			for i in range(3):
				var t := _hash01(config.name, i)
				_m(head, "Drip%d" % i, _sphere(0.025 + 0.015 * t), _mat("fur"),
						Vector3(lerpf(-0.12, 0.12, t), -0.02 - 0.05 * t, lerpf(-0.08, 0.1, _hash01(config.name, i + 9))))
		"antenna_bolt":
			_m(head, "Antenna", _cyl(0.008, 0.008, 0.12), _mat("line"), Vector3(0.09, 0.24, 0))
			_m(head, "AntennaBall", _sphere(0.02), _mat("accent"), Vector3(0.09, 0.31, 0))
			for side in [1.0, -1.0]:
				var suffix := "L" if side > 0.0 else "R"
				_m(head, "Bolt" + suffix, _cyl(0.025, 0.025, 0.04), _mat("line"), Vector3(side * 0.17, 0.02, 0), Vector3(0, 0, 90.0))
		"seams":
			_m(head, "Seam", _box(Vector3(0.005, 0.22, 0.24)), _mat("accent"), Vector3(0, 0.08, 0))
		_:
			pass


# =============================================================================
# Slot parts (tail / wings / ears / feature / accessory / markings / hair)
# =============================================================================

func _build_slot_parts(family: String) -> void:
	# ears are consumed inside _build_head (they replace the family default).
	for slot in ["tail", "wings", "feature", "accessory", "markings", "hair"]:
		var part: Variant = config.parts.get(slot)
		var part_id := "" if part == null else String(part)
		if part_id.is_empty():
			# Default-on assemblies even with no explicit part chosen.
			if slot == "tail" and _default_tail_for(family) != "":
				_build_tail(_default_tail_for(family), family)
			elif slot == "hair" and family == "humanoid":
				_build_hair("hair_default", family)
			continue
		var custom := _custom_builder_node(slot, part_id)
		if custom != null:
			continue
		match slot:
			"tail":
				_build_tail(part_id, family)
			"wings":
				_build_wings(part_id)
			"feature":
				_build_feature(part_id)
			"accessory":
				_build_accessory(part_id)
			"markings":
				_build_markings(part_id)
			"hair":
				_build_hair(part_id, family)


## Consults the GLB/override registry first. Returns the produced node or null.
func _custom_builder_node(slot: String, part_id: String) -> Node3D:
	for entry in _extra_builders:
		if entry.slot != slot:
			continue
		if not entry.matcher.call(part_id):
			continue
		var node: Variant = entry.builder.call(self, part_id)
		if node is Node3D:
			return node
	return null


func _default_tail_for(family: String) -> String:
	match family:
		"canid":
			return "tail_wolf_bushy_01"
		"felid":
			return "tail_cat_01"
		"dragon", "kobold", "dino", "reptile":
			return "tail_thick_lizard_01"
		"equine":
			return "tail_horse_01"
		"lapine":
			return "tail_bunny_puff_01"
		"rodent":
			return "tail_rat_thin_01"
		"aquatic":
			return "tail_cetacean_01"
		"macropod":
			return "tail_macropod_01"
		"hyena":
			return "tail_hyena_01"
		"mustelid", "procyonid":
			return "tail_ringed_01"
		"ursine", "cervine":
			return "tail_deer_01"
		"slime":
			return "tail_goo_01"
		"humanoid", "moth", "insect", "robot", "synth", "avian", "amphibian", "bat", "gryphon", "bovine", "caprine", "suid":
			return ""
		_:
			return "tail_cat_01"


func _tail_root() -> Node3D:
	var mount: Node3D = _refs["tail_mount"]
	var root := _anchor(mount, "Tail", Vector3.ZERO)
	return root


func _build_tail(part_id: String, family: String) -> void:
	var t := part_id.to_lower()
	var root := _tail_root()
	var fur := _mat("fur")
	var accent := _mat("accent")
	# Tail tips are their own kemono colour block; `tailTip` derives from
	# `accent` when a config supplies no explicit hex, so existing tails keep
	# exactly the colour they had before the region existed.
	var tip_mat := _mat("tailTip")
	var var_len := 0.85 + 0.4 * _hash01(part_id, 1)
	if t.contains("fox") or t.contains("wolf") or t.contains("husky") or t.contains("bushy") or t.contains("squirrel"):
		# One brush: thin at the root, full in the middle, with the tip block cut
		# from the same outline. A squirrel carries it up its back.
		var rise := 0.62 if t.contains("squirrel") else 0.16
		var full := 1.15 if t.contains("squirrel") else 1.0
		var ring := func(z: float, r: float) -> Dictionary:
			return {"z": z * var_len, "rx": r * full, "ry": r * full * 0.92, "y": rise * z * z / 0.5 - 0.10 * z}
		var back := Vector3(0, 180.0, 0)
		_m(root, "Brush", CharForgeLoft.ring_loft([ring.call(0.0, 0.034), ring.call(0.09, 0.052),
				ring.call(0.20, 0.078), ring.call(0.30, 0.088), ring.call(0.38, 0.080)],
				CharForgePalette.region_uv("fur"), CharForgePalette.region_color(config, "fur")), fur,
				Vector3.ZERO, back)
		_m(root, "Tip", CharForgeLoft.ring_loft([ring.call(0.38, 0.080), ring.call(0.44, 0.063),
				ring.call(0.50, 0.036), ring.call(0.54, 0.010)],
				CharForgePalette.region_uv("tailTip"), CharForgePalette.region_color(config, "tailTip")), tip_mat,
				Vector3.ZERO, back)
	elif t.contains("cat") or t.contains("thin") or t.contains("rat"):
		_m(root, "Tail", _capsule(0.028, 0.42 * var_len), fur, Vector3(0, 0.05, -0.16), Vector3(-55.0, 0, 0))
		if not t.contains("rat"):
			_m(root, "Tip", _sphere(0.03), tip_mat, Vector3(0, 0.22, -0.3))
	elif t.contains("lion") or t.contains("cow") or t.contains("tassel"):
		_m(root, "Tail", _capsule(0.02, 0.4), fur, Vector3(0, -0.06, -0.12), Vector3(-115.0, 0, 0))
		_m(root, "Tuft", _sphere(0.045), tip_mat, Vector3(0, -0.24, -0.22))
	elif t.contains("shark") or t.contains("cetacean") or t.contains("orca"):
		_m(root, "Stem", _cyl(0.05, 0.08, 0.22), fur, Vector3(0, -0.02, -0.14), Vector3(-70.0, 0, 0))
		_m(root, "Fluke", _prism(Vector3(0.22, 0.1, 0.03)), accent, Vector3(0, -0.02, -0.3), Vector3(-90.0, 0, 0))
	elif t.contains("feather") or t.contains("phoenix") or t.contains("fan") or t.contains("gryphon"):
		for i in range(5):
			var spread := (float(i) - 2.0) * 14.0
			_m(root, "Feather%d" % i, _box(Vector3(0.05, 0.008, 0.3)), accent if i % 2 == 0 else fur,
					Vector3(0, 0.0, -0.18), Vector3(-18.0, spread, 0))
	elif t.contains("spade") or t.contains("kobold") or t.contains("lizard") or t.contains("dragon") or t.contains("dino") or t.contains("thick"):
		_m(root, "Base", _cyl(0.05, 0.09, 0.3), fur, Vector3(0, -0.04, -0.18), Vector3(-65.0, 0, 0))
		_m(root, "Tip", _cyl(0.008, 0.05, 0.24), fur, Vector3(0, -0.1, -0.42), Vector3(-80.0, 0, 0))
		if t.contains("spade"):
			_m(root, "Spade", _prism(Vector3(0.09, 0.09, 0.02)), accent, Vector3(0, -0.13, -0.55), Vector3(-90.0, 0, 0))
	elif t.contains("eastern") or t.contains("serpent"):
		for i in range(4):
			_m(root, "Seg%d" % i, _capsule(0.04 - 0.006 * i, 0.18), fur,
					Vector3(0.05 * sin(float(i) * 1.7), 0.02 + 0.05 * i, -0.16 - 0.11 * i), Vector3(-80.0, 10.0 * i, 0))
	elif t.contains("puff") or t.contains("bunny") or t.contains("deer") or t.contains("stub") or t.contains("bear"):
		_m(root, "Puff", _sphere(0.055), tip_mat if t.contains("deer") else fur, Vector3(0, 0.02, -0.06))
	elif t.contains("horse"):
		_m(root, "Dock", _capsule(0.03, 0.1), fur, Vector3(0, 0.0, -0.08), Vector3(-30.0, 0, 0))
		_m(root, "Hair", _box(Vector3(0.08, 0.42, 0.05)), _mat("hair"), Vector3(0, -0.22, -0.12))
	elif t.contains("ringed") or t.contains("redpanda"):
		for i in range(4):
			_m(root, "Ring%d" % i, _capsule(0.045 - 0.004 * i, 0.1), fur if i % 2 == 0 else accent,
					Vector3(0, 0.03 + 0.02 * i, -0.12 - 0.09 * i), Vector3(-70.0, 0, 0))
	elif t.contains("goo"):
		var goo := _m(root, "Goo", _sphere(0.07), fur, Vector3(0, -0.01, -0.12), Vector3.ZERO, Vector3(0.9, 0.75, 1.3))
		goo.rotation_degrees.x = -20.0
	elif t.contains("synth"):
		for i in range(3):
			_m(root, "Seg%d" % i, _box(Vector3(0.05, 0.05, 0.09)), accent if i == 2 else fur,
					Vector3(0, 0.02 * i, -0.1 - 0.11 * i), Vector3(-12.0 * i, 0, 0))
	elif t.contains("macropod") or t.contains("kangaroo"):
		_m(root, "Tail", _cyl(0.035, 0.09, 0.5), fur, Vector3(0, -0.18, -0.22), Vector3(-125.0, 0, 0))
	elif t.contains("pig") or t.contains("curl"):
		_m(root, "Curl", _torus(0.012, 0.045), fur, Vector3(0, 0.02, -0.08), Vector3(0, 90.0, 0))
	elif t.contains("otter") or t.contains("tadpole"):
		_m(root, "Tail", _cyl(0.02, 0.07, 0.36), fur, Vector3(0, -0.08, -0.2), Vector3(-105.0, 0, 0))
	else:
		# Unknown id: family default silhouette, hash-varied.
		var fallback := _default_tail_for(family)
		if fallback != "" and fallback.to_lower() != t:
			_build_tail_into(root, fallback, family)
		else:
			_m(root, "Tail", _capsule(0.04, 0.3 * var_len), fur, Vector3(0, 0.0, -0.16), Vector3(-60.0, 0, 0))


## Re-dispatch helper used by the unknown-id fallback (keeps one Tail root).
func _build_tail_into(root: Node3D, part_id: String, family: String) -> void:
	var saved: Node3D = _refs["tail_mount"]
	_refs["tail_mount"] = root.get_parent()
	root.get_parent().remove_child(root)
	root.free()
	_build_tail(part_id, family)
	_refs["tail_mount"] = saved


func _build_wings(part_id: String) -> void:
	var t := part_id.to_lower()
	var mount: Node3D = _refs["wing_mount"]
	for side in [1.0, -1.0]:
		var suffix := "L" if side > 0.0 else "R"
		var wing := _anchor(mount, "Wing" + suffix, Vector3(side * 0.12, 0.02, 0))
		wing.rotation_degrees = Vector3(8.0, side * -30.0, side * 20.0)
		if t.contains("feather") or t.contains("small"):
			var span := 0.5 if t.contains("feather") else 0.28
			for i in range(3):
				_m(wing, "Layer%d" % i, _box(Vector3(span - 0.1 * i, 0.02, 0.1)), _white_mat if i == 2 else _mat("accent"),
						Vector3(side * (0.16 + 0.08 * i), 0.03 * i, -0.02 * i), Vector3(0, 0, side * (6.0 + 4.0 * i)))
		elif t.contains("bat") or t.contains("dragon"):
			_m(wing, "Arm", _cyl(0.015, 0.02, 0.3), _mat("fur"), Vector3(side * 0.14, 0.06, 0), Vector3(0, 0, side * -70.0))
			_m(wing, "Membrane", _prism(Vector3(0.4, 0.26, 0.015)), _mat("accent"),
					Vector3(side * 0.22, -0.06, 0), Vector3(180.0, 0, side * 8.0))
		elif t.contains("insect") or t.contains("butterfly") or t.contains("moth"):
			var wm := materials.variant("accent", {"alpha": 0.6, "rim_strength": 0.7})
			_m(wing, "Fore", _sphere(0.16), wm, Vector3(side * 0.14, 0.06, 0), Vector3.ZERO, Vector3(1.4, 0.9, 0.1))
			_m(wing, "Hind", _sphere(0.11), wm, Vector3(side * 0.1, -0.08, 0), Vector3.ZERO, Vector3(1.2, 0.8, 0.1))
		elif t.contains("crystal"):
			_m(wing, "Shard1", _prism(Vector3(0.08, 0.3, 0.03)), _mat("accent"), Vector3(side * 0.12, 0.1, 0), Vector3(0, 0, side * -35.0))
			_m(wing, "Shard2", _prism(Vector3(0.06, 0.2, 0.025)), _mat("detail"), Vector3(side * 0.2, 0.0, 0), Vector3(0, 0, side * -60.0))
		elif t.contains("goo"):
			_m(wing, "Blob", _sphere(0.1), _mat("fur"), Vector3(side * 0.1, 0.02, 0), Vector3.ZERO, Vector3(1.3, 0.8, 0.4))
		else:
			_m(wing, "Wing", _prism(Vector3(0.3, 0.2, 0.02)), _mat("accent"), Vector3(side * 0.16, 0.02, 0), Vector3(180.0, 0, side * 15.0))


func _build_feature(part_id: String) -> void:
	var t := part_id.to_lower()
	var head: Node3D = _refs["head"]
	var mount: Node3D = _refs["feature_mount"]
	if t.contains("mane") and not t.contains("fin"):
		var ring := _m(_refs["accessory_mount"], "Mane", _torus(0.07, 0.2), _mat("hair"), Vector3(0, 0.04, 0), Vector3(14.0, 0, 0))
		ring.scale = Vector3(1.0, 1.25, 1.0)
	elif t.contains("antler"):
		_build_horn(head, "antler")
	elif t.contains("unicorn"):
		_build_horn(head, "unicorn")
	elif t.contains("ram") or t.contains("goat"):
		_build_horn(head, "ram")
	elif t.contains("bull"):
		_build_horn(head, "straight_out")
	elif t.contains("horn"):
		_build_horn(head, "curved")
	elif t.contains("dorsal"):
		_m(_refs["wing_mount"], "DorsalFin", _prism(Vector3(0.06, 0.18, 0.2)), _mat("accent"), Vector3(0, 0.1, -0.02), Vector3(-25.0, 0, 0))
	elif t.contains("head_fin") or t.contains("fin_mane") or t.contains("synth_fin") or t.contains("fins"):
		for i in range(3):
			_m(mount, "Fin%d" % i, _prism(Vector3(0.04, 0.09 - 0.02 * i, 0.1)), _mat("accent"),
					Vector3(0, 0.03 - 0.045 * i, -0.04 - 0.07 * i), Vector3(-35.0 - 10.0 * i, 0, 0))
	elif t.contains("crest"):
		_build_extra(head, "crest", _head_spec(config.head.family))
	elif t.contains("frill"):
		var frill := _m(mount, "Frill", _torus(0.03, 0.17), _mat("accent"), Vector3(0, -0.02, -0.04), Vector3(75.0, 0, 0))
		frill.scale = Vector3(1.2, 1.0, 1.2)
	elif t.contains("tusk"):
		_build_extra(head, "tusks", _head_spec(config.head.family))
	elif t.contains("antennae_ball"):
		_build_extra(head, "antennae", _head_spec(config.head.family))
	elif t.contains("antenna"):
		_build_extra(head, "antennae_feather", _head_spec(config.head.family))
	elif t.contains("halo"):
		_m(mount, "Halo", _torus(0.012, 0.1), materials.variant("accent", {"emission": 1.6}),
				Vector3(0, 0.18, 0))
	elif t.contains("core_orb"):
		_m(_refs["chest_front"], "CoreOrb", _sphere(0.05),
				materials.variant("accent", {"emission": 1.6}), Vector3.ZERO)
	elif t.contains("shell"):
		_m(_refs["wing_mount"], "Shell", _sphere(0.19), _mat("detail"), Vector3(0, 0.02, -0.1), Vector3.ZERO, Vector3(1.0, 0.95, 0.8))
		_m(_refs["wing_mount"], "ShellCurl", _torus(0.04, 0.13), _mat("line"), Vector3(0, 0.04, -0.16), Vector3(0, 0, 90.0))
	elif t.contains("spine"):
		for i in range(4):
			_m(_refs["wing_mount"], "Spine%d" % i, _prism(Vector3(0.035, 0.06, 0.03)), _mat("detail"),
					Vector3(0, 0.16 - 0.09 * i, -0.05), Vector3(-25.0, 0, 0))
	elif t.contains("goo_crown"):
		for i in range(4):
			_m(mount, "GooSpike%d" % i, _sphere(0.03), _mat("fur"),
					Vector3(lerpf(-0.09, 0.09, float(i) / 3.0), 0.06, 0), Vector3.ZERO, Vector3(0.8, 1.6, 0.8))
	else:
		_build_extra(head, "crest", _head_spec(config.head.family))


func _build_accessory(part_id: String) -> void:
	var t := part_id.to_lower()
	var neck: Node3D = _refs["accessory_mount"]
	var head: Node3D = _refs["head"]
	if t.contains("bandana"):
		var band := _m(neck, "Bandana", _torus(0.05, 0.115), _mat("accent"), Vector3(0, -0.01, 0), Vector3(8.0, 0, 0))
		band.scale = Vector3(1.0, 0.8, 1.0)
		_m(neck, "Knot", _prism(Vector3(0.09, 0.11, 0.02)), _mat("accent"), Vector3(0, -0.07, 0.115), Vector3(168.0, 0, 0))
	elif t.contains("collar"):
		_m(neck, "Collar", _torus(0.058, 0.086), _mat("line"), Vector3(0, 0.02, 0), Vector3(8.0, 0, 0))
		_m(neck, "Tag", _sphere(0.022), _mat("accent"), Vector3(0, -0.012, 0.088))
	elif t.contains("glasses"):
		for side in [1.0, -1.0]:
			var suffix := "L" if side > 0.0 else "R"
			var eye: Node3D = _refs.get("eye_" + suffix.to_lower())
			var at := Vector3(side * 0.085, 0.05, 0.15)
			var yaw := 0.0
			if eye != null and _refs.get("eye_l") != _refs.get("eye_r"):
				yaw = eye.rotation_degrees.y
				at = eye.position + Basis(Vector3.UP, deg_to_rad(yaw)) * Vector3(0, 0, 0.034)
			var lens := _m(head, "Lens" + suffix, _torus(0.056, 0.066), _mat("line"), at, Vector3(90.0, 0, 0))
			lens.rotation_degrees = Vector3(90.0, yaw, 0)
			if side > 0.0:
				_m(head, "Bridge", _cyl(0.005, 0.005, maxf(2.0 * at.x - 0.11, 0.02)), _mat("line"),
						Vector3(0, at.y, at.z + 0.012), Vector3(0, 0, 90.0))
	elif t.contains("mushroom"):
		_m(_refs["hair_mount"], "Cap", _sphere(0.14), _mat("accent"), Vector3(0, 0.06, 0), Vector3.ZERO, Vector3(1.1, 0.55, 1.1))
		for i in range(3):
			_m(_refs["hair_mount"], "Dot%d" % i, _sphere(0.025), _white_mat,
					Vector3(lerpf(-0.08, 0.08, float(i) / 2.0), 0.1, 0.06 - 0.05 * i))
	elif t.contains("piercing"):
		_m(head, "Piercing", _torus(0.005, 0.018), _mat("accent"), Vector3(-0.13, 0.14, 0.0), Vector3(0, 90.0, 0))
	elif t.contains("slime_pet") or t.contains("pet"):
		var pet_mat := materials.variant("accent", {"alpha": 0.75})
		var pet := _m(_refs["body"], "SlimePet", _sphere(0.07), pet_mat, Vector3(0.3, 1.22, 0.02), Vector3.ZERO, Vector3(1.0, 0.8, 1.0))
		_m(pet, "EyeL", _sphere(0.012), _mat("line"), Vector3(0.02, 0.02, 0.06))
		_m(pet, "EyeR", _sphere(0.012), _mat("line"), Vector3(-0.02, 0.02, 0.06))
	else:
		_m(neck, "Charm", _sphere(0.028), _mat("accent"), Vector3(0, -0.10, 0.112))


func _build_markings(part_id: String) -> void:
	var t := part_id.to_lower()
	var body: Node3D = _refs["body"]
	var head: Node3D = _refs["head"]
	var accent := _mat("accent")
	var detail := _mat("detail")
	if t.contains("mask"):
		_eye_mask(head, "MaskMark", accent)
	elif t.contains("countershade") or t.contains("belly"):
		_m(body, "BellyMark", _belly_patch("detail"), detail, Vector3(0, _hip_lift, 0.004))
	elif t.contains("sock"):
		for side in [1.0, -1.0]:
			var suffix := "L" if side > 0.0 else "R"
			# Socks/gloves are their own kemono colour block (derives from accent).
			_m(body, "SockLeg" + suffix, _cyl(0.095, 0.1, 0.14), _mat("socks"), Vector3(side * LEG_X * 1.04, 0.14, 0))
			var forearm: Node3D = body.get_node_or_null("Forearm" + suffix)
			if forearm != null:
				var sock := _m(body, "SockArm" + suffix, _cyl(0.054 * _limb_girth, 0.05 * _limb_girth, 0.1),
						_mat("socks"), forearm.position)
				sock.quaternion = forearm.quaternion
	elif t.contains("blaze") or t.contains("muzzle"):
		_m(head, "Blaze", _box(Vector3(0.05, 0.02, 0.22)), detail, Vector3(0, 0.11, 0.1), Vector3(-14.0, 0, 0))
	elif t.contains("stripe") and t.contains("bee"):
		for i in range(3):
			_m(body, "BeeStripe%d" % i, _torso_loft(0.70 + 0.14 * i, 0.75 + 0.14 * i, 0.0, "line", 1.03, 2), _mat("line"), Vector3(0, _hip_lift, 0))
	elif t.contains("stripe") or t.contains("coil"):
		for i in range(4):
			_m(body, "Stripe%d" % i, _box(Vector3(0.17, 0.03, 0.03)), accent,
					Vector3(0, 0.75 + 0.13 * i + _hip_lift, -_torso_ring(0.75 + 0.13 * i).rz * 0.86), Vector3(12.0 - 4.0 * i, 0, 0))
	elif t.contains("spot") or t.contains("fawn") or t.contains("patch"):
		for i in range(6):
			var tx := _hash01(part_id, i)
			var ty := _hash01(part_id, i + 20)
			var big := t.contains("holstein") or t.contains("patch")
			var sx := lerpf(-0.11, 0.11, tx)
			var sy := lerpf(0.62, 1.12, ty)
			var back := -1.0 if _hash01(part_id, i + 40) > 0.6 else 1.0
			_m(body, "Spot%d" % i, _sphere(0.055 if big else 0.03), accent if not big else detail,
					Vector3(sx, sy + _hip_lift, back * (_torso_z(sx, sy) - 0.004)),
					Vector3.ZERO, Vector3(1.0, 1.0, 0.25))
	elif t.contains("scute"):
		for i in range(3):
			_m(body, "Scute%d" % i, _box(Vector3(0.16 - 0.02 * i, 0.08, 0.03)), detail, Vector3(0, 0.72 + 0.15 * i + _hip_lift, _torso_z(0.0, 0.72 + 0.15 * i)))
	elif t.contains("crack") or t.contains("growth") or t.contains("crystal"):
		for i in range(4):
			var hx := lerpf(-0.11, 0.11, _hash01(part_id, i))
			var hy := lerpf(0.75, 1.1, _hash01(part_id, i + 7))
			_m(body, "Shard%d" % i, _prism(Vector3(0.03, 0.06, 0.02)), accent,
					Vector3(hx, hy + _hip_lift, _torso_z(hx, hy)),
					Vector3(0, 0, lerpf(-40.0, 40.0, _hash01(part_id, i + 13))))
	elif t.contains("sheen") or t.contains("metallic"):
		_m(body, "Sheen", _box(Vector3(0.06, 0.4, 0.02)), _white_mat, Vector3(0.07, 0.92 + _hip_lift, _torso_z(0.07, 0.92)), Vector3(0, 0, 15.0))
	elif t.contains("drip") or t.contains("goo"):
		for i in range(4):
			var dx := lerpf(-0.11, 0.11, _hash01(part_id, i))
			var dy := lerpf(0.6, 1.05, _hash01(part_id, i + 5))
			_m(body, "DripMark%d" % i, _sphere(0.03), accent,
					Vector3(dx, dy + _hip_lift, _torso_z(dx, dy) - 0.004),
					Vector3.ZERO, Vector3(0.8, 1.5, 0.5))
	else:
		_m(body, "GenericMark", _belly_patch("detail"), detail, Vector3(0, _hip_lift, 0.004))


func _build_hair(part_id: String, family: String) -> void:
	var t := part_id.to_lower()
	var mount: Node3D = _refs["hair_mount"]
	var hair := _mat("hair")
	if t.contains("flower"):
		_m(mount, "Stem", _cyl(0.006, 0.006, 0.05), _mat("detail"), Vector3(0.08, 0.03, 0))
		for i in range(5):
			var ang := float(i) * TAU / 5.0
			_m(mount, "Petal%d" % i, _sphere(0.022), _mat("accent"),
					Vector3(0.08 + 0.028 * cos(ang), 0.065 + 0.028 * sin(ang), 0), Vector3.ZERO, Vector3(1.0, 1.0, 0.4))
		_m(mount, "FlowerCore", _sphere(0.016), _white_mat, Vector3(0.08, 0.065, 0.012))
	elif t.contains("leaf"):
		for i in range(3):
			_m(mount, "Leaf%d" % i, _prism(Vector3(0.05, 0.09, 0.01)), _mat("accent"),
					Vector3(lerpf(-0.06, 0.06, float(i) / 2.0), 0.05, 0), Vector3(-20.0, 0, lerpf(-25.0, 25.0, float(i) / 2.0)))
	elif t.contains("goo"):
		_m(mount, "GooCap", _sphere(0.13), _mat("fur"), Vector3(0, 0.02, 0), Vector3.ZERO, Vector3(1.15, 0.6, 1.1))
	elif int(proportions.get("hairClusters", 0)) > 0:
		_build_spike_cluster_hair(mount, part_id, hair)
	else:
		# Standard cap + bangs + back, hash-varied length (anime hairstyles).
		var length := 0.7 + 0.8 * _hash01(part_id, 3)
		_m(mount, "Cap", _sphere(0.155), hair, Vector3(0, 0.01, -0.01), Vector3.ZERO, Vector3(1.08, 0.85, 1.05))
		for i in range(3):
			_m(mount, "Bang%d" % i, _box(Vector3(0.055, 0.09, 0.03)), hair,
					Vector3(lerpf(-0.08, 0.08, float(i) / 2.0), -0.02, 0.12), Vector3(lerpf(-8.0, 8.0, _hash01(part_id, i)), 0, 0))
		_m(mount, "Back", _box(Vector3(0.2, 0.28 * length, 0.06)), hair, Vector3(0, -0.12 * length, -0.12))


## JRPG hair (jrpg-bases.md): "5-9 asymmetric spike clusters, 1.2-1.4x the
## cranium, black-silhouette-readable at 64px". Asymmetry is the point — the
## clusters are laid out around the crown with a deterministic per-partId
## offset so no two hairstyles line up, and every cluster gets its own tilt and
## length. Silhouette readability comes from the clusters overshooting the
## cranium radius rather than hugging it.
func _build_spike_cluster_hair(mount: Node3D, part_id: String, hair: Material) -> void:
	var count: int = clampi(int(proportions.get("hairClusters", 7)),
			CharForgeProportions.HAIR_CLUSTER_BAND.x, CharForgeProportions.HAIR_CLUSTER_BAND.y)
	var scale_ratio: float = clampf(float(proportions.get("hairScale", 1.3)), 1.0, 1.5)
	var radius := SKULL_RADIUS * 0.92
	_m(mount, "Cap", _sphere(radius), hair, Vector3(0, 0.0, -0.005),
			Vector3.ZERO, Vector3(1.06, 0.88, 1.04))
	# The rotational phase is hashed off the partId, so "spiky_01" and
	# "spiky_02" are visibly different heads rather than the same one twice.
	var phase := _hash01(part_id, 11) * TAU
	for i in range(count):
		var t := float(i) / float(count)
		var angle := phase + t * TAU
		# Asymmetric: the per-cluster jitter is intentionally NOT mirrored.
		var jitter := _hash01(part_id, 40 + i)
		var length := radius * scale_ratio * lerpf(0.55, 1.0, jitter)
		var lean := lerpf(-26.0, 26.0, _hash01(part_id, 70 + i))
		var pos := Vector3(cos(angle) * radius * 0.72, radius * 0.36 + 0.02 * jitter,
				sin(angle) * radius * 0.72)
		var spike := _m(mount, "Spike%d" % i,
				_prism(Vector3(radius * lerpf(0.34, 0.52, jitter), length, radius * 0.34)),
				hair, pos)
		spike.rotation_degrees = Vector3(
				-rad_to_deg(atan2(sin(angle), 1.6)) * 0.5,
				rad_to_deg(angle),
				lean)


# =============================================================================
# Expressions + jaw
# =============================================================================

func _expr(key: String, fallback: Variant) -> Variant:
	var preset: Dictionary = expression_pose if expression == CUSTOM_EXPRESSION \
			else EXPRESSION_PRESETS.get(expression, {})
	return preset.get(key, fallback)


func _apply_expression() -> void:
	# Reset every rig joint to its built pose first: expression + rig are both
	# applied as deltas from that base, so repeated calls never accumulate.
	for joint in _rig_base:
		var n: Node3D = _refs.get(joint)
		if n != null:
			n.position = _rig_base[joint].pos
			n.scale = _rig_base[joint].scale
	var eye_open: float = _expr("eye_open", 1.0)
	var lids := 1.0 - blink
	var eye_l_open: float = float(_expr("eye_l", eye_open)) * lids * float(live_face.get("eye_l", 1.0))
	var eye_r_open: float = float(_expr("eye_r", eye_open)) * lids * float(live_face.get("eye_r", 1.0))
	var brow_tilt: float = float(_expr("brow_tilt", 0.0)) + float(live_face.get("brow_tilt", 0.0))
	var brow_raise: float = _expr("brow_raise", 0.0)
	var brow_asym: bool = _expr("brow_asym", false)
	var ear_pitch: float = _expr("ear_pitch", 0.0)
	var head_tilt: float = _expr("head_tilt", 0.0)

	var eye_l: Node3D = _refs.get("eye_l")
	var eye_r: Node3D = _refs.get("eye_r")
	if eye_l != null and eye_l == eye_r:
		# Visor: one node expresses for both eyes.
		eye_l.scale.y = clampf(minf(eye_open, maxf(eye_l_open, eye_r_open)), 0.05, 1.6)
	else:
		if eye_l != null:
			eye_l.scale.y = clampf(eye_l_open, 0.05, 1.6)
		if eye_r != null:
			eye_r.scale.y = clampf(eye_r_open, 0.05, 1.6)

	var brow_l: Node3D = _refs.get("brow_l")
	var brow_r: Node3D = _refs.get("brow_r")
	if brow_l != null:
		# At +X the inner end is the -X one, so "inner ends up" is a NEGATIVE turn.
		brow_l.rotation_degrees.z = -brow_tilt
		brow_l.position.y += brow_raise + float(live_face.get("brow_l", 0.0))
	if brow_r != null:
		brow_r.rotation_degrees.z = brow_tilt
		brow_r.position.y += brow_raise + (0.02 if brow_asym else 0.0) + float(live_face.get("brow_r", 0.0))
		if brow_asym:
			brow_r.rotation_degrees.z = brow_tilt - 10.0

	for ear_key in ["ear_l", "ear_r"]:
		var ear: Node3D = _refs.get(ear_key)
		if ear != null:
			ear.rotation_degrees.x = ear_pitch

	var head: Node3D = _refs.get("head")
	if head != null:
		head.rotation_degrees.z = head_tilt

	var blush: Node3D = _refs.get("blush")
	if blush != null:
		blush.visible = _expr("blush", false)

	# Upper-lid angle — the kemono expression driver. Neutral droop comes from
	# the proportion row; the preset adds a delta on top.
	var lid_neutral: float = float(_refs.get("lid_neutral", 0.0))
	var lid_delta: float = _expr("lid_delta", 0.0)
	for lid_key in ["lid_l", "lid_r"]:
		var lid: Node3D = _refs.get(lid_key)
		if lid != null:
			lid.rotation_degrees.x = clampf(lid_neutral + lid_delta, -25.0, 62.0)
			lid.rotation_degrees.z = float(_expr("lid_tilt", 0.0)) * (-1.0 if lid_key == "lid_l" else 1.0)

	_apply_rig()
	_apply_gaze(live_face.get("gaze", Vector2.ZERO))
	_apply_shut_eyes(eye_l_open, eye_r_open)
	_apply_jaw()


## Looks to the wearer's left (+x) and up (+y), -1..1. The pupil slides further
## than the iris, which nearly fills the eye and would poke out of it.
func _apply_gaze(gaze: Vector2) -> void:
	for key in ["eye_l", "eye_r"]:
		var eye: Node3D = _refs.get(key)
		var sclera: MeshInstance3D = eye.get_node_or_null("Sclera") if eye != null else null
		if sclera == null:
			continue
		var reach := gaze.clamp(-Vector2.ONE, Vector2.ONE) * (sclera.mesh as SphereMesh).radius
		for row in [["Iris", 0.1], ["Pupil", 0.27], ["Highlight", 0.1], ["Glint", 0.1]]:
			var layer: Node3D = eye.get_node_or_null(row[0])
			if layer == null:
				continue
			if not layer.has_meta("home"):
				layer.set_meta("home", layer.position)
			var home: Vector3 = layer.get_meta("home")
			layer.position = home + Vector3(reach.x, reach.y, 0.0) * float(row[1])


## Below this openness an eye is drawn as a closed-eye arc instead of a squashed
## eyeball, which only ever looked like a glitch.
const EYE_SHUT_BELOW := 0.16


func _apply_shut_eyes(open_l: float, open_r: float) -> void:
	for row in [["l", open_l], ["r", open_r]]:
		var eye: Node3D = _refs.get("eye_" + row[0])
		var shut: Node3D = _refs.get("shut_" + row[0])
		if eye == null or shut == null:
			continue
		var is_shut: bool = row[1] < EYE_SHUT_BELOW
		eye.visible = not is_shut
		shut.visible = is_shut
		shut.position = eye.position
		shut.scale = Vector3(eye.scale.x, eye.scale.x, 1.0)
		shut.rotation.z = eye.rotation.z
		if String(_expr("closed", "rest")) == "rest":
			# A resting eye curves the other way; turn it rather than mirror it so
			# the ribbon keeps facing out.
			shut.rotation.z += PI


func _apply_jaw() -> void:
	var jaw: Node3D = _refs.get("jaw")
	if jaw == null:
		return
	# The jaw is the MANDATORY lip-sync channel; the angle math lives in
	# CharForgeLipSync so the procedural rig and imported skeletons cannot
	# drift apart.
	lip_sync.bind_jaw_node(jaw)
	lip_sync.expression_jaw_base = clampf(float(_expr("jaw_base", 0.0)), 0.0, 1.0)
	lip_sync.set_openness(openness)
	if jaw.has_node("LowerBeak"):
		# A beak is hinged at its root; the full swing of a chin tears it off.
		jaw.rotation_degrees.x *= 0.45
	var mouth: Node3D = _refs.get("mouth")
	if mouth != null:
		# The jaw joint carries the user's mouth adjustments, so the drawn mouth
		# follows it: moved with it, and sized about its own centre.
		var base: Dictionary = _rig_base.get("jaw", {"pos": jaw.position, "scale": Vector3.ONE})
		var shape: Dictionary = _refs["mouth_shape"]
		var moved: Vector3 = jaw.position - base.pos
		shape.shift = Vector2(moved.x, moved.y)
		shape.scale = Vector2(jaw.scale.x, jaw.scale.y)
		mouth.position = Vector3(0, float(shape.y), 0) + moved
		_draw_mouth()
