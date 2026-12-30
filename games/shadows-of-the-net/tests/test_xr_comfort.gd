extends "res://tests/test_case.gd"

# Standing or seated in VR, and putting yourself back at your place.

const XrComfort := preload("res://scripts/xr_comfort.gd")


func suite_name() -> String:
	return "VR comfort (sit or stand, recentre)"


func plan() -> int:
	return 13


func run() -> void:
	var c := XrComfort.new()
	not_ok(c.seated, "everybody starts standing")
	eq(c.update(0.1, false, false), "", "nothing pressed does nothing")
	eq(c.update(0.1, false, true), "flip", "a click on the stick flips to sitting")
	ok(c.seated, "and they are seated")
	eq(c.update(0.1, false, true), "", "holding the click does not flip again")
	eq(c.update(0.1, false, false), "", "let go")
	eq(c.update(0.1, false, true), "flip", "the next click stands them up")
	not_ok(c.seated, "standing again")

	eq(c.update(0.5, true, false), "", "a short press does not recentre")
	eq(c.update(0.4, true, false), "recenter", "holding it long enough does")
	eq(c.update(0.4, true, false), "", "and only once per hold")

	c.seated = true
	almost(c.rig_height(0.3), XrComfort.SEATED_EYE - 0.3, "seated, the rig lifts the eyes to the seat")
	var path := "user://xr_comfort_test.cfg"
	c.save_choice(path)
	var again := XrComfort.new()
	again.load_choice(path)
	ok(again.seated, "the choice is remembered")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
