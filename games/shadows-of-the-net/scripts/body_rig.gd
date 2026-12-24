extends Node

# Moves a character of the Character Forge the way a person in VR moves: head,
# torso, both arms, fingers and both legs, from a BodyFrame.
#
# The forge builds a body from loose pieces and has no skeleton, so this reads
# where each limb starts, bends and ends from the pieces themselves and carries
# them along. It never changes a piece that is not part of a limb, and puts
# everything back when the frames stop. Slimes have no limbs: they lean and look.
#
# Runs after CharForgeLife (it is added later), whose breathing and blinking go
# on underneath.

const BodyFrame := preload("res://scripts/body_frame.gd")

## Without a new frame for this long the person has left VR.
const PATIENCE := 1.2
const FINGER_THICK := 0.27
const THUMB_THICK := 0.3
const THUMB_OUT := [Vector3(0.22, 0.92, 0.70), Vector3(0.20, 1.40, 1.02), Vector3(0.20, 1.78, 1.30)]
const THUMB_AT_REST := [Vector3(0.50, 0.92, 0.65), Vector3(0.68, 1.38, 0.80), Vector3(0.84, 1.74, 0.94)]
const THUMB_IN := [Vector3(0.58, 0.92, 0.60), Vector3(0.82, 1.35, 0.50), Vector3(0.95, 1.62, 0.22)]
const EASE_IN := 4.0
## How quickly other people's movements follow what they sent, 20 times a second.
const FOLLOW := 16.0
## Arms and legs grow this much at most to get where the real ones are.
const MOST_STRETCH := 1.45
const STEP_LENGTH := 0.17
const STEP_TURN := 0.6
const STEP_TIME := 0.26
## The eyes over and ahead of the neck joint, in eye heights.
const NECK := Vector3(0, -0.055, -0.055)
const NECK_AT_REST := Vector3(0, 0.945, 0.01)
## Where the hips are on a seat, whose cushion is 0.42 high and 0.36 wide each way:
## on its front half, so that the legs hang down before it.
const SEAT_HIPS := 0.5
const SEAT_AHEAD := 0.2
const SEAT_EASE := 3.0

## Shown to its own wearer, who looks out of its head.
var first_person := false:
	set(value):
		first_person = value
		_wanted_head = not value
## Follow every frame exactly; for the wearer, whose own hands must not lag.
var exact := false

var _avatar: Node3D = null
var _rig: CharacterAssembler = null
var _life: CharForgeLife = null
var _frame: BodyFrame = null
var _shown: BodyFrame = null
var _age := INF
var _weight := 0.0
var _wanted_head := true
## {body, rest: {node: Transform3D}, limbs: [{a, b, c, pole, upper, lower, end}, ...], eye}
var _parts := {}
## On a seat. Whatever the head and hands do, the legs then sit.
var sitting := false
var _sat := 0.0
var _split: Array[Node3D] = []
var _fingers: Array[MultiMeshInstance3D] = []
var _feet: Array[Dictionary] = []


func setup(avatar: Node3D, rig: CharacterAssembler, life: CharForgeLife) -> void:
	name = "Body"
	_avatar = avatar
	_rig = rig
	_life = life
	rig.rebuilt.connect(func(_config: Dictionary) -> void: _parts = {})


## Whether a person in VR moves this character right now.
func active() -> bool:
	return _weight > 0.0 or _age < PATIENCE


func follow(frame: BodyFrame) -> void:
	_frame = frame
	if _shown == null or _age >= PATIENCE:
		_shown = BodyFrame.decode(frame.encode())
		_feet.clear()
	_age = 0.0


func stop() -> void:
	_age = INF


## How high this character's eyes are when it stands, in the avatar's space.
func eye_height() -> float:
	_collect()
	return float(_parts.get("eye", 1.5))


func _process(delta: float) -> void:
	if _rig == null:
		return
	_sat = move_toward(_sat, 1.0 if sitting else 0.0, delta * SEAT_EASE)
	_age += delta
	if sitting and _age >= PATIENCE:
		_rest_on_seat()
	if _frame == null:
		return
	var here := _age < PATIENCE
	_weight = 1.0 if here and exact else move_toward(_weight, 1.0 if here else 0.0, delta * EASE_IN)
	if _weight <= 0.0:
		_put_back()
		_frame = null
		_shown = null
		return
	_collect()
	_blend(1.0 if exact else clampf(delta * FOLLOW, 0.0, 1.0))
	_apply(smoothstep(0.0, 1.0, _weight), delta)


