class_name CharForgeLife
extends Node3D

# What makes a 3D character alive: it breathes, bobs, blinks, swishes its tail,
# flicks its ears and beats its wings. If its config says so it also hops, has
# hearts or sparkles around it, and holds something. The set is the one Mochi,
# the HugMesh dragon, has; the character studio's rig/life.ts is the 2D twin and
# shares the prop names, so a character can carry the same thing in both.
#
# Put it NEXT TO an assembler, under the same parent. It moves whole nodes only:
# an imported model (VRoid included) is carried and turned, never reshaped.

## Every movement fits a whole number of times into this, so a recording loops.
const LOOP := 3.2
const BLINK_TIME := 0.16
const BLINK_GAP := Vector2(2.4, 6.0)
## How far apart, in stage units, the held thing and the chest are.
const HELD_REACH := 0.15
## Props are drawn about 0.2 across and shown this much bigger.
const PROP_SIZE := 1.45

const GOLD := Color(1.0, 0.82, 0.1)
const NIGHT := Color(0.09, 0.065, 0.15)
## x, y, size and colour, on a picture that runs from -1 to 1 both ways.
const SPARKLES := [
	[-0.64, 0.52, 0.20, Color("fcf434")], [0.69, -0.05, 0.19, Color.WHITE],
	[-0.69, -0.52, 0.19, Color("b388ff")], [-0.76, 0.10, 0.13, Color("ffc8dd")],
	[0.74, -0.70, 0.17, Color("fcf434")], [0.44, 0.74, 0.13, Color.WHITE],
]
const HEARTS := [[0.57, 0.40, 0.16, Color("ff9ec4")], [0.72, 0.18, 0.11, Color("d0b4f5")]]

static var _textures: Dictionary = {}

var assembler: CharacterAssembler = null
## False holds the resting pose (a still picture must not catch half a blink).
var moving := not wants_less_motion()
## What the camera shows, {y, span}, so that a close-up has its hearts too.
## Empty: the whole character.
var view := {}

var _time := 0.0
var _blink_in := 0.0
var _held: Node3D = null
var _job: Node3D = null
var _dots: Array[Node3D] = []
var _hearts: Array[MeshInstance3D] = []
var _sparkles: Array[MeshInstance3D] = []
var _height := 1.6
## An imported model's own shut-eye shape: [mesh, blend shape index], or empty.
var _shut_shape: Array = []


func _init(target: CharacterAssembler = null) -> void:
	name = "Life"
	assembler = target
	# A room full of people must not breathe in step.
	_time = randf() * LOOP
	_blink_in = randf_range(BLINK_GAP.x, BLINK_GAP.y)


func _ready() -> void:
	if assembler != null:
		assembler.rebuilt.connect(func(_config: Dictionary) -> void: refresh())
		refresh()


func _process(delta: float) -> void:
	if assembler == null or not moving or not is_visible_in_tree():
		return
	_time = fmod(_time + delta, LOOP)
	_blink_in -= delta
	var shut := 0.0
	if _blink_in < -BLINK_TIME:
		_blink_in = randf_range(BLINK_GAP.x, BLINK_GAP.y)
	elif _blink_in < 0.0:
		shut = sin(-_blink_in / BLINK_TIME * PI)
	_pose(_time, shut)


## Whether this person's device asks for less motion.
static func wants_less_motion() -> bool:
	if not OS.has_feature("web"):
		return false
	var query: Variant = JavaScriptBridge.get_interface("window").matchMedia("(prefers-reduced-motion: reduce)")
	return query != null and bool(query.matches)


## Hold the pose of one moment of the loop, for one frame of a recording. Its
## blink comes at a fixed point, so the recording holds exactly one.
func hold(at: float) -> void:
	moving = false
	var phase := fposmod(at, LOOP) / LOOP
	_pose(fposmod(at, LOOP), sin(clampf(inverse_lerp(0.86, 0.96, phase), 0.0, 1.0) * PI))


## Hold the resting pose.
func rest() -> void:
	moving = false
	if assembler == null:
		return
	assembler.transform = Transform3D.IDENTITY
	for joint in ["neck_top", "tail_mount", "ear_l", "ear_r"]:
		var node := assembler.rig_ref(joint)
		if node != null:
			node.rotation = Vector3(node.rotation.x if joint.begins_with("ear") else 0.0, 0.0, 0.0)
	for wing in _wings():
		wing.rotation = wing.get_meta("rest")
	_blink(0.0)
	_carry()
	_show_extras(LOOP * 0.3)


