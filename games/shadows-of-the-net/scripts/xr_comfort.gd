extends RefCounted

# What a VR player chooses about how they sit in the room: standing or seated, and
# a way to put themselves back at their place. The choice is kept for next time.

## How long the button is held to put the wearer back at their place, seconds.
const HOLD := 0.8
## Eye height above the floor of somebody sitting on a seat, metres.
const SEATED_EYE := 1.2
const FILE := "user://xr_comfort.cfg"

## Sitting still: no walking about, and the headset's height is the seat's.
var seated := false
## Turning with the right stick: smoothly, or in jumps (which some find easier on the stomach).
var smooth_turning := true

var _held := 0.0
var _pressed := false
var _fired := false
var _turn_pressed := false


## One frame. `hold` is the recentre button, `flip` the stick click that
## switches between standing and sitting. Returns "recenter", "flip" or "".
func update(delta: float, hold: bool, flip: bool) -> String:
	var result := ""
	if flip and not _pressed:
		seated = not seated
		result = "flip"
	_pressed = flip
	if hold:
		_held += delta
		if _held >= HOLD and not _fired:
			_fired = true
			result = "recenter"
	else:
		_held = 0.0
		_fired = false
	return result


## The rig's height for a headset whose camera is `camera_y` above the rig,
## so that seated eyes are at the seat's eye height. Standing needs no lift.
## The right stick's click switches between smooth turning and jumps. True on the click that did.
func turn_click(pressed: bool) -> bool:
	var fresh := pressed and not _turn_pressed
	_turn_pressed = pressed
	if fresh:
		smooth_turning = not smooth_turning
	return fresh


func rig_height(camera_y: float) -> float:
	return SEATED_EYE - camera_y if seated else 0.0


func load_choice(path: String = FILE) -> void:
	var cfg := ConfigFile.new()
	if cfg.load(path) == OK:
		seated = bool(cfg.get_value("xr", "seated", false))
		smooth_turning = bool(cfg.get_value("xr", "smooth_turning", true))


func save_choice(path: String = FILE) -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("xr", "seated", seated)
	cfg.set_value("xr", "smooth_turning", smooth_turning)
	cfg.save(path)