## Nobody moves them: they sit still, and breathe and blink as ever.
func _rest_on_seat() -> void:
	var calm := BodyFrame.new()
	calm.points[BodyFrame.HEAD] = Vector3(0, 1, -NECK.z + NECK_AT_REST.z)
	if _shown == null:
		_shown = calm
	_frame = calm
	_age = 0.0


func _blend(t: float) -> void:
	_shown.flags = _frame.flags
	for i in BodyFrame.POINTS:
		_shown.points[i] = _shown.points[i].lerp(_frame.points[i], t)
	for i in BodyFrame.TURNS:
		_shown.turns[i] = _shown.turns[i].slerp(_frame.turns[i], t)
	for i in BodyFrame.FINGERS:
		_shown.curls[i] = lerpf(_shown.curls[i], _frame.curls[i], t)


# =============================================================================
# Reading the pieces
# =============================================================================

func _collect() -> void:
	if not _parts.is_empty():
		return
	_split.clear()
	_fingers.clear()
	_feet.clear()
	var body := _rig.rig_ref("body")
	var neck := _rig.rig_ref("neck_top")
	if body == null or neck == null:
		return
	var limbs: Array[Dictionary] = []
	for suffix: String in ["L", "R"]:
		limbs.append(_find_arm(body, suffix))
	for suffix: String in ["L", "R"]:
		limbs.append(_find_leg(body, suffix))
	var eyes := 0.0
	var head := _rig.rig_ref("head")
	var eye := _rig.rig_ref("eye_l")
	var up := Transform3D.IDENTITY
	var node := eye if eye != null else head
	while node != null and node != _rig:
		up = node.transform * up
		node = node.get_parent() as Node3D
	eyes = maxf(up.origin.y, 0.4)
	_parts = {"body": body, "neck": neck, "neck_at": neck.position, "limbs": limbs, "eye": eyes, "rest": {}}
	for child in body.get_children():
		if child is Node3D:
			_parts.rest[child] = (child as Node3D).transform


func _ends(piece: MeshInstance3D) -> Array[Vector3]:
	var half := (piece.mesh as CylinderMesh).height * 0.5
	return [piece.transform * Vector3(0, half, 0), piece.transform * Vector3(0, -half, 0)]


func _named(body: Node3D, names: Array[String], suffix: String) -> Array[Node3D]:
	var out: Array[Node3D] = []
	for piece in names:
		var node := body.get_node_or_null(piece + suffix) as Node3D
		if node != null:
			out.append(node)
	return out


func _find_arm(body: Node3D, suffix: String) -> Dictionary:
	var upper := body.get_node_or_null("Arm" + suffix) as MeshInstance3D
	var lower := body.get_node_or_null("Forearm" + suffix) as MeshInstance3D
	var hand := body.get_node_or_null("Hand" + suffix) as MeshInstance3D
	if upper == null or lower == null or hand == null:
		return {}
	var a := _ends(upper)
	var b := _ends(lower)
	_fingers.append(_make_fingers(body, hand, suffix))
	return {"a": a[0], "b": b[0], "c": b[1], "size": (hand.mesh as SphereMesh).radius,
			"upper": _named(body, ["Shoulder", "Arm"], suffix),
			"lower": _named(body, ["Elbow", "Forearm", "SockArm"], suffix),
			"end": _named(body, ["Hand"], suffix), "thumb": _named(body, ["Thumb"], suffix)}


