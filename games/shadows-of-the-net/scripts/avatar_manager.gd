extends Node3D

# Roster → rigs. Owns one RoomAvatar rig per participant (keyed by a
# string user key: mxid in matrix mode, characterId in session mode), applies
# pose / seat / openness / expression / blendshape / speaking updates, and
# smooths remote motion. Seat + stage anchors are resolved from the scene by
# the room controller and injected via `seats_root` / `stage_anchor`.
#
# NODE SHAPE (load-bearing — do not flatten):
#
#   AvatarManager
#   └── Avatar_<key> (Node3D)      ← the node this manager MOVES (target_pos/yaw)
#       ├── Rig (RoomAvatar)  ← re-assembled on every avatar() update
#       ├── Billboard (MeshInstance3D) ← billboard mode only (hidden otherwise)
#       ├── NameTag (Label3D)
#       └── SpeakingRing (MeshInstance3D)
#
# The nametag, billboard and speaking ring are SIBLINGS of the rig, never its
# children: RoomAvatar.assemble() frees ALL of its own children on every
# rebuild (`for child in get_children(): child.queue_free()`), so anything
# parented to the rig is destroyed the first time a participant publishes their
# config — which is the normal roster→avatar order, i.e. everyone.

const RoomAvatar := preload("res://scripts/room_avatar.gd")
const BodyFrame := preload("res://scripts/body_frame.gd")
const FaceMap := preload("res://forge/face_map.gd")
## Reused for its decoder, not for its nodes: sniff_format/decode_image are the
## room's ONE place that turns bytes into an Image, so a billboard sticker and a
## table placement accept exactly the same containers by construction.
const MediaSurfaces := preload("res://scripts/media_surfaces.gd")

const LERP_SPEED := 8.0
const MAX_AVATARS := 16
## Chamber radius (mirrors local_controller.ROOM_RADIUS). Remote poses are
## clamped into it — see set_pose().
const ROOM_RADIUS := 8.6
## Longest nametag rendered above a participant.
const MAX_NAMETAG := 24
## The blank billboard plate: what a billboard participant looks like before
## their sticker BYTES arrive, and what clearing a sticker restores.
const BILLBOARD_BLANK := Color(0.12, 0.14, 0.22)
## A flat character stands this tall, as wide as its picture asks, with its
## face level with everyone else's across the table.
const PLATE_HEIGHT := 1.5
const PLATE_MAX_WIDTH := 1.5
const PLATE_FLOOR := 0.35
## Between the table (2.4) and the seats (5.2).
const ENTRY_RADIUS := 3.9
## How far a flat character with no face note bobs while it talks. Its mouth is
## unknown, so the whole figure moves rather than a mouth in the wrong place.
const PLATE_BOB := 0.035
## How far every flat character rises and sinks as it breathes.
const PLATE_BREATH := 0.012

var _flat_moves := not CharForgeLife.wants_less_motion()
var seats_root: Node3D = null
var stage_anchor: Node3D = null
var local_key := ""

## key → {root: Node3D, rig: RoomAvatar, target_pos: Vector3,
##        target_yaw: float, seat: int, on_stage: bool,
##        ring: MeshInstance3D, label: Label3D}
var _avatars: Dictionary = {}


func _process(delta: float) -> void:
	var t := clampf(delta * LERP_SPEED, 0.0, 1.0)
	for key in _avatars:
		var av: Dictionary = _avatars[key]
		var root_node: Node3D = av["root"]
		root_node.position = root_node.position.lerp(av["target_pos"], t)
		root_node.rotation.y = lerp_angle(root_node.rotation.y, av["target_yaw"], t)
		_animate_plate(av, delta)


## The nametag text for a participant: the DISPLAY NAME the host supplies in
## every roster row and avatar envelope, falling back to the mxid localpart.
##
## The host documents `name` as the nametag source and computes it on every
## poll; this side used to build the tag from the localpart and throw the
## supplied name away, so a participant's chosen display name never appeared in
## the room they were standing in. The name is sanitised with the SERVER's
## display-name rule (control/bidi/invisible code points stripped) before it
## goes anywhere near a Label3D — an unsanitised tag lets one member's name
## visually rewrite their neighbour's.
static func nametag_for(key: String, display_name: String) -> String:
	var clean := RoomAvatar.display_name(display_name)
	if clean == "":
		clean = key.get_slice(":", 0).trim_prefix("@")
	return clean.substr(0, MAX_NAMETAG)


