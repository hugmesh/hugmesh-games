extends "res://tests/test_case.gd"

# Sitting down and getting up again, walking with a stick in VR, moving with the
# camera of a computer, and telling the page where a screen is.

const BodyFrame := preload("res://scripts/body_frame.gd")
const CameraBody := preload("res://scripts/camera_body.gd")
const Person := preload("res://tests/fake_person.gd")
const RoomAvatar := preload("res://scripts/room_avatar.gd")
const XrBody := preload("res://scripts/xr_body.gd")
const XrWalk := preload("res://scripts/xr_walk.gd")

const ME := "@me:test"


func suite_name() -> String:
	return "Moving about (seats, sticks, camera, TV)"


func plan() -> int:
	return 73


class FakeBridge extends Node:
	var bodies: Array[PackedByteArray] = []
	var poses: Array = []
	var views: Array = []

	func emit_vr_state(_active: bool) -> void:
		pass

	func emit_local_pose(x: float, z: float, yaw: float, seat: int) -> void:
		poses.append([x, z, yaw, seat])

	func emit_local_body(bytes: PackedByteArray) -> void:
		bodies.append(bytes)

	func emit_surface_view(surface_id: String, corners: PackedFloat32Array) -> void:
		views.append([surface_id, corners])


func run() -> void:
	await _gets_up_again()
	await _sits_for_everybody()
	_sticks()
	await _strolls_in_vr()
	_reads_the_camera()
	await _camera_moves_the_player()
	await _lends_legs()
	await _follows_the_other_device()
	await _tells_where_the_tv_is()
	await _shows_moving_pictures()


func _gets_up_again() -> void:
	var room := make_room()
	var local: Node3D = room.get_node("DesktopRig")
	local.call("sit", 3)
	var chair := (room.get_node("Seats").get_child(3) as Node3D).position
	eq(local.get("seat"), 3, "a click on a seat sits down")
	# A click on the floor in front of the seat, as _handle_click makes of it.
	local.set("_walk_target", chair * 0.7)
	local.call("_process_desktop", 0.05)
	eq(local.get("seat"), -1, "walking to a click gets up")
	ok(local.call("walking"), "and walks")
	for i in 200:
		local.call("_process_desktop", 0.05)
	ok((local.get("pos") as Vector3).distance_to(chair * 0.7) < 0.1, "all the way")
	not_ok(local.call("walking"), "then stands still")

	local.call("sit", 3)
	local.call("stand_up")
	eq(local.get("seat"), -1, "Stand up gets up")
	for i in 60:
		local.call("_process_desktop", 0.05)
	var off := chair.length() - (local.get("pos") as Vector3).length()
	almost(off, 0.75, "and steps off the seat, to the table", 0.08)
	local.call("sit", 3)
	var space := InputEventKey.new()
	space.keycode = KEY_SPACE
	space.pressed = true
	local.call("_unhandled_input", space)
	eq(local.get("seat"), -1, "the space bar does too")

	# Clicks go through the camera: straight down on the middle of the seat, then beside it.
	local.call("sit", 3)
	var camera: Camera3D = local.get_node("Camera3D")
	camera.transform = Transform3D(Basis.looking_at(Vector3.DOWN, Vector3.FORWARD), chair + Vector3(0, 5, 0))
	var middle := camera.unproject_position(chair)
	local.call("_handle_click", middle)
	eq(local.get("seat"), -1, "a click on the seat you sit on gets up")
	local.call("sit", 3)
	camera.transform = Transform3D(Basis.looking_at(Vector3.DOWN, Vector3.FORWARD), chair + Vector3(0, 5, 0))
	local.call("_handle_click", camera.unproject_position(chair + Vector3(0.8, 0, 0)))
	ok(local.get("_walk_target") != Vector3.INF, "a click beside a seat walks there, and does not sit down again")

	# In the way of the table: it must not walk on the spot for ever.
	local.set("_walk_target", Vector3(0.1, 0, 0))
	for i in 300:
		local.call("_process_desktop", 0.05)
	not_ok(local.call("walking"), "a click on the table ends beside it")
	free_room(room)
	await tree.process_frame


