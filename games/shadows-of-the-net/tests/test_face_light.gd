extends "res://tests/test_case.gd"

# Faces could hardly be seen in the dark room. A light over the table shows them,
# and must leave the room itself as dark as it is meant to be.


func suite_name() -> String:
	return "face light (characters only)"


func plan() -> int:
	return 5


func run() -> void:
	var room := make_room()
	var light: OmniLight3D = room.get_node("Lights/FaceLight")
	var lit := 0
	var parts := 0
	for path: String in ["Chamber", "Surfaces", "Seats"]:
		for mesh: GeometryInstance3D in room.get_node(path).find_children("*", "GeometryInstance3D", true, false):
			parts += 1
			if mesh.layers & light.light_cull_mask:
				lit += 1
	ok(parts > 30, "the room has its walls, tables and seats")
	eq(lit, 0, "none of them is lit")

	var avatars: Node3D = room.get_node("Avatars")
	avatars.call("upsert", "@fox:test", {"schemaVersion": 1, "head": {"family": "canid"}, "body": {"archetype": "canid"}})
	var pieces := avatars.get_node("Avatar_%s/Rig" % "@fox:test".validate_node_name()).find_children(
			"*", "GeometryInstance3D", true, false)
	ok(pieces.size() > 20, "a character has many pieces")
	ok(pieces.all(func(m: GeometryInstance3D) -> bool: return m.layers & light.light_cull_mask != 0), "all of them are lit")
	var seen := true
	for camera: Camera3D in room.find_children("*", "Camera3D", true, false):
		seen = seen and camera.cull_mask & 2 != 0 and camera.cull_mask & 1 != 0
	ok(seen, "and every camera still sees the room")
	free_room(room)
