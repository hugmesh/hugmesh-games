extends Node3D

# One character from the front on a plain colour, for a page that films it: the
# Go live page draws this picture into a stream (`?mode=matrix&view=portrait&bg=rrggbb`).
# The room is not shown, and nobody is walking about in it.

const RoomAvatar := preload("res://scripts/room_avatar.gd")

const FIELD := 28.0
## How much of the character is in the picture: head and chest.
const TALL := 0.92
const HEADROOM := 0.12
const PLAIN := Color("232136")

var camera := Camera3D.new()
var _shown: RoomAvatar = null


func _init() -> void:
	name = "Portrait"
	camera.fov = FIELD
	add_child(camera)
	# From the front, a little above and to the side, as in a photo studio.
	for spot: Array in [[Vector3(0.9, 2.3, 2.2), 1.5], [Vector3(-1.4, 1.6, 1.8), 0.6]]:
		var lamp := OmniLight3D.new()
		lamp.position = spot[0]
		lamp.light_energy = spot[1]
		lamp.omni_range = 5.0
		add_child(lamp)


## Take the room away and put a plain colour behind.
func open(room: Node, colour: String) -> void:
	for part: String in ["Chamber", "Surfaces", "ChatWall", "Seats", "Ui"]:
		room.get_node(part).set("visible", false)
	room.get_node("DesktopRig").process_mode = Node.PROCESS_MODE_DISABLED
	var world: WorldEnvironment = room.get_node("Env")
	world.environment = plain(world.environment, colour)
	camera.make_current()


static func plain(of: Environment, colour: String) -> Environment:
	var env: Environment = of.duplicate()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(colour) if colour.length() == 6 and colour.is_valid_hex_number() else PLAIN
	env.fog_enabled = false
	env.volumetric_fog_enabled = false
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color.WHITE
	env.ambient_light_energy = 0.55
	return env


## Film `key`, without the name and rings that float over people in a room.
func film(avatars: Node3D, key: String) -> void:
	avatars.set("local_key", key)
	avatars.call("set_pose", key, 0.0, 0.0, 0.0, -1)
	var root := avatars.get_node_or_null("Avatar_%s" % key.validate_node_name()) as Node3D
	if root == null:
		return
	root.position = Vector3.ZERO
	root.rotation = Vector3.ZERO
	_shown = root.get_node("Rig") as RoomAvatar
	if not _shown.rig.rebuilt.is_connected(_aim):
		_shown.rig.rebuilt.connect(_aim)
	_aim()


func _process(_delta: float) -> void:
	if _shown == null or not is_instance_valid(_shown):
		return
	for extra: Node in _shown.get_parent().get_children():
		if extra != _shown and extra is Node3D:
			(extra as Node3D).visible = false


func _aim(_config: Variant = null) -> void:
	var middle := _shown.top() + HEADROOM - TALL / 2.0
	camera.position = Vector3(0.0, middle, TALL / 2.0 / tan(deg_to_rad(FIELD / 2.0)))
