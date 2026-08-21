extends SceneTree
##
## E2E3 - FPV rendered-frame, PNG and frame-cost probe.
##
## Runs the real project in a window, because everything below needs a drawn
## frame: a SubViewport has no image without a rendering device, and a frame-time
## budget measured on a dummy renderer would mean nothing.
##
##   bash tools/godot.sh --path . --script res://tests/fpv_render_probe.gd
##
## The PNG assertions are byte-level and come from the W3C specification: a
## datastream begins with the eight-byte signature, IHDR is its first chunk and
## IEND its last. "Produces a valid PNG buffer" is therefore checked, not
## claimed.

const PNG_SIGNATURE: Array[int] = [137, 80, 78, 71, 13, 10, 26, 10]
const EVIDENCE_DIR := "res://test-output"
const EVIDENCE_PATH := EVIDENCE_DIR + "/E2E3.json"
const PANEL_IMAGE_PATH := EVIDENCE_DIR + "/E2E3-fpv-panel.png"
const MAIN_IMAGE_PATH := EVIDENCE_DIR + "/E2E3-main-view.png"

## Frame-time budget the contract binds "no visible FPS loss" to.
const MAX_FRAME_TIME_RATIO := 1.10
const MIN_SUSTAINED_FPS := 55.0
const MEASURE_SECONDS := 2.0
const WARMUP_FRAMES := 45

