extends "res://tests/test_case.gd"

# A person in VR is their character: what the headset sees of them has to arrive
# in the character's head, hands and feet, for the wearer and for everybody else.

const BodyFrame := preload("res://scripts/body_frame.gd")
const Person := preload("res://tests/fake_person.gd")
const BodyRig := preload("res://scripts/body_rig.gd")
const RoomAvatar := preload("res://scripts/room_avatar.gd")
const XrBody := preload("res://scripts/xr_body.gd")

const ME := "@me:test"
const FRIEND := "@friend:test"


func suite_name() -> String:
	return "VR body (head, hands, feet)"


func plan() -> int:
	return 76


class FakeBridge extends Node:
	var bodies: Array[PackedByteArray] = []
	var poses: Array = []

	func emit_vr_state(_active: bool) -> void:
		pass

	func emit_local_pose(x: float, z: float, yaw: float, seat: int) -> void:
		poses.append([x, z, yaw, seat])

	func emit_local_body(bytes: PackedByteArray) -> void:
		bodies.append(bytes)


func run() -> void:
	_frames_survive_the_wire()
	_forged_frames_do_no_harm()
	_reads_a_person()
	_reads_what_is_left()
	_height_settles()
	_thumbs()
	_mouths_are_cheap()
	await _limbs_follow_and_stay_whole()
	await _feet_step()
	await _stands_normally_again()
	await _other_people()
	await _wearer_in_the_room()


func _frames_survive_the_wire() -> void:
	var person := _waving()
	var frame: BodyFrame = person.frame()
	var bytes := frame.encode()
	eq(bytes.size(), 89, "a frame is 89 bytes, which matrix-ui counts on")
	var back: BodyFrame = BodyFrame.decode(bytes)
	eq(back.flags, 15, "both hands, the torso and the legs were seen")
	var off := 0.0
	for i in BodyFrame.POINTS:
		off = maxf(off, back.points[i].distance_to(frame.points[i]))
	ok(off < 0.0003, "points arrive to the millimetre")
	var turned := 0.0
	for i in BodyFrame.TURNS:
		turned = maxf(turned, back.turns[i].angle_to(frame.turns[i]))
	ok(turned < 0.03, "and rotations to within two degrees")
	almost(back.curls[9], frame.curls[9], "fingers too", 0.005)


func _forged_frames_do_no_harm() -> void:
	ok(BodyFrame.decode(PackedByteArray()) == null, "nothing is no frame")
	var long := PackedByteArray()
	long.resize(90)
	ok(BodyFrame.decode(long) == null, "nor is one byte too many")
	var sane := true
	for fill in [0, 1, 127, 128, 200, 255]:
		var bytes := PackedByteArray()
		bytes.resize(89)
		bytes.fill(fill)
		var frame: BodyFrame = BodyFrame.decode(bytes)
		for p in frame.points:
			sane = sane and p.is_finite() and absf(p.x) <= 2.5 and absf(p.y) <= 2.5 and absf(p.z) <= 2.5
		for q in frame.turns:
			sane = sane and q.is_finite() and q.is_normalized()
	ok(sane, "whatever the bytes, points are within reach and rotations are rotations")
	var broken := BodyFrame.new()
	broken.points[0] = Vector3(NAN, INF, -INF)
	broken.turns[0] = Quaternion(NAN, 0, 0, 1)
	ok((BodyFrame.decode(broken.encode()) as BodyFrame).points[0].is_finite(), "a broken reading is not passed on")


func _reads_a_person() -> void:
	var person := _waving()
	var frame: BodyFrame = person.frame()
	almost(frame.points[BodyFrame.HEAD].y, 1.0, "the eyes are one unit up")
	ok(frame.points[BodyFrame.WRIST_L].x > 0.05, "the left hand is on the character's left (+x)")
	ok(frame.points[BodyFrame.WRIST_R].x < -0.05, "the right one on its right")
	ok(frame.points[BodyFrame.WRIST_R].y > frame.points[BodyFrame.WRIST_L].y + 0.3, "the waving hand is the higher one")
	ok(frame.points[BodyFrame.HEAD].z > 0.0, "forward is +z")
	ok((frame.turns[BodyFrame.TURN_HAND_R] * Vector3.UP).y > 0.9, "its fingers point up")
	ok(frame.curls[1] < 0.35 and frame.curls[6] > 0.6, "one hand is open, the other a fist")

	# Turning round on the spot, or standing elsewhere, is the pose's business.
	var spin := Transform3D(Basis(Vector3.UP, 2.1), Vector3(0.7, 0, -0.4))
	person.head = spin * person.head
	for side in 2:
		for i in person.hands[side].size():
			person.hands[side][i] = spin * person.hands[side][i]
	for i in person.body.size():
		var p := spin * Vector3(person.body[i].x, person.body[i].y, person.body[i].z)
		person.body[i] = Vector4(p.x, p.y, p.z, 1.0)
	var spun: BodyFrame = person.frame()
	var off := 0.0
	for i in BodyFrame.POINTS:
		off = maxf(off, spun.points[i].distance_to(frame.points[i]))
	ok(off < 0.001, "the same person facing another way sends the same frame")


