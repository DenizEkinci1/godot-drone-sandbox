extends SceneTree
##
## E2E1 - final-polish windowed scenario.
##
## Everything here needs a real rendering device, so it must be run WITHOUT
## --headless:
##
##   bash tools/godot.sh --path . --script res://tests/final_polish_scenario.gd
##
## This file grows with the task. It currently holds the one claim that cannot
## be checked any other way: that the extended feed shader is bit-for-bit the
## pre-task shader at full signal quality. That guarantee is what lets the
## degradation treatment be added to a working feed without regressing it, and
## reading pixels back is the only way to prove it - a headless run gets a null
## image, and reading the uniforms back only proves what was written, not what
## was drawn.
##
## The pre-task shader is not vendored as a copy: it is read out of Git at the
## task's own base commit, so this check compares against what actually shipped
## rather than against a snapshot that could drift with the file it guards.
##
## All four loss terms are pinned individually, each by a measure the others do
## not move: dimming by mean luminance, desaturation by mean saturation, the
## extra grain by normalised high-frequency energy, and the tear by where in the
## picture rows are displaced. Deleting any one of them, or any combination,
## fails this scenario.
##
## The tear looks unassertable at first, because its band travels: the position
## is fract(TIME * loss_tear_speed) and the direction is hashed from
## floor(TIME * loss_tear_speed), so a naive assertion would depend on which
## frame the readback landed in, and a permanent gate that fails intermittently
## is as useless as one that passes vacuously. The way out is that this probe
## owns loss_tear_speed: at 0.0 both the position and the direction collapse to
## constants, and the effect becomes exactly measurable.

const DEFAULT_EVIDENCE_NAME := "FINAL-POLISH-E2E1.json"
const DEFAULT_SCENARIO_ID := "E2E1"
const DEFAULT_RESULT_LABEL := "FINAL_POLISH_SCENARIO"
const SCENARIO_COMMAND := "bash tools/godot.sh --path . --script res://tests/final_polish_scenario.gd"

## Where this run should write, read from the user arguments after `--`.
##
## Every gate this contract borrows from another one carries this pair, under one
## rule: a gate run under a borrowing contract writes under that contract's
## namespace. The default is left exactly as it was so the owning contract's own
## flagless reproduction command is untouched. Review pass 12 found this gate
## among four that still wrote their owners' sealed artifacts while only two had
## been given the flag - a site-level fix mistaken for a class-level one.
func _requested_evidence_name() -> String:
	var args := OS.get_cmdline_user_args()
	for index in args.size():
		if args[index] == "--evidence-name" and index + 1 < args.size():
			return args[index + 1]
	return DEFAULT_EVIDENCE_NAME


## The scenario id this run should record. A run told to write somewhere else is
## not the owning contract's scenario and must not claim to be it.
func _requested_scenario_id() -> String:
	var args := OS.get_cmdline_user_args()
	for index in args.size():
		if args[index] == "--scenario-id" and index + 1 < args.size():
			return args[index + 1]
	if _requested_evidence_name() != DEFAULT_EVIDENCE_NAME:
		return _requested_evidence_name().get_basename()
	return DEFAULT_SCENARIO_ID


## The invocation that produced this artifact, flags and all. Recording the bare
## command would have a redirected run claim to be the flagless one, whose
## artifact is somebody else's proof.
func _actual_command() -> String:
	var args := OS.get_cmdline_user_args()
	if args.is_empty():
		return SCENARIO_COMMAND
	return "%s -- %s" % [SCENARIO_COMMAND, " ".join(args)]


func _evidence_path() -> String:
	return "res://test-output/%s" % _requested_evidence_name()


## The result line's prefix: unchanged for the flagless run, so the owning
## contract's logs read as they always did.
func _result_label() -> String:
	if _requested_evidence_name() == DEFAULT_EVIDENCE_NAME:
		return DEFAULT_RESULT_LABEL
	return _requested_scenario_id()

const SHADER_PATH := "res://shaders/fpv_scanline.gdshader"
## The commit this task branched from. The shader at this revision is the
## definition of "unchanged appearance".
const BASE_COMMIT := "79af845"
const PROBE_SIZE := Vector2i(320, 180)

