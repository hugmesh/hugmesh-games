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

const BodyFrame := preload("res://scripts/body_frame.gd")
const BodyRig := preload("res://scripts/body_rig.gd")

## The mouth moves towards the amplitude it was sent instead of jumping to it.
const MOUTH_SPEED := 18.0
## A mouth is made anew for every step it opens, the dearest thing a talking
## person does. This often is enough for the eye.
const MOUTH_EVERY := 0.04

var config: Dictionary = {}
var rig: CharacterAssembler = null
## Breathing, blinking and the rest, and whatever this person holds.
var life: CharForgeLife = null
## Moves the head, hands and feet of somebody who wears a headset.
var body: BodyRig = null
## The last of their movements, for whoever shows this person a second time.
var body_frame: BodyFrame = null

var _face_scores: PackedByteArray = []
var _openness := 0.0
var _shown_openness := 0.0
var _mouth_wait := MOUTH_EVERY


## Builds (or rebuilds) the person. Any value is safe: what cannot be used falls
## back to the forge's defaults.
func assemble(raw_config: Variant) -> void:
	config = parse_config(raw_config)
	if rig == null:
		rig = CharacterAssembler.new()
		rig.name = "Forge"
		add_child(rig)
		life = CharForgeLife.new(rig)
		add_child(life)
		body = BodyRig.new()
		body.setup(self, rig, life)
		add_child(body)
	rig.apply_config(config)
	if body.first_person:
		wear(true)
	rig.set_openness(_shown_openness)


func _process(delta: float) -> void:
	if rig == null or not is_visible_in_tree():
		return
	_mouth_wait += delta
	# Nobody sees their own mouth from inside their head.
	if body.first_person or is_equal_approx(_shown_openness, _openness):
		return
	if _mouth_wait >= MOUTH_EVERY:
		_shown_openness = lerpf(_shown_openness, _openness, clampf(MOUTH_EVERY * MOUTH_SPEED, 0.0, 1.0))
		_mouth_wait = 0.0
		if absf(_shown_openness - _openness) < 0.01:
			_shown_openness = _openness
		rig.set_openness(_shown_openness)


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
	_face_scores = weights
	_openness = rig.openness
	_shown_openness = rig.openness


## Move as this frame says; they come many times a second while a headset is worn.
func follow_body(frame: BodyFrame) -> void:
	body_frame = frame
	if body != null:
		body.follow(frame)


## On a seat, or up again.
func sit(on_seat: bool) -> void:
	if body != null:
		body.sitting = on_seat


func leave_body() -> void:
	body_frame = null
	if body != null:
		body.stop()


## Look out of this person's eyes: no head in the way, nothing floating before it.
func wear(worn: bool) -> void:
	if body == null:
		return
	body.first_person = worn
	body.exact = worn
	for extra in life.get_children():
		if extra is Node3D and extra.name != &"Held":
			(extra as Node3D).visible = not worn


## Wear the same face as `other` does this moment.
func copy_face(other: Node3D) -> void:
	if rig == null or other.rig == null:
		return
	if rig.expression != other.rig.expression:
		rig.set_expression(other.rig.expression)
	if other.rig.live_face.is_empty():
		_openness = other._openness
	elif _face_scores != other._face_scores:
		set_blendshapes(other._face_scores)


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