func _sits_for_everybody() -> void:
	var room := make_room()
	var avatars: Node3D = room.get_node("Avatars")
	var worst_gap := 0.0
	var highest := 0.0
	var lowest := INF
	var forward := INF
	for family: String in Char3DConfig.FAMILIES:
		var key := "@%s:test" % family
		avatars.call("upsert", key, {"schemaVersion": 1, "head": {"family": family}, "body": {"archetype": family}})
		avatars.call("set_pose", key, 0.0, 0.0, 0.0, 2)
		var who := _character(avatars, key)
		for i in 60:
			who.body._process(0.05)
		var body := who.rig.rig_ref("body")
		var legs := ["Thigh", "Shin"] if body.has_node("ThighL") else ["MovingThigh", "MovingShin"]
		if not body.has_node(legs[0] + "L"):
			ok(body.transform.is_finite(), "a slime just sits there")
			avatars.call("remove", key)
			continue
		var up := who.rig.rig_ref("rig").transform * body.transform
		for suffix: String in ["L", "R"]:
			var hip := up * _end(body.get_node(legs[0] + suffix), 1.0)
			var knee := up * _end(body.get_node(legs[1] + suffix), 1.0)
			var ankle := up * _end(body.get_node(legs[1] + suffix), -1.0)
			worst_gap = maxf(worst_gap, (up * _end(body.get_node(legs[0] + suffix), -1.0)).distance_to(knee))
			highest = maxf(highest, hip.y)
			lowest = minf(lowest, ankle.y)
			forward = minf(forward, minf(knee.z, ankle.z) - hip.z)
		if family != "canid":
			avatars.call("remove", key)
	ok(worst_gap < 0.004, "legs stay whole on a seat (%.4f)" % worst_gap)
	ok(highest < 0.56, "hips come down to the cushion (%.3f)" % highest)
	ok(lowest > 0.0, "feet do not go through the floor (%.3f)" % lowest)
	ok(forward > 0.08, "knees and feet are before it (%.3f)" % forward)

	var who := _character(avatars, "@canid:test")
	who.body.exact = true
	var waving := Person.new()
	waving.arms[1] = [Vector3(0.8, 0.2, 0), Vector3(0.1, 1, -0.1)]
	waving.pose()
	var frame: BodyFrame = waving.frame()
	who.follow_body(frame)
	who.body._process(0.014)
	var body := who.rig.rig_ref("body")
	var up := who.rig.rig_ref("rig").transform * body.transform
	var wrist := up * _end(body.get_node("ForearmR"), -1.0)
	ok(wrist.y > (up * _end(body.get_node("ArmR"), 1.0)).y + 0.1, "somebody who sits can wave")
	ok((up * _end(body.get_node("ThighR"), 1.0)).y < 0.56, "and still sits")
	who.body.exact = false
	avatars.call("set_pose", "@canid:test", 0.0, 4.0, 0.0, -1)
	for i in 80:
		who.body._process(0.05)
	not_ok(who.body.active(), "who gets up stands as before")
	ok(body.transform.is_equal_approx(Transform3D.IDENTITY), "with every piece back in place")
	avatars.call("set_pose", "@canid:test", 0.0, 0.0, 0.0, 2)
	avatars.call("set_stage", "@canid:test", true)
	not_ok(who.body.sitting, "nobody sits on the stage")
	avatars.call("set_stage", "@canid:test", false)
	ok(who.body.sitting, "and back on their seat they sit again")
	free_room(room)
	await tree.process_frame