## Create/replace a participant's rig from a Char3DConfig (or null → keep).
##
## `meta` is the §5 avatar envelope's mode/sticker/name slots ({} when the
## caller has none — session mode, or an `ensure()` from the roster).
func upsert(key: String, config: Variant, meta: Dictionary = {}) -> void:
	if _avatars.has(key):
		if config != null:
			(_avatars[key]["rig"] as Node3D).call("assemble", config)
			_place_overhead(_avatars[key])
		_apply_meta(key, meta)
		return
	if _avatars.size() >= MAX_AVATARS:
		push_warning("[sotn] avatar cap (%d) reached — ignoring %s" % [MAX_AVATARS, key])
		return
	var root_node := Node3D.new()
	root_node.name = "Avatar_" + key.validate_node_name()
	add_child(root_node)
	var entry := entry_point(key)
	root_node.position = entry
	root_node.rotation.y = atan2(-entry.x, -entry.z)

	# The rig is a CHILD of the per-participant root — assemble() wipes its own
	# children, so the room-owned decorations below must not live under it.
	var rig := RoomAvatar.new()
	rig.name = "Rig"
	root_node.add_child(rig)
	rig.assemble(config if config != null else RoomAvatar.random_config(hash(key)))

	# A flat sticker plane for billboard-mode participants — hidden until the
	# avatar envelope says `mode:"billboard"` or a `sticker` payload arrives.
	# It starts BLANK; set_sticker() is what puts a picture on it.
	var billboard := MeshInstance3D.new()
	billboard.name = "Billboard"
	var billboard_mesh := QuadMesh.new()
	billboard_mesh.size = Vector2(0.9, 1.2)
	billboard.mesh = billboard_mesh
	var billboard_mat := StandardMaterial3D.new()
	billboard_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	billboard_mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	billboard_mat.albedo_color = BILLBOARD_BLANK
	billboard_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	billboard_mat.texture_repeat = false  # or the feet show as a line above the head
	billboard.material_override = billboard_mat
	billboard.position = Vector3(0, 0.95, 0)
	billboard.visible = false
	root_node.add_child(billboard)

	var label := Label3D.new()
	label.name = "NameTag"
	label.text = nametag_for(key, str(meta.get("name", "")))
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.pixel_size = 0.004
	label.position = Vector3(0, 1.75, 0)
	label.modulate = Color(0.66, 0.68, 0.77)
	root_node.add_child(label)

	var ring := MeshInstance3D.new()
	ring.name = "SpeakingRing"
	var ring_mesh := TorusMesh.new()
	ring_mesh.inner_radius = 0.16
	ring_mesh.outer_radius = 0.2
	ring.mesh = ring_mesh
	var ring_mat := StandardMaterial3D.new()
	ring_mat.albedo_color = Color(0.22, 0.83, 0.73)
	ring_mat.emission_enabled = true
	ring_mat.emission = Color(0.22, 0.83, 0.73)
	ring.material_override = ring_mat
	ring.position = Vector3(0, 1.62, 0)
	ring.visible = false
	root_node.add_child(ring)

	_avatars[key] = {"root": root_node, "rig": rig,
			"target_pos": entry, "target_yaw": root_node.rotation.y,
			"seat": -1, "on_stage": false, "ring": ring, "label": label,
			"billboard": billboard, "mode": "", "sticker": "", "has_sticker": false,
			"openness": 0.0, "shown_openness": 0.0, "blink_in": 3.0, "plate_y": 0.95,
			"breath": randf() * CharForgeLife.LOOP}
	_place_overhead(_avatars[key])
	_apply_meta(key, meta)


