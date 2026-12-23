extends "res://tests/test_case.gd"

# People in the room must be SEEN to talk.
#
# The room used to build its own heads, whose jaw was a box inside the skull:
# humans had no mouth, and on every other head it swung up out of sight as they
# spoke. It also dropped the face a member had shaped. And a flat character had
# no mouth at all, on a plate that squashed it.

const RoomAvatar := preload("res://scripts/room_avatar.gd")
const FaceMap := preload("res://forge/face_map.gd")

const MOUTH := Rect2(0.4, 0.5, 0.2, 0.05)


func suite_name() -> String:
	return "talking (mouths, faces and flat characters)"


## See test_case.plan() — pinned so an aborted suite cannot report green.
func plan() -> int:
	return 29 * 3 + 16 + 13 + 9


func run() -> void:
	for family in Char3DConfig.FAMILIES:
		_mouth_opens_in_sight(family)
	_face_follows_the_saved_character_and_the_camera()
	await _flat_characters_talk()
	_people_meet_face_to_face()


func _avatar(cfg: Dictionary) -> Node3D:
	var avatar: Node3D = RoomAvatar.new()
	tree.root.add_child(avatar)
	avatar.call("assemble", cfg)
	return avatar


func _drop(avatar: Node3D, openness: float) -> Array:
	var rig: CharacterAssembler = avatar.get("rig")
	rig.set_openness(openness)
	var line := rig.find_child("Line", true, false) as MeshInstance3D
	if line != null:
		var box := line.mesh.get_aabb()
		return [box.size.y, line.get_parent_node_3d().position + box.get_center()]
	# Beaks and grilles have a hinged jaw instead of a drawn mouth.
	var jaw := rig.rig_ref("jaw")
	return [deg_to_rad(jaw.rotation_degrees.x), Vector3(0, -0.05, 0.15)]


func _mouth_opens_in_sight(family: String) -> void:
	var avatar := _avatar({"head": {"family": family}})
	var shut := _drop(avatar, 0.0)
	var open := _drop(avatar, 1.0)
	ok(open[0] > shut[0] + 0.02, "%s: talking opens the mouth" % family)
	var at: Vector3 = open[1]
	ok(at.z > 0.08, "%s: the mouth is on the front of the face" % family)
	ok(at.y > -0.2 and at.y < 0.09, "%s: the mouth is on the lower half of the head" % family)
	avatar.free()


func _face_follows_the_saved_character_and_the_camera() -> void:
	var cfg := {"head": {"family": "felid"}, "body": {"legs": 0.8},
			"rig": {"jaw": {"offset": [0.0, 0.02, 0.0], "scale": [1.4, 1.0, 1.0]}}}
	var plain := _avatar({"head": {"family": "felid"}})
	var shaped := _avatar(cfg)
	var rig: CharacterAssembler = shaped.get("rig")
	eq(rig.config["body"]["legs"], 0.8, "the saved body proportions reach the room")
	ok(rig.config.has("rig"), "the saved face adjustments reach the room")
	var width := func(a: Node3D) -> float:
		return ((a.get("rig") as Node3D).find_child("Line", true, false) as MeshInstance3D).mesh.get_aabb().size.x
	ok(width.call(shaped) > width.call(plain) * 1.25, "a widened mouth is wider in the room")

	var scores := PackedByteArray()
	scores.resize(CharacterAssembler.FACE_SCORE_COUNT)
	var set_score := func(key: String, value: int) -> void:
		scores[CharacterAssembler.FACE_SCORES[key]] = value
	shaped.call("set_blendshapes", scores)
	var rest: float = width.call(shaped)
	set_score.call("mouthSmileLeft", 255)
	set_score.call("mouthSmileRight", 255)
	shaped.call("set_blendshapes", scores)
	ok(width.call(shaped) > rest * 1.1, "a smile widens the lips")
	set_score.call("mouthSmileLeft", 0)
	set_score.call("mouthSmileRight", 0)
	set_score.call("mouthPucker", 255)
	shaped.call("set_blendshapes", scores)
	ok(width.call(shaped) < rest * 0.7, "a pucker narrows the lips")
	set_score.call("eyeBlinkLeft", 255)
	set_score.call("jawOpen", 200)
	set_score.call("eyeLookUpLeft", 255)
	set_score.call("eyeLookUpRight", 255)
	var pupil := rig.rig_ref("eye_r").get_node("Pupil") as Node3D
	var pupil_y := pupil.position.y
	shaped.call("set_blendshapes", scores)
	not_ok(rig.rig_ref("eye_l").visible, "the wearer's left lid shuts")
	ok(rig.rig_ref("eye_r").visible, "the right one stays open")
	ok(rig.rig_ref("shut_l").visible, "a shut eye draws its lid line")
	ok(pupil.position.y > pupil_y, "the pupils look up")
	ok(float(shaped.call("get_openness")) > 0.6, "the jaw score opens the mouth")
	shaped.call("set_blendshapes", PackedByteArray([1, 2, 3]))
	ok(float(shaped.call("get_openness")) > 0.6, "a short vector is ignored")

	shaped.call("set_expression", "happy")
	eq(shaped.call("get_expression"), "happy", "expressions are the forge's ten")
	shaped.call("set_expression", "<b>")
	eq(shaped.call("get_expression"), "neutral", "an unknown expression is neutral")

	# With no camera the mouth eases towards the voice.
	plain.call("set_openness", 1.0)
	plain.call("_process", 0.016)
	var early := (plain.get("rig") as CharacterAssembler).openness
	ok(early > 0.05 and early < 0.9, "the mouth moves towards the voice")
	for i in 60:
		plain.call("_process", 0.016)
	eq((plain.get("rig") as CharacterAssembler).openness, 1.0, "and gets there")
	ok(float(plain.call("top")) > 1.2, "the top of the head is known, for the name tag")
	plain.free()
	shaped.free()