func _reads_what_is_left() -> void:
	var person := Person.new()
	person.pose(true, false)
	var frame: BodyFrame = person.frame()
	eq(frame.flags, BodyFrame.HAND_L | BodyFrame.HAND_R, "without body tracking there are still hands")
	person.pose(false, true)
	frame = person.frame()
	eq(frame.flags, 15, "hands out of sight are where the body tracking puts them")
	person.arms = [[Vector3(-1, 0.2, 0), Vector3(-0.1, 1, 0)], [Vector3(1, 0.2, 0), Vector3(0.1, 1, 0)]]
	person.thumbs = [Vector3(1, 0, 0), Vector3(-1, 0, 0)]
	person.pose()
	var tracked: BodyFrame = person.frame()
	person.pose(false, true)
	frame = person.frame()
	for side in 2:
		var slot := BodyFrame.TURN_HAND_L + side
		ok(frame.turns[slot].angle_to(tracked.turns[slot]) < 0.2, "with the palm turned the right way, side %d" % side)
	person = Person.new()
	person.pose()
	var real := (person.frame() as BodyFrame).points[BodyFrame.WRIST_L]
	for i in person.hands[0].size():
		person.hands[0][i] += Vector3(0.1, 0.5, -0.2)
	ok((person.frame() as BodyFrame).points[BodyFrame.WRIST_L].distance_to(real) < 0.01,
			"a hand frozen where it was last seen does not hold the arm there")
	person.pose(false, false)
	eq((person.frame() as BodyFrame).flags, 0, "with neither, only the head moves")
	person.grips[1] = Transform3D(Basis.IDENTITY, Vector3(0.3, 1.1, -0.4))
	frame = person.frame()
	eq(frame.flags, BodyFrame.HAND_R, "a controller is a hand")
	ok(frame.curls[6] > 0.5, "that holds something")
	var down := Person.new()
	down.head.basis = Basis.from_euler(Vector3(-PI * 0.5, 0.9, 0), EULER_ORDER_YXZ)
	var reader := XrBody.new()
	reader.build(0.014, down.head, down.hands, down.grips, down.body)
	almost(absf(angle_difference(reader.standing.z, 0.9 + PI)), 0.0, "looking at the floor does not turn anybody round", 0.02)
	reader.free()


func _height_settles() -> void:
	var person := Person.new()
	var reader := XrBody.new()
	person.head.origin.y = 1.1
	reader.build(0.014, person.head, person.hands, person.grips, person.body)
	almost(reader.eye_height, 1.45, "who starts in a chair is not taken for a small child")
	person.head.origin.y = 1.7
	reader.build(0.3, person.head, person.hands, person.grips, person.body)
	ok(reader.eye_height < 1.52, "a jump does not make them taller")
	for i in 20:
		reader.build(0.1, person.head, person.hands, person.grips, person.body)
	almost(reader.eye_height, 1.7, "standing up does", 0.001)
	reader.free()


func _thumbs() -> void:
	for curl: float in [0.35, 0.8]:
		var tip := BodyRig.thumb_joints(curl)[2]
		ok(tip.x > 0.7 and tip.z < 1.0, "a thumb bent %.2f lies before the palm, not flat beside it" % curl)


func _mouths_are_cheap() -> void:
	var avatar := RoomAvatar.new()
	(Engine.get_main_loop() as SceneTree).root.add_child(avatar)
	avatar.assemble({"schemaVersion": 1, "head": {"family": "canid"}, "body": {"archetype": "canid"}})
	avatar.set_openness(1.0)
	var steps := 0
	var last := avatar.rig.openness
	for i in 72:
		avatar._process(1.0 / 72.0)
		steps += 1 if avatar.rig.openness != last else 0
		last = avatar.rig.openness
	ok(last == 1.0 and steps < 12, "a mouth opens fully in few steps (%d)" % steps)
	avatar.wear(true)
	avatar.set_openness(0.0)
	for i in 72:
		avatar._process(1.0 / 72.0)
	eq(avatar.rig.openness, 1.0, "and the wearer's own, which nobody sees, is left alone")
	avatar.free()


