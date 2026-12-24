extends "res://tests/test_case.gd"

# A page that films a character gets that character alone, from the front.

const WHO := "me"


func suite_name() -> String:
	return "portrait (one character, for a stream)"


func plan() -> int:
	return 12


func run() -> void:
	var room := make_room()
	room.call("film_only", "ff8800")
	var hidden := ["Chamber", "Surfaces", "ChatWall", "Seats", "Ui"].all(
			func(part: String) -> bool: return not room.get_node(part).visible)
	ok(hidden, "the room is not in the picture")
	var env: Environment = (room.get_node("Env") as WorldEnvironment).environment
	eq(env.background_color, Color("ff8800"), "the colour that was asked for is behind")
	var portrait := room.get_node("Portrait")
	eq(portrait.get_script().plain(env, "red;x").background_color, portrait.get_script().PLAIN, "anything else is not a colour")

	for family: String in ["canid", "human"]:
		room.call("_on_avatar", WHO, {"schemaVersion": 1, "head": {"family": family}, "body": {"archetype": family}})
		var avatars: Node3D = room.get_node("Avatars")
		var root: Node3D = avatars.get_node("Avatar_" + WHO)
		eq(root.position, Vector3.ZERO, family + " stands in the middle")
		var top: float = root.get_node("Rig").call("top")
		var camera: Camera3D = portrait.camera
		var half := camera.position.z * tan(deg_to_rad(camera.fov / 2.0))
		ok(top < camera.position.y + half and top > camera.position.y, family + ": the top of the head is in the picture")
		ok(camera.position.z > 1.0, family + ": from the front")

	portrait._process(0.016)
	var root: Node3D = room.get_node("Avatars/Avatar_" + WHO)
	var floating := root.get_children().filter(
			func(n: Node) -> bool: return n is Node3D and n.name != &"Rig" and (n as Node3D).visible)
	eq(floating.size(), 0, "no name floats over it")
	room.call("_on_openness", WHO, 0.8)
	almost(root.get_node("Rig").call("get_openness"), 0.8, "it talks")
	room.call("_on_expression", WHO, "happy")
	eq(root.get_node("Rig").call("get_expression"), "happy", "and shows its feelings")
	free_room(room)
