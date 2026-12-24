extends RefCounted

# A person as the camera of their computer sees them. The page finds the joints
# in the picture and sends them here as plain numbers, no picture; this makes the
# same BodyFrame of them that a headset would.
#
# At the computer that moves the whole character. In VR the headset knows head and
# hands better, but has no camera on the legs: there it lends only those.
#
# 101 float32: the eyes' place (3), which way the face looks (x y z w), a point and
# whether it was seen for each of XrBody.JOINT_NAMES (4 each), then how far the ten
# fingers are bent, left thumb first, or -1. Metres over the floor; the camera is on +Z.

const BodyFrame := preload("res://scripts/body_frame.gd")
const XrBody := preload("res://scripts/xr_body.gd")

const FLOATS := 7 + XrBody.JOINTS * 4 + BodyFrame.FINGERS
## Without a new picture for this long the person is out of sight.
const PATIENCE := 0.7
## Nothing the camera sees is further from its middle than this.
const FAR := 6.0

var _reader := XrBody.new()
var _head := Transform3D()
var _joints: PackedVector4Array = []
var _curls: PackedFloat32Array = []
var _age := INF


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and is_instance_valid(_reader):
		_reader.free()


## Takes the page's numbers. Whatever is not a whole, sane set is dropped.
func take(bytes: PackedByteArray) -> bool:
	if bytes.size() != FLOATS * 4:
		return false
	var v := bytes.to_float32_array()
	for number in v:
		if not is_finite(number) or absf(number) > FAR:
			return false
	var turn := Quaternion(v[3], v[4], v[5], v[6])
	if turn.length_squared() < 0.5:
		return false
	# A headset looks down its own -Z, and XrBody reads heads that way.
	_head = Transform3D(Basis(turn.normalized()) * Basis(Vector3.UP, PI), Vector3(v[0], v[1], v[2]))
	_joints.resize(XrBody.JOINTS)
	for i in XrBody.JOINTS:
		_joints[i] = Vector4(v[7 + i * 4], v[8 + i * 4], v[9 + i * 4], v[10 + i * 4])
	_curls = v.slice(FLOATS - BodyFrame.FINGERS)
	if _age > PATIENCE:
		_reader.start()
	_age = 0.0
	return true


func seen() -> bool:
	return _age <= PATIENCE


func forget() -> void:
	_age = INF


## Call once a frame. The person now, or null when the camera has lost them.
## `turning`: relative to where their shoulders point, as headsets do, instead of
## to the camera.
func sample(delta: float, turning := false) -> BodyFrame:
	_age += delta
	if not seen():
		return null
	_reader.faces_front = not turning
	var frame: BodyFrame = _reader.build(delta, _head, [PackedVector3Array(), PackedVector3Array()],
			[Transform3D(), Transform3D()], _joints)
	for i in BodyFrame.FINGERS:
		if _curls[i] >= 0.0 and frame.has(BodyFrame.HAND_L if i < 5 else BodyFrame.HAND_R):
			frame.curls[i] = clampf(_curls[i], 0.0, 1.0)
	return frame


## Give somebody in VR the legs that the camera sees.
func lend_legs(frame: BodyFrame, delta: float) -> void:
	var mine := sample(delta, true)
	if mine == null or not mine.has(BodyFrame.LEGS):
		return
	frame.flags |= BodyFrame.LEGS
	for i: int in [BodyFrame.KNEE_L, BodyFrame.KNEE_R, BodyFrame.ANKLE_L, BodyFrame.ANKLE_R]:
		frame.points[i] = mine.points[i]
	for i: int in [BodyFrame.TURN_FOOT_L, BodyFrame.TURN_FOOT_R]:
		frame.turns[i] = mine.turns[i]