## Apply the §5 avatar envelope's mode/sticker/name slots.
##
## BILLBOARD MODE is a real participant choice ("appear as my flat VN sticker,
## not as a 3D character"), and the host cannot express it any other way: it
## sends configJson=null and puts everything in these fields. Rendering such a
## participant as a randomised 3D character — which is what happened while the
## fields were unreachable — misrepresents them.
##
## THE MXC IS STILL NOT AN IMAGE. `sticker` here is an `mxc://` URL; Matrix
## media is authenticated and lives on the HOST's origin, and this wasm bundle
## runs on the games origin with no access token, so it can never fetch one.
## That has not changed and cannot. What changed is that the host now ships the
## BYTES on their own §5 channel (`sticker(userId, b64, mime)` → set_sticker),
## exactly as this docstring said it would need to — so a billboard participant
## renders as a blank plate only until those bytes land, instead of forever. The
## mxc is still kept because it is what the host DIFFS on, and because it is the
## only durable identity a sticker has in room state.
func _apply_meta(key: String, meta: Dictionary) -> void:
	if meta.is_empty() or not _avatars.has(key):
		return
	var av: Dictionary = _avatars[key]
	# A SUPPLIED name updates the tag. An absent/empty one must not clobber it:
	# the roster row is the other place the host publishes the display name, and
	# an older host's two-slot avatar envelope carries no name at all — resetting
	# everyone to their mxid localpart on the next avatar diff is not a fallback,
	# it is data loss.
	var supplied_name := str(meta.get("name", ""))
	if supplied_name != "":
		set_display_name(key, supplied_name)
	var mode := str(meta.get("mode", ""))
	if mode == "":
		return          # host said nothing — leave the current representation
	av["mode"] = mode
	av["sticker"] = str(meta.get("sticker", ""))
	_show_billboard(av, mode == "billboard")


## Where somebody stands when they come in: around the table, looking at it. Every
## client works out the same place from the same key, and neighbouring keys land
## far apart (the golden angle), so a room does not fill up on one spot.
static func entry_point(key: String) -> Vector3:
	var angle := fmod(absi(key.hash()) * 2.399963, TAU)
	return Vector3(sin(angle), 0.0, cos(angle)) * ENTRY_RADIUS


## Floats the name and the speaking ring just above whoever is standing there.
func _place_overhead(av: Dictionary) -> void:
	var rig: Node3D = av["rig"]
	var height: float = rig.call("top")
	var plate: MeshInstance3D = av["billboard"]
	if plate.visible:
		height = float(av["plate_y"]) + (plate.mesh as QuadMesh).size.y * 0.5
	(av["ring"] as Node3D).position.y = height + 0.1
	(av["label"] as Node3D).position.y = height + 0.23


## Moves the mouth and lids of a flat character that is on show.
func _animate_plate(av: Dictionary, delta: float) -> void:
	var plate: MeshInstance3D = av["billboard"]
	if not is_instance_valid(plate) or not plate.visible or not av["has_sticker"]:
		return
	av["shown_openness"] = lerpf(av["shown_openness"], av["openness"], clampf(delta * 18.0, 0.0, 1.0))
	var face := (plate.material_override as StandardMaterial3D).next_pass as ShaderMaterial
	if _flat_moves:
		av["breath"] = fmod(float(av["breath"]) + delta, CharForgeLife.LOOP)
	plate.position.y = float(av["plate_y"]) \
			+ PLATE_BREATH * (1.0 - cos(TAU * float(av["breath"]) / CharForgeLife.LOOP)) * 0.5
	if face == null:
		plate.position.y += PLATE_BOB * float(av["shown_openness"])
		return
	face.set_shader_parameter("openness", av["shown_openness"])
	av["blink_in"] = float(av["blink_in"]) - delta
	if av["blink_in"] < -CharForgeLife.BLINK_TIME:
		av["blink_in"] = randf_range(CharForgeLife.BLINK_GAP.x, CharForgeLife.BLINK_GAP.y)
	face.set_shader_parameter("blink",
			sin(clampf(-av["blink_in"] / CharForgeLife.BLINK_TIME, 0.0, 1.0) * PI))


## Flip a participant between their flat plate and their 3D rig. The ONE place
## that decides which of the two is visible — the avatar envelope's `mode` slot
## and the `sticker` byte channel are two producers for the same question, and
## they must not each grow their own copy of the answer.
## Head, hands and feet of somebody in VR. `bytes` come from another member, so
## anything that is not a whole frame is dropped. Unlike the other channels this
## one never brings a member in: a late frame must not bring back who has left.
func set_body(key: String, bytes: PackedByteArray) -> void:
	if key == local_key or not _avatars.has(key):
		return
	var frame: BodyFrame = BodyFrame.decode(bytes)
	if frame != null:
		(_avatars[key]["rig"] as RoomAvatar).follow_body(frame)


