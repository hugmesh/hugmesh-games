class_name CharForgeFaceMap
extends RefCounted

# Where the face is in a picture of a character.
#
# A flat picture has no jaw to open, so whoever makes one writes down where the
# mouth and eyes ended up, and whoever shows it draws the talking mouth there.
# The note travels inside the PNG itself, in a `hug-face` text chunk:
#
#   {"v":1,"mouth":[x,y,w,h],"eyes":[[x,y,w,h],...],"line":"#rrggbb","skin":"#rrggbb"}
#
# Boxes are [left, top, width, height] as fractions of the picture. Only `mouth`
# is required. The web side reads and writes the same note (face-map.ts).

const KEYWORD := "hug-face"
const MAX_TEXT := 2048
const PNG_MAGIC: Array = [137, 80, 78, 71, 13, 10, 26, 10]


## The face note of a PNG, checked and clamped, or {} when there is none.
static func read(png: PackedByteArray) -> Dictionary:
	if png.size() < 20 or Array(png.slice(0, 8)) != PNG_MAGIC:
		return {}
	var at := 8
	while at + 12 <= png.size():
		var length := _u32(png, at)
		if length < 0 or at + 12 + length > png.size():
			return {}
		var kind := png.slice(at + 4, at + 8).get_string_from_ascii()
		if kind == "IDAT" or kind == "IEND":
			return {}
		if kind == "tEXt" and length <= MAX_TEXT:
			var body := png.slice(at + 8, at + 8 + length)
			var split := body.find(0)
			if split > 0 and body.slice(0, split).get_string_from_ascii() == KEYWORD:
				return clean(JSON.parse_string(body.slice(split + 1).get_string_from_ascii()))
		at += 12 + length
	return {}


## The same PNG carrying `face`, which must already be in the shape `clean`
## accepts. Anything that is not a PNG comes back unchanged.
static func write(png: PackedByteArray, face: Dictionary) -> PackedByteArray:
	if png.size() < 33 or Array(png.slice(0, 8)) != PNG_MAGIC:
		return png
	var body := "tEXt".to_ascii_buffer() + KEYWORD.to_ascii_buffer()
	body.append(0)
	body.append_array(JSON.stringify(face).to_ascii_buffer())
	var chunk := _be32(body.size() - 4) + body + _be32(_crc32(body))
	# Right after the signature and the header chunk, which is always 25 bytes.
	return png.slice(0, 33) + chunk + png.slice(33)


## The colour to draw a shut lid in, read off the finished picture between the
## eyes, so it is lit the way the face is. `fallback` when nothing is drawn there.
static func skin_between(eyes: Array, img: Image, fallback: String) -> String:
	if eyes.size() != 2:
		return fallback
	var a: Array = eyes[0] if eyes[0][0] < eyes[1][0] else eyes[1]
	var b: Array = eyes[1] if eyes[0][0] < eyes[1][0] else eyes[0]
	var x: float = (a[0] + a[2] + b[0]) * 0.5
	var y: float = (a[1] + a[3] * 0.3 + b[1] + b[3] * 0.3) * 0.5
	var at := Vector2i(Vector2(x, y).clamp(Vector2.ZERO, Vector2(0.999, 0.999)) * Vector2(img.get_size()))
	var color := img.get_pixelv(at)
	return "#" + color.to_html(false) if color.a > 0.95 else fallback


## A trusted note from an untrusted one, or {} when it names no usable mouth.
static func clean(raw: Variant) -> Dictionary:
	if not (raw is Dictionary) or raw.get("v") != 1.0 and raw.get("v") != 1:
		return {}
	var mouth: Variant = _box(raw.get("mouth"))
	if mouth == null:
		return {}
	var out := {"mouth": mouth, "eyes": [], "line": Color("#2f2f2f"), "skin": null}
	var eyes: Variant = raw.get("eyes")
	if eyes is Array:
		for row in eyes.slice(0, 2):
			var eye: Variant = _box(row)
			if eye != null:
				out.eyes.append(eye)
	for key in ["line", "skin"]:
		var hex: Variant = raw.get(key)
		if hex is String and hex.length() == 7 and hex.begins_with("#") and Color.html_is_valid(hex):
			out[key] = Color.html(hex)
	return out


static func _box(raw: Variant) -> Variant:
	if not (raw is Array) or raw.size() != 4:
		return null
	for v in raw:
		if not (v is float or v is int) or not is_finite(float(v)):
			return null
	var box := Rect2(raw[0], raw[1], raw[2], raw[3])
	if box.size.x < 0.005 or box.size.y < 0.001 or not Rect2(0, 0, 1, 1).encloses(box):
		return null
	return box


static func _be32(v: int) -> PackedByteArray:
	return PackedByteArray([(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF])


static func _crc32(data: PackedByteArray) -> int:
	var crc := 0xFFFFFFFF
	for byte in data:
		crc ^= byte
		for i in 8:
			crc = (crc >> 1) ^ 0xEDB88320 if crc & 1 else crc >> 1
	return crc ^ 0xFFFFFFFF


static func _u32(b: PackedByteArray, at: int) -> int:
	return (b[at] << 24) | (b[at + 1] << 16) | (b[at + 2] << 8) | b[at + 3]


## The moving face for a picture with this note: a material to set as the
## `next_pass` of the one that shows the picture. Drive `openness` and `blink`.
static func overlay(face: Dictionary, picture: Texture2D, billboard := false) -> ShaderMaterial:
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/talking_plate.gdshader")
	mat.render_priority = 1
	mat.set_shader_parameter("billboard", billboard)
	mat.set_shader_parameter("picture", picture)
	mat.set_shader_parameter("aspect", float(picture.get_width()) / maxf(picture.get_height(), 1.0))
	mat.set_shader_parameter("mouth", _vec(face.mouth))
	mat.set_shader_parameter("line_color", face.line)
	if face.skin != null:
		# Without the colour of the lid there is nothing honest to blink with.
		mat.set_shader_parameter("skin_color", face.skin)
		for i in mini(face.eyes.size(), 2):
			mat.set_shader_parameter(["eye_a", "eye_b"][i], _vec(face.eyes[i]))
	return mat


static func _vec(box: Rect2) -> Vector4:
	return Vector4(box.position.x, box.position.y, box.size.x, box.size.y)
