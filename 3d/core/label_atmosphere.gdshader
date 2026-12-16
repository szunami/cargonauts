// Atmosphere-style glow around text, the Label3D version of atmosphere.gdshader.
// Label3D can't take a custom material, so label_atmosphere.gd renders a copy of
// the label into a SubViewport and this shader draws the glow on a quad over it.
// Like the planet's atmosphere: additive, brightest right at the letters' edge,
// fading out over `atmosphere_width`, with a faint haze over the letters.
shader_type spatial;
render_mode blend_add, unshaded, depth_draw_never, cull_disabled, fog_disabled;

// Alpha of the label, rendered by the SubViewport.
uniform sampler2D text_tex : filter_linear, repeat_disable;
uniform vec4 glow_color : source_color = vec4(0.45, 0.65, 1.0, 1.0);
uniform float glow_strength : hint_range(0.0, 4.0, 0.01) = 0.35;
// Higher = glow hugs the letter edges more tightly.
uniform float falloff : hint_range(0.1, 8.0, 0.01) = 2.0;
// How much haze shows over the letters themselves (0 = only a rim outside).
uniform float text_haze : hint_range(0.0, 1.0, 0.01) = 0.4;
// Glow width as a fraction of the quad's size, per axis (set by the script).
uniform vec2 radius_uv = vec2(0.05, 0.2);

const int DIRS = 32;
const int RINGS = 32;

void fragment() {
	float a0 = texture(text_tex, UV).a;
	// Glow from the nearest letter: weight each sample by how far away it is.
	float glow = 0.0;
	for (int r = 1; r <= RINGS; r++) {
		float t = float(r) / float(RINGS);
		float w = pow(1.0 - t, falloff);
		if (w <= glow) {
			break;
		}
		for (int i = 0; i < DIRS; i++) {
			float ang = (float(i) + 0.5 * float(r % 2)) * TAU / float(DIRS);
			vec2 off = vec2(cos(ang), sin(ang)) * radius_uv * t;
			glow = max(glow, texture(text_tex, UV + off).a * w);
		}
	}
	float v = mix(glow, text_haze, a0);
	ALBEDO = glow_color.rgb * v * glow_strength;
}