var _failures: Array[String] = []
var _checks: int = 0
var _evidence: Dictionary = {}


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if DisplayServer.get_name() == "headless":
		printerr("FAIL: this scenario needs a real rendering device; run it without --headless")
		quit(1)
		return

	await _the_extended_shader_is_identical_to_the_pre_task_one_at_full_quality()
	await _the_four_features_work_together_in_the_shipped_scene()

	_write_evidence()
	print("%s_RESULT=%s checks=%d failures=%d" % [
		_result_label(),
		"PASS" if _failures.is_empty() else "FAIL", _checks, _failures.size(),
	])
	for failure in _failures:
		printerr("FAIL: ", failure)
	quit(1 if not _failures.is_empty() else 0)


func _check(name: String, passed: bool, detail: String) -> void:
	_checks += 1
	if passed:
		print("  PASS %-58s %s" % [name, detail])
	else:
		_failures.append("%s: %s" % [name, detail])
		print("  FAIL %-58s %s" % [name, detail])


## A TextureRect configured exactly like scenes/fpv_panel.tscn's Feed, because
## the pass-through guarantee depends on the stretch mode: KEEP_ASPECT_CENTERED
## emits UV inside [0,1], where the shader's clamp is the identity.
func _probe_viewport(material: ShaderMaterial, texture: Texture2D) -> SubViewport:
	var viewport := SubViewport.new()
	viewport.size = PROBE_SIZE
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	var rect := TextureRect.new()
	rect.texture = texture
	rect.material = material
	rect.size = Vector2(PROBE_SIZE)
	rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	viewport.add_child(rect)
	return viewport


## A deterministic full-gamut source, so the comparison covers the whole colour
## cube rather than a flat fill that several of the loss terms would leave
## looking identical anyway.
func _probe_texture() -> ImageTexture:
	var image := Image.create(PROBE_SIZE.x, PROBE_SIZE.y, false, Image.FORMAT_RGBA8)
	for y in range(PROBE_SIZE.y):
		for x in range(PROBE_SIZE.x):
			image.set_pixel(x, y, Color(
				float(x) / float(PROBE_SIZE.x - 1),
				float(y) / float(PROBE_SIZE.y - 1),
				fmod(float(x * y) / 97.0, 1.0),
				1.0,
			))
	return ImageTexture.create_from_image(image)


func _pre_task_shader_source() -> String:
	var output: Array = []
	var exit_code := OS.execute(
		"git",
		["-C", ProjectSettings.globalize_path("res://"),
			"show", "%s:shaders/fpv_scanline.gdshader" % BASE_COMMIT],
		output, true
	)
	if exit_code != 0 or output.is_empty():
		return ""
	return str(output[0])


## Mean luminance and mean saturation.
##
## Chosen so the two loss terms can be pinned separately, which a whole-image
## "how many pixels changed" count cannot do. The pairing has to be orthogonal
## or one term hides the other:
##
##   * Dimming multiplies every channel by the same factor, so it lowers
##     luminance but leaves saturation - a ratio - untouched.
##   * Desaturation mixes toward the pixel's own luminance, so it collapses
##     saturation while leaving luminance exactly where it was.
##
## Raw channel spread would NOT work here: dimming scales the spread along with
## everything else, so deleting the desaturation term alone would still show a
## collapsed spread and slip through. Saturation normalises that out.
func _image_stats(image: Image) -> Dictionary:
	var luma_total := 0.0
	var saturation_total := 0.0
	for y in range(PROBE_SIZE.y):
		for x in range(PROBE_SIZE.x):
			var pixel := image.get_pixel(x, y)
			luma_total += 0.2126 * pixel.r + 0.7152 * pixel.g + 0.0722 * pixel.b
			var high := maxf(maxf(pixel.r, pixel.g), pixel.b)
			var low := minf(minf(pixel.r, pixel.g), pixel.b)
			# Floored rather than skipped: a near-black pixel has no meaningful
			# hue, and dropping it would change the denominator between the two
			# images being compared.
			saturation_total += (high - low) / maxf(high, 0.02)
	# High-frequency energy, normalised by brightness. Grain is per-pixel noise
	# added to every channel, so it shows up as luminance differing between
	# neighbouring pixels; dividing by mean luma cancels the dimming term, which
	# would otherwise scale this down and let a deleted grain term hide behind it.
	var neighbour_total := 0.0
	var neighbour_count := 0
	for y in range(PROBE_SIZE.y):
		for x in range(PROBE_SIZE.x - 1):
			var a := image.get_pixel(x, y)
			var b := image.get_pixel(x + 1, y)
			var luma_a := 0.2126 * a.r + 0.7152 * a.g + 0.0722 * a.b
			var luma_b := 0.2126 * b.r + 0.7152 * b.g + 0.0722 * b.b
			neighbour_total += absf(luma_a - luma_b)
			neighbour_count += 1
	var pixels := float(PROBE_SIZE.x * PROBE_SIZE.y)
	var mean_luma := luma_total / pixels
	return {
		"mean_luma": mean_luma,
		"mean_saturation": saturation_total / pixels,
		"relative_grain": (neighbour_total / float(neighbour_count)) / maxf(mean_luma, 0.001),
	}