func _find_leg(body: Node3D, suffix: String) -> Dictionary:
	var thigh := body.get_node_or_null("Thigh" + suffix) as MeshInstance3D
	if thigh != null:
		var a := _ends(thigh)
		var b := _ends(body.get_node("Shin" + suffix) as MeshInstance3D)
		return {"a": a[0], "b": a[1], "c": b[1], "upper": _named(body, ["Hip", "Thigh"], suffix),
				"lower": _named(body, ["Knee", "Shin"], suffix),
				"end": _named(body, ["Hock", "Ankle", "Paw", "SockLeg"], suffix)}
	var leg := body.get_node_or_null("Leg" + suffix) as MeshInstance3D
	if leg == null:
		return {}
	# One tube without a knee. Two that look the same take its place while it moves.
	var ends := _ends(leg)
	var knee := ends[0].lerp(ends[1], 0.5)
	var mesh := leg.mesh as CylinderMesh
	var middle := (mesh.top_radius + mesh.bottom_radius) * 0.5
	var upper := _tube(body, "MovingThigh" + suffix, ends[0], knee, mesh.top_radius, middle, leg)
	var lower := _tube(body, "MovingShin" + suffix, knee, ends[1], middle, mesh.bottom_radius, leg)
	var joint := MeshInstance3D.new()
	joint.name = "MovingKnee" + suffix
	joint.mesh = CharacterAssembler.sphere(middle)
	joint.material_override = leg.material_override
	joint.position = knee
	joint.visible = false
	body.add_child(joint)
	_split.append_array([upper, lower, joint])
	return {"a": ends[0], "b": knee, "c": ends[1], "whole": leg, "upper": [upper] as Array[Node3D],
			"lower": ([joint, lower] as Array[Node3D]) + _named(body, ["SockLeg"], suffix),
			"end": _named(body, ["Foot", "Hoof", "Fetlock"], suffix)}


func _tube(body: Node3D, tube_name: String, a: Vector3, b: Vector3, ra: float, rb: float,
		like: MeshInstance3D) -> MeshInstance3D:
	var mesh := (like.mesh as CylinderMesh).duplicate() as CylinderMesh
	mesh.top_radius = ra
	mesh.bottom_radius = rb
	mesh.height = a.distance_to(b)
	var node := MeshInstance3D.new()
	node.name = tube_name
	node.mesh = mesh
	node.material_override = like.material_override
	node.position = (a + b) * 0.5
	node.quaternion = Quaternion(Vector3.UP, (a - b).normalized())
	node.visible = false
	body.add_child(node)
	return node


## Two pieces per finger, drawn in one go. Only seen while hands are tracked.
func _make_fingers(body: Node3D, hand: MeshInstance3D, suffix: String) -> MultiMeshInstance3D:
	var many := MultiMesh.new()
	many.transform_format = MultiMesh.TRANSFORM_3D
	many.mesh = CharacterAssembler.sphere((hand.mesh as SphereMesh).radius)
	many.instance_count = BodyFrame.FINGERS
	var node := MultiMeshInstance3D.new()
	node.name = "Fingers" + suffix
	node.multimesh = many
	node.material_override = hand.material_override
	node.visible = false
	body.add_child(node)
	return node


# =============================================================================
# Moving them
# =============================================================================

func _apply(w: float, delta: float) -> void:
	if _parts.is_empty():
		return
	var body: Node3D = _parts.body
	var neck: Node3D = _parts.neck
	var tall: float = _parts.eye
	# Breathing stays; hopping would take the head off the wearer's shoulders.
	_rig.transform = _rig.transform.interpolate_with(Transform3D.IDENTITY, w)
	var rig := _rig.rig_ref("rig").transform

	var torso := Quaternion.IDENTITY.slerp(_shown.turns[BodyFrame.TURN_TORSO], w)
	var head := Quaternion.IDENTITY.slerp(_shown.turns[BodyFrame.TURN_HEAD], w)
	var moved := (_shown.points[BodyFrame.HEAD] + _shown.turns[BodyFrame.TURN_HEAD] * NECK - NECK_AT_REST) * tall * w
	var seat := smoothstep(0.0, 1.0, _sat)
	if seat > 0.0 and not (_parts.limbs[2] as Dictionary).is_empty():
		# Whoever moves them may sit or stand; up and down it changes little here.
		moved.y *= 1.0 - 0.7 * seat
		moved.y -= maxf(0.0, (_rig.rig_ref("rig").transform * (_parts.limbs[2].a as Vector3)).y - SEAT_HIPS) * seat
		moved.z += SEAT_AHEAD * seat
	var neck_at: Vector3 = _parts.neck_at
	var origin := neck_at + rig.basis.inverse() * moved - torso * neck_at
	# Nobody sinks into the floor, however far down the wearer goes.
	var hips := origin + torso * Vector3(0, 0.55, 0)
	origin.y += maxf(0.0, 0.2 - hips.y)
	var shape := Basis(torso)
	if (_parts.limbs[2] as Dictionary).is_empty():
		# Nothing to bend: a slime stays on the floor and gets flatter.
		origin.y = 0.0
		shape = shape.scaled(Vector3(1, clampf(1.0 + rig.basis.inverse().y.y * moved.y / neck_at.y, 0.45, 1.15), 1))
	body.transform = Transform3D(shape, origin)
	neck.quaternion = torso.inverse() * head
	neck.visible = _wanted_head

	var into := (rig * body.transform).affine_inverse()
	var aim := torso.inverse()
	for side in 2:
		_move_arm(side, w, tall, into, aim)
		_move_leg(side, w, tall, into, aim, delta)
	_carry(w)