## Every kind of character, in poses that bend everything.
func _limbs_follow_and_stay_whole() -> void:
	var stage := Node3D.new()
	tree.root.add_child(stage)
	var worst_gap := 0.0
	var worst_reach := 0.0
	var finite_all := true
	var armed := 0
	var culprit := ""
	for family: String in Char3DConfig.FAMILIES:
		var avatar := _avatar(stage, family)
		for person: Person in [_waving(), _crouching(), _reaching()]:
			var frame: BodyFrame = person.frame()
			avatar.body.exact = true
			avatar.follow_body(frame)
			avatar.body._process(0.014)
			var body := avatar.rig.rig_ref("body")
			for piece in body.get_children():
				finite_all = finite_all and (piece as Node3D).transform.is_finite()
			for suffix: String in ["L", "R"]:
				if not body.has_node("Arm" + suffix):
					continue
				armed += 1
				var gap := maxf(_apart(body, "Arm" + suffix, "Forearm" + suffix),
						(_end(body.get_node("Forearm" + suffix), -1.0)).distance_to(
						(body.get_node("Hand" + suffix) as Node3D).position) - 0.075)
				var legs := ["Thigh", "Shin"] if body.has_node("Thigh" + suffix) else ["MovingThigh", "MovingShin"]
				gap = maxf(gap, _apart(body, legs[0] + suffix, legs[1] + suffix))
				if gap > worst_gap:
					worst_gap = gap
					culprit = family
				var slot := BodyFrame.WRIST_L if suffix == "L" else BodyFrame.WRIST_R
				var goal: Vector3 = frame.points[slot] * avatar.body.eye_height()
				var up := avatar.rig.rig_ref("rig").transform * body.transform
				var got := up * _end(body.get_node("Forearm" + suffix), -1.0)
				var head := avatar.rig.rig_ref("head")
				if goal.distance_to(up * (avatar.rig.rig_ref("neck_top").transform * (head.transform * Vector3(0, 0.09, 0)))) > 0.45:
					worst_reach = maxf(worst_reach, got.distance_to(goal))
		avatar.free()
	eq(armed, (Char3DConfig.FAMILIES.size() - 1) * 6, "every character but the slime has arms")
	ok(finite_all, "no piece is lost")
	ok(worst_gap < 0.004, "elbows, wrists and knees hold together (%.4f, %s)" % [worst_gap, culprit])
	ok(worst_reach < 0.03, "hands are where the person's are (%.4f)" % worst_reach)

	var fox := _avatar(stage, "canid")
	var person := Person.new()
	person.head.basis = Basis(Vector3.UP, 0.6)
	person.feet[1] = Vector3(0, 0.3, -0.4)
	person.pose()
	fox.body.exact = true
	fox.follow_body(person.frame())
	fox.body._process(0.014)
	var body := fox.rig.rig_ref("body")
	ok((fox.rig.rig_ref("neck_top").global_transform.basis * Vector3.BACK).x > 0.4, "the head looks to its left")
	ok((body.get_node("PawR") as Node3D).position.y > (body.get_node("PawL") as Node3D).position.y + 0.15, "the right foot is up")
	ok((body.get_node("PawR") as Node3D).position.z > (body.get_node("PawL") as Node3D).position.z + 0.15, "and in front")
	var fingers := (body.get_node("FingersL") as MultiMeshInstance3D)
	ok(fingers.visible and not (body.get_node("ThumbL") as Node3D).visible, "real fingers take the mitten's place")
	fox.free()

	var slime := _avatar(stage, "slime")
	slime.body.exact = true
	slime.follow_body(_crouching().frame())
	slime.body._process(0.014)
	var blob := slime.rig.rig_ref("body")
	ok(blob.scale.y < 0.9 and is_zero_approx(blob.position.y), "a slime crouches by getting flatter")
	stage.free()
	await tree.process_frame


