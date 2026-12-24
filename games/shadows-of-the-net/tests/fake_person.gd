extends RefCounted

# A made-up wearer, 1.70 m to the eyes, as a headset would report them. Metres,
# in the headset's own space: they look down -Z, their left is -X.

const XrBody := preload("res://scripts/xr_body.gd")

var head := Transform3D(Basis.IDENTITY, Vector3(0, 1.7, 0))
var hands: Array[PackedVector3Array] = [PackedVector3Array(), PackedVector3Array()]
var grips: Array[Transform3D] = [Transform3D(), Transform3D()]
var body := PackedVector4Array()
## Which way each arm goes: shoulder to elbow and elbow to wrist.
var arms := [[Vector3(-0.15, -1, 0), Vector3(-0.05, -1, -0.2)], [Vector3(0.15, -1, 0), Vector3(0.05, -1, -0.2)]]
var thumbs := [Vector3(0, 0, -1), Vector3(0, 0, -1)]
var curls := [0.2, 0.2]
## Where each foot is, from below its hip, and how far the person has gone down.
var feet := [Vector3.ZERO, Vector3.ZERO]
var down := 0.0


func pose(hand_tracking := true, body_tracking := true) -> void:
	head.origin.y = 1.7 - down
	var points: Array[Vector3] = []
	points.resize(XrBody.JOINTS)
	points[XrBody.HIPS] = Vector3(0, 0.98 - down, 0.10)
	points[XrBody.CHEST] = Vector3(0, 1.3 - down, 0.10)
	points[XrBody.NECK] = Vector3(0, 1.52 - down, 0.10)
	for side in 2:
		var out := -1.0 if side == 0 else 1.0
		var shoulder := Vector3(out * 0.18, 1.42 - down, 0.10)
		var elbow: Vector3 = shoulder + (arms[side][0] as Vector3).normalized() * 0.29
		var wrist: Vector3 = elbow + (arms[side][1] as Vector3).normalized() * 0.26
		points[XrBody.SHOULDER_L + side] = shoulder
		points[XrBody.ELBOW_L + side] = elbow
		points[XrBody.WRIST_L + side] = wrist
		var ankle: Vector3 = Vector3(out * 0.1, 0.09, 0.10) + feet[side]
		points[XrBody.ANKLE_L + side] = ankle
		points[XrBody.BALL_L + side] = ankle + Vector3(0, -0.08, -0.14)
		var y := (arms[side][1] as Vector3).normalized()
		var z: Vector3 = (thumbs[side] - y * y.dot(thumbs[side])).normalized()
		points[XrBody.MIDDLE_L + side] = wrist + y * 0.09
		points[XrBody.INDEX_L + side] = wrist + y * 0.09 + z * 0.02
		points[XrBody.LITTLE_L + side] = wrist + y * 0.075 - z * 0.04
		var hip := Vector3(out * 0.1, 0.94 - down, 0.10)
		var bent := sqrt(maxf(0.0, 0.43 * 0.43 - hip.distance_squared_to(ankle) * 0.25))
		points[XrBody.KNEE_L + side] = (hip + ankle) * 0.5 + Vector3(0, 0, -bent)
		hands[side] = _hand(side, wrist, (arms[side][1] as Vector3).normalized(), thumbs[side], curls[side]) \
				if hand_tracking else PackedVector3Array()
	body.clear()
	if body_tracking:
		for p in points:
			body.append(Vector4(p.x, p.y, p.z, 1.0))


func frame() -> RefCounted:
	return _read()


func _hand(side: int, wrist: Vector3, along: Vector3, thumb: Vector3, curl: float) -> PackedVector3Array:
	var y := along.normalized()
	var z := (thumb - y * thumb.dot(y)).normalized()
	var palm := (y.cross(z)) * (1.0 if side == 0 else -1.0)
	var out := PackedVector3Array()
	out.resize(XRHandTracker.HAND_JOINT_MAX)
	out[XRHandTracker.HAND_JOINT_WRIST] = wrist
	out[XRHandTracker.HAND_JOINT_PALM] = wrist + y * 0.06
	for finger in 5:
		var first := XRHandTracker.HAND_JOINT_THUMB_METACARPAL if finger == 0 \
				else XRHandTracker.HAND_JOINT_INDEX_FINGER_METACARPAL + (finger - 1) * 5
		var count := 4 if finger == 0 else 5
		var at := wrist + z * (0.03 - 0.018 * (finger - 1)) + y * 0.03
		var way := (y * 0.6 + z * 0.8).normalized() if finger == 0 else y
		for i in count:
			out[first + i] = at
			if i > 0:
				way = way.rotated(way.cross(palm).normalized(), curl * 1.2)
			at += way * (0.06 if i == 0 else 0.03)
	return out


func _read() -> RefCounted:
	var reader := XrBody.new()
	var out: RefCounted = reader.build(0.014, head, hands, grips, body)
	reader.free()
	return out