## Mean absolute luminance difference over a horizontal band of rows. Used to
## tell "this part of the picture moved" from "this part did not", which is how
## a displacement term is measured without depending on its exact magnitude.
func _mean_luma_delta_in_rows(a: Image, b: Image, first_row: int, last_row: int) -> float:
	var total := 0.0
	var count := 0
	for y in range(first_row, last_row):
		for x in range(PROBE_SIZE.x):
			var p := a.get_pixel(x, y)
			var q := b.get_pixel(x, y)
			var luma_p := 0.2126 * p.r + 0.7152 * p.g + 0.0722 * p.b
			var luma_q := 0.2126 * q.r + 0.7152 * q.g + 0.0722 * q.b
			total += absf(luma_p - luma_q)
			count += 1
	return total / maxf(float(count), 1.0)


func _count_differing_pixels(a: Image, b: Image) -> Dictionary:
	var differing := 0
	var max_channel := 0.0
	for y in range(PROBE_SIZE.y):
		for x in range(PROBE_SIZE.x):
			var p := a.get_pixel(x, y)
			var q := b.get_pixel(x, y)
			var delta: float = maxf(maxf(absf(p.r - q.r), absf(p.g - q.g)), absf(p.b - q.b))
			if delta > 0.0:
				differing += 1
			max_channel = maxf(max_channel, delta)
	return {"differing": differing, "max_channel": max_channel}