func resume() -> void:
	moving = true


## Take over the parts of a character that was just built, or of a model that
## was just put in its place.
func refresh() -> void:
	for child in get_children():
		remove_child(child)
		child.queue_free()
	_held = null
	_job = null
	_dots.clear()
	_hearts.clear()
	_sparkles.clear()
	var head := assembler.rig_ref("head")
	_height = _in_assembler(head).origin.y + 0.3 if head != null else 1.6
	_shut_shape = _find_shut_shape()
	var life: Dictionary = assembler.config.get("life", {})
	if life.get("hearts", false):
		for spot in HEARTS:
			_hearts.append(_floating(spot, "heart"))
	if life.get("sparkles", false):
		for spot in SPARKLES:
			_sparkles.append(_floating(spot, "sparkle"))
	if life.get("holding") is String:
		_held = Node3D.new()
		_held.name = "Held"
		add_child(_held)
		_build_prop(life.holding)
	if moving:
		_pose(_time, 0.0)
	else:
		rest()


# =============================================================================
# Movement
# =============================================================================

func _pose(t: float, shut: float) -> void:
	var turn := TAU * t / LOOP
	var breath := (1.0 - cos(turn)) * 0.5
	var life: Dictionary = assembler.config.get("life", {})
	var lift := 0.012 * breath
	var size := Vector3(1.0 + 0.006 * breath, 1.0 + 0.012 * breath, 1.0 + 0.012 * breath)
	if life.get("hop", false):
		var hop := inverse_lerp(0.58, 1.0, t / LOOP)
		if hop > 0.0:
			var up := sin(clampf(inverse_lerp(0.2, 0.8, hop), 0.0, 1.0) * PI)
			# Down before it jumps and again as it lands.
			var squash := sin(clampf(hop / 0.2, 0.0, 1.0) * PI) + sin(clampf((hop - 0.8) / 0.2, 0.0, 1.0) * PI)
			lift += 0.15 * up
			size *= Vector3(1.0 + 0.05 * squash, 1.0 - 0.07 * squash + 0.03 * up, 1.0 + 0.05 * squash)
	assembler.position = Vector3(0, lift, 0)
	assembler.scale = size

	var neck := assembler.rig_ref("neck_top")
	if neck != null:
		neck.rotation_degrees = Vector3(0.8 * sin(turn * 2.0), 0.0, 1.4 * sin(turn))
	var tail := assembler.rig_ref("tail_mount")
	if tail != null:
		tail.rotation_degrees = Vector3(3.0 * cos(turn), 16.0 * sin(turn), 0.0)
	for wing in _wings():
		var side := 1.0 if String(wing.name).ends_with("L") else -1.0
		var home: Vector3 = wing.get_meta("rest")
		wing.rotation = home + Vector3(0.0, 0.0, side * deg_to_rad(18.0) * (1.0 - cos(turn * 2.0)) * 0.5)
	for side in [1.0, -1.0]:
		var ear := assembler.rig_ref("ear_l" if side > 0.0 else "ear_r")
		if ear != null:
			ear.rotation_degrees.z = -side * _flick(fposmod(t / LOOP + (0.06 if side < 0.0 else 0.0), 1.0))
	# A camera knows when its wearer blinks; everybody else blinks by themselves.
	_blink(shut if assembler.live_face.is_empty() else 0.0)
	_carry()
	_show_extras(t)


## Ears twitch near the end of each round: out quickly, a little past home, still.
func _flick(phase: float) -> float:
	if phase < 0.70:
		return 0.0
	if phase < 0.78:
		return lerpf(0.0, 12.0, smoothstep(0.70, 0.78, phase))
	if phase < 0.87:
		return lerpf(12.0, -4.0, smoothstep(0.78, 0.87, phase))
	return lerpf(-4.0, 0.0, smoothstep(0.87, 1.0, phase))


