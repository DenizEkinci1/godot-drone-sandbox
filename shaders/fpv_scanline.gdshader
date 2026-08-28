shader_type canvas_item;
//
// Light CRT-style treatment for the onboard feed, plus a downlink-degradation
// treatment layered on top of it.
//
// The CRT part is deliberately subtle: horizontal scanlines that darken every
// other row, and a small amount of per-pixel noise that moves over time. The
// point is to read as a live downlink without making the feed harder to see, so
// every term is scaled by a uniform the panel drives from its exports and the
// whole thing collapses to a pass-through when those are zero.
//
// The degradation part is driven by one uniform, `signal_quality`, which the
// panel feeds from FpvSignalLink. Every term it adds is multiplied by
// `loss = 1.0 - signal_quality`, so at full quality this shader computes bit
// for bit what it computed before the degradation terms existed:
//
//   * the UV offset is + 0.0, and the clamp that follows is the identity on
//     the [0,1] range a canvas_item UV already lives in;
//   * mix(rgb, grey, 0.0) returns rgb;
//   * multiplying by mix(1.0, dim, 0.0) multiplies by exactly 1.0;
//   * the extra grain term is added as exactly 0.0.
//
// That exactness is the reason the loss terms are written as multiplications by
// `loss` rather than as an `if`: a branch would be free to drift, this cannot.

// How much a scanline darkens the pixels it falls on. 0 disables the lines.
uniform float scanline_strength : hint_range(0.0, 1.0) = 0.14;

// Scanlines across the height of the panel. Higher is a finer pattern.
uniform float scanline_density : hint_range(1.0, 1000.0) = 90.0;

// Amplitude of the moving noise, as a fraction of full brightness.
uniform float noise_strength : hint_range(0.0, 1.0) = 0.05;

// Downlink quality: 1.0 is a perfect link and leaves the image untouched by
// every term below, 0.0 is no link at all.
uniform float signal_quality : hint_range(0.0, 1.0) = 1.0;

// Extra grain at zero quality, on top of the always-present noise above.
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

// Cheap value hash. Deterministic per coordinate, which keeps the grain stable
// within a frame and lets TIME move it between frames.
float hash21(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453123);
}

void fragment() {
	float loss = clamp(1.0 - signal_quality, 0.0, 1.0);

	// A band sweeping down the picture that drags the rows it covers sideways.
	// smoothstep gives it soft edges so it reads as a tear rather than a cut.
	// Written as 1.0 - smoothstep(0, w, d) rather than smoothstep(w, 0, d):
	// the descending form passes edge0 > edge1, which the GLSL specification
	// leaves undefined even though every implementation happens to accept it.
	float band_centre = fract(TIME * loss_tear_speed);
	float band = 1.0 - smoothstep(0.0, loss_tear_width, abs(UV.y - band_centre));
	// Signed per-band jitter so successive tears do not all slide the same way.
	float tear_direction = hash21(vec2(floor(TIME * loss_tear_speed), 0.0)) * 2.0 - 1.0;
	float tear = band * tear_direction * loss_tear_strength * loss;

	// clamp, not fract: clamp is the identity wherever UV is already inside
	// [0,1], so it costs the pass-through guarantee nothing when tear is 0.0,
	// whereas fract would wrap UV.x == 1.0 to 0.0 and shift the rightmost
	// column even at full signal quality.
	//
	// The precondition is the Feed's stretch mode, NOT a property of
	// canvas_item UV in general: STRETCH_KEEP_ASPECT_CENTERED (what
	// scenes/fpv_panel.tscn uses) emits UV inside [0,1] even when it
	// letterboxes, but STRETCH_TILE emits UV far outside it. The precondition is
	// asserted by the_feed_still_uses_keep_aspect_centered in
	// tests/final_polish_unit_test.gd, and the pass-through guarantee itself by
	// the_extended_shader_is_identical_to_the_pre_task_one_at_full_quality in
	// tests/final_polish_scenario.gd, so neither can drift unnoticed.
	vec2 uv = clamp(UV + vec2(tear, 0.0), vec2(0.0), vec2(1.0));
	vec4 source = texture(TEXTURE, uv);

	// 0 in the trough of a line, 1 between lines.
	float line = 0.5 + 0.5 * sin(UV.y * scanline_density * TAU);
	source.rgb *= mix(1.0, line, scanline_strength);

	// Signed noise so the grain brightens and darkens rather than only lifting
	// the image, and quantised in time so it flickers instead of crawling.
	float grain = hash21(UV + vec2(floor(TIME * 24.0) * 0.017, 0.0)) - 0.5;
	source.rgb += grain * noise_strength;

	// Degradation grain uses a different time quantisation and a different
	// coordinate offset from the CRT grain, so the two do not beat against each
	// other into a single stronger pattern.
	float loss_grain = hash21(UV.yx + vec2(floor(TIME * 40.0) * 0.031, 0.7)) - 0.5;
	source.rgb += loss_grain * loss_noise_strength * loss;

	// Wash out toward luminance, then dim. Both are identities at loss 0.0.
	float grey = dot(source.rgb, vec3(0.2126, 0.7152, 0.0722));
	source.rgb = mix(source.rgb, vec3(grey), loss_desaturation * loss);
	source.rgb *= mix(1.0, loss_dim, loss);

	COLOR = vec4(clamp(source.rgb, vec3(0.0), vec3(1.0)), source.a);
}
