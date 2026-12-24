extends RefCounted

# One moment of a person's body in VR: 89 bytes that say where the head, hands
# and feet are and which way they point. The chat page carries them unopened, so
# matrix-ui's BODY_FRAME_BYTES has to be the same number.
#
# Points are relative to where the person stands and faces (their `pose`): +Z is
# forward, y starts at the floor, and one unit is their own eye height. A tall
# person can so move a small character, and the other way round.
#
#   0       flags
#   1..54   9 points, 3 x int16 LE each, 1/8192 of a unit
#   55..78  6 rotations, x y z w as int8
#   79..88  how far each finger is bent, left hand then right, thumb first

const SIZE := 89
const POINT_SCALE := 8192.0
## Nobody reaches further than this from where they stand.
const REACH := 2.5

const HAND_L := 1
const HAND_R := 2
## The torso and elbows were seen, not guessed from the head.
const TORSO := 4
const LEGS := 8

enum {HEAD, ELBOW_L, ELBOW_R, WRIST_L, WRIST_R, KNEE_L, KNEE_R, ANKLE_L, ANKLE_R, POINTS}
enum {TURN_HEAD, TURN_TORSO, TURN_HAND_L, TURN_HAND_R, TURN_FOOT_L, TURN_FOOT_R, TURNS}
const FINGERS := 10

var flags := 0
var points: PackedVector3Array = []
var turns: Array[Quaternion] = []
var curls: PackedFloat32Array = []


func _init() -> void:
	points.resize(POINTS)
	points[HEAD] = Vector3(0, 1, 0)
	for i in TURNS:
		turns.append(Quaternion.IDENTITY)
	curls.resize(FINGERS)
	curls.fill(0.25)


func has(flag: int) -> bool:
	return flags & flag != 0


func encode() -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(SIZE)
	out[0] = flags & 15
	var at := 1
	for p in points:
		for axis in 3:
			var v := p[axis] if is_finite(p[axis]) else 0.0
			out.encode_s16(at, roundi(clampf(v, -REACH, REACH) * POINT_SCALE))
			at += 2
	for q in turns:
		for v: float in [q.x, q.y, q.z, q.w]:
			out.encode_s8(at, roundi(clampf(v, -1.0, 1.0) * 127.0) if is_finite(v) else 0)
			at += 1
	for v in curls:
		out[at] = roundi(clampf(v, 0.0, 1.0) * 255.0) if is_finite(v) else 0
		at += 1
	return out


## The frame in these bytes, or null. They come from other people: whatever is
## in them, the numbers that come out are finite and within reach.
static func decode(bytes: PackedByteArray) -> RefCounted:
	if bytes.size() != SIZE:
		return null
	var frame := new()
	frame.flags = bytes[0] & 15
	var at := 1
	for i in POINTS:
		var p := Vector3(bytes.decode_s16(at), bytes.decode_s16(at + 2), bytes.decode_s16(at + 4)) / POINT_SCALE
		frame.points[i] = p.clamp(Vector3.ONE * -REACH, Vector3.ONE * REACH)
		at += 6
	for i in TURNS:
		var q := Quaternion(bytes.decode_s8(at), bytes.decode_s8(at + 1), bytes.decode_s8(at + 2), bytes.decode_s8(at + 3))
		frame.turns[i] = q.normalized() if q.length_squared() > 1.0 else Quaternion.IDENTITY
		at += 4
	for i in FINGERS:
		frame.curls[i] = bytes[at] / 255.0
		at += 1
	return frame
