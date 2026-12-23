extends Node3D

# One person in the room: the Character Forge's own rig (res://forge/), driven by
# the room's channels. Forward is +Z, as every yaw in this room means it
# (atan2(x, z) of where you look); the old bodies looked the other way, so
# everybody sat with their back to the table.
#
# The rig used to be a second, room-only build of boxes and spheres. It ignored
# the face, body and lip settings a member had saved, and its jaw opened inside
# the skull, so nobody's mouth was seen to move. The forge files are copies kept
# identical by scripts/sync-forge-rig.mjs; change the forge, never the copies.
#
# avatar_manager owns this node and moves its PARENT. Everything under here is
# rebuilt whenever a member's character changes.

## A blink every few seconds, closing and opening over this long.
const BLINK_TIME := 0.16
const BLINK_GAP := Vector2(2.4, 6.0)
## The mouth moves towards the amplitude it was sent instead of jumping to it.
const MOUTH_SPEED := 18.0

var config: Dictionary = {}
var rig: CharacterAssembler = null

var _openness := 0.0
var _shown_openness := 0.0
var _blink_in := 0.0
var _rng := RandomNumberGenerator.new()


func _init() -> void:
	_blink_in = _rng.randf_range(BLINK_GAP.x, BLINK_GAP.y)


## Builds (or rebuilds) the person. Any value is safe: what cannot be used falls
## back to the forge's defaults.
func assemble(raw_config: Variant) -> void:
	config = parse_config(raw_config)
	if rig == null:
		rig = CharacterAssembler.new()
		rig.name = "Forge"
		add_child(rig)
	rig.apply_config(config)
	rig.set_openness(_shown_openness)


func _process(delta: float) -> void:
	if rig == null or not is_visible_in_tree():
		return
	if not is_equal_approx(_shown_openness, _openness):
		_shown_openness = lerpf(_shown_openness, _openness, clampf(delta * MOUTH_SPEED, 0.0, 1.0))
		if absf(_shown_openness - _openness) < 0.01:
			_shown_openness = _openness
		rig.set_openness(_shown_openness)
	# A camera knows when its wearer blinks; everyone else blinks by themselves.
	if not rig.live_face.is_empty():
		rig.set_blink(0.0)
		return
	_blink_in -= delta
	if _blink_in < -BLINK_TIME:
		_blink_in = _rng.randf_range(BLINK_GAP.x, BLINK_GAP.y)
		rig.set_blink(0.0)
	elif _blink_in < 0.0:
		rig.set_blink(sin(-_blink_in / BLINK_TIME * PI))


## One of the ten canonical expressions; anything else is neutral.
func set_expression(label: String) -> void:
	if rig != null:
		rig.set_expression(label if label in Char3DConfig.EXPRESSIONS else "neutral")


func get_expression() -> String:
	return rig.expression if rig != null else "neutral"


## How loudly this person is talking, 0..1.
func set_openness(value: float) -> void:
	_openness = clampf(value, 0.0, 1.0)


func get_openness() -> float:
	return _openness


## One frame of webcam scores: drives lips, jaw, lids, gaze and brows together.
func set_blendshapes(weights: PackedByteArray) -> void:
	if rig == null or weights.size() != CharacterAssembler.FACE_SCORE_COUNT:
		return
	rig.set_face_weights(weights)
	_openness = rig.openness
	_shown_openness = rig.openness


## How high the top of the head is, so a name can float above any build.
func top() -> float:
	var head: Node3D = rig.rig_ref("head") if rig != null else null
	if head == null:
		return 1.6
	var xf := Transform3D.IDENTITY
	var node: Node3D = head
	while node != self and node != null:
		xf = node.transform * xf
		node = node.get_parent() as Node3D
	return (xf * Vector3(0, 0.09, 0)).y + 0.34 * xf.basis.get_scale().y * 1.25


## Check and clamp an untrusted character. The forge's own rules, which mirror
## the server's.
static func parse_config(raw: Variant) -> Dictionary:
	return Char3DConfig.sanitize(raw if raw is Dictionary else {})


## The same seed gives the same guest on every member's screen.
static func random_config(seed_value: int) -> Dictionary:
	return CharRandomizer.randomize_config(seed_value)


## A name that is safe on a tag next to other people's: control and bidi code
## points removed, trimmed and capped. "" when there is nothing left.
static func display_name(v: Variant) -> String:
	var clean: String = Char3DConfig._display_name(v)
	return "" if clean == "Untitled" else clean