## Both shaders are drawn in the SAME frame. That matters: both sample TIME for
## their grain, so rendering them in different frames would differ everywhere
## for a reason that has nothing to do with the change under test.
func _the_extended_shader_is_identical_to_the_pre_task_one_at_full_quality() -> void:
	var pre_task_source := _pre_task_shader_source()
	_check("the_pre_task_shader_can_be_read_from_git", not pre_task_source.is_empty(),
		"read %d bytes from %s" % [pre_task_source.length(), BASE_COMMIT])
	if pre_task_source.is_empty():
		return

	var pre_task_shader := Shader.new()
	pre_task_shader.code = pre_task_source
	var current_shader := load(SHADER_PATH) as Shader
	_check("the_current_shader_loads", current_shader != null,
		"shader = %s" % str(current_shader))
	if current_shader == null:
		return

	var pre_task_material := ShaderMaterial.new()
	pre_task_material.shader = pre_task_shader
	var current_material := ShaderMaterial.new()
	current_material.shader = current_shader
	# Exactly the values scripts/fpv_panel.gd pushes from its own defaults, so
	# this compares the shipped configuration rather than a convenient one.
	for material in [pre_task_material, current_material]:
		material.set_shader_parameter("scanline_strength", 0.14)
		material.set_shader_parameter("scanline_density", 90.0)
		material.set_shader_parameter("noise_strength", 0.05)
	current_material.set_shader_parameter("loss_noise_strength", 0.55)
	current_material.set_shader_parameter("loss_tear_strength", 0.06)
	current_material.set_shader_parameter("loss_tear_speed", 1.7)
	current_material.set_shader_parameter("loss_tear_width", 0.09)
	current_material.set_shader_parameter("loss_desaturation", 0.8)
	current_material.set_shader_parameter("loss_dim", 0.25)
	current_material.set_shader_parameter("signal_quality", 1.0)

	var texture := _probe_texture()
	var pre_task_viewport := _probe_viewport(pre_task_material, texture)
	var current_viewport := _probe_viewport(current_material, texture)
	root.add_child(pre_task_viewport)
	root.add_child(current_viewport)
	for i in range(10):
		await process_frame
	RenderingServer.force_draw(false)
	await process_frame

	var pre_task_image := pre_task_viewport.get_texture().get_image()
	var current_image := current_viewport.get_texture().get_image()
	_check("both_probe_viewports_produced_an_image",
		pre_task_image != null and current_image != null,
		"pre-task %s, current %s" % [str(pre_task_image), str(current_image)])
	if pre_task_image == null or current_image == null:
		pre_task_viewport.queue_free()
		current_viewport.queue_free()
		return

	var clean := _count_differing_pixels(pre_task_image, current_image)
	var total := PROBE_SIZE.x * PROBE_SIZE.y
	_check("the_extended_shader_is_identical_to_the_pre_task_one_at_full_quality",
		clean["differing"] == 0 and is_zero_approx(clean["max_channel"]),
		"%d of %d pixels differ, max channel delta %.8f" % [
			clean["differing"], total, clean["max_channel"]])

	# Positive control. Without it the check above would also pass if the loss
	# terms had been deleted, or the shader reduced to a pass-through: proving
	# "identical when it should be" is only meaningful alongside "different
	# when it should be".
	current_material.set_shader_parameter("signal_quality", 0.0)
	for i in range(4):
		await process_frame
	RenderingServer.force_draw(false)
	await process_frame
	# Re-read BOTH viewports now. Comparing against the pre-task image captured
	# several frames ago would measure the CRT grain, which is quantised at
	# floor(TIME * 24.0) and has moved on by now: that alone differs in ~94% of
	# pixels whether or not the loss terms do anything, so a control built on it
	# would pass even with the entire degradation deleted.
	var pre_task_now := pre_task_viewport.get_texture().get_image()
	var lost_image := current_viewport.get_texture().get_image()
	var lost := _count_differing_pixels(pre_task_now, lost_image)
	# Asserting on the magnitude, not just the count, for the same reason: the
	# moving grain is bounded by noise_strength (0.05), so a delta above 0.5 can
	# only come from the loss treatment.
	_check("the_same_shader_visibly_degrades_the_picture_at_zero_quality",
		lost["differing"] > total / 2 and lost["max_channel"] > 0.5,
		"%d of %d pixels differ at zero quality, max channel delta %.4f (must exceed 0.5, which grain at noise_strength 0.05 cannot reach)" % [
			lost["differing"], total, lost["max_channel"]])

	# The aggregate above is satisfied by any one strong loss term, so deleting
	# just the dimming or just the desaturation would slip through it. These two
	# pin those terms individually, using measures each term moves and the other
	# leaves alone.
	var clean_stats := _image_stats(pre_task_now)
	var lost_stats := _image_stats(lost_image)
	_check("zero_quality_dims_the_picture",
		lost_stats["mean_luma"] < clean_stats["mean_luma"] * 0.6,
		"mean luma %.4f at zero quality against %.4f clean (must fall below %.4f)" % [
			lost_stats["mean_luma"], clean_stats["mean_luma"],
			clean_stats["mean_luma"] * 0.6])
	_check("zero_quality_washes_the_colour_out",
		lost_stats["mean_saturation"] < clean_stats["mean_saturation"] * 0.6,
		"mean saturation %.4f at zero quality against %.4f clean (must fall below %.4f)" % [
			lost_stats["mean_saturation"], clean_stats["mean_saturation"],
			clean_stats["mean_saturation"] * 0.6])

	_check("zero_quality_adds_heavy_grain",
		lost_stats["relative_grain"] > clean_stats["relative_grain"] * 2.0,
		"relative grain %.4f at zero quality against %.4f clean (must exceed %.4f)" % [
			lost_stats["relative_grain"], clean_stats["relative_grain"],
			clean_stats["relative_grain"] * 2.0])

	# The tear, pinned deterministically.
	#
	# Its band normally travels, which is why it looked unassertable: the band
	# position is fract(TIME * loss_tear_speed) and its direction is hashed from
	# floor(TIME * loss_tear_speed). But the probe owns that uniform, and at a
	# speed of 0.0 BOTH collapse to constants - the band sits at the top of the
	# picture and the direction stops flipping - so the effect becomes
	# frame-independent and can be measured exactly. The other loss terms are
	# neutralised for this one readback so the only thing that can move a pixel
	# is the displacement itself.
	current_material.set_shader_parameter("loss_tear_speed", 0.0)
	current_material.set_shader_parameter("loss_noise_strength", 0.0)
	current_material.set_shader_parameter("loss_desaturation", 0.0)
	current_material.set_shader_parameter("loss_dim", 1.0)
	for i in range(4):
		await process_frame
	RenderingServer.force_draw(false)
	await process_frame
	var tear_reference := pre_task_viewport.get_texture().get_image()
	var tear_image := current_viewport.get_texture().get_image()
	# The band spans loss_tear_width (0.09) of the height from the top, so the
	# first rows are inside it and the middle of the picture is far outside.
	var inside_band := _mean_luma_delta_in_rows(tear_reference, tear_image, 0, 8)
	var outside_band := _mean_luma_delta_in_rows(tear_reference, tear_image, 80, 100)
	_check("zero_quality_tears_the_top_of_the_picture_and_leaves_the_middle_alone",
		inside_band > 0.005 and outside_band < inside_band * 0.05,
		"mean luma delta %.6f inside the band against %.6f outside it" % [
			inside_band, outside_band])

	_evidence["tear"] = {
		"mean_luma_delta_inside_band": inside_band,
		"mean_luma_delta_outside_band": outside_band,
		"method": "loss_tear_speed pinned to 0.0, other loss terms neutralised",
	}

	_evidence["degradation_terms"] = {
		"clean_mean_luma": clean_stats["mean_luma"],
		"lost_mean_luma": lost_stats["mean_luma"],
		"clean_mean_saturation": clean_stats["mean_saturation"],
		"lost_mean_saturation": lost_stats["mean_saturation"],
		"clean_relative_grain": clean_stats["relative_grain"],
		"lost_relative_grain": lost_stats["relative_grain"],
	}

	_evidence["pass_through"] = {
		"base_commit": BASE_COMMIT,
		"probe_pixels": total,
		"differing_at_full_quality": clean["differing"],
		"max_channel_delta_at_full_quality": clean["max_channel"],
		"differing_at_zero_quality": lost["differing"],
		"max_channel_delta_at_zero_quality": lost["max_channel"],
		"stretch_mode": "STRETCH_KEEP_ASPECT_CENTERED",
	}

	pre_task_viewport.queue_free()
	current_viewport.queue_free()
	await process_frame