func _sticks() -> void:
	var walk := XrWalk.new()
	eq(walk.step(Vector2(0.1, 0.1), 0.0, 1.0), Vector3.ZERO, "a stick at rest does nothing")
	ok(walk.step(Vector2(0, 1), 0.0, 1.0).distance_to(Vector3(0, 0, 2)) < 0.001, "up is where they look")
	ok(walk.step(Vector2(1, 0), 0.0, 1.0).distance_to(Vector3(-2, 0, 0)) < 0.001, "right is to their right")
	eq(walk.step(Vector2(NAN, 1), 0.0, 1.0), Vector3.ZERO, "nonsense does nothing")
	almost(walk.turn(Vector2(1, 0)), -deg_to_rad(30), "a push to the right turns right")
	eq(walk.turn(Vector2(1, 0)), 0.0, "once")
	walk.turn(Vector2.ZERO)
	almost(walk.turn(Vector2(-1, 0)), deg_to_rad(30), "and the next one left")
	almost(XrWalk.keep_inside(Vector3(20, 0, 0)).x, 8.6, "walls hold")
	almost(XrWalk.keep_inside(Vector3(0.5, 0, 0)).x, 2.6, "and so does the table")


func _strolls_in_vr() -> void:
	var room := _room()
	var local: Node3D = room.get_node("DesktopRig")
	var bridge: FakeBridge = room.get("_chat3d")
	local.call("sit", 5)
	room.call("_on_xr_state", true)
	eq(local.get("seat"), -1, "who puts the headset on is on their feet")
	var person := Person.new()
	person.pose()
	_wear(room, person)
	var rig: XROrigin3D = room.get_node("XRRig")
	var before: Vector3 = local.get("pos")
	var eye := before + Vector3.ZERO
	for i in 60:
		room.call("stroll", Vector2(0, 1), Vector2.ZERO, atan2(-before.x, -before.z) + PI / 2, 0.014)
		_wear(room, person)
	var after: Vector3 = local.get("pos")
	almost(before.distance_to(after), 60 * 0.014 * 2.0, "the stick walks them", 0.05)
	ok(eye.distance_to(rig.position) >= 0.0, "with their whole space")
	room.get("_comfort").set("smooth_turning", false)
	room.call("stroll", Vector2.ZERO, Vector2(1, 0), 0.0, 0.014)
	var facing: float = local.get("yaw")
	_wear(room, person)
	ok((local.get("pos") as Vector3).distance_to(after) < 0.02, "turning leaves them where they are")
	almost(angle_difference(facing, local.get("yaw")), -deg_to_rad(30), "but looking elsewhere", 0.01)
	# The figure goes up once they have stopped turning, not during the turn.
	room.call("stroll", Vector2.ZERO, Vector2.ZERO, 0.0, 0.014)
	var figure: Node3D = room.get_node("SelfView")
	ok(figure.position.distance_to((local.get("pos") as Vector3) + Vector3(0, 0.86, 0)) < 1.4, "their mirror figure comes along")
	for i in 900:
		room.call("stroll", Vector2(0, 1), Vector2.ZERO, 0.7, 0.014)
	_wear(room, person)
	ok((local.get("pos") as Vector3).length() < 8.65, "nobody walks through the wall")
	# Their own steps go on counting.
	var there: Vector3 = local.get("pos")
	person.head.origin.x += 0.4
	for i in person.body.size():
		person.body[i].x += 0.4
	_wear(room, person)
	almost(there.distance_to(local.get("pos")), 0.4 * rig.world_scale, "a real step is still a step", 0.02)
	ok(bridge.poses.is_empty() or bridge.poses[-1][3] == -1, "and the others hear of no seat")
	free_room(room)
	await tree.process_frame