## Legs the headset cannot see walk when the person does.
func _feet_step() -> void:
	var stage := Node3D.new()
	tree.root.add_child(stage)
	var avatar := _avatar(stage, "humanoid")
	var person := Person.new()
	person.pose(true, false)
	avatar.body.exact = true
	avatar.follow_body(person.frame())
	avatar.body._process(0.014)
	var body := avatar.rig.rig_ref("body")
	var foot := body.get_node("FootL") as Node3D
	var before := foot.global_position
	stage.position.z = 0.1
	avatar.follow_body(person.frame())
	avatar.body._process(0.014)
	ok(foot.global_position.distance_to(before) < 0.01, "a small shift leaves the feet where they are")
	var lifted := 0.0
	var both := false
	for i in 90:
		stage.position.z += 0.014
		avatar.follow_body(person.frame())
		avatar.body._process(0.014)
		var l := foot.global_position.y
		var r := (body.get_node("FootR") as Node3D).global_position.y
		lifted = maxf(lifted, l)
		both = both or (l > before.y + 0.045 and r > before.y + 0.045)
	ok(lifted > before.y + 0.04, "walking lifts the feet")
	not_ok(both, "one at a time")
	ok(absf(foot.global_position.z - stage.position.z) < 0.45, "and they keep up")
	stage.free()
	await tree.process_frame


func _stands_normally_again() -> void:
	var stage := Node3D.new()
	tree.root.add_child(stage)
	for family: String in ["humanoid", "canid", "robot", "slime", "equine"]:
		var avatar := _avatar(stage, family)
		avatar.life.rest()
		var body := avatar.rig.rig_ref("body")
		var before := {}
		for piece in body.get_children():
			before[piece] = [(piece as Node3D).transform, (piece as Node3D).visible]
		avatar.follow_body(_waving().frame())
		for i in 40:
			avatar.follow_body(_waving().frame())
			avatar.body._process(0.05)
		ok(avatar.body.active(), "%s moves with its person" % family)
		for i in 60:
			avatar.body._process(0.05)
		var same := body.transform.is_equal_approx(Transform3D.IDENTITY) and avatar.rig.rig_ref("neck_top").visible
		for piece: Node3D in before:
			same = same and piece.transform.is_equal_approx(before[piece][0]) and piece.visible == before[piece][1]
		ok(same and not avatar.body.active(), "%s stands as before when they take the headset off" % family)
	stage.free()
	await tree.process_frame


func _other_people() -> void:
	var room := make_room()
	var avatars: Node3D = room.get_node("Avatars")
	room.call("_enter_as", ME)
	avatars.call("ensure", FRIEND)
	var bytes := (_waving().frame() as BodyFrame).encode()
	room.call("_on_body", "@gone:test", bytes)
	not_ok(avatars.call("has_avatar", "@gone:test"), "a late frame does not bring back who has left")
	var headset := tree.root.get_node("XrBoot")
	headset.set("xr_active", true)
	room.call("_on_body", ME, bytes)
	headset.set("xr_active", false)
	not_ok(_character(avatars, ME).body.active(), "nothing else moves the body of somebody who wears a headset")
	room.call("_on_body", FRIEND, bytes.slice(1))
	not_ok(_character(avatars, FRIEND).body.active(), "half a frame is dropped")
	room.call("_on_body", FRIEND, bytes)
	ok(_character(avatars, FRIEND).body.active(), "a friend's frame moves the friend")
	free_room(room)