var _failures: Array[String] = []
var _checks: int = 0
var _evidence: Dictionary = {}


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	_evidence["scenario_id"] = "E2E3"
	_evidence["kind"] = "real-runtime"
	_evidence["baseline_id"] = "BASELINE-FPV-RENDER"
	_evidence["command"] = "bash tools/godot.sh --path . --script res://tests/fpv_render_probe.gd"
	_evidence["real_runtime"] = true
	_evidence["mock_only"] = false
	_evidence["observed_layers"] = ["entrypoint", "business-authority", "persistence"]
	_evidence["persistence_scope"] = (
		"Filesystem only: this probe writes two PNG frames and its proof artifact and reads "
		+ "the artifact back, failing closed if any write fails. Captured feed frames live in "
		+ "memory and are never persisted or transmitted, which is an exclusion of this phase."
	)
	_evidence["godot_version"] = Engine.get_version_info()["string"]
	_evidence["display_server"] = DisplayServer.get_name()
	_evidence["video_adapter"] = RenderingServer.get_video_adapter_name()

	var main := (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(main)
	await process_frame

	var rig := main.get_node_or_null("Drone/VisualPivot/FpvRig") as Node3D
	var viewport := main.get_node_or_null("Drone/VisualPivot/FpvRig/FpvViewport") as SubViewport
	var panel := main.get_node_or_null("HUD/FpvPanel") as Control
	if rig == null or viewport == null or panel == null:
		printerr("FAIL: the FPV rig or panel is missing from the assembled scene")
		print("RENDER_FPV_RESULT=FAIL checks=0 failures=1")
		quit(1)
		return

	await _advance(WARMUP_FRAMES)
	_check("a_rendering_device_is_present", rig.call("has_rendering_device"),
		"video adapter %s" % RenderingServer.get_video_adapter_name())

	await _the_panel_shows_the_onboard_lens_not_the_main_view(rig, viewport, panel)
	await _capture_produces_a_specification_valid_png(rig, viewport)
	await _the_ring_buffer_evicts_the_oldest_frame(rig)
	await _the_feed_costs_less_than_the_agreed_budget(rig, viewport, panel)

	_evidence["checks"] = _checks
	_evidence["failures"] = _failures
	_evidence["result"] = "PASS" if _failures.is_empty() else "FAIL"
	_evidence["exit_code"] = 0 if _failures.is_empty() else 1
	if not _write_evidence():
		_failures.append("evidence artifact could not be written or read back")

	for failure in _failures:
		printerr("FAIL: %s" % failure)
	print("RENDER_FPV_RESULT=%s checks=%d failures=%d" % [
		"PASS" if _failures.is_empty() else "FAIL", _checks, _failures.size(),
	])
	quit(1 if _failures.size() > 0 else 0)


## The decisive independence test: capture the screen without the panel, then
## with it, and require the panel region to match the onboard feed rather than
## the main view it covers. The effect is switched off for this comparison so
## the scanlines do not muddy the pixel distance; the effect has its own check.
func _the_panel_shows_the_onboard_lens_not_the_main_view(
	rig: Node3D, viewport: SubViewport, panel: Control
) -> void:
	var effect_was_on: bool = panel.get("effect_enabled")
	panel.set("effect_enabled", false)

	panel.visible = false
	await _advance(4)
	var screen_without_panel := await _grab_screen()

	panel.visible = true
	await _advance(4)
	var screen_with_panel := await _grab_screen()
	var feed := viewport.get_texture().get_image()

	var feed_rect := _feed_rect(panel)
	var panel_region := _crop(screen_with_panel, feed_rect)
	var main_region := _crop(screen_without_panel, feed_rect)

	var to_feed := _mean_difference(panel_region, feed)
	var to_main := _mean_difference(panel_region, main_region)
	var feed_vs_main := _mean_difference(feed, main_region)

	_check("the_onboard_feed_differs_from_the_main_view", feed_vs_main > 0.05,
		"mean channel distance %.4f between the two cameras" % feed_vs_main)
	_check("the_panel_draws_the_onboard_feed", to_feed < 0.05,
		"panel to feed distance %.4f" % to_feed)
	_check("the_panel_is_not_showing_the_main_view", to_main > to_feed * 3.0,
		"panel to main %.4f vs panel to feed %.4f" % [to_main, to_feed])

	panel.set("effect_enabled", effect_was_on)
	await _advance(4)
	var screen_with_effect := await _grab_screen()
	var effect_region := _crop(screen_with_effect, feed_rect)
	var effect_distance := _mean_difference(effect_region, panel_region)
	_check("the_scanline_effect_changes_what_is_drawn", effect_distance > 0.002,
		"effect moves the panel by %.4f" % effect_distance)

	# Differing from the main view is not the same as being the drone's view: a
	# camera stuck at the origin would also differ. The feed must track the
	# drone, so the drone is moved and the feed required to change with it.
	var drone := rig.get_parent().get_parent() as Node3D
	var before_move := viewport.get_texture().get_image()
	var origin := drone.global_position
	drone.global_position = origin + Vector3(0.0, 9.0, -14.0)
	drone.rotate_y(deg_to_rad(35.0))
	await _advance(4)
	var after_move := viewport.get_texture().get_image()
	var move_distance := _mean_difference(before_move, after_move)
	_check("the_feed_follows_the_drone", move_distance > 0.03,
		"moving the drone moved the feed by %.4f" % move_distance)
	drone.global_position = origin
	drone.rotate_y(deg_to_rad(-35.0))
	await _advance(4)
	_evidence["distance_feed_before_to_after_move"] = move_distance

	_evidence["panel_feed_rect"] = [feed_rect.position.x, feed_rect.position.y, feed_rect.size.x, feed_rect.size.y]
	_evidence["distance_panel_to_feed"] = to_feed
	_evidence["distance_panel_to_main_view"] = to_main
	_evidence["distance_feed_to_main_view"] = feed_vs_main
	_evidence["distance_effect_on_to_off"] = effect_distance

	_save_image(effect_region, PANEL_IMAGE_PATH)
	_save_image(screen_without_panel, MAIN_IMAGE_PATH)


## Byte-level PNG validation against the W3C specification.
func _capture_produces_a_specification_valid_png(rig: Node3D, viewport: SubViewport) -> void:
	await _advance(2)
	var buffer: PackedByteArray = rig.call("capture_now")
	_check("capture_now_returns_bytes", not buffer.is_empty(),
		"capture returned %d bytes" % buffer.size())
	if buffer.is_empty():
		return

	var signature := buffer.slice(0, 8)
	var signature_ok := true
	for i in range(8):
		if signature[i] != PNG_SIGNATURE[i]:
			signature_ok = false
	_check("buffer_starts_with_the_png_signature", signature_ok,
		"first eight bytes %s" % str(Array(signature)))
	_check("first_chunk_is_ihdr",
		buffer.slice(12, 16).get_string_from_ascii() == "IHDR",
		"first chunk type %s" % buffer.slice(12, 16).get_string_from_ascii())
	_check("last_chunk_is_iend",
		buffer.slice(buffer.size() - 8, buffer.size() - 4).get_string_from_ascii() == "IEND",
		"last chunk type %s" % buffer.slice(buffer.size() - 8, buffer.size() - 4).get_string_from_ascii())

	# A structurally valid header is not the same as a decodable image.
	var decoded := Image.new()
	var decode_error := decoded.load_png_from_buffer(buffer)
	_check("buffer_decodes_back_to_an_image", decode_error == OK,
		"load_png_from_buffer returned %d" % decode_error)
	if decode_error == OK:
		_check("decoded_image_matches_the_feed_resolution",
			decoded.get_size() == viewport.size,
			"decoded %s vs feed %s" % [decoded.get_size(), viewport.size])

	_evidence["png_bytes"] = buffer.size()
	_evidence["png_signature"] = Array(signature)
	_evidence["png_first_chunk"] = buffer.slice(12, 16).get_string_from_ascii()
	_evidence["png_last_chunk"] = buffer.slice(buffer.size() - 8, buffer.size() - 4).get_string_from_ascii()
	_evidence["png_decoded_size"] = [decoded.get_size().x, decoded.get_size().y]


## The ring must stay bounded and drop the oldest frame, not the newest.
func _the_ring_buffer_evicts_the_oldest_frame(rig: Node3D) -> void:
	var original_bound: int = rig.get("buffer_frame_count")
	var capture_was_on: bool = rig.get("capture_enabled")
	# The automatic cadence would insert frames between the manual ones and make
	# the expected order impossible to state.
	rig.set("capture_enabled", false)
	rig.set("buffer_frame_count", 3)
	rig.call("clear_buffer")

	var captured: Array[PackedByteArray] = []
	var drone := rig.get_parent().get_parent() as Node3D
	for i in range(5):
		# Move the drone so consecutive frames really differ; identical bytes
		# would make the eviction order unprovable.
		drone.global_position.y = 6.0 + float(i) * 1.5
		drone.rotate_y(deg_to_rad(9.0))
		await _advance(3)
		captured.append(rig.call("capture_now"))

	_check("buffer_never_exceeds_its_bound", rig.call("get_buffered_frame_count") == 3,
		"buffer holds %d frames for a bound of 3" % rig.call("get_buffered_frame_count"))
	var distinct := {}
	for frame in captured:
		distinct[frame.size()] = true
	_check("captured_frames_are_distinguishable", distinct.size() > 1,
		"%d distinct frame sizes across 5 captures" % distinct.size())

	var kept_the_newest := true
	for offset in range(3):
		if rig.call("get_buffered_frame", offset) != captured[2 + offset]:
			kept_the_newest = false
	_check("the_ring_keeps_the_three_newest_frames_in_order", kept_the_newest,
		"buffered frames match captures 3, 4 and 5" if kept_the_newest else "buffered order does not match")
	_check("the_oldest_frames_were_dropped",
		rig.call("get_buffered_frame", 0) != captured[0]
			and rig.call("get_buffered_frame", 0) != captured[1],
		"the first two captures are no longer in the ring")
	_check("latest_frame_is_the_last_capture",
		rig.call("get_latest_frame") == captured[4],
		"latest frame matches the fifth capture")

	_evidence["ring_bound_under_test"] = 3
	_evidence["ring_frames_after_five_captures"] = rig.call("get_buffered_frame_count")
	_evidence["ring_bytes_after_five_captures"] = rig.call("get_buffered_byte_count")
	_evidence["capture_frame_sizes"] = captured.map(func(f: PackedByteArray) -> int: return f.size())

	rig.set("buffer_frame_count", original_bound)
	rig.set("capture_enabled", capture_was_on)
	rig.call("clear_buffer")


## Measures what the feed actually costs. Vsync is switched off first: pinned to
## the display refresh every frame would take the same time whatever the work.
func _the_feed_costs_less_than_the_agreed_budget(
	rig: Node3D, viewport: SubViewport, panel: Control
) -> void:
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	await _advance(WARMUP_FRAMES)

	# Off: no feed rendering, no capture, no panel.
	panel.visible = false
	rig.set("capture_enabled", false)
	viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	await _advance(WARMUP_FRAMES)
	var without := await _measure_frame_time()

	# On: exactly the shipped configuration.
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	rig.set("capture_enabled", true)
	panel.visible = true
	await _advance(WARMUP_FRAMES)
	var with_feed := await _measure_frame_time()

	var ratio: float = with_feed["mean_ms"] / maxf(without["mean_ms"], 0.0001)
	var fps: float = 1000.0 / maxf(with_feed["mean_ms"], 0.0001)
	_check("frame_time_stays_within_the_budget", ratio <= MAX_FRAME_TIME_RATIO,
		"%.4f ms without the feed, %.4f ms with it, ratio %.4f (budget %.2f)" % [
			without["mean_ms"], with_feed["mean_ms"], ratio, MAX_FRAME_TIME_RATIO])
	_check("the_enabled_configuration_sustains_the_target_rate", fps >= MIN_SUSTAINED_FPS,
		"%.1f fps with the feed enabled (floor %.0f)" % [fps, MIN_SUSTAINED_FPS])

	_evidence["frame_time_without_feed_ms"] = without
	_evidence["frame_time_with_feed_ms"] = with_feed
	_evidence["frame_time_ratio"] = ratio
	_evidence["fps_with_feed"] = fps
	_evidence["captures_during_measurement"] = rig.call("get_capture_count")


func _measure_frame_time() -> Dictionary:
	var frames := 0
	var worst := 0.0
	var started := Time.get_ticks_usec()
	var previous := started
	while float(Time.get_ticks_usec() - started) / 1000000.0 < MEASURE_SECONDS:
		await process_frame
		var now := Time.get_ticks_usec()
		var frame_ms := float(now - previous) / 1000.0
		previous = now
		worst = maxf(worst, frame_ms)
		frames += 1
	var elapsed_ms := float(Time.get_ticks_usec() - started) / 1000.0
	return {
		"mean_ms": elapsed_ms / maxf(float(frames), 1.0),
		"worst_ms": worst,
		"frames": frames,
		"elapsed_ms": elapsed_ms,
	}


func _feed_rect(panel: Control) -> Rect2i:
	var feed := panel.get_node("Border/Feed") as TextureRect
	return Rect2i(Vector2i(feed.global_position), Vector2i(feed.size))


func _grab_screen() -> Image:
	await RenderingServer.frame_post_draw
	return root.get_texture().get_image()


func _crop(source: Image, rect: Rect2i) -> Image:
	return source.get_region(rect)


## Mean absolute per-channel difference over a sampled grid. Sampling rather
## than every pixel keeps the probe fast without changing the verdict.
func _mean_difference(a: Image, b: Image) -> float:
	if a == null or b == null:
		return 1.0
	var width := mini(a.get_width(), b.get_width())
	var height := mini(a.get_height(), b.get_height())
	if width == 0 or height == 0:
		return 1.0
	var total := 0.0
	var samples := 0
	var step := maxi(1, int(float(height) / 60.0))
	for y in range(0, height, step):
		for x in range(0, width, step):
			var pa := a.get_pixel(x, y)
			var pb := b.get_pixel(x, y)
			total += absf(pa.r - pb.r) + absf(pa.g - pb.g) + absf(pa.b - pb.b)
			samples += 1
	return total / maxf(float(samples) * 3.0, 1.0)


func _save_image(image: Image, path: String) -> void:
	if image == null:
		_failures.append("no image to save for %s" % path)
		return
	var error := image.save_png(ProjectSettings.globalize_path(path))
	if error != OK:
		_failures.append("could not save %s: error %d" % [path, error])
	else:
		print("  saved %s (%dx%d)" % [path, image.get_width(), image.get_height()])


func _write_evidence() -> bool:
	var directory := ProjectSettings.globalize_path(EVIDENCE_DIR)
	if DirAccess.make_dir_recursive_absolute(directory) != OK and not DirAccess.dir_exists_absolute(directory):
		printerr("evidence directory could not be created: %s" % directory)
		return false
	var path := ProjectSettings.globalize_path(EVIDENCE_PATH)
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		printerr("evidence file could not be opened: error %d" % FileAccess.get_open_error())
		return false
	file.store_string(JSON.stringify(_evidence, "  "))
	file.close()
	var written := FileAccess.open(path, FileAccess.READ)
	if written == null:
		printerr("evidence file could not be read back: error %d" % FileAccess.get_open_error())
		return false
	var round_trip = JSON.parse_string(written.get_as_text())
	written.close()
	if typeof(round_trip) != TYPE_DICTIONARY or round_trip.get("scenario_id") != "E2E3":
		printerr("evidence file did not round-trip")
		return false
	print("  evidence: %s (round-trip verified)" % EVIDENCE_PATH)
	return true


func _advance(frames: int) -> void:
	for i in range(frames):
		await process_frame


func _check(name: String, passed: bool, detail: String) -> void:
	_checks += 1
	if passed:
		print("  PASS %-52s %s" % [name, detail])
	else:
		_failures.append("%s -> %s" % [name, detail])
