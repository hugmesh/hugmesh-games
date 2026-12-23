class_name CharForgeModelPose
extends RefCounted

# Imported models arrive with their arms straight out. This lowers them, or puts
# both hands on what the character holds, by turning the shoulder and elbow
# joints, and closes the eyes with the model's own blink. Nothing is reshaped.

## What CharForgeMount calls the model it puts under the assembler.
const MODEL_NODE := "PackMesh"

## Bone names by joint, lower case without separators; {s} is left/right or l/r.
const BONES := {
	"upper": ["{side}upperarm", "upperarm{s}", "mixamorig{side}arm"],
	"lower": ["{side}lowerarm", "lowerarm{s}", "mixamorig{side}forearm"],
	"hand": ["{side}hand", "hand{s}", "mixamorig{side}hand"],
}
## How relaxed arms hang, as directions for the body's left side.
const UPPER_HANGS := Vector3(0.26, -1.0, -0.02)
const LOWER_HANGS := Vector3(0.10, -1.0, 0.22)
## From the held thing's middle to the left wrist.
const WRIST_BESIDE := Vector3(0.155, -0.045, -0.05)

var _skeleton: Skeleton3D = null
var _to_model := Transform3D.IDENTITY
## One {upper, lower, hand} of bone indices per arm.
var _arms: Array[Dictionary] = []
## [mesh, blend shape index, weight when shut]
var _eyelids: Array = []


## `model` as seen by its parent.
func _init(model: Node3D) -> void:
	_find_eyelids(model)
	for found in model.find_children("*", "Skeleton3D", true, false):
		var arms := _find_arms(found)
		if arms.size() == 2:
			_skeleton = found
			_arms = arms
			break
	var at: Node = _skeleton
	while at is Node3D:
		_to_model = (at as Node3D).transform * _to_model
		if at == model:
			break
		at = at.get_parent()


func has_arms() -> bool:
	return not _arms.is_empty()


## Free to carry something: some models come with a sword and shield in hand.
func has_free_hands() -> bool:
	if _arms.is_empty():
		return false
	for i in _skeleton.get_bone_count():
		if _skeleton.get_bone_name(i).to_lower().begins_with("handslot"):
			return false
	return true


## Where to hold something: before the chest, `out` in front of the middle.
func chest(out: float) -> Vector3:
	var left := _at(_arms[0].upper)
	var right := _at(_arms[1].upper)
	var arm := left.distance_to(_at(_arms[0].lower)) + _at(_arms[0].lower).distance_to(_at(_arms[0].hand))
	var middle := (left + right) * 0.5
	return Vector3(middle.x, middle.y - arm * 0.5, maxf(out, middle.z + arm * 0.4))


func hang() -> void:
	for arm in _arms:
		_reset(arm)
		var side := signf(_at(arm.upper).x)
		_aim(arm.upper, arm.lower, UPPER_HANGS * Vector3(side, 1, 1))
		_aim(arm.lower, arm.hand, LOWER_HANGS * Vector3(side, 1, 1))


func hold(thing: Vector3) -> void:
	for arm in _arms:
		_reset(arm)
		var shoulder := _at(arm.upper)
		var side := signf(shoulder.x)
		var upper := shoulder.distance_to(_at(arm.lower))
		var lower := _at(arm.lower).distance_to(_at(arm.hand))
		var reach := thing + WRIST_BESIDE * Vector3(side, 1, 1) - shoulder
		reach = reach.limit_length((upper + lower) * 0.98)
		# The elbow: `along` the line to the wrist, then out to the side and down.
		var span := reach.length()
		var along := (upper * upper - lower * lower + span * span) / (2.0 * span)
		var out := sqrt(maxf(upper * upper - along * along, 0.0))
		var bend := Vector3(side * 0.7, -0.7, -0.3).slide(reach.normalized()).normalized()
		_aim(arm.upper, arm.lower, reach.normalized() * along + bend * out)
		_aim(arm.lower, arm.hand, shoulder + reach - _at(arm.lower))


func blink(shut: float) -> void:
	for lid in _eyelids:
		if is_instance_valid(lid[0]):
			(lid[0] as MeshInstance3D).set_blend_shape_value(lid[1], shut * float(lid[2]))


func can_blink() -> bool:
	return not _eyelids.is_empty()


## A joint's place, as the model's parent sees it.
func _at(bone: int) -> Vector3:
	return _to_model * _skeleton.get_bone_global_pose(bone).origin


func _reset(arm: Dictionary) -> void:
	_skeleton.reset_bone_pose(arm.upper)
	_skeleton.reset_bone_pose(arm.lower)


## Turn `bone` the short way round, until `next` lies in `direction` from it.
func _aim(bone: int, next: int, direction: Vector3) -> void:
	var into := _to_model.basis.inverse()
	var pose := _skeleton.get_bone_global_pose(bone)
	var now := (_skeleton.get_bone_global_pose(next).origin - pose.origin).normalized()
	var turned := Quaternion(now, (into * direction).normalized()) * pose.basis.get_rotation_quaternion()
	var parent := _skeleton.get_bone_parent(bone)
	var above := _skeleton.get_bone_global_pose(parent).basis.get_rotation_quaternion() if parent >= 0 else Quaternion.IDENTITY
	_skeleton.set_bone_pose_rotation(bone, above.inverse() * turned)


static func _find_arms(skeleton: Skeleton3D) -> Array[Dictionary]:
	var by_name := {}
	for i in skeleton.get_bone_count():
		var plain := skeleton.get_bone_name(i).to_lower()
		for mark in ["_", ".", "-", ":", " "]:
			plain = plain.replace(mark, "")
		by_name[plain] = i
	var arms: Array[Dictionary] = []
	for side in ["left", "right"]:
		var arm := {}
		for joint in BONES:
			for pattern: String in BONES[joint]:
				var bone: int = by_name.get(pattern.format({"side": side, "s": side[0]}), -1)
				if bone >= 0:
					arm[joint] = bone
					break
		if arm.size() == BONES.size():
			arms.append(arm)
	return arms


## A VRM says how it blinks in an animation of that name; other models may have a
## shape that is called so.
func _find_eyelids(model: Node3D) -> void:
	for found in model.find_children("*", "AnimationPlayer", true, false):
		var player := found as AnimationPlayer
		if not player.has_animation("blink"):
			continue
		var blinking := player.get_animation("blink")
		var from := player.get_node_or_null(player.root_node)
		for track in blinking.get_track_count():
			if from == null or blinking.track_get_type(track) != Animation.TYPE_BLEND_SHAPE:
				continue
			var path := blinking.track_get_path(track)
			var mesh := from.get_node_or_null(NodePath(path.get_concatenated_names())) as MeshInstance3D
			var shape := mesh.find_blend_shape_by_name(path.get_concatenated_subnames()) if mesh != null else -1
			if shape >= 0 and blinking.track_get_key_count(track) > 0:
				var last := blinking.track_get_key_count(track) - 1
				_eyelids.append([mesh, shape, float(blinking.track_get_key_value(track, last))])
		if not _eyelids.is_empty():
			return
	for found in model.find_children("*", "MeshInstance3D", true, false):
		for shape in (found as MeshInstance3D).get_blend_shape_count():
			var called := String((found as MeshInstance3D).mesh.get_blend_shape_name(shape)).to_lower()
			if called.ends_with("blink") or called.ends_with("eyesclosed"):
				_eyelids.append([found, shape, 1.0])
				return