func _move_arm(side: int, w: float, tall: float, into: Transform3D, aim: Quaternion) -> void:
	var limb: Dictionary = _parts.limbs[side]
	if limb.is_empty():
		return
	var fingers := _fingers[side]
	if not _shown.has(BodyFrame.HAND_L << side):
		_restore(limb)
		fingers.visible = false
		return
	var out := 1.0 if side == 0 else -1.0
	var wrist: Vector3 = into * (_shown.points[BodyFrame.WRIST_L + side] * tall)
	wrist = _outside_head(wrist)
	wrist = (limb.c as Vector3).lerp(wrist, w)
	var pole := Vector3(out * 0.55, -0.75, -0.45)
	if _shown.has(BodyFrame.TORSO):
		var elbow: Vector3 = into * (_shown.points[BodyFrame.ELBOW_L + side] * tall)
		var real := into * (_shown.points[BodyFrame.WRIST_L + side] * tall)
		var bent := elbow - ((limb.a as Vector3) + real) * 0.5
		pole = pole.lerp(bent.normalized(), clampf(bent.length() / 0.08, 0.0, 1.0))
	var rest_turn := _bone((limb.c as Vector3) - (limb.b as Vector3), Vector3.BACK)
	var turn := Basis(Quaternion(rest_turn).slerp(aim * _shown.turns[BodyFrame.TURN_HAND_L + side], w))
	var at := _bend(limb, wrist, pole, turn * rest_turn.inverse())
	# Fingers instead of the mitten's thumb.
	for thumb: Node3D in limb.thumb:
		thumb.visible = false
	fingers.visible = true
	_pose_fingers(fingers.multimesh, side, float(limb.size))
	fingers.transform = Transform3D(turn, at)


## A big head is where the wearer's own face is not: a hand at the face stays on it.
func _outside_head(point: Vector3) -> Vector3:
	if first_person:
		return point
	var head := _rig.rig_ref("head")
	var neck: Node3D = _parts.neck
	var middle := neck.transform * (head.transform * Vector3(0, 0.09, 0))
	var size := 0.19 * head.transform.basis.get_scale().y
	var away := point - middle
	if away.length() >= size:
		return point
	return middle + (away.normalized() if away.length() > 0.01 else Vector3.BACK) * size


## Curled towards the palm. In a hand's own space y runs along the fingers and z
## to the thumb, so the palm is on -x of a right hand and +x of a left one.
func _pose_fingers(many: MultiMesh, side: int, size: float) -> void:
	var palm := 1.0 if side == 0 else -1.0
	for finger in range(1, 5):
		var from := Vector3(0, size * 1.45, size * (0.66 - 0.44 * (finger - 1)))
		var bend := _shown.curls[side * 5 + finger] * 1.45
		var length := size * (1.0 if finger < 4 else 0.8)
		for part in 2:
			var way := Vector3.UP.rotated(Vector3(0, 0, -palm), bend if part == 0 else bend * 2.1)
			many.set_instance_transform(finger * 2 + part, Transform3D(
					_bone(way, Vector3.BACK) * Basis.from_scale(Vector3(
					FINGER_THICK - 0.03 * part, length * 0.62 / size, FINGER_THICK - 0.03 * part)),
					from + way * length * 0.45))
			from += way * length * 0.85
	var thumb := thumb_joints(_shown.curls[side * 5])
	for part in 2:
		var a := thumb[part] * Vector3(palm, 1, 1) * size
		var b := thumb[part + 1] * Vector3(palm, 1, 1) * size
		many.set_instance_transform(part, Transform3D(
				_bone(b - a, Vector3.RIGHT) * Basis.from_scale(Vector3(
				THUMB_THICK, a.distance_to(b) * 0.72 / size, THUMB_THICK)), (a + b) * 0.5))