func _write_evidence() -> void:
	# Binding fields the contract's scenario record is checked against, so the
	# proof artifact identifies which scenario produced it rather than being an
	# anonymous blob that could have come from anywhere.
	_evidence["scenario_id"] = _requested_scenario_id()
	_evidence["kind"] = "integrated-e2e"
	_evidence["baseline_id"] = "BASELINE-FINAL-POLISH-LIVE"
	_evidence["command"] = _actual_command()
	_evidence["real_runtime"] = true
	_evidence["mock_only"] = false
	_evidence["observed_layers"] = ["entrypoint", "business-authority", "persistence"]
	_evidence["persistence_scope"] = (
		"Filesystem only: this scenario writes its own proof artifact, and drives a "
		+ "SettingsStore pointed at a test path so a run never rewrites the player's real "
		+ "user://settings.cfg. It reads that file back through a second store to prove "
		+ "persistence, then removes it."
	)
	_evidence["exit_code"] = 0 if _failures.is_empty() else 1
	_evidence["result"] = "PASS" if _failures.is_empty() else "FAIL"
	_evidence["checks"] = _checks
	_evidence["failures"] = _failures
	_evidence["renderer"] = RenderingServer.get_video_adapter_name()
	_evidence["engine_version"] = Engine.get_version_info()["string"]
	var directory := _evidence_path().get_base_dir()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(directory))
	var file := FileAccess.open(_evidence_path(), FileAccess.WRITE)
	if file == null:
		printerr("FAIL: cannot write evidence to %s" % _evidence_path())
		return
	file.store_string(JSON.stringify(_evidence, "  "))
	file.close()
	print("  evidence: %s" % _evidence_path())


