extends Node

# Moving pictures on the room's screens, in VR too: a video from the chat, or a
# window that somebody shows from their computer.
#
# The host page plays the video and posts single pictures (ImageBitmaps) into this
# frame. They would not survive the trip through the engine at that rate, so the
# script below puts them straight into the texture that the engine draws with. It
# learns which texture that is by listening in while the engine makes it.

const SIZE := Vector2i(1280, 720)

var _materials := {}


## Must run before the first picture comes. `origin` rules are the bridge's: it
## hands over only what came from the host page.
static func install() -> void:
	if not OS.has_feature("web"):
		return
	JavaScriptBridge.eval("""
(function() {
	if (window.SotnLive) return;
	var gl = null, taken = null, waiting = {}, textures = {};
	function listen(name) {
		var real = WebGL2RenderingContext.prototype[name];
		WebGL2RenderingContext.prototype[name] = function() {
			// texImage2D(target, level, internal, width, height, ...)
			if (taken && !taken.texture && arguments[3] === taken.w && arguments[4] === taken.h) {
				gl = this;
				taken.texture = this.getParameter(this.TEXTURE_BINDING_2D);
			}
			return real.apply(this, arguments);
		};
	}
	listen('texImage2D');
	listen('texStorage2D');
	window.SotnLive = {
		expect: function(w, h) { taken = { w: w, h: h, texture: null }; },
		took: function(surface) {
			var got = taken && taken.texture;
			taken = null;
			if (got) textures[surface] = got;
			return !!got;
		},
		offer: function(surface, picture) {
			if (!textures[surface]) { picture.close(); return; }
			if (waiting[surface]) waiting[surface].close();
			waiting[surface] = picture;
		},
		drop: function(surface) {
			if (waiting[surface]) waiting[surface].close();
			delete waiting[surface];
			delete textures[surface];
		},
		draw: function() {
			for (var surface in waiting) {
				var picture = waiting[surface];
				delete waiting[surface];
				if (gl.isContextLost()) { picture.close(); continue; }
				// The engine remembers what it bound: leave everything as it was.
				var bound = gl.getParameter(gl.TEXTURE_BINDING_2D), buffer = gl.getParameter(gl.PIXEL_UNPACK_BUFFER_BINDING);
				var flip = gl.getParameter(gl.UNPACK_FLIP_Y_WEBGL), alpha = gl.getParameter(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL);
				gl.bindBuffer(gl.PIXEL_UNPACK_BUFFER, null);
				gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
				gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
				gl.bindTexture(gl.TEXTURE_2D, textures[surface]);
				gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, gl.RGBA, gl.UNSIGNED_BYTE, picture);
				gl.bindTexture(gl.TEXTURE_2D, bound);
				gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, flip);
				gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, alpha);
				gl.bindBuffer(gl.PIXEL_UNPACK_BUFFER, buffer);
				picture.close();
			}
		},
	};
})();""", true)


## Make `screen` show what the page sends for `surface_id`. False when this
## browser does not allow it; the screen then keeps what it shows.
func start(surface_id: String, screen: MeshInstance3D) -> bool:
	if _materials.has(surface_id):
		screen.material_override = _materials[surface_id]
		return true
	var web := OS.has_feature("web")
	if web:
		JavaScriptBridge.eval("window.SotnLive && window.SotnLive.expect(%d, %d)" % [SIZE.x, SIZE.y], true)
	var blank := Image.create_empty(SIZE.x, SIZE.y, false, Image.FORMAT_RGBA8)
	blank.fill(Color.BLACK)
	var texture := ImageTexture.create_from_image(blank)
	if web and not bool(JavaScriptBridge.eval("!!(window.SotnLive && window.SotnLive.took(%s))" % JSON.stringify(surface_id), true)):
		push_warning("[sotn] no moving pictures on %s: its texture was not found" % surface_id)
		return false
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_texture = texture
	_materials[surface_id] = material
	screen.material_override = material
	return true


## Something else is on that screen now.
func stop(surface_id: String) -> void:
	if _materials.erase(surface_id) and OS.has_feature("web"):
		JavaScriptBridge.eval("window.SotnLive.drop(%s)" % JSON.stringify(surface_id), true)


func showing(surface_id: String) -> bool:
	return _materials.has(surface_id)


func _process(_delta: float) -> void:
	if not _materials.is_empty() and OS.has_feature("web"):
		JavaScriptBridge.eval("window.SotnLive.draw()", true)