## The wearer's own body, this very frame: it must be where they feel it is, so
## nothing here is smoothed, and neither seat nor stage holds it.
func wear_body(key: String, frame: BodyFrame, at: Vector3, yaw: float) -> void:
	if not _avatars.has(key):
		return
	var av: Dictionary = _avatars[key]
	av["target_pos"] = at
	av["target_yaw"] = yaw
	(av["root"] as Node3D).position = at
	(av["root"] as Node3D).rotation.y = yaw
	(av["rig"] as RoomAvatar).sit(false)
	(av["rig"] as RoomAvatar).follow_body(frame)


## The local player moves as the camera of this computer, or their own headset
## next to it, sees them. Seat and stage hold them where they are.
func move_local(frame: BodyFrame) -> void:
	if _avatars.has(local_key):
		(_avatars[local_key]["rig"] as RoomAvatar).follow_body(frame)


## Take `key`'s own view, or leave it. Returns the character, or null when they
## are here as a flat picture and have no body to look down at.
func wear(key: String, worn: bool) -> RoomAvatar:
	if not _avatars.has(key):
		return null
	var av: Dictionary = _avatars[key]
	var rig := av["rig"] as RoomAvatar
	av["worn"] = worn
	rig.wear(worn)
	if not worn:
		rig.leave_body()
	_show_worn(av)
	return null if (av["billboard"] as MeshInstance3D).visible else rig


## Nobody wants their own name, ring or picture hanging before their eyes.
func _show_worn(av: Dictionary) -> void:
	var worn: bool = av.get("worn", false)
	(av["label"] as Node3D).visible = not worn
	if worn:
		(av["ring"] as Node3D).visible = false
	(av["root"] as Node3D).visible = not (worn and (av["billboard"] as MeshInstance3D).visible)


func _show_billboard(av: Dictionary, on: bool) -> void:
	var billboard: Variant = av["billboard"]
	if is_instance_valid(billboard):
		(billboard as MeshInstance3D).visible = on
	(av["rig"] as Node3D).visible = not on
	_show_worn(av)
	_place_overhead(av)


## Put a participant's VN sticker on their billboard plate — the §5
## `sticker(userId, b64, mime)` channel's landing spot.
##
## RECEIVING A STICKER *IS* THE BILLBOARD SIGNAL. `mode` deliberately does not
## travel on this channel: bytes mean "render this member as their flat sticker",
## EMPTY means "clear the plate and give them back the rig they have" (for a
## billboard member that is the deterministic stand-in `ensure()` built them).
## Neither side then has to keep a `mode` field in sync with the other.
##
## THIS MUTATOR MUST NEVER ensure(). Every other one here conjures a rig for an
## unknown key, which is right for channels the host orders after the roster
## row. Conjuring from a sticker would let ARRIVAL ORDER decide whether a member
## exists, and a sticker for somebody who has left would resurrect them. An
## unknown key is DROPPED, and not buffered either — a buffer here would be a
## second roster nobody prunes, painting a plate onto whoever next claimed that
## mxid.
##
## THE DROP IS LOSSY, AND ORDERING IS THE HOST'S JOB (contract §4, amended to v3
## after this shipped). Earlier revisions of that contract called this channel
## "order-independent", which read as "either order is fine" and is not what a
## silent drop is: nothing on this channel reports one, so a sticker that
## outruns its roster row is simply never seen again. The host now (a) keeps its
## pre-handshake queue in produced order so a roster cannot sink behind a
## sticker, and (b) treats every plate a roster names as unsent, which is what
## makes the drop below RECOVERABLE rather than permanent. The rule here is
## unchanged and stays: this side refuses, the host re-sends.
func set_sticker(key: String, bytes: PackedByteArray) -> void:
	if not _avatars.has(key):
		return
	var av: Dictionary = _avatars[key]
	var plate: Variant = av["billboard"]
	if not is_instance_valid(plate):
		return
	var mat := (plate as MeshInstance3D).material_override as StandardMaterial3D
	if mat == null:
		return
	if bytes.is_empty():
		mat.albedo_texture = null
		mat.albedo_color = BILLBOARD_BLANK
		mat.next_pass = null
		av["has_sticker"] = false
		_show_billboard(av, false)
		return
	# The room's whole decoder surface, shared with placeMedia: the container is
	# sniffed only to choose which of load_png/jpg/webp_from_buffer to try
	# FIRST, so a sticker whose declared type and magic number disagree still
	# renders if any decoder can read it.
	var img := MediaSurfaces.decode_image(bytes)
	if img == null:
		# Undecodable bytes leave the participant EXACTLY as they were. Flipping
		# them to a blank plate would replace a character somebody is looking at
		# with a slab, which is a worse answer than "the new sticker did not
		# arrive".
		push_warning("[sotn] undecodable sticker for %s (not PNG/JPEG/WebP) — keeping the current look" % key)
		return
	mat.albedo_texture = ImageTexture.create_from_image(img)
	mat.albedo_color = Color.WHITE
	var aspect := float(img.get_width()) / maxf(img.get_height(), 1.0)
	var size := Vector2(PLATE_HEIGHT * aspect, PLATE_HEIGHT)
	if size.x > PLATE_MAX_WIDTH:
		size *= PLATE_MAX_WIDTH / size.x
	((plate as MeshInstance3D).mesh as QuadMesh).size = size
	av["plate_y"] = PLATE_FLOOR + size.y * 0.5
	(plate as MeshInstance3D).position.y = av["plate_y"]
	var face := FaceMap.read(bytes)
	mat.next_pass = null if face.is_empty() else FaceMap.overlay(face, mat.albedo_texture, true)
	av["has_sticker"] = true
	_show_billboard(av, true)


