extends Node

# Reads the wearer's body from the headset. Hands and head come from the engine.
# The body does not: Godot's web build knows WebXR hands but not WebXR bodies, so
# a few lines of script in the page collect those joints next to it.
#
# What a headset cannot see, it leaves out, and the frame says so in its flags.
# A Quest 3 works out the legs from the rest of the body; it has no camera on
# them, and none on the face.

const BodyFrame := preload("res://scripts/body_frame.gd")

## In the order the script below sends them.
enum {HIPS, CHEST, NECK, SHOULDER_L, SHOULDER_R, ELBOW_L, ELBOW_R, WRIST_L, WRIST_R,
		KNEE_L, KNEE_R, ANKLE_L, ANKLE_R, BALL_L, BALL_R,
		MIDDLE_L, MIDDLE_R, INDEX_L, INDEX_R, LITTLE_L, LITTLE_R, JOINTS}
const JOINT_NAMES := ["hips", "chest", "neck", "left-arm-upper", "right-arm-upper",
		"left-arm-lower", "right-arm-lower", "left-hand-wrist", "right-hand-wrist",
		"left-lower-leg", "right-lower-leg", "left-foot-ankle", "right-foot-ankle",
		"left-foot-ball", "right-foot-ball",
		"left-hand-middle-phalanx-proximal", "right-hand-middle-phalanx-proximal",
		"left-hand-index-phalanx-proximal", "right-hand-index-phalanx-proximal",
		"left-hand-little-phalanx-proximal", "right-hand-little-phalanx-proximal"]
## Somebody who puts the headset on in a chair is not a very short person.
const LEAST_EYE_HEIGHT := 1.45
const MOST_EYE_HEIGHT := 2.1
## Eyes to where the neck begins, and how far the hips are behind the eyes, both
## in eye heights.
const EYES_AHEAD := 0.065
## A hand that leaves the cameras' sight stays frozen where it was last seen,
## while the body goes on with the arm. Further apart than this, the hand is old.
const HAND_IS_OLD := 0.15
## How far fingers nobody can see are bent: like those of a hand at rest.
const AT_REST := 0.3
const FINGER_BEND := [1.4, 3.6, 3.6, 3.6, 3.6]

## The wearer's eye height when they stand, in metres.
var eye_height := 0.0
## Where the hips are over the floor and which way they face, in the headset's
## own space: x, z, yaw. Forward is +Z, as everywhere in the room.
var standing := Vector3.ZERO

var _camera: XRCamera3D = null
var _origin: XROrigin3D = null
var _controllers: Array[XRController3D] = []
var _shim: JavaScriptObject = null
var _yaw := 0.0
## Seen by a camera that stands still: turn the shoulders within the frame rather
## than the frame with them.
var faces_front := false
var _started := false


func setup(origin: XROrigin3D) -> void:
	_origin = origin
	_camera = origin.get_node("XRCamera")
	_controllers = [origin.get_node("LeftHand"), origin.get_node("RightHand")]


func start() -> void:
	_started = false
	eye_height = 0.0


## Must run before the session is asked for: it listens in on the request.
static func install() -> void:
	if not OS.has_feature("web"):
		return
	JavaScriptBridge.eval("""
(function() {
	if (window.SotnBody || !navigator.xr) return;
	var NAMES = %s, joints = null, seen = 0;
	window.SotnBody = { read: function() { return joints && performance.now() - seen < 250 ? joints.buffer : null; } };
	var ask = navigator.xr.requestSession.bind(navigator.xr);
	navigator.xr.requestSession = async function(mode, options) {
		var session = await ask(mode, options), space = null;
		if (mode !== 'immersive-vr') return session;
		var place = session.requestReferenceSpace.bind(session);
		session.requestReferenceSpace = async function(type) {
			var got = await place(type);
			if (type !== 'viewer') space = got;
			return got;
		};
		function look(frame) {
			var body = null;
			try { body = frame.body; } catch (e) { return; }
			if (!body || !space) return;
			var out = new Float32Array(NAMES.length * 4), any = false;
			NAMES.forEach(function(name, i) {
				var joint = body.get(name), pose = joint && frame.getPose(joint, space);
				if (!pose) return;
				var p = pose.transform.position;
				out.set([p.x, p.y, p.z, 1], i * 4);
				any = true;
			});
			if (any) { joints = out; seen = performance.now(); }
		}
		// In the game's own callback: the joints belong to the frame it draws.
		var draw = session.requestAnimationFrame.bind(session);
		session.requestAnimationFrame = function(callback) {
			return draw(function(t, frame) { look(frame); callback(t, frame); });
		};
		session.addEventListener('end', function() { joints = null; });
		return session;
	};
})();""" % JSON.stringify(JOINT_NAMES), true)


## The wearer right now. Call it once a frame while VR runs; null until the
## headset knows where it is.
func sample(delta: float) -> RefCounted:
	var scale := _origin.world_scale
	var head := Transform3D(_camera.basis.orthonormalized(), _camera.position / scale)
	if head.origin == Vector3.ZERO or not head.is_finite():
		return null
	var hands: Array[PackedVector3Array] = [_hand("/user/hand_tracker/left"), _hand("/user/hand_tracker/right")]
	var grips: Array[Transform3D] = []
	for controller in _controllers:
		grips.append(Transform3D(controller.basis.orthonormalized(), controller.position / scale)
				if controller.get_has_tracking_data() else Transform3D())
	return build(delta, head, hands, grips, _body())


