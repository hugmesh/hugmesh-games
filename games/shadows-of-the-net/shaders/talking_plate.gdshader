shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled, depth_draw_never;

// The moving face of a FLAT character, drawn as a second pass over its picture:
// an opening mouth where the picture's own mouth is, and lids that blink.
// Everything outside those shapes stays transparent.

uniform bool billboard = false;
uniform sampler2D picture : filter_linear;
// Boxes are left, top, width, height as fractions of the picture.
uniform vec4 mouth = vec4(0.0);
uniform vec4 eye_a = vec4(0.0);
uniform vec4 eye_b = vec4(0.0);
uniform vec3 line_color : source_color = vec3(0.18);
uniform vec3 skin_color : source_color = vec3(1.0);
uniform float aspect = 1.0; // picture width / height
uniform float openness : hint_range(0.0, 1.0) = 0.0;
uniform float blink : hint_range(0.0, 1.0) = 0.0;

void vertex() {
	if (billboard) {
		MODELVIEW_MATRIX = VIEW_MATRIX * mat4(INV_VIEW_MATRIX[0], INV_VIEW_MATRIX[1],
				INV_VIEW_MATRIX[2], MODEL_MATRIX[3]);
	}
}

// 1 inside the ellipse, 0 outside, soft over about a pixel.
float ellipse(vec2 p, vec2 centre, vec2 radius) {
	float d = length((p - centre) / max(radius, vec2(0.0001)));
	float soft = max(fwidth(d), 0.0001);
	return 1.0 - smoothstep(1.0 - soft, 1.0 + soft, d);
}

vec4 over(vec4 under, vec3 color, float a) {
	return vec4(mix(under.rgb, color, a), max(under.a, a));
}

vec4 lid(vec4 under, vec2 uv, vec4 eye) {
	if (eye.z <= 0.0 || blink <= 0.05) {
		return under;
	}
	vec2 centre = eye.xy + eye.zw * 0.5;
	vec2 radius = eye.zw * 0.5 * vec2(1.16, 1.2);
	float shape = ellipse(uv, centre, radius);
	// The lid must not stick out past the character's own outline.
	shape *= smoothstep(0.5, 0.95, texture(picture, uv).a);
	under = over(under, skin_color, shape * step(uv.y, eye.y - eye.w * 0.12 + eye.w * 1.24 * blink));
	// Shut lids meet in a line that hangs lowest in the middle.
	float sag = 1.0 - pow((uv.x - centre.x) / radius.x, 2.0);
	float lash = abs(uv.y - (eye.y + eye.w * (0.5 + 0.16 * sag)));
	return over(under, line_color, shape * smoothstep(0.7, 1.0, blink)
			* (1.0 - smoothstep(eye.w * 0.05, eye.w * 0.07, lash)));
}

void fragment() {
	vec4 c = vec4(0.0);
	c = lid(c, UV, eye_a);
	c = lid(c, UV, eye_b);
	if (mouth.z > 0.0 && openness > 0.05) {
		// The upper lip stays where it was drawn; the opening grows down from it.
		float drop = max(openness * mouth.z * 0.52 * aspect, mouth.w * 0.9);
		vec2 radius = vec2(mouth.z * mix(0.44, 0.36, openness), drop * 0.5);
		vec2 centre = vec2(mouth.x + mouth.z * 0.5, mouth.y + mouth.w * 0.35 + drop * 0.42);
		vec2 rim = vec2(mouth.z * 0.045, mouth.z * 0.045 * aspect);
		c = over(c, line_color, ellipse(UV, centre, radius + rim));
		float inside = ellipse(UV, centre, radius);
		c = over(c, vec3(0.24, 0.03, 0.06), inside);
		c = over(c, vec3(0.80, 0.30, 0.34),
				inside * ellipse(UV, centre + vec2(0.0, radius.y * 0.72), radius * vec2(0.72, 0.62)));
	}
	ALBEDO = c.rgb;
	ALPHA = c.a;
}