func _wings() -> Array[Node3D]:
	var out: Array[Node3D] = []
	var mount := assembler.rig_ref("wing_mount")
	if mount != null:
		for child in mount.get_children():
			if child is Node3D and String(child.name).begins_with("Wing"):
				if not child.has_meta("rest"):
					child.set_meta("rest", (child as Node3D).rotation)
				out.append(child)
	return out


func _blink(shut: float) -> void:
	if not is_equal_approx(assembler.blink, shut):
		assembler.set_blink(shut)
	if not _shut_shape.is_empty() and is_instance_valid(_shut_shape[0]):
		(_shut_shape[0] as MeshInstance3D).set_blend_shape_value(_shut_shape[1], shut)


## The blink an imported model was made with, if it has one.
func _find_shut_shape() -> Array:
	var model := assembler.get_node_or_null("PackMesh")
	if model == null:
		return []
	for node in model.find_children("*", "MeshInstance3D", true, false):
		var mesh_node := node as MeshInstance3D
		for shape in ["Fcl_EYE_Close", "blink", "Blink", "eyesClosed"]:
			var index := mesh_node.find_blend_shape_by_name(shape)
			if index >= 0:
				return [mesh_node, index]
	return []


# =============================================================================
# Hearts, sparkles and what it holds
# =============================================================================

## The transform of a rig node as the assembler sees it.
func _in_assembler(node: Node3D) -> Transform3D:
	var xf := Transform3D.IDENTITY
	var at: Node = node
	while at != null and at != assembler:
		xf = (at as Node3D).transform * xf
		at = at.get_parent()
	return xf


func _carry() -> void:
	if _held == null:
		return
	var chest := assembler.rig_ref("chest_front")
	if chest == null:
		return
	var at := _in_assembler(chest).origin
	if String(assembler.config.head.family) == "slime":
		# No arms and no chest: it floats before the middle of the upper blob.
		at = Vector3(0, 0.68 * float(assembler.config.body.height), 0.24)
	_held.transform = assembler.transform * Transform3D(
			Basis.from_scale(Vector3.ONE * PROP_SIZE), at + Vector3(0, 0, HELD_REACH))


func _show_extras(t: float) -> void:
	var middle: float = view.get("y", _height * 0.55)
	var half: float = view.get("span", _height * 1.1) * 0.5
	for i in _hearts.size():
		var p := fposmod(t / LOOP + 0.5 * i, 1.0)
		var heart := _hearts[i]
		heart.position = Vector3(HEARTS[i][0] + 0.04 * p, HEARTS[i][1] + 0.27 * p, 0.0) * half
		heart.position.y += middle
		heart.scale = Vector3.ONE * half * maxf(0.001, smoothstep(0.0, 0.25, p) * (1.0 - smoothstep(0.8, 1.0, p)))
	for i in _sparkles.size():
		var twinkle := (1.0 - cos(TAU * (t / LOOP + i / 3.0))) * 0.5
		_sparkles[i].position = Vector3(SPARKLES[i][0] * half, middle + SPARKLES[i][1] * half, 0.0)
		_sparkles[i].scale = Vector3.ONE * half * lerpf(0.35, 1.0, twinkle)
	if _job == null:
		return
	var phase := t / LOOP
	var wave := sin(TAU * phase)
	_job.transform = Transform3D.IDENTITY
	match String(_job.get_meta("motion")):
		"pulse":
			for i in _dots.size():
				_dots[i].scale = Vector3.ONE * (1.0 + 0.3 * maxf(0.0, sin(TAU * (phase - i / 3.0))))
			if _dots.is_empty():
				_job.scale = Vector3.ONE * (1.0 + 0.12 * maxf(0.0, wave))
		"sweep":
			_job.rotation_degrees = Vector3(0, 0, 20.0 * wave)
			_job.position.x = 0.04 * wave
		"turn":
			_job.rotation_degrees.z = 360.0 * smoothstep(0.15, 0.85, phase)
		"flip":
			_job.rotation_degrees.y = 360.0 * smoothstep(0.45, 0.85, phase)
		"tap":
			_job.rotation_degrees.z = 32.0 * (maxf(0.0, sin(TAU * phase * 2.0)) if phase < 0.5 else 0.0)
		"bounce":
			_job.position.y = 0.06 * absf(sin(TAU * phase))
		"plug":
			_job.position.x = 0.035 * wave
		"wiggle":
			_job.rotation_degrees.z = 13.0 * sin(TAU * phase * 3.0) * smoothstep(0.5, 0.7, phase) * (1.0 - smoothstep(0.85, 1.0, phase))


