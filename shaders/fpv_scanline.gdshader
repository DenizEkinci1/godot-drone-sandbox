shader_type canvas_item;
//
// Light CRT-style treatment for the onboard feed.
//
// Two effects, both deliberately subtle: horizontal scanlines that darken every
// other row, and a small amount of per-pixel noise that moves over time. The
// point is to read as a live downlink without making the feed harder to see, so
// every term is scaled by a uniform the panel drives from its exports and the
// whole thing collapses to a pass-through when those are zero.

// How much a scanline darkens the pixels it falls on. 0 disables the lines.
uniform float scanline_strength : hint_range(0.0, 1.0) = 0.14;

// Scanlines across the height of the panel. Higher is a finer pattern.
uniform float scanline_density : hint_range(1.0, 1000.0) = 90.0;

// Amplitude of the moving noise, as a fraction of full brightness.
uniform float noise_strength : hint_range(0.0, 1.0) = 0.05;

// Cheap value hash. Deterministic per coordinate, which keeps the grain stable
// within a frame and lets TIME move it between frames.
float hash21(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453123);
}

void fragment() {
	vec4 source = texture(TEXTURE, UV);

	// 0 in the trough of a line, 1 between lines.
	float line = 0.5 + 0.5 * sin(UV.y * scanline_density * TAU);
	source.rgb *= mix(1.0, line, scanline_strength);

	// Signed noise so the grain brightens and darkens rather than only lifting
	// the image, and quantised in time so it flickers instead of crawling.
	float grain = hash21(UV + vec2(floor(TIME * 24.0) * 0.017, 0.0)) - 0.5;
	source.rgb += grain * noise_strength;

	COLOR = vec4(clamp(source.rgb, vec3(0.0), vec3(1.0)), source.a);
}