## Where a thumb's joints are, in hand sizes: x out of the palm, y along the
## fingers, z to the index finger's side. A thumb at rest lies in front of the
## palm. Drawn flat beside it, a hand looks the same from both sides and people
## take its back for its palm. Measured on real hands.
static func thumb_joints(curl: float) -> Array[Vector3]:
	var out: Array[Vector3] = []
	for i in 3:
		out.append((THUMB_OUT[i] as Vector3).lerp(THUMB_AT_REST[i], clampf(curl / 0.35, 0.0, 1.0)).lerp(
				THUMB_IN[i], clampf((curl - 0.35) / 0.45, 0.0, 1.0)))
	return out


func _move_leg(side: int, w: float, tall: float, into: Transform3D, aim: Quaternion, delta: float) -> void:
	var limb: Dictionary = _parts.limbs[2 + side]
	if limb.is_empty():
		return
	if limb.has("whole"):
		(limb.whole as Node3D).visible = false
		for piece in _split:
			piece.visible = true
	# Where the foot stands when nobody moves it, in the avatar's space.
	var rest: Vector3 = _rig.rig_ref("rig").transform * (limb.c as Vector3)
	var ankle: Vector3
	var turn: Quaternion
	var pole := Vector3(0.0, 0.0, 1.0)
	if _shown.has(BodyFrame.LEGS):
		ankle = _shown.points[BodyFrame.ANKLE_L + side] * tall
		# Ankles are about this high in a person who stands.
		ankle.y = maxf(rest.y, rest.y + ankle.y - 0.052 * tall)
		turn = _shown.turns[BodyFrame.TURN_FOOT_L + side]
		var knee := into * (_shown.points[BodyFrame.KNEE_L + side] * tall)
		var bent := knee - ((limb.a as Vector3) + into * ankle) * 0.5
		pole = pole.lerp(bent.normalized(), clampf(bent.length() / 0.08, 0.0, 1.0))
	else:
		var foot := _walk(side, rest, delta)
		ankle = foot.origin
		turn = foot.basis.get_rotation_quaternion()
	var seat := smoothstep(0.0, 1.0, _sat)
	if seat > 0.0:
		var hip := into.affine_inverse() * (limb.a as Vector3)
		var upper := (limb.a as Vector3).distance_to(limb.b)
		var lower := (limb.b as Vector3).distance_to(limb.c)
		var hanging := Vector3(hip.x * 1.1, maxf(rest.y, hip.y - lower * 0.96), hip.z + upper * 0.96)
		ankle = ankle.lerp(hanging, seat)
		turn = turn.slerp(Quaternion.IDENTITY, seat)
		pole = pole.lerp(Vector3(0, 0.7, 1), seat)
	var goal := (limb.c as Vector3).lerp(into * ankle, w)
	_bend(limb, goal, pole, Basis(Quaternion.IDENTITY.slerp(aim * turn, w)))


## Feet nobody can see stay where they are until the body has moved on, then take
## a step, one at a time.
func _walk(side: int, rest: Vector3, delta: float) -> Transform3D:
	var here := _avatar.global_transform.orthonormalized()
	var under := _shown.points[BodyFrame.HEAD] * float(_parts.eye)
	var home := here * Transform3D(Basis.IDENTITY, rest + Vector3(under.x, 0, under.z - 0.065 * float(_parts.eye)))
	if _feet.size() < 2:
		_feet.append({"from": home, "to": home, "t": 1.0})
	if _feet.size() <= side:
		return here.affine_inverse() * home
	var foot := _feet[side]
	var other: Dictionary = _feet[1 - side] if _feet.size() == 2 else {"t": 1.0}
	var gap: Vector3 = home.origin - (foot.to as Transform3D).origin
	if foot.t >= 1.0 and other.t >= 0.6:
		var turned := (foot.to as Transform3D).basis.z.angle_to(home.basis.z)
		if gap.length() > STEP_LENGTH or turned > STEP_TURN:
			foot.from = foot.to
			# A little past home, so that walking does not trail behind.
			foot.to = home.translated(Vector3(gap.x, 0, gap.z).limit_length(0.12))
			foot.t = 0.0
	elif gap.length() > 1.5:
		foot.from = home
		foot.to = home
		foot.t = 1.0
	foot.t = minf(1.0, float(foot.t) + delta / STEP_TIME)
	var now: Transform3D = (foot.from as Transform3D).interpolate_with(foot.to, smoothstep(0.0, 1.0, foot.t))
	now.origin.y += sin(float(foot.t) * PI) * 0.07
	return here.affine_inverse() * now


