extends Node3D

# The way out of VR: a sign within the wearer's reach that comes along with them.
# Point at it, or put your hand on it, and pinch or pull the trigger. It asks
# once more, so that a stray pinch throws nobody out.

signal chosen()

const SIZE := Vector2(0.30, 0.11)
## In front of the wearer and to their right; their mirror figure is on the left.
const AWAY := 0.72
const ASIDE := -0.42
## Below the wearer's eyes.
const DROP := 0.55
## It stays put until they have walked, turned, or sat down this far from where
## it was hung.
const WALKED := 0.7
const SAT := 0.3
const TURNED := deg_to_rad(70.0)
## A hand this near the sign is on it, whichever way it points.
const REACH := 0.12
const ASK_SECONDS := 5.0
const TEXT := "Leave VR"
const TEXT_ASK := "Leave VR?\nPress again"
const CALM := Color(0.42, 0.09, 0.14)
const LIT := Color(0.80, 0.18, 0.25)

var asking := false

var _plate := StandardMaterial3D.new()
var _label := Label3D.new()
var _dot := MeshInstance3D.new()
var _ask_left := 0.0
var _hung_at := Vector3.INF
var _hung_yaw := 0.0


func _init() -> void:
	name = "ExitSign"
	visible = false
	var quad := QuadMesh.new()
	quad.size = SIZE
	var plate := MeshInstance3D.new()
	plate.mesh = quad
	_plate.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_plate.cull_mode = BaseMaterial3D.CULL_DISABLED
	_plate.albedo_color = CALM
	plate.material_override = _plate
	add_child(plate)
	_label.text = TEXT
	_label.font_size = 64
	_label.pixel_size = 0.0007
	_label.outline_size = 0
	_label.position.z = 0.004
	add_child(_label)
	var ball := SphereMesh.new()
	ball.radius = 0.008
	ball.height = 0.016
	ball.radial_segments = 12
	ball.rings = 6
	_dot.mesh = ball
	var white := StandardMaterial3D.new()
	white.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_dot.material_override = white
	_dot.visible = false
	add_child(_dot)


## Keep the sign by somebody whose eyes are at `eyes`, looking along `yaw`.
func follow(eyes: Vector3, yaw: float) -> void:
	var walked := Vector2(eyes.x - _hung_at.x, eyes.z - _hung_at.z).length()
	if visible and walked < WALKED and absf(eyes.y - _hung_at.y) < SAT and absf(angle_difference(_hung_yaw, yaw)) < TURNED:
		return
	_hung_at = eyes
	_hung_yaw = yaw
	var ahead := Vector3(sin(yaw), 0, cos(yaw))
	var left := Vector3(ahead.z, 0, -ahead.x)
	position = eyes + ahead * AWAY + left * ASIDE + Vector3(0, -DROP, 0)
	basis = Basis.looking_at(position - eyes, Vector3.UP)
	visible = true


func leave() -> void:
	visible = false
	_dot.visible = false
	_ask(false)


## Whether a hand at `ray`, pointing along its -Z, is on the sign; shows it too.
func hover(rays: Array[Transform3D]) -> bool:
	_dot.visible = false
	for ray in rays:
		var at := _touched(ray)
		if at != Vector3.INF:
			_dot.position = at
			_dot.visible = true
			break
	_plate.albedo_color = LIT if _dot.visible or asking else CALM
	return _dot.visible


## A pinch or a trigger pull of the hand at `ray`.
func press(ray: Transform3D) -> void:
	if not visible or _touched(ray) == Vector3.INF:
		return
	if asking:
		_ask(false)
		chosen.emit()
	else:
		_ask(true)


func _touched(ray: Transform3D) -> Vector3:
	var to_sign := global_transform.affine_inverse()
	var from := to_sign * ray.origin
	if from.length() < REACH:
		return Vector3(clampf(from.x, -SIZE.x / 2, SIZE.x / 2), clampf(from.y, -SIZE.y / 2, SIZE.y / 2), 0)
	var way := (to_sign.basis * -ray.basis.z).normalized()
	if from.z <= 0.0 or way.z > -0.05:
		return Vector3.INF
	var hit := from + way * (from.z / -way.z)
	# A little room around the edge: hands tremble.
	return hit if absf(hit.x) < SIZE.x / 2 + 0.03 and absf(hit.y) < SIZE.y / 2 + 0.03 else Vector3.INF


func _ask(on: bool) -> void:
	asking = on
	_ask_left = ASK_SECONDS
	_label.text = TEXT_ASK if on else TEXT
	_label.font_size = 48 if on else 64


func _process(delta: float) -> void:
	if asking:
		_ask_left -= delta
		if _ask_left <= 0.0:
			_ask(false)
