extends "res://tests/test_case.gd"

# REGRESSION: the host page's "Enter VR" did nothing on a real headset. Its press
# belongs to another origin, so the browser refused the room's VR request.


func suite_name() -> String:
	return "enter VR (asked for by the host page)"


func plan() -> int:
	return 6


class FakeBridge extends Node:
	var states: Array[bool] = []

	func emit_vr_state(active: bool) -> void:
		states.append(active)


func run() -> void:
	var room := await make_room()
	var bridge := FakeBridge.new()
	room.add_child(bridge)
	room.set("_chat3d", bridge)
	var button := room.get("_vr_button") as Button
	var screen := button.get_viewport_rect()
	ok(button.get_rect().size.x < 200.0, "the button starts small")

	room.call("_on_enter_vr_requested")
	ok(button.get_rect().size.x >= 400.0, "asking for VR makes the button large")
	ok(button.get_rect().get_center().distance_to(screen.get_center()) < 2.0, "and puts it in the middle")
	ok(bridge.states == [false], "the host page is told VR has not started")

	room.call("_on_xr_state", true)
	ok(button.get_rect().size.x < 200.0, "it is small again once VR runs")
	ok(screen.encloses(button.get_rect()), "and back inside the corner")
	free_room(room)