func _wearer_in_the_room() -> void:
	var room := make_room()
	var bridge := FakeBridge.new()
	room.add_child(bridge)
	room.set("_chat3d", bridge)
	room.set("mode", 1)
	var avatars: Node3D = room.get_node("Avatars")
	room.call("_enter_as", ME)
	avatars.call("upsert", ME, _config("canid"))
	var home: Vector3 = avatars.call("entry_point", ME)
	room.call("_on_xr_state", true)
	var me := _character(avatars, ME)
	# The headset's own floor has its middle somewhere else and faces elsewhere.
	var person := _waving()
	var away := Transform3D(Basis(Vector3.UP, 1.2), Vector3(1.5, 0, -0.8))
	_move(person, away)
	_wear(room, person)
	var rig: XROrigin3D = room.get_node("XRRig")
	var eyes := rig.transform * (person.head.origin * rig.world_scale)
	ok(Vector2(eyes.x - home.x, eyes.z - home.z).length() < 0.15, "VR begins at the player's own place")
	var look := rig.basis * -person.head.basis.z
	ok(look.dot(-home.normalized()) > 0.99, "looking at the table")
	almost(eyes.y, me.body.eye_height(), "as tall as their character", 0.01)
	ok((avatars.get_node("Avatar_" + ME.validate_node_name()) as Node3D).visible, "their body is there")
	not_ok(me.rig.rig_ref("neck_top").visible, "without the head they look out of")
	var hand := me.rig.rig_ref("body").get_node("ForearmR") as MeshInstance3D
	var wrist := hand.global_transform * Vector3(0, -(hand.mesh as CylinderMesh).height * 0.5, 0)
	var real := rig.global_transform * (person.hands[1][XRHandTracker.HAND_JOINT_WRIST] * rig.world_scale)
	ok(wrist.distance_to(real) < 0.03, "its hand is where theirs is (%.3f)" % wrist.distance_to(real))

	var view: Node3D = room.get_node("SelfView")
	ok(view.visible, "a small figure of them stands before them")
	room.call("_on_openness", ME, 0.8)
	view.call("_process", 0.014)
	var figure: RoomAvatar = view.call("figure")
	almost(figure.get_openness(), 0.8, "it speaks when they speak")
	ok(figure.rig.rig_ref("neck_top").visible and figure.body.active(), "it has a head and moves")
	ok(figure.global_transform.basis.determinant() < 0.0, "as in a mirror")

	eq(bridge.bodies.size(), 1, "their movements go out")
	eq(bridge.bodies[0].size(), 89, "as one frame")
	_wear(room, person, 0.01)
	eq(bridge.bodies.size(), 1, "not more than 20 times a second")
	_move(person, Transform3D(Basis.IDENTITY, Vector3(0.5, 0, 0)))
	_wear(room, person, 0.2)
	var local: Node3D = room.get_node("DesktopRig")
	almost(Vector2(local.get("pos").x - home.x, local.get("pos").z - home.z).length(), 0.5 * rig.world_scale,
			"who walks half a metre is half a metre further", 0.02)

	room.call("_on_xr_state", false)
	not_ok(view.visible, "the figure goes when VR ends")
	me.body._process(0.014)
	ok(me.rig.rig_ref("neck_top").visible or me.body.active(), "and the head comes back")
	free_room(room)
	await tree.process_frame


# ── helpers ──────────────────────────────────────────────────────────────────

func _wear(room: Node3D, person: Person, delta := 0.014) -> void:
	var reader: XrBody = room.get_node("XrBody")
	var frame: BodyFrame = reader.build(delta, person.head, person.hands, person.grips, person.body)
	room.call("move_wearer", frame, reader.standing, reader.eye_height, delta)
	_character(room.get_node("Avatars"), ME).body._process(delta)


func _move(person: Person, by: Transform3D) -> void:
	person.head = by * person.head
	for side in 2:
		person.hands[side] = by * person.hands[side]
	for i in person.body.size():
		var p := by * Vector3(person.body[i].x, person.body[i].y, person.body[i].z)
		person.body[i] = Vector4(p.x, p.y, p.z, 1.0)


func _character(avatars: Node3D, key: String) -> RoomAvatar:
	return avatars.get_node("Avatar_%s/Rig" % key.validate_node_name()) as RoomAvatar


func _config(family: String) -> Dictionary:
	return {"schemaVersion": 1, "head": {"family": family}, "body": {"archetype": family}}


func _avatar(stage: Node3D, family: String) -> RoomAvatar:
	var avatar := RoomAvatar.new()
	stage.add_child(avatar)
	avatar.assemble(_config(family))
	return avatar


func _end(piece: Node, way: float) -> Vector3:
	var tube := piece as MeshInstance3D
	return tube.transform * Vector3(0, way * (tube.mesh as CylinderMesh).height * 0.5, 0)


func _apart(body: Node3D, upper: String, lower: String) -> float:
	return _end(body.get_node(upper), -1.0).distance_to(_end(body.get_node(lower), 1.0))


func _waving() -> Person:
	var person := Person.new()
	person.arms[1] = [Vector3(0.8, 0.2, 0), Vector3(0.1, 1, -0.1)]
	person.thumbs[1] = Vector3(-1, 0, 0)
	person.curls = [0.0, 1.0]
	person.pose()
	return person


func _crouching() -> Person:
	var person := Person.new()
	person.down = 0.45
	person.arms = [[Vector3(-0.2, -0.4, -0.9), Vector3(0.1, 0.1, -1)], [Vector3(0.2, -0.4, -0.9), Vector3(-0.1, 0.1, -1)]]
	person.pose()
	return person


func _reaching() -> Person:
	var person := Person.new()
	person.arms = [[Vector3(-0.3, 1, -0.1), Vector3(0, 1, -0.1)], [Vector3(1, 0, 0), Vector3(1, 0, 0)]]
	person.feet = [Vector3(0, 0.3, -0.45), Vector3.ZERO]
	person.pose()
	return person
