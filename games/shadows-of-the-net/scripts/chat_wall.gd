extends MeshInstance3D

# The monitor that shows the chat this room belongs to. The host page draws the
# chat (it has the fonts and the emoji; this build has neither) and sends a
# picture each time it changes. Until one comes there is no monitor: a room that
# is a game session has no chat.

const MediaSurfaces := preload("res://scripts/media_surfaces.gd")
const FRAME := 0.07

var _material := StandardMaterial3D.new()
var _texture := ImageTexture.new()


func _ready() -> void:
	visible = false
	_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_material.albedo_texture = _texture
	_material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	material_override = _material
	var box := BoxMesh.new()
	var size: Vector2 = (mesh as QuadMesh).size
	box.size = Vector3(size.x + FRAME * 2.0, size.y + FRAME * 2.0, 0.06)
	var back := StandardMaterial3D.new()
	back.albedo_color = Color(0.03, 0.04, 0.07)
	back.roughness = 0.5
	var case := MeshInstance3D.new()
	case.mesh = box
	case.material_override = back
	case.position.z = -0.035
	add_child(case)


## False when the bytes are no picture; the last good one then stays.
func show_picture(bytes: PackedByteArray) -> bool:
	var img := MediaSurfaces.decode_image(bytes)
	if img == null:
		return false
	img.convert(Image.FORMAT_RGB8)
	img.generate_mipmaps()
	if _texture.get_size() == Vector2(img.get_size()):
		_texture.update(img)
	else:
		_texture.set_image(img)
	visible = true
	return true


func clear() -> void:
	visible = false
