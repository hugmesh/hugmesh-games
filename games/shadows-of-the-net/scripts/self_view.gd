extends Node3D

# A small moving figure of the wearer in front of them, as in a mirror: raise
# your left hand and the one on your left goes up. In VR nobody can see their own
# face, so without it there is no telling that a mouth or a hand works.
# Only the wearer has it; it is never sent to anybody.

const RoomAvatar := preload("res://scripts/room_avatar.gd")
const SIZE := 0.36
## In front of the wearer and a little to their left, below the others' faces.
const AWAY := 0.95
const ASIDE := 0.42
const HEIGHT := 0.86

var _figure: RoomAvatar = null
var _of: RoomAvatar = null


func _init() -> void:
	name = "SelfView"
	visible = false
	var stand := MeshInstance3D.new()
	var disc := CylinderMesh.new()
	disc.top_radius = 0.15
	disc.bottom_radius = 0.17
	disc.height = 0.03
	disc.radial_segments = 32
	stand.mesh = disc
	stand.position.y = -0.016
	var glow := StandardMaterial3D.new()
	glow.albedo_color = Color(0.10, 0.12, 0.2)
	glow.emission_enabled = true
	glow.emission = Color(0.22, 0.83, 0.73)
	glow.emission_energy_multiplier = 0.35
	stand.material_override = glow
	add_child(stand)
	var lamp := OmniLight3D.new()
	lamp.position = Vector3(0.1, 0.65, 0.55)
	lamp.omni_range = 1.1
	lamp.light_energy = 0.7
	add_child(lamp)


## Put the figure before somebody who stands at `at` and looks along `yaw`.
func show_before(source: RoomAvatar, at: Vector3, yaw: float) -> void:
	_of = source
	if _figure == null:
		_figure = RoomAvatar.new()
		_figure.name = "Figure"
		add_child(_figure)
	_figure.scale = Vector3(-SIZE, SIZE, SIZE)
	_dress()
	if not source.rig.rebuilt.is_connected(_on_rebuilt):
		source.rig.rebuilt.connect(_on_rebuilt)
	var ahead := Vector3(sin(yaw), 0, cos(yaw))
	var left := Vector3(ahead.z, 0, -ahead.x)
	position = at + ahead * AWAY + left * ASIDE + Vector3(0, HEIGHT, 0)
	rotation.y = atan2(at.x - position.x, at.z - position.z)
	visible = true


func leave() -> void:
	visible = false
	if _of != null and is_instance_valid(_of) and _of.rig.rebuilt.is_connected(_on_rebuilt):
		_of.rig.rebuilt.disconnect(_on_rebuilt)
	_of = null


func figure() -> RoomAvatar:
	return _figure


func _on_rebuilt(_config: Dictionary) -> void:
	_dress.call_deferred()


func _dress() -> void:
	if _figure != null and _of != null:
		_figure.assemble(_of.config)
		_figure.body.exact = true


func _process(_delta: float) -> void:
	if not visible or _of == null or not is_instance_valid(_of):
		return
	_figure.copy_face(_of)
	if _of.body_frame != null:
		_figure.follow_body(_of.body_frame)