## Whether this participant's plate is carrying a decoded sticker image
## (test/diagnostic hook — a plate can also be shown BLANK, by the mxc-only
## `mode:"billboard"` path, which is what happens before the bytes land).
func has_sticker_image(key: String) -> bool:
	return _avatars.has(key) and bool(_avatars[key]["has_sticker"])


## Set a participant's nametag from a host-supplied display name (roster row or
## avatar envelope). Empty ⇒ the mxid-localpart fallback.
func set_display_name(key: String, display_name: String) -> void:
	if not _avatars.has(key):
		return
	var label: Variant = _avatars[key]["label"]
	if is_instance_valid(label):
		(label as Label3D).text = nametag_for(key, display_name)


## How a participant chose to appear ("" until the host says).
func mode_of(key: String) -> String:
	return str(_avatars[key]["mode"]) if _avatars.has(key) else ""


## The billboard sticker mxc a participant published ("" when not billboard).
func sticker_of(key: String) -> String:
	return str(_avatars[key]["sticker"]) if _avatars.has(key) else ""


## Deterministic guest fallback for participants without a config.
##
## Returns whether `key` HAS a rig once the call returns — i.e. false when the
## room is already at MAX_AVATARS and this key is new. Every mutator below MUST
## check it: `upsert()` legitimately refuses over the cap, and `_avatars[key]`
## on a refused key is a hard GDScript error ("Invalid access to property or
## key"), not a silent no-op. A 17th participant used to make set_pose /
## set_speaking / set_openness / set_expression / set_blendshapes / set_stage
## throw on EVERY update for that peer — 10-15 Hz per pose channel — and the
## games shim republishes each one to the embedding page as an SD_WASM_CONSOLE
## message. Reachable from either transport: a Matrix roster larger than the
## clamp, or session-mode member churn (nothing prunes departed characterIds,
## so `_avatars` grows past 16 across a long-lived session).
func ensure(key: String) -> bool:
	if not _avatars.has(key):
		upsert(key, null)
	return _avatars.has(key)


func remove(key: String) -> void:
	if _avatars.has(key):
		(_avatars[key]["root"] as Node3D).queue_free()
		_avatars.erase(key)


## Drop every avatar not present in `keys` (roster reconciliation).
func prune(keys: Array) -> void:
	for key in _avatars.keys():
		if not keys.has(key):
			remove(key)


func has_avatar(key: String) -> bool:
	return _avatars.has(key)


func keys() -> Array:
	return _avatars.keys()