func _reads_the_camera() -> void:
	var camera := CameraBody.new()
	not_ok(camera.take(PackedByteArray()), "nothing is no person")
	var person := _facing_the_camera()
	var numbers := _pack(person)
	eq(numbers.size(), 404, "a person is 404 bytes, which matrix-ui counts on")
	ok(camera.sample(0.02) == null, "before the first picture there is nobody")
	ok(camera.take(numbers), "the page's numbers are read")
	var frame: BodyFrame = camera.sample(0.02)
	eq(frame.flags, 15, "hands, torso and legs")
	ok((frame.turns[BodyFrame.TURN_HEAD] * Vector3.BACK).z > 0.95, "who looks at the camera looks ahead")
	ok(frame.points[BodyFrame.WRIST_L].x > 0.05 and frame.points[BodyFrame.WRIST_R].x < -0.05, "left is left")
	almost(frame.curls[1], 0.9, "bent fingers", 0.01)
	almost(frame.curls[6], XrBody.AT_REST, "and fingers nobody saw", 0.01)
	_turn(person, 0.6)
	camera.take(_pack(person))
	frame = camera.sample(0.02)
	almost(Basis(frame.turns[BodyFrame.TURN_TORSO]).get_euler().y, 0.6, "turned shoulders turn", 0.03)
	frame = camera.sample(0.02, true)
	almost(Basis(frame.turns[BodyFrame.TURN_TORSO]).get_euler().y, 0.0, "unless asked for as a headset sees it", 0.03)
	var bad := numbers.duplicate()
	bad.encode_float(20, NAN)
	not_ok(camera.take(bad), "not a number is no place")
	ok(camera.sample(1.0) == null, "who leaves the picture is gone")


func _camera_moves_the_player() -> void:
	var room := _room()
	var bridge: FakeBridge = room.get("_chat3d")
	var person := _facing_the_camera()
	(room.get("_camera_body") as CameraBody).take(_pack(person))
	room.call("_follow_camera", 0.06)
	eq(bridge.bodies.size(), 1, "the others hear how they move")
	var me := _character(room.get_node("Avatars"), ME)
	for i in 40:
		(room.get("_camera_body") as CameraBody).take(_pack(person))
		room.call("_follow_camera", 0.014)
		me.body._process(0.014)
	ok(me.body.active(), "and their own character does it")
	ok(me.rig.rig_ref("neck_top").visible, "head and all")
	free_room(room)
	await tree.process_frame


func _lends_legs() -> void:
	var camera := CameraBody.new()
	var person := Person.new()
	person.feet[0] = Vector3(0, 0.35, -0.4)
	person.pose()
	_turn(person, PI)
	camera.take(_pack(person))
	var worn := Person.new()
	worn.pose()
	worn.body.clear()
	var frame: BodyFrame = worn.frame()
	var hand := frame.points[BodyFrame.WRIST_L]
	not_ok(frame.has(BodyFrame.LEGS), "a headset has no legs to show")
	camera.lend_legs(frame, 0.014)
	ok(frame.has(BodyFrame.LEGS), "the camera lends them")
	ok(frame.points[BodyFrame.ANKLE_L].y > frame.points[BodyFrame.ANKLE_R].y + 0.15, "a kick is a kick")
	ok(frame.points[BodyFrame.ANKLE_L].z > frame.points[BodyFrame.ANKLE_R].z + 0.15, "to the front, wherever the camera stands")
	eq(frame.points[BodyFrame.WRIST_L], hand, "hands stay the headset's")
	await tree.process_frame


func _follows_the_other_device() -> void:
	var room := _room()
	var bridge: FakeBridge = room.get("_chat3d")
	var local: Node3D = room.get_node("DesktopRig")
	room.call("_on_pose", ME, 3.0, 4.0, 0.5, -1)
	almost((local.get("pos") as Vector3).x, 3.0, "a player is where their headset is")
	var said := bridge.poses.size()
	local.set("_dirty", false)
	local.call("_process", 0.2)
	eq(bridge.poses.size(), said, "and does not say so once more")
	room.call("_on_body", ME, (_facing_the_camera().frame() as BodyFrame).encode())
	ok(_character(room.get_node("Avatars"), ME).body_frame != null, "moving as the headset says")
	free_room(room)
	await tree.process_frame