## People used to come in inside the table, sit with their backs to it, and look
## at the wall behind them.
func _people_meet_face_to_face() -> void:
	var room := make_room()
	var avatars: Node3D = room.get_node("Avatars")
	room.call("_on_roster", ["@a:example.org", "@b:example.org"])
	room.call("_on_set_local", "@me:example.org")
	var spots: Array = []
	for key in avatars.get("_avatars"):
		var body: Node3D = avatars.get("_avatars")[key]["root"]
		var rig: CharacterAssembler = avatars.get("_avatars")[key]["rig"].get("rig")
		ok(body.position.length() > 2.6, "%s comes in beside the table, not inside it" % key)
		var eyes := rig.rig_ref("eye_l").global_position - rig.rig_ref("head").global_position
		ok(eyes.dot(-body.position) > 0.0, "%s looks at the table" % key)
		spots.append(body.position)
	ok(spots[0].distance_to(spots[1]) > 0.8, "two newcomers do not share a spot")
	var local: Node3D = room.get_node("DesktopRig")
	var camera: Camera3D = local.get_node("Camera3D")
	ok((-camera.global_basis.z).dot(-camera.global_position.normalized()) > 0.8, "the view is of the table")
	local.call("sit", 3)
	ok((-camera.global_basis.z).dot(-camera.global_position.normalized()) > 0.8, "and still is after sitting down")
	free_room(room)


## A PNG with a face note, the way the character makers write one.
func _picture(width: int, height: int, face: Variant) -> PackedByteArray:
	var img := Image.create_empty(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.4, 0.6, 0.9))
	var png := img.save_png_to_buffer()
	if face == null:
		return png
	return FaceMap.write(png, face)


func _flat_characters_talk() -> void:
	var room := make_room()
	var avatars: Node3D = room.get_node("Avatars")
	room.call("_on_roster", ["@vn:example.org"])
	var av: Dictionary = avatars.get("_avatars")["@vn:example.org"]
	var plate: MeshInstance3D = av["billboard"]
	var note := {"v": 1, "mouth": [0.4, 0.5, 0.2, 0.05], "eyes": [[0.3, 0.3, 0.1, 0.1]],
			"line": "#201010", "skin": "#ffddcc"}
	eq(FaceMap.read(_picture(8, 8, note)).get("mouth"), MOUTH, "the face note is read from the PNG")
	eq(FaceMap.read(_picture(8, 8, null)), {}, "a picture without a note has none")
	for bad in [{"v": 2, "mouth": [0, 0, 1, 1]}, {"v": 1}, {"v": 1, "mouth": [0.9, 0.5, 0.4, 0.1]},
			{"v": 1, "mouth": ["a", 0, 1, 1]}]:
		eq(FaceMap.read(_picture(8, 8, bad)), {}, "an unusable note is refused: %s" % str(bad))

	avatars.call("set_sticker", "@vn:example.org", _picture(64, 128, note))
	var size := (plate.mesh as QuadMesh).size
	ok(is_equal_approx(size.x / size.y, 0.5), "the plate keeps the picture's shape")
	avatars.call("set_openness", "@vn:example.org", 1.0)
	for i in 40:
		avatars.call("_process", 0.016)
	var face := (plate.material_override as StandardMaterial3D).next_pass as ShaderMaterial
	ok(face != null, "a picture with a note gets a moving face")
	if face != null:
		eq(face.get_shader_parameter("mouth"), Vector4(0.4, 0.5, 0.2, 0.05), "the mouth is where the note says")
		ok(float(face.get_shader_parameter("openness")) > 0.9, "talking opens it")
	ok((av["label"] as Node3D).position.y > plate.position.y + size.y * 0.5, "the name floats above the plate")

	avatars.call("set_sticker", "@vn:example.org", _picture(64, 64, null))
	ok((plate.material_override as StandardMaterial3D).next_pass == null,
			"no note: no mouth is drawn in a made-up place")
	var rest := float(av["plate_y"])
	for i in 40:
		avatars.call("_process", 0.016)
	ok(plate.position.y > rest + 0.02, "the figure bobs instead")
	free_room(room)