func _floating(spot: Array, shape: String) -> MeshInstance3D:
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE * float(spot[2])
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	mat.billboard_keep_scale = true
	mat.albedo_texture = _drawn(shape)
	mat.albedo_color = spot[3]
	var node := MeshInstance3D.new()
	node.mesh = quad
	node.material_override = mat
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(node)
	return node


## A white shape on nothing, drawn once and shared: "heart" or "sparkle".
static func _drawn(shape: String) -> ImageTexture:
	if _textures.has(shape):
		return _textures[shape]
	const SIDE := 128
	var image := Image.create_empty(SIDE, SIDE, false, Image.FORMAT_RGBA8)
	for y in SIDE:
		for x in SIDE:
			var p := Vector2(x + 0.5, y + 0.5) / SIDE * 2.0 - Vector2.ONE
			var inside := false
			if shape == "heart":
				var q := Vector2(p.x * 1.22, -p.y * 1.22 + 0.1)
				inside = pow(q.x * q.x + q.y * q.y - 1.0, 3.0) <= q.x * q.x * q.y * q.y * q.y
			else:
				# Four points: thin where the axes are far apart.
				inside = sqrt(absf(p.x)) + sqrt(absf(p.y)) <= 1.0
			image.set_pixel(x, y, Color(1, 1, 1, 1.0 if inside else 0.0))
	image.resize(SIDE >> 1, SIDE >> 1, Image.INTERPOLATE_BILINEAR)  # soft edges
	image.generate_mipmaps()
	_textures[shape] = ImageTexture.create_from_image(image)
	return _textures[shape]


static func _paint(color: Color, glow := 0.0) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.roughness = 0.45
	mat.emission_enabled = glow > 0.0
	mat.emission = color
	mat.emission_energy_multiplier = glow
	return mat


func _piece(mesh: PrimitiveMesh, mat: Material, at := Vector3.ZERO, turn := Vector3.ZERO,
		size := Vector3.ONE) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	node.mesh = mesh
	node.material_override = mat
	node.position = at
	node.rotation_degrees = turn
	node.scale = size
	_job.add_child(node)
	return node


func _ball(radius: float) -> SphereMesh:
	return CharacterAssembler.sphere(radius)


func _rod(radius: float, length: float, top := -1.0) -> CylinderMesh:
	var mesh := CylinderMesh.new()
	mesh.bottom_radius = radius
	mesh.top_radius = radius if top < 0.0 else top
	mesh.height = length
	mesh.radial_segments = 14
	mesh.rings = 1
	return mesh


func _block(x: float, y: float, z: float) -> BoxMesh:
	var mesh := BoxMesh.new()
	mesh.size = Vector3(x, y, z)
	return mesh


func _ring(inner: float, outer: float) -> TorusMesh:
	var mesh := TorusMesh.new()
	mesh.inner_radius = inner
	mesh.outer_radius = outer
	mesh.rings = 24
	mesh.ring_segments = 8
	return mesh


