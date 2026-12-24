extends Node

# XR bootstrap (autoload "XrBoot") — one project, three targets:
#
#   * Web export  → WebXRInterface. 'immersive-vr', reference space
#     'local-floor' with fallbacks ('bounded-floor, local-floor, local').
#     WebXR REQUIRES the session request to happen inside a browser
#     user-gesture handler, so enter_vr() is only ever called from
#     (a) the in-scene "Enter VR" button press (a real gesture inside the
#     iframe) or (b) the host page's Chat3D.enterVR() bridge call while a
#     press in this frame still counts (has_user_gesture). A press in a page
#     of another origin does not reach us, and no browser can delegate it for VR.
#   * Native (Linux/Windows PCVR) → OpenXRInterface, initialized by the
#     engine at startup (project setting xr/openxr/enabled). SteamVR /
#     Monado / WiVRn / Meta Link are all standard OpenXR runtimes.
#   * No XR available → signal never reports active; the room stays on the
#     mouse/WASD desktop camera (local_controller.gd).
#
# Emits xr_state_changed(active) on every transition so the room controller
# can swap cameras and the bridges can emit vrState(active) outward.

const XrBody := preload("res://scripts/xr_body.gd")

signal xr_state_changed(active: bool)
## A pinch or a trigger pull; `ray` is where that hand points, in the headset's
## own space, along -Z.
signal pressed(ray: Transform3D)

## True while an immersive session is running.
var xr_active := false
## True when a WebXR immersive-vr session could be offered (web only).
var web_xr_supported := false

var _webxr: WebXRInterface = null
var _openxr: XRInterface = null


func _ready() -> void:
	if OS.has_feature("web"):
		_setup_webxr()
	else:
		_setup_openxr()


# ── WebXR (browser) ──────────────────────────────────────────────────────────

func _setup_webxr() -> void:
	_webxr = XRServer.find_interface("WebXR") as WebXRInterface
	if _webxr == null:
		print("[sotn] WebXR interface not found — desktop fallback only")
		return
	_webxr.session_supported.connect(_on_webxr_session_supported)
	_webxr.session_started.connect(_on_webxr_session_started)
	_webxr.session_ended.connect(_on_webxr_session_ended)
	_webxr.session_failed.connect(_on_webxr_session_failed)
	_webxr.selectstart.connect(_on_webxr_select)
	# Async capability probe; result lands in _on_webxr_session_supported.
	_webxr.is_session_supported("immersive-vr")
	XrBody.install()


func _on_webxr_session_supported(session_mode: String, supported: bool) -> void:
	if session_mode != "immersive-vr":
		return
	web_xr_supported = supported
	print("[sotn] WebXR immersive-vr supported: %s" % supported)


## Whether the browser would still count a recent press in this frame. A press in
## an embedding page of another origin never does.
func has_user_gesture() -> bool:
	return OS.has_feature("web") and bool(JavaScriptBridge.eval(
			"!!(navigator.userActivation && navigator.userActivation.isActive)"))


## MUST be reached synchronously from a user gesture (button press in-scene,
## or a host-page call that still holds transient activation). Returns false
## when the request could not even be issued.
func enter_vr() -> bool:
	if _webxr == null or not OS.has_feature("web"):
		return false
	_webxr.session_mode = "immersive-vr"
	# Prefer a floor-referenced space; Quest browser historically mishandled
	# bounded-floor (godotengine/godot#95039, fixed Meta-side ~OS v69), so
	# local-floor is required and bounded-floor only optional.
	_webxr.requested_reference_space_types = "bounded-floor, local-floor, local"
	_webxr.required_features = "local-floor"
	# Hands and body move the player's character. A headset that has neither, or
	# a player who says no, still gets VR.
	_webxr.optional_features = "bounded-floor, hand-tracking, body-tracking"
	return _webxr.initialize()


func exit_vr() -> void:
	if _webxr != null and xr_active:
		_webxr.uninitialize()
		_on_webxr_session_ended()


## Where the hands or controllers point, in the headset's own space.
func hand_rays() -> Array[Transform3D]:
	var out: Array[Transform3D] = []
	for hand: StringName in [&"left_hand", &"right_hand"]:
		var ray := _ray_of(XRServer.get_tracker(hand) as XRPositionalTracker)
		if ray != Transform3D():
			out.append(ray)
	return out


func _ray_of(tracker: XRPositionalTracker) -> Transform3D:
	if tracker == null:
		return Transform3D()
	for pose_name: StringName in [&"aim", &"default"]:
		var pose := tracker.get_pose(pose_name)
		if pose != null and pose.has_tracking_data:
			return pose.transform
	return Transform3D()


func _on_webxr_select(input_source_id: int) -> void:
	var ray := _ray_of(_webxr.get_input_source_tracker(input_source_id))
	if ray != Transform3D():
		pressed.emit(ray)


func _on_webxr_session_started() -> void:
	get_viewport().use_xr = true
	xr_active = true
	xr_state_changed.emit(true)
	print("[sotn] WebXR session started — reference space: %s, granted: %s"
			% [_webxr.reference_space_type, _webxr.enabled_features])


func _on_webxr_session_ended() -> void:
	if not xr_active:
		return
	get_viewport().use_xr = false
	xr_active = false
	xr_state_changed.emit(false)


func _on_webxr_session_failed(message: String) -> void:
	xr_active = false
	xr_state_changed.emit(false)
	# Honest capability note — the usual cause in an iframe is a missing
	# allow="xr-spatial-tracking" or a request outside a user gesture.
	push_warning("[sotn] WebXR session failed: %s" % message)


# ── OpenXR (native PCVR) ─────────────────────────────────────────────────────

func _setup_openxr() -> void:
	_openxr = XRServer.find_interface("OpenXR")
	if _openxr != null and _openxr.is_initialized():
		get_viewport().use_xr = true
		xr_active = true
		# Recommended for XR: uncap from vsync, raise the physics tick rate.
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
		Engine.physics_ticks_per_second = 90
		# Defer so listeners connected in _ready order still hear it.
		xr_state_changed.emit.call_deferred(true)
		print("[sotn] OpenXR initialized — native PCVR mode")
	else:
		print("[sotn] no OpenXR runtime — desktop (non-XR) mode")
