shader_type canvas_item;

// Light CRT look for the FPV feed (scanlines and moving noise) plus signal-loss
// effects driven by signal_quality. Every loss term is multiplied by
// loss = 1.0 - signal_quality, so at full quality the output is exactly the
// plain CRT image. All effects switch off when their uniforms are zero.

// How much a scanline darkens the pixels it falls on. 0 disables the lines.
uniform float scanline_strength : hint_range(0.0, 1.0) = 0.14;

// Scanlines across the height of the panel. Higher is a finer pattern.
uniform float scanline_density : hint_range(1.0, 1000.0) = 90.0;

// Amplitude of the moving noise, as a fraction of full brightness.
uniform float noise_strength : hint_range(0.0, 1.0) = 0.05;

// 1.0 is a perfect link (no loss effects), 0.0 is no link.
uniform float signal_quality : hint_range(0.0, 1.0) = 1.0;

// Extra grain at zero quality, on top of the normal noise.
uniform float loss_noise_strength : hint_range(0.0, 1.0) = 0.55;

// How far a torn band slides sideways at zero quality, in UV units.
uniform float loss_tear_strength : hint_range(0.0, 0.5) = 0.06;

// How fast the torn band travels down the picture, in screens per second.
uniform float loss_tear_speed : hint_range(0.0, 10.0) = 1.7;

// Height of the torn band as a fraction of the picture.
uniform float loss_tear_width : hint_range(0.001, 1.0) = 0.09;

// How far toward grey the picture washes out at zero quality.
uniform float loss_desaturation : hint_range(0.0, 1.0) = 0.8;

// How far the picture dims at zero quality. 0.25 leaves a quarter brightness.
uniform float loss_dim : hint_range(0.0, 1.0) = 0.25;

// Cheap hash: stable within a frame, moved between frames by TIME.
float hash21(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453123);
}

void fragment() {
	float loss = clamp(1.0 - signal_quality, 0.0, 1.0);

	// A soft-edged band sweeping down the picture that drags rows sideways. 1.0
	// - smoothstep(0, w, d) because smoothstep with edge0 > edge1 is undefined.
	float band_centre = fract(TIME * loss_tear_speed);
	float band = 1.0 - smoothstep(0.0, loss_tear_width, abs(UV.y - band_centre));
	// Each band slides a random way.
	float tear_direction = hash21(vec2(floor(TIME * loss_tear_speed), 0.0)) * 2.0 - 1.0;
	float tear = band * tear_direction * loss_tear_strength * loss;

	// clamp, not fract: with no tear, clamp leaves UV in [0,1] untouched while
	// fract would wrap the right edge. This relies on the Feed's
	// STRETCH_KEEP_ASPECT_CENTERED mode, which final_polish_unit_test checks.
	vec2 uv = clamp(UV + vec2(tear, 0.0), vec2(0.0), vec2(1.0));
	vec4 source = texture(TEXTURE, uv);

	// 0 in the trough of a line, 1 between lines.
	float line = 0.5 + 0.5 * sin(UV.y * scanline_density * TAU);
	source.rgb *= mix(1.0, line, scanline_strength);

	// Signed and stepped in time, so it flickers instead of crawling.
	float grain = hash21(UV + vec2(floor(TIME * 24.0) * 0.017, 0.0)) - 0.5;
	source.rgb += grain * noise_strength;

	// Different rate and offset from the CRT grain so the two don't reinforce.
	float loss_grain = hash21(UV.yx + vec2(floor(TIME * 40.0) * 0.031, 0.7)) - 0.5;
	source.rgb += loss_grain * loss_noise_strength * loss;

	// Wash out toward grey, then dim. Both do nothing at loss 0.0.
	float grey = dot(source.rgb, vec3(0.2126, 0.7152, 0.0722));
	source.rgb = mix(source.rgb, vec3(grey), loss_desaturation * loss);
	source.rgb *= mix(1.0, loss_dim, loss);

	COLOR = vec4(clamp(source.rgb, vec3(0.0), vec3(1.0)), source.a);
}