## Free-roam pose (seat -1) or seated (snapped to the seat anchor).
##
## SECURITY: x/z/yaw are PEER-SUPPLIED in both transports. A non-finite value
## reaching a Node3D transform makes the renderer assert
## (`instance_set_transform: !v.is_finite()`) EVERY frame and poisons the lerp
## target permanently (lerp(INF, finite) == NaN), so one forged pose from any
## room member would wreck every other participant's view until they reload.
## This is the single choke point for every pose source (session movement
## relay, Chat3D matrix relay, authoritative world echo, local rig), so the
## finiteness rejection and the chamber clamp live HERE, not only at the
## parsers. Non-finite ⇒ drop the update entirely; finite-but-absurd ⇒ clamp
## into the chamber so a peer can't park itself outside the room either.
func set_pose(key: String, x: float, z: float, yaw: float, seat: int) -> void:
	if not (is_finite(x) and is_finite(z) and is_finite(yaw)):
		return
	if not ensure(key):
		return
	var av: Dictionary = _avatars[key]
	if av["on_stage"]:
		return  # stage placement wins until revoked
	av["seat"] = seat
	var anchor := _seat_anchor(seat)
	(av["rig"] as RoomAvatar).sit(anchor != null)
	if anchor != null:
		av["target_pos"] = anchor.position
		# Seats have no baked rotation — face the room center.
		av["target_yaw"] = atan2(-anchor.position.x, -anchor.position.z)
	else:
		av["target_pos"] = _clamp_to_room(x, z)
		# Yaw is periodic: wrap rather than clamp (a spun-around avatar is
		# fine; a 1e30 yaw fed into lerp_angle is not).
		av["target_yaw"] = wrapf(yaw, -PI, PI)


## Component-clamp FIRST (keeps the magnitude finite and small enough that
## Vector2.length() can never overflow), then radius-clamp onto the chamber.
func _clamp_to_room(x: float, z: float) -> Vector3:
	var flat := Vector2(clampf(x, -ROOM_RADIUS, ROOM_RADIUS), clampf(z, -ROOM_RADIUS, ROOM_RADIUS))
	if flat.length() > ROOM_RADIUS:
		flat = flat.normalized() * ROOM_RADIUS
	return Vector3(flat.x, 0.0, flat.y)


func seat_of(key: String) -> int:
	return int(_avatars[key]["seat"]) if _avatars.has(key) else -1


func is_on_stage(key: String) -> bool:
	return bool(_avatars[key]["on_stage"]) if _avatars.has(key) else false


func set_openness(key: String, value: float) -> void:
	if not ensure(key):
		return
	# openness is peer-supplied: NaN would propagate into the jaw rotation.
	if not is_finite(value):
		return
	_avatars[key]["openness"] = clampf(value, 0.0, 1.0)
	(_avatars[key]["rig"] as Node3D).call("set_openness", clampf(value, 0.0, 1.0))


func set_expression(key: String, label: String) -> void:
	if not ensure(key):
		return
	(_avatars[key]["rig"] as Node3D).call("set_expression", label)


## 52 quantized MediaPipe blendshapes (raw model-card order incl. _neutral at
## index 0; 0..255 ≙ 0..1). The assembler's head rig consumes the full vector:
## per-eye blink lids, conjugate eyeLook* gaze, brow raise/lower, jawOpen.
func set_blendshapes(key: String, weights: PackedByteArray) -> void:
	if weights.size() != 52:
		return
	if not ensure(key):
		return
	(_avatars[key]["rig"] as Node3D).call("set_blendshapes", weights)
	_avatars[key]["openness"] = (_avatars[key]["rig"] as Node3D).call("get_openness")


func set_speaking(key: String, value: bool) -> void:
	if not ensure(key):
		return
	var ring: Variant = _avatars[key]["ring"]
	# Defence in depth: a cast of a freed object is a hard GDScript error that
	# would kill the whole speaking channel for the room. The ring is a sibling
	# of the rig now (see the node-shape note at the top) so it survives every
	# re-assemble — the guard just keeps a future regression non-fatal.
	if is_instance_valid(ring):
		(ring as MeshInstance3D).visible = value and not _avatars[key].get("worn", false)


## Stage grant: move onto the stage platform; revoke: return to last seat/pose.
func set_stage(key: String, value: bool) -> void:
	if not ensure(key):
		return
	var av: Dictionary = _avatars[key]
	av["on_stage"] = value
	(av["rig"] as RoomAvatar).sit(not value and _seat_anchor(int(av["seat"])) != null)
	if value and stage_anchor != null:
		av["target_pos"] = stage_anchor.position
		av["target_yaw"] = atan2(-stage_anchor.position.x, -stage_anchor.position.z)
	elif not value:
		var anchor := _seat_anchor(int(av["seat"]))
		if anchor != null:
			av["target_pos"] = anchor.position


func position_of(key: String) -> Vector3:
	return (_avatars[key]["root"] as Node3D).position if _avatars.has(key) else Vector3.ZERO


func _seat_anchor(seat: int) -> Node3D:
	if seats_root == null or seat < 0 or seat >= seats_root.get_child_count():
		return null
	return seats_root.get_child(seat) as Node3D