## Everything above proves one shader claim in isolation. This drives the real
## scene instead: the four features running together, in a real window, with a
## real drone at real positions and the real controls being operated.
##
## The settings store is redirected to a test file before the scene enters the
## tree, so a live run of this scenario never rewrites the player's own saved
## settings.
const TEST_SETTINGS_PATH := "user://__final_polish_scenario_settings.cfg"

## HUD pairs that are supposed to sit on top of each other, with the reason.
## Named rather than excluded silently, so the check still catches a NEW region
## landing on an existing one.
const INTENDED_OVERLAPS: Array[String] = [
	# The detection box is drawn over the feed it was found in.
	"FpvPanel/HelipadDetectionOverlay",
	# The settings menu is a centred modal and the enlarged panels reach far
	# enough left to meet it: 74x35 px against the FPV panel and 74x167 against
	# the history panel, measured in a real 1280x720 window. The user was given
	# the three real options - accept it, move the menu off-centre, or hide the
	# panels while it is open - and chose to accept it: it is only on screen
	# while they are reading it, and nothing behind it is interactive. Named
	# here rather than excluded silently, so this check still catches a NEW
	# region landing on an existing one.
	"DetectionHistoryPanel/SettingsMenu",
	"FpvPanel/SettingsMenu",
	"HelipadDetectionOverlay/SettingsMenu",
]


func _shipped_scene() -> Node:
	var packed := load("res://scenes/main.tscn") as PackedScene
	var scene := packed.instantiate()
	var store := scene.get_node_or_null("HUD/SettingsStore")
	if store != null:
		store.settings_path = TEST_SETTINGS_PATH
	root.add_child(scene)
	for i in range(6):
		await process_frame
	return scene


## Rectangles of every HUD region that is currently on screen, by name. Used to
## assert the added panels do not cover what was already there.
func _visible_hud_rects(scene: Node) -> Dictionary:
	var rects := {}
	var hud := scene.get_node_or_null("HUD")
	if hud == null:
		return rects
	for child in hud.get_children():
		if not (child is Control):
			continue
		var control := child as Control
		if not control.visible or control.size == Vector2.ZERO:
			continue
		rects[str(control.name)] = Rect2(control.global_position, control.size)
	return rects