## The same from plain numbers, in metres.
##   hands  the 26 points of XRHandTracker for each side, or none
##   grips  where each controller is held, or an identity transform
##   body   a point per JOINT_NAMES entry with w = 1 when it was seen, or none
func build(delta: float, head: Transform3D, hands: Array[PackedVector3Array],
		grips: Array[Transform3D], body: PackedVector4Array) -> RefCounted:
	var frame := BodyFrame.new()
	var tall := clampf(head.origin.y, LEAST_EYE_HEIGHT, MOST_EYE_HEIGHT)
	if not _started:
		eye_height = tall
	elif tall > eye_height:
		# Slowly, or a jump would make them a taller person.
		eye_height = move_toward(eye_height, tall, delta * 0.2)

	# A headset looks down its own -Z.
	var look := -head.basis.z
	var upright := head.basis.y
	# Straight up or down the direction says nothing; the crown or chin does.
	var facing := look + upright * -signf(look.y) * smoothstep(0.6, 0.95, absf(look.y)) * 2.0
	var head_yaw := atan2(facing.x, facing.z)

	var seen := func(joint: int) -> bool: return joint < body.size() and body[joint].w > 0.5
	var at := func(joint: int) -> Vector3: return Vector3(body[joint].x, body[joint].y, body[joint].z)
	var torso: bool = seen.call(HIPS) and seen.call(NECK) and seen.call(SHOULDER_L) and seen.call(SHOULDER_R)
	var hips := Vector3(head.origin.x, 0, head.origin.z) - Vector3(sin(head_yaw), 0, cos(head_yaw)) * EYES_AHEAD * eye_height
	var spine := Basis.IDENTITY
	if torso:
		frame.flags |= BodyFrame.TORSO
		hips = at.call(HIPS)
		var up: Vector3 = (at.call(NECK) - hips).normalized()
		var left: Vector3 = at.call(SHOULDER_L) - at.call(SHOULDER_R)
		spine = _basis(up, left.cross(up))
		var flat := spine.z if absf(spine.z.y) < 0.8 else spine.y * -signf(spine.z.y)
		_yaw = atan2(flat.x, flat.z)
	else:
		# The shoulders follow once the head turns further than a neck does.
		var turn := angle_difference(_yaw, head_yaw)
		_yaw = head_yaw - clampf(turn, -0.7, 0.7) * exp(-delta * 1.5) if _started else head_yaw
		spine = Basis(Vector3.UP, _yaw)
	_yaw = 0.0 if faces_front else wrapf(_yaw, -PI, PI)
	_started = true
	standing = Vector3(hips.x, hips.z, _yaw)

	var here := Transform3D(Basis(Vector3.UP, _yaw), Vector3(hips.x, 0, hips.z)).affine_inverse()
	var put := func(slot: int, point: Vector3) -> void: frame.points[slot] = here * point / eye_height
	var turn_to := func(slot: int, basis: Basis) -> void:
		frame.turns[slot] = (here.basis * basis).get_rotation_quaternion()
	put.call(BodyFrame.HEAD, head.origin)
	# Turned round, so that +Z is where the face looks.
	turn_to.call(BodyFrame.TURN_HEAD, head.basis * Basis(Vector3.UP, PI))
	turn_to.call(BodyFrame.TURN_TORSO, spine)
	for side in 2:
		_arm(frame, side, hands[side], grips[side], seen, at, put, turn_to)
	if seen.call(ANKLE_L) and seen.call(ANKLE_R) and seen.call(KNEE_L) and seen.call(KNEE_R):
		frame.flags |= BodyFrame.LEGS
		for side in 2:
			var ankle: Vector3 = at.call(ANKLE_L + side)
			put.call(BodyFrame.KNEE_L + side, at.call(KNEE_L + side))
			put.call(BodyFrame.ANKLE_L + side, ankle)
			var toes := spine.z
			if seen.call(BALL_L + side):
				# The ball of a foot lies lower than its ankle when it stands flat.
				toes = at.call(BALL_L + side) + Vector3(0, 0.05 * eye_height, 0) - ankle
			turn_to.call(BodyFrame.TURN_FOOT_L + side, _basis_forward(toes))
	return frame