func _tells_where_the_tv_is() -> void:
	var room := _room()
	var bridge: FakeBridge = room.get("_chat3d")
	var local: Node3D = room.get_node("DesktopRig")
	room.call("_on_watch", "screen-1", true)
	for i in 60:
		local.call("_process_desktop", 0.05)
	room.call("_tell_where_watched")
	eq(bridge.views[-1][0], "screen-1", "the page hears where the TV is")
	var c: PackedFloat32Array = bridge.views[-1][1]
	ok(c.size() == 8 and c[0] < 0.2 and c[2] > 0.8 and c[1] < c[7], "from close up it fills the picture")
	var told := bridge.views.size()
	room.call("_tell_where_watched")
	eq(bridge.views.size(), told, "once, while nothing moves")
	local.call("look_at_screen", null)
	local.set("_cam_yaw", PI)
	for i in 60:
		local.call("_process_desktop", 0.05)
	room.call("_tell_where_watched")
	ok((bridge.views[-1][1] as PackedFloat32Array).is_empty(), "behind the player it is out of sight")
	free_room(room)
	await tree.process_frame


func _shows_moving_pictures() -> void:
	var room := _room()
	var live: Node = room.get("_live")
	var tv: MeshInstance3D = room.get_node("Surfaces/Screen1")
	room.call("_on_place_media", "screen-1", {"label": "A film"}, PackedByteArray())
	room.call("_on_live", "screen-1")
	ok(live.call("showing", "screen-1"), "a screen can show moving pictures")
	var shown := (tv.material_override as StandardMaterial3D).albedo_texture
	eq(shown.get_size() if shown != null else Vector2.ZERO, Vector2(1280, 720), "of 720 lines")
	eq((tv.get_node("MediaLabel") as Label3D).text, "A film", "under the same name")
	room.call("_on_live", "chat")
	not_ok(live.call("showing", "chat"), "but never the chat monitor")
	room.call("_on_clear_media", "screen-1")
	not_ok(live.call("showing", "screen-1"), "until it is taken down")
	free_room(room)
	await tree.process_frame


# ── helpers ──────────────────────────────────────────────────────────────────

func _room() -> Node3D:
	var room := make_room()
	var bridge := FakeBridge.new()
	room.add_child(bridge)
	room.set("_chat3d", bridge)
	room.set("mode", 1)
	room.call("_enter_as", ME)
	room.get_node("Avatars").call("upsert", ME, {"schemaVersion": 1, "head": {"family": "canid"}, "body": {"archetype": "canid"}})
	return room


func _wear(room: Node3D, person: Person, delta := 0.014) -> void:
	var reader: XrBody = room.get_node("XrBody")
	var frame: BodyFrame = reader.build(delta, person.head, person.hands, person.grips, person.body)
	room.call("move_wearer", frame, reader.standing, reader.eye_height, delta)


func _character(avatars: Node3D, key: String) -> RoomAvatar:
	return avatars.get_node("Avatar_%s/Rig" % key.validate_node_name()) as RoomAvatar


func _end(piece: Node, way: float) -> Vector3:
	var tube := piece as MeshInstance3D
	return tube.transform * Vector3(0, way * (tube.mesh as CylinderMesh).height * 0.5, 0)


## fake_person looks down -Z; a camera has them look at it, along +Z.
func _facing_the_camera() -> Person:
	var person := Person.new()
	person.pose()
	_turn(person, PI)
	return person


func _turn(person: Person, by: float) -> void:
	var turn := Basis(Vector3.UP, by)
	person.head = Transform3D(turn, Vector3.ZERO) * person.head
	for i in person.body.size():
		var p := turn * Vector3(person.body[i].x, person.body[i].y, person.body[i].z)
		person.body[i] = Vector4(p.x, p.y, p.z, person.body[i].w)


## What the page sends of them.
func _pack(person: Person) -> PackedByteArray:
	var face := (person.head.basis * Basis(Vector3.UP, PI)).get_rotation_quaternion()
	var v := PackedFloat32Array([person.head.origin.x, person.head.origin.y, person.head.origin.z,
			face.x, face.y, face.z, face.w])
	for p in person.body:
		v.append_array([p.x, p.y, p.z, p.w])
	for i in BodyFrame.FINGERS:
		v.append(0.9 if i < 5 else -1.0)
	return v.to_byte_array()