## Bends a limb so that its end is at `goal`, and says where the end got to. The
## bones keep their length unless `goal` is out of reach.
func _bend(limb: Dictionary, goal: Vector3, pole: Vector3, end_turn: Basis) -> Vector3:
	var a: Vector3 = limb.a
	var upper := a.distance_to(limb.b)
	var lower := (limb.b as Vector3).distance_to(limb.c)
	var way := goal - a
	var far := maxf(way.length(), 0.02)
	way = way / far if far > 0.02 else Vector3.DOWN
	var stretch := clampf(far / ((upper + lower) * 0.999), 1.0, MOST_STRETCH)
	upper *= stretch
	lower *= stretch
	far = clampf(far, absf(upper - lower) + 0.005, (upper + lower) * 0.999)
	var side := pole - way * pole.dot(way)
	if side.length_squared() < 1e-6:
		side = way.cross(Vector3.RIGHT if absf(way.x) < 0.9 else Vector3.UP)
	side = side.normalized()
	var along := (upper * upper - lower * lower + far * far) / (2.0 * far)
	var b := a + way * along + side * sqrt(maxf(upper * upper - along * along, 0.0))
	var c := a + way * far
	_lay(limb.upper, limb.a, limb.b, a, b, side)
	_lay(limb.lower, limb.b, limb.c, b, c, side)
	for piece: Node3D in limb.end:
		var rest := _rest(piece)
		piece.transform = Transform3D(end_turn * rest.basis, c + end_turn * (rest.origin - (limb.c as Vector3)))
	return c


## Carries the pieces that lie along a0-b0 to a1-b1.
func _lay(pieces: Array[Node3D], a0: Vector3, b0: Vector3, a1: Vector3, b1: Vector3, side: Vector3) -> void:
	var before := _bone(b0 - a0, Vector3.BACK)
	var after := _bone(b1 - a1, side)
	var turn := after * Basis.from_scale(Vector3(1, a1.distance_to(b1) / a0.distance_to(b0), 1)) * before.inverse()
	for piece in pieces:
		var rest := _rest(piece)
		piece.transform = Transform3D(turn * rest.basis, a1 + turn * (rest.origin - a0))


static func _bone(along: Vector3, side: Vector3) -> Basis:
	var y := along.normalized()
	var z := side - y * side.dot(y)
	if z.length_squared() < 1e-6:
		z = y.cross(Vector3.RIGHT if absf(y.x) < 0.9 else Vector3.UP)
	z = z.normalized()
	return Basis(y.cross(z), y, z)


func _rest(piece: Node3D) -> Transform3D:
	if not _parts.rest.has(piece):
		_parts.rest[piece] = piece.transform
	return _parts.rest[piece]


func _restore(limb: Dictionary) -> void:
	for group: String in ["upper", "lower", "end", "thumb"]:
		for piece: Node3D in limb.get(group, []):
			piece.transform = _rest(piece)
			if group == "thumb":
				piece.visible = true


## What it carries goes to where its hands are: between them, or in the right one.
func _carry(w: float) -> void:
	var held := _life.get_node_or_null("Held") as Node3D
	if held == null:
		return
	var left: Dictionary = _parts.limbs[0]
	var right: Dictionary = _parts.limbs[1]
	var both := BodyFrame.HAND_L | BodyFrame.HAND_R
	if left.is_empty() or right.is_empty() or _shown.flags & both == 0:
		return
	var up := _rig.rig_ref("rig").transform * (_parts.body as Node3D).transform
	var l: Vector3 = up * (left.end[0] as Node3D).position
	var r: Vector3 = up * (right.end[0] as Node3D).position
	var hand := r if _shown.has(BodyFrame.HAND_R) else l
	var together := 1.0 - smoothstep(0.3, 0.5, l.distance_to(r)) if _shown.flags & both == both else 0.0
	var at := hand.lerp((l + r) * 0.5, together) + (up.basis * Vector3(0, 0.03, 0.09))
	held.position = held.position.lerp(at, w)


func _put_back() -> void:
	if _parts.is_empty():
		return
	var body: Node3D = _parts.body
	body.transform = Transform3D.IDENTITY
	(_parts.neck as Node3D).visible = true
	for limb: Dictionary in _parts.limbs:
		_restore(limb)
		if limb.has("whole"):
			(limb.whole as Node3D).visible = true
	for piece in _split:
		piece.visible = false
	for fingers in _fingers:
		fingers.visible = false
	_feet.clear()