## A hand from the best source there is: seen by the cameras, else holding a
## controller, else where the body tracking thinks the wrist is.
func _arm(frame: RefCounted, side: int, hand: PackedVector3Array, grip: Transform3D,
		seen: Callable, at: Callable, put: Callable, turn_to: Callable) -> void:
	var flag: int = BodyFrame.HAND_L << side
	if seen.call(ELBOW_L + side):
		put.call(BodyFrame.ELBOW_L + side, at.call(ELBOW_L + side))
	var body_wrist: bool = seen.call(WRIST_L + side) and seen.call(ELBOW_L + side)
	if hand.size() == XRHandTracker.HAND_JOINT_MAX and not (body_wrist
			and hand[XRHandTracker.HAND_JOINT_WRIST].distance_to(at.call(WRIST_L + side)) > HAND_IS_OLD):
		var wrist := hand[XRHandTracker.HAND_JOINT_WRIST]
		var along := hand[XRHandTracker.HAND_JOINT_MIDDLE_FINGER_PHALANX_PROXIMAL] - wrist
		var across := hand[XRHandTracker.HAND_JOINT_INDEX_FINGER_PHALANX_PROXIMAL] \
				- hand[XRHandTracker.HAND_JOINT_PINKY_FINGER_PHALANX_PROXIMAL]
		frame.flags |= flag
		put.call(BodyFrame.WRIST_L + side, wrist)
		turn_to.call(BodyFrame.TURN_HAND_L + side, _basis(along, across))
		for finger in 5:
			frame.curls[side * 5 + finger] = _bend(hand, finger)
	elif grip != Transform3D():
		# A grip is the hand laid flat, palm down: -Z along the fingers and x across it.
		# The thumb is on the inside, which is x for the left hand and -x for the right.
		var along := grip.basis.z * -1.0
		var thumb := grip.basis.x * (1.0 if side == 0 else -1.0)
		frame.flags |= flag
		put.call(BodyFrame.WRIST_L + side, grip.origin - along * 0.07)
		turn_to.call(BodyFrame.TURN_HAND_L + side, _basis(along, thumb))
		for finger in 5:
			frame.curls[side * 5 + finger] = 0.75
	elif body_wrist:
		var wrist: Vector3 = at.call(WRIST_L + side)
		var along: Vector3 = wrist - at.call(ELBOW_L + side)
		# Only the knuckles tell which way the palm is turned.
		var thumb := Basis(Vector3.UP, _yaw).z
		if seen.call(MIDDLE_L + side) and seen.call(INDEX_L + side) and seen.call(LITTLE_L + side):
			along = at.call(MIDDLE_L + side) - wrist
			thumb = at.call(INDEX_L + side) - at.call(LITTLE_L + side)
		frame.flags |= flag
		put.call(BodyFrame.WRIST_L + side, wrist)
		turn_to.call(BodyFrame.TURN_HAND_L + side, _basis(along, thumb))
		for finger in 5:
			frame.curls[side * 5 + finger] = AT_REST


## How far a finger is bent, 0..1, from its joints alone.
func _bend(hand: PackedVector3Array, finger: int) -> float:
	var first := XRHandTracker.HAND_JOINT_THUMB_METACARPAL
	var count := 4
	if finger > 0:
		first = XRHandTracker.HAND_JOINT_INDEX_FINGER_METACARPAL + (finger - 1) * 5
		count = 5
	var total := 0.0
	for i in range(first + 1, first + count - 1):
		var before := hand[i] - hand[i - 1]
		var after := hand[i + 1] - hand[i]
		if before.length_squared() > 1e-8 and after.length_squared() > 1e-8:
			total += before.angle_to(after)
	return clampf(total / float(FINGER_BEND[finger]), 0.0, 1.0)


## y along `up`, z as near to `front` as that allows.
static func _basis(up: Vector3, front: Vector3) -> Basis:
	var y := up.normalized() if up.length_squared() > 1e-8 else Vector3.UP
	var z := front - y * front.dot(y)
	if z.length_squared() < 1e-8:
		z = y.cross(Vector3.RIGHT if absf(y.x) < 0.9 else Vector3.UP)
	z = z.normalized()
	return Basis(y.cross(z), y, z)


## z along `front`, y as near to up as that allows.
static func _basis_forward(front: Vector3) -> Basis:
	var z := front.normalized() if front.length_squared() > 1e-8 else Vector3.BACK
	var x := Vector3.UP.cross(z)
	x = x.normalized() if x.length_squared() > 1e-6 else Vector3.RIGHT
	return Basis(x, z.cross(x), z)


func _hand(path: String) -> PackedVector3Array:
	var out := PackedVector3Array()
	var tracker := XRServer.get_tracker(path) as XRHandTracker
	if tracker == null or not tracker.has_tracking_data:
		return out
	for joint in XRHandTracker.HAND_JOINT_MAX:
		out.append(tracker.get_hand_joint_transform(joint).origin)
	return out


func _body() -> PackedVector4Array:
	var out := PackedVector4Array()
	if not OS.has_feature("web"):
		return out
	if _shim == null:
		_shim = JavaScriptBridge.get_interface("SotnBody")
		if _shim == null:
			return out
	var buffer: Variant = _shim.read()
	if buffer == null:
		return out
	var numbers := JavaScriptBridge.js_buffer_to_packed_byte_array(buffer).to_float32_array()
	if numbers.size() != JOINTS * 4:
		return out
	for i in JOINTS:
		var p := Vector4(numbers[i * 4], numbers[i * 4 + 1], numbers[i * 4 + 2], numbers[i * 4 + 3])
		out.append(p if p.is_finite() else Vector4.ZERO)
	return out