## About 0.2 across and centred, so every prop sits in the same pair of hands.
func _build_prop(id: String) -> void:
	_job = Node3D.new()
	_job.name = "Prop"
	_job.set_meta("motion", Char3DConfig.PROPS.get(id, "pulse"))
	_held.add_child(_job)
	var gold := _paint(GOLD, 0.25)
	var night := _paint(NIGHT)
	var violet := _paint(Color("7c4dff"), 0.3)
	var pale := _paint(Color("efe9ff"), 0.1)
	var flat := Vector3(90, 0, 0)
	match id:
		"magnifier":
			_piece(_ring(0.05, 0.066), gold, Vector3(-0.02, 0.03, 0), flat)
			var glass := _paint(Color(0.75, 0.88, 1.0, 0.35))
			glass.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			_piece(_rod(0.052, 0.006), glass, Vector3(-0.02, 0.03, 0), flat)
			_piece(_rod(0.012, 0.09), violet, Vector3(0.056, -0.046, 0), Vector3(0, 0, 45))
		"key":
			_piece(_ring(0.026, 0.044), gold, Vector3(-0.055, 0, 0), flat)
			_piece(_block(0.12, 0.018, 0.016), gold, Vector3(0.045, 0, 0))
			_piece(_block(0.016, 0.034, 0.016), gold, Vector3(0.095, -0.02, 0))
			_piece(_block(0.016, 0.026, 0.016), gold, Vector3(0.062, -0.016, 0))
		"book":
			_piece(_block(0.15, 0.17, 0.034), violet)
			_piece(_block(0.142, 0.158, 0.026), pale, Vector3(0.007, 0, 0))
			_piece(_block(0.012, 0.172, 0.038), gold, Vector3(-0.07, 0, 0))
			_piece(_ring(0.018, 0.026), gold, Vector3(0.01, 0.02, 0.018), flat)
		"hammer":
			_piece(_rod(0.012, 0.19), violet, Vector3(0, -0.02, 0))
			_piece(_rod(0.028, 0.11), gold, Vector3(0, 0.075, 0), Vector3(0, 0, 90))
		"shield":
			_piece(_rod(0.082, 0.02), gold, Vector3(0, 0.02, 0), flat)
			_piece(_rod(0.07, 0.024), violet, Vector3(0, 0.02, 0), flat)
			var point := PrismMesh.new()
			point.size = Vector3(0.15, 0.085, 0.02)
			_piece(point, gold, Vector3(0, -0.057, -0.001), Vector3(0, 0, 180))
			_piece(_block(0.014, 0.036, 0.008), pale, Vector3(-0.018, 0.008, 0.016), Vector3(0, 0, 45))
			_piece(_block(0.014, 0.066, 0.008), pale, Vector3(0.012, 0.02, 0.016), Vector3(0, 0, -40))
		"rocket":
			_piece(_rod(0.034, 0.11), pale, Vector3(0, -0.005, 0))
			_piece(_rod(0.034, 0.055, 0.0), violet, Vector3(0, 0.077, 0))
			_piece(_ball(0.016), night, Vector3(0, 0.015, 0.027))
			for side in [-1.0, 1.0]:
				_piece(_block(0.028, 0.045, 0.01), gold, Vector3(side * 0.042, -0.045, 0), Vector3(0, 0, side * 18.0))
			_piece(_rod(0.0, 0.04, 0.02), _paint(Color("ff9d3c"), 0.8), Vector3(0, -0.08, 0))
		"plug":
			_piece(_rod(0.042, 0.06), violet, Vector3(-0.01, 0, 0), Vector3(0, 0, 90))
			for side in [-1.0, 1.0]:
				_piece(_rod(0.007, 0.045), gold, Vector3(0.042, side * 0.018, 0), Vector3(0, 0, 90))
			_piece(_rod(0.011, 0.06), night, Vector3(-0.068, 0, 0), Vector3(0, 0, 90))
		"gamepad":
			_piece(_block(0.12, 0.058, 0.032), violet)
			for side in [-1.0, 1.0]:
				_piece(_ball(0.036), violet, Vector3(side * 0.066, -0.012, 0), Vector3.ZERO, Vector3(1, 1.15, 0.6))
			_piece(_block(0.034, 0.01, 0.01), pale, Vector3(-0.045, 0.006, 0.02))
			_piece(_block(0.01, 0.034, 0.01), pale, Vector3(-0.045, 0.006, 0.02))
			_piece(_ball(0.008), gold, Vector3(0.036, -0.002, 0.02))
			_piece(_ball(0.008), gold, Vector3(0.056, 0.014, 0.02))
		"message":
			_piece(_block(0.17, 0.11, 0.022), pale)
			_piece(_rod(0.0, 0.04, 0.022), pale, Vector3(-0.045, -0.068, 0), Vector3(0, 0, -12))
			for i in 3:
				_piece(_ball(0.011), violet, Vector3(0.042 * (i - 1), 0, 0.013))
		_:  # the mesh orb
			_piece(_ball(0.085), night)
			_piece(_ring(0.082, 0.092), gold, Vector3.ZERO, flat)
			for dot in [[-0.034, 0.024, "7c4dff"], [0.034, 0.024, "b388ff"], [0.0, -0.036, "fcf434"]]:
				_dots.append(_piece(_ball(0.026), _paint(Color(dot[2]), 0.12), Vector3(dot[0], dot[1], 0.066)))
