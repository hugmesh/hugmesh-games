extends "res://tests/test_case.gd"

# The monitor with the chat of the room, and the way out of VR.

const ExitSign := preload("res://scripts/exit_sign.gd")
const EYES := Vector3(1, 1.6, 3)


func suite_name() -> String:
	return "chat monitor and the way out of VR"


func plan() -> int:
	return 21


func run() -> void:
	await _chat_wall()
	await _exit_sign()


func _chat_wall() -> void:
	var room := await make_room()
	var wall := room.get_node("ChatWall") as MeshInstance3D
	var surfaces: Node = room.get("_surfaces")
	ok(not wall.visible, "there is no monitor before the host page sends a picture")

	var bridge: Node = room.get("_chat3d")
	bridge.connect("place_media_received", Callable(room, "_on_place_media"))
	bridge.connect("clear_media_received", Callable(room, "_on_clear_media"))
	var img := Image.create_empty(64, 45, false, Image.FORMAT_RGBA8)
	img.fill(Color.RED)
	var png := Marshalls.raw_to_base64(img.save_png_to_buffer())
	bridge.call("_dispatch", "placeMedia", ["chat", "{}", png])
	ok(wall.visible, "a picture for `chat` shows the monitor")
	var shown := (wall.material_override as StandardMaterial3D).albedo_texture as ImageTexture
	ok(shown.get_size() == Vector2(64, 45), "with that picture on it")
	img.crop(32, 45)
	bridge.call("_dispatch", "placeMedia", ["chat", "{}", Marshalls.raw_to_base64(img.save_png_to_buffer())])
	ok(shown.get_size() == Vector2(32, 45), "the next one replaces it")
	ok(not wall.call("show_picture", PackedByteArray([1, 2, 3])) and wall.visible, "junk leaves the last good one up")
	bridge.call("_dispatch", "clearMedia", ["chat"])
	ok(not wall.visible, "and clearing takes the monitor away")
	ok(not surfaces.call("has_surface", "chat"), "nobody can place their own media on it")
	free_room(room)


func _aim(from: Vector3, at: Vector3) -> Transform3D:
	return Transform3D(Basis.looking_at(at - from, Vector3.UP), from)


func _exit_sign() -> void:
	var sign: ExitSign = ExitSign.new()
	tree.root.add_child(sign)
	var left := [0]
	sign.chosen.connect(func() -> void: left[0] += 1)
	ok(not sign.visible, "no sign outside VR")
	sign.press(_aim(EYES, sign.global_position))
	ok(not sign.asking, "and nothing to press")

	sign.follow(EYES, PI)
	var place := sign.global_position
	ok(sign.visible and place.distance_to(EYES) < 1.1, "in VR it hangs within reach")
	ok(sign.global_basis.z.dot((EYES - place).normalized()) > 0.99, "and faces the wearer")
	sign.follow(EYES + Vector3(0.3, 0, 0), PI + 0.5)
	ok(sign.global_position == place, "it stays put while they look around")
	sign.follow(EYES + Vector3(2, 0, 0), PI)
	ok(sign.global_position.distance_to(place) > 1.5, "and comes along when they walk")

	place = sign.global_position
	sign.follow(EYES + Vector3(2, -0.4, 0), PI)
	ok(sign.global_position.y < place.y - 0.3, "and down when they sit")

	place = sign.global_position
	var hand := Vector3(3.2, 0.7, 2.9)
	var away := _aim(hand, place + Vector3(0, 0.6, 0))
	ok(not sign.hover([away]), "a hand pointing elsewhere is not on it")
	sign.press(away)
	ok(not sign.asking, "and its pinch does nothing")
	ok(sign.hover([_aim(hand, place)]), "a hand pointing at it is")
	sign.press(_aim(hand, place))
	ok(sign.asking and left[0] == 0, "the first pinch only asks")
	sign.press(Transform3D(Basis(), place + Vector3(0.02, 0.02, 0.05)))
	ok(left[0] == 1, "the second leaves, also with the hand right on the sign")
	sign.press(_aim(hand, place))
	sign.call("_process", 6.0)
	ok(not sign.asking and left[0] == 1, "a question nobody answers goes away")
	sign.leave()
	ok(not sign.visible, "after VR the sign is gone")
	sign.queue_free()
	await tree.process_frame
