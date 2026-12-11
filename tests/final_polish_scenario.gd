extends SceneTree
## On real frames: the FPV shader is unchanged at full signal, and signal loss,
## detection, history and settings work together without overlapping the HUD.
## Needs a window. Writes a JSON report to test-output/.
##
##   bash tools/godot.sh --path . --script res://tests/final_polish_scenario.gd

const DEFAULT_EVIDENCE_NAME := "FINAL-POLISH-E2E1.json"
const DEFAULT_SCENARIO_ID := "E2E1"
const DEFAULT_RESULT_LABEL := "FINAL_POLISH_SCENARIO"
const SCENARIO_COMMAND := "bash tools/godot.sh --path . --script res://tests/final_polish_scenario.gd"

func _requested_evidence_name() -> String:
	var args := OS.get_cmdline_user_args()
	for index in args.size():
		if args[index] == "--evidence-name" and index + 1 < args.size():
			return args[index + 1]
	return DEFAULT_EVIDENCE_NAME


## Scenario id for the report. A run with a custom report name uses its own.
func _requested_scenario_id() -> String:
	var args := OS.get_cmdline_user_args()
	for index in args.size():
		if args[index] == "--scenario-id" and index + 1 < args.size():
			return args[index + 1]
	if _requested_evidence_name() != DEFAULT_EVIDENCE_NAME:
		return _requested_evidence_name().get_basename()
	return DEFAULT_SCENARIO_ID


func _actual_command() -> String:
	var args := OS.get_cmdline_user_args()
	if args.is_empty():
		return SCENARIO_COMMAND
	return "%s -- %s" % [SCENARIO_COMMAND, " ".join(args)]


func _evidence_path() -> String:
	return "res://test-output/%s" % _requested_evidence_name()


## Prefix of the result line. A run with a custom report name uses its id.
func _result_label() -> String:
	if _requested_evidence_name() == DEFAULT_EVIDENCE_NAME:
		return DEFAULT_RESULT_LABEL
	return _requested_scenario_id()

const SHADER_PATH := "res://shaders/fpv_scanline.gdshader"
## Git blob of the shader before signal loss was added; it defines "unchanged
## appearance". A blob id survives a rewrite of commit metadata, but the blob
## must stay in the repository history.
const BASE_SHADER_BLOB := "671347321484cacde8b4f46c59bc6bce371bb3d1"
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
			"show", BASE_SHADER_BLOB],
		output, true
	)
	if exit_code != 0 or output.is_empty():
		return ""
	return str(output[0])


func _image_stats(image: Image) -> Dictionary:
	var luma_total := 0.0
	var saturation_total := 0.0
	for y in range(PROBE_SIZE.y):
		for x in range(PROBE_SIZE.x):
			var pixel := image.get_pixel(x, y)
			luma_total += 0.2126 * pixel.r + 0.7152 * pixel.g + 0.0722 * pixel.b
			var high := maxf(maxf(pixel.r, pixel.g), pixel.b)
			var low := minf(minf(pixel.r, pixel.g), pixel.b)
			saturation_total += (high - low) / maxf(high, 0.02)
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


func _the_extended_shader_is_identical_to_the_pre_task_one_at_full_quality() -> void:
	var pre_task_source := _pre_task_shader_source()
	_check("the_pre_task_shader_can_be_read_from_git", not pre_task_source.is_empty(),
		"read %d bytes from %s" % [pre_task_source.length(), BASE_SHADER_BLOB])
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

	current_material.set_shader_parameter("signal_quality", 0.0)
	for i in range(4):
		await process_frame
	RenderingServer.force_draw(false)
	await process_frame
	var pre_task_now := pre_task_viewport.get_texture().get_image()
	var lost_image := current_viewport.get_texture().get_image()
	var lost := _count_differing_pixels(pre_task_now, lost_image)
	_check("the_same_shader_visibly_degrades_the_picture_at_zero_quality",
		lost["differing"] > total / 2 and lost["max_channel"] > 0.5,
		"%d of %d pixels differ at zero quality, max channel delta %.4f (must exceed 0.5, which grain at noise_strength 0.05 cannot reach)" % [
			lost["differing"], total, lost["max_channel"]])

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
		"base_shader_blob": BASE_SHADER_BLOB,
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
	_evidence["scenario_id"] = _requested_scenario_id()
	_evidence["kind"] = "integrated-e2e"
	_evidence["baseline_id"] = "BASELINE-FINAL-POLISH-LIVE"
	_evidence["command"] = _actual_command()
	_evidence["real_runtime"] = true
	_evidence["mock_only"] = false
	_evidence["observed_layers"] = ["entrypoint", "business-authority", "persistence"]
	_evidence["persistence_scope"] = (
		"Filesystem only: this scenario writes its own report, and drives a "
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


const TEST_SETTINGS_PATH := "user://__final_polish_scenario_settings.cfg"

const INTENDED_OVERLAPS: Array[String] = [
	# The detection box is drawn over the feed it was found in.
	"FpvPanel/HelipadDetectionOverlay",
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

	# Feature 1: the feed degrades with range, and detection goes with it.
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

	# Feature 3: a blackout closes a sighting rather than merging two.
	history.call("clear")
	client.detections_updated.emit([_detection(Rect2i(10, 10, 40, 40), 0.71)])
	client.detection_unreachable.emit("link_down")
	client.detections_updated.emit([_detection(Rect2i(10, 10, 40, 40), 0.42)])
	await process_frame
	var lines: Array = history_panel.call("get_visible_lines")
	_check("a_blackout_splits_two_sightings_in_the_live_panel",
		lines.size() == 2 and str(lines[0]).contains("42%") and str(lines[1]).contains("71%"),
		"panel lines = %s" % str(lines))

	drone.global_position = Vector3(0.0, 1.6, 0.0)
	await process_frame
	await process_frame
	_check("returning_home_restores_the_feed_and_detection",
		is_equal_approx(material.get_shader_parameter("signal_quality"), 1.0)
			and not timer.paused,
		"signal_quality %.4f, timer.paused %s" % [
			material.get_shader_parameter("signal_quality"), timer.paused])

	# Feature 2: settings change the live world at once.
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

	# Feature 2: and they survive a restart.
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


func _detection(
	box: Rect2i, confidence: float, number: int = 1, track_id: int = -1
) -> Object:
	return preload("res://scripts/helipad_detection_client.gd").TrackedDetection.new(
		box, confidence, number, number if track_id < 0 else track_id
	)