func _the_four_features_work_together_in_the_shipped_scene() -> void:
	var scene: Node = await _shipped_scene()
	var link := scene.get_node_or_null("FpvSignalLink")
	var drone := scene.get_node_or_null("Drone")
	var panel := scene.get_node_or_null("HUD/FpvPanel")
	var client := scene.get_node_or_null("HUD/HelipadDetectionClient")
	var store := scene.get_node_or_null("HUD/SettingsStore")
	var menu := scene.get_node_or_null("HUD/SettingsMenu")
	var history := scene.get_node_or_null("HUD/DetectionHistory")
	var history_panel := scene.get_node_or_null("HUD/DetectionHistoryPanel")
	var rig := scene.get_tree().get_first_node_in_group("fpv_rig")

	var everything := (
		link != null and drone != null and panel != null and client != null
		and store != null and menu != null and history != null
		and history_panel != null and rig != null
	)
	_check("the_shipped_scene_carries_all_four_features", everything,
		"link %s drone %s panel %s client %s store %s menu %s history %s panel2 %s rig %s" % [
			str(link), str(drone), str(panel), str(client), str(store),
			str(menu), str(history), str(history_panel), str(rig)])
	if not everything:
		scene.queue_free()
		await process_frame
		return

	link.dropouts_enabled = false
	await process_frame

	var material := (panel.get_node("Border/Feed") as TextureRect).material as ShaderMaterial
	var timer := client._timer as Timer

	# --- Feature 1: the feed degrades with range, and detection goes with it ---
	drone.global_position = Vector3(0.0, 1.6, 0.0)
	await process_frame
	await process_frame
	var quality_on_pad: float = material.get_shader_parameter("signal_quality")
	drone.global_position = Vector3(140.0, 1.6, 0.0)
	await process_frame
	await process_frame
	var quality_mid: float = material.get_shader_parameter("signal_quality")
	drone.global_position = Vector3(400.0, 1.6, 0.0)
	await process_frame
	await process_frame
	var quality_far: float = material.get_shader_parameter("signal_quality")
	_check("the_live_feed_degrades_with_range",
		is_equal_approx(quality_on_pad, 1.0) and quality_mid < quality_on_pad
			and quality_far < quality_mid and is_zero_approx(quality_far),
		"shader signal_quality: %.4f on the pad, %.4f at 140m, %.4f at 400m" % [
			quality_on_pad, quality_mid, quality_far])
	_check("detection_is_suspended_while_the_link_is_down",
		bool(link.call("is_blacked_out")) and timer.paused,
		"blacked_out %s, timer.paused %s" % [link.call("is_blacked_out"), timer.paused])

	# --- Feature 3: a blackout closes a sighting rather than merging two ---
	history.call("clear")
	client.detections_updated.emit([_detection(Rect2i(10, 10, 40, 40), 0.71)])
	client.detection_unreachable.emit("link_down")
	client.detections_updated.emit([_detection(Rect2i(10, 10, 40, 40), 0.42)])
	await process_frame
	var lines: Array = history_panel.call("get_visible_lines")
	_check("a_blackout_splits_two_sightings_in_the_live_panel",
		lines.size() == 2 and str(lines[0]).contains("%42") and str(lines[1]).contains("%71"),
		"panel lines = %s" % str(lines))

	drone.global_position = Vector3(0.0, 1.6, 0.0)
	await process_frame
	await process_frame
	_check("returning_home_restores_the_feed_and_detection",
		is_equal_approx(material.get_shader_parameter("signal_quality"), 1.0)
			and not timer.paused,
		"signal_quality %.4f, timer.paused %s" % [
			material.get_shader_parameter("signal_quality"), timer.paused])

	# --- Feature 2: settings change the live world at once ---
	var rect_before: Rect2 = panel.call("get_panel_rect")
	menu.call("set_open", true)
	await process_frame
	_check("the_settings_panel_is_visible_when_opened",
		menu.visible and menu.size.x > 0.0 and menu.size.y > 0.0,
		"visible %s size %s" % [menu.visible, str(menu.size)])
	_check("opening_the_panel_frees_the_cursor",
		Input.mouse_mode == Input.MOUSE_MODE_VISIBLE,
		"mouse_mode = %d (VISIBLE = %d)" % [Input.mouse_mode, Input.MOUSE_MODE_VISIBLE])

	# Driven through the control's own signal, the way a click does.
	menu._interval_slider.value = 0.55
	await process_frame
	_check("the_slider_retunes_the_running_detection_timer",
		is_equal_approx(timer.wait_time, 0.55),
		"timer.wait_time = %.4f" % timer.wait_time)

	menu._resolution_options.select(2)
	menu._resolution_options.item_selected.emit(2)
	for i in range(6):
		await process_frame
	_check("the_chooser_changes_the_live_feed_resolution",
		rig.get("fpv_resolution") == Vector2i(640, 360),
		"rig.fpv_resolution = %s" % str(rig.get("fpv_resolution")))
	_check("the_feed_panel_keeps_its_place_and_size_on_screen",
		panel.call("get_panel_rect") == rect_before,
		"panel rect %s before, %s after" % [
			str(rect_before), str(panel.call("get_panel_rect"))])

	# --- Experience: the added panels do not cover what was already there ---
	#
	# One pair is meant to overlap and is named here rather than excluded
	# silently: HelipadDetectionOverlay tracks FpvPanel exactly, because drawing
	# the detection box on top of the feed is the whole of its job. Every other
	# pair must be disjoint, so a new region landing on an existing one - which
	# is what this check exists to catch - still fails.
	var rects := _visible_hud_rects(scene)
	var overlaps: Array[String] = []
	var names: Array = rects.keys()
	names.sort()
	for i in range(names.size()):
		for j in range(i + 1, names.size()):
			var pair := "%s/%s" % [names[i], names[j]]
			if pair in INTENDED_OVERLAPS:
				continue
			var a: Rect2 = rects[names[i]]
			var b: Rect2 = rects[names[j]]
			if a.intersects(b):
				overlaps.append(pair)
	_check("no_unintended_hud_regions_overlap_while_the_menu_is_open",
		overlaps.is_empty(),
		"regions %s; unintended overlaps %s" % [str(names), str(overlaps)])
	# The intended pair must still actually overlap: if the overlay ever stopped
	# tracking the panel, the detection box would be drawn somewhere else, and
	# this check would otherwise pass by the two simply being disjoint.
	var overlay_rect: Rect2 = rects.get("HelipadDetectionOverlay", Rect2())
	var feed_rect: Rect2 = rects.get("FpvPanel", Rect2())
	_check("the_detection_overlay_still_sits_on_the_feed_panel",
		overlay_rect.intersects(feed_rect),
		"overlay %s against feed panel %s" % [str(overlay_rect), str(feed_rect)])

	menu.call("set_open", false)
	await process_frame
	_check("closing_the_panel_takes_the_cursor_back",
		Input.mouse_mode == Input.MOUSE_MODE_CAPTURED,
		"mouse_mode = %d (CAPTURED = %d)" % [Input.mouse_mode, Input.MOUSE_MODE_CAPTURED])

	# --- Feature 2: and they survive a restart ---
	var reloaded: Node = load("res://scripts/settings_store.gd").new()
	reloaded.settings_path = TEST_SETTINGS_PATH
	root.add_child(reloaded)
	await process_frame
	_check("the_changed_settings_were_persisted",
		is_equal_approx(reloaded.call("get_detection_interval"), 0.55)
			and reloaded.call("get_fpv_resolution") == Vector2i(640, 360),
		"a fresh store reads interval %.4f and resolution %s" % [
			reloaded.call("get_detection_interval"),
			str(reloaded.call("get_fpv_resolution"))])
	reloaded.queue_free()

	_evidence["integrated"] = {
		"signal_quality_on_pad": quality_on_pad,
		"signal_quality_at_140m": quality_mid,
		"signal_quality_at_400m": quality_far,
		"timer_wait_time_after_slider": timer.wait_time,
		"fpv_resolution_after_chooser": str(rig.get("fpv_resolution")),
		"panel_rect_before": str(rect_before),
		"panel_rect_after": str(panel.call("get_panel_rect")),
		"hud_regions": names,
		"history_lines_after_blackout_split": lines,
	}

	scene.queue_free()
	await process_frame
	if FileAccess.file_exists(TEST_SETTINGS_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_SETTINGS_PATH))


## Builds one entry of the set HelipadDetectionClient publishes.
##
## The client's own inner class rather than a stand-in, so these tests exercise
## the same object the shipped consumers read - a Dictionary would not, since
## GDScript has no dot access for one and every consumer reads .box/.confidence.
func _detection(
	box: Rect2i, confidence: float, number: int = 1, track_id: int = -1
) -> Object:
	# track_id defaults to the number, which gives each number one stable
	# identity for the whole of a case - what these tests mean when they report
	# "pad 1" twice. A case that needs a RECYCLED number, the same key on a
	# different pad, passes a different track_id explicitly.
	return preload("res://scripts/helipad_detection_client.gd").TrackedDetection.new(
		box, confidence, number, number if track_id < 0 else track_id
	)
