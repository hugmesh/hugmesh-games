extends RefCounted

# Getting about in VR with the thumbsticks, on top of the wearer's own steps:
# left walks the way they look, right turns them in jumps. Turning smoothly makes
# many people sick.

const SPEED := 2.0
const DEAD := 0.2
const TURN := deg_to_rad(30.0)
## The stick has to come back this far before it turns them again.
const TURN_ON := 0.7
const TURN_OFF := 0.4
## Smooth turning, radians a second at full push.
const SMOOTH_SPEED := deg_to_rad(100.0)
const ROOM_RADIUS := 8.6
const TABLE_RADIUS := 2.6

var _turned := false


## Where to go this frame, in the room, for somebody who looks along `yaw`. Up on
## the stick is ahead.
func step(stick: Vector2, yaw: float, delta: float) -> Vector3:
	var push := clampf((stick.length() - DEAD) / (1.0 - DEAD), 0.0, 1.0)
	if push <= 0.0 or not stick.is_finite():
		return Vector3.ZERO
	var way := stick.normalized()
	var ahead := Vector3(sin(yaw), 0, cos(yaw))
	var left := Vector3(ahead.z, 0, -ahead.x)
	return (ahead * way.y - left * way.x) * push * SPEED * delta


## How far to turn this frame: one jump for each push to the side.
func turn(stick: Vector2) -> float:
	if absf(stick.x) < TURN_OFF:
		_turned = false
	elif absf(stick.x) > TURN_ON and not _turned:
		_turned = true
		return -signf(stick.x) * TURN
	return 0.0


## Turning smoothly: how far to turn this frame, the further the stick the faster.
func smooth_turn(stick: Vector2, delta: float) -> float:
	var push := clampf((absf(stick.x) - DEAD) / (1.0 - DEAD), 0.0, 1.0)
	if push <= 0.0 or not is_finite(stick.x):
		return 0.0
	return -signf(stick.x) * push * SMOOTH_SPEED * delta


## The nearest spot to `to` that is inside the room and not in the table.
static func keep_inside(to: Vector3) -> Vector3:
	var r := Vector2(to.x, to.z).length()
	if r > ROOM_RADIUS:
		return Vector3(to.x, 0, to.z) * (ROOM_RADIUS / r)
	if r < TABLE_RADIUS:
		return Vector3(to.x, 0, to.z) * (TABLE_RADIUS / r) if r > 0.001 else Vector3(0, 0, TABLE_RADIUS)
	return Vector3(to.x, 0, to.z)
