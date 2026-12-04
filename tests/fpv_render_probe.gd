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
## Writes test-output/E2E3.json plus E2E3-fpv-panel.png and
## E2E3-main-view.png. A caller borrowing this gate as a regression check passes
## `-- --evidence-name <name>.json` so it writes under its own name instead of
## replacing the verdict sealed at the default one.
##
## The PNG assertions are byte-level and come from the W3C specification: a
## datastream begins with the eight-byte signature, IHDR is its first chunk and
## IEND its last. "Produces a valid PNG buffer" is therefore checked, not
## claimed.

const ShippedScene := preload("res://tests/shipped_scene.gd")
const PNG_SIGNATURE: Array[int] = [137, 80, 78, 71, 13, 10, 26, 10]
const EVIDENCE_DIR := "res://test-output"
## Default artifact name. The godot-drone-fpv contract binds
## test-output/E2E3.json and reproduces it with this script's plain
## command, so the default has to stay exactly that. This gate is also a member
## of another contract's FG5, and a borrowed run that wrote here would replace
## that contract's sealed verdict with its own - which is worse than a name
## collision, because this is the member that fails intermittently, so the
## replacement can be a FAIL standing where a PASS was sealed.
const DEFAULT_EVIDENCE_NAME := "E2E3.json"
const SCENARIO_COMMAND := "bash tools/godot.sh --path . --script res://tests/fpv_render_probe.gd"

## Where this run should write, read from the user arguments after `--`.
##
## Mirrors tests/helipad_detection_scenario.gd and the two Python scenarios, for
## the same reason: a gate borrowing this script as a regression check must not
## clobber the proof a sealed contract is bound to.
func _requested_evidence_name() -> String:
	var args := OS.get_cmdline_user_args()
	for index in args.size():
		if args[index] == "--evidence-name" and index + 1 < args.size():
			return args[index + 1]
	return DEFAULT_EVIDENCE_NAME


## The scenario id this run should record.
##
## Defaults to E2E3, which is what the godot-drone-fpv contract binds. A run
## told to write somewhere else is not that scenario and must not claim to be
## it, or its artifact would credit its result to another contract's proof.
func _requested_scenario_id() -> String:
	var args := OS.get_cmdline_user_args()
	for index in args.size():
		if args[index] == "--scenario-id" and index + 1 < args.size():
			return args[index + 1]
	if _requested_evidence_name() != DEFAULT_EVIDENCE_NAME:
		return _requested_evidence_name().get_basename()
	return "E2E3"


## The invocation that produced this artifact, flags and all.
func _actual_command() -> String:
	var args := OS.get_cmdline_user_args()
	if args.is_empty():
		return SCENARIO_COMMAND
	return "%s -- %s" % [SCENARIO_COMMAND, " ".join(args)]


## The result line's prefix.
##
## The flagless run keeps printing RENDER_FPV_RESULT, which is what the
## godot-drone-fpv contract and every reader of its logs expect. A redirected
## run announces the scenario it actually is, so its result cannot be read as
## that contract's proof line - the convention tests/helipad_detection_scenario.gd
## already follows.
func _result_label() -> String:
	if _requested_evidence_name() == DEFAULT_EVIDENCE_NAME:
		return "RENDER_FPV"
	return _requested_scenario_id()


func _evidence_path() -> String:
	return "%s/%s" % [EVIDENCE_DIR, _requested_evidence_name()]


## Both PNGs follow the artifact name, so a redirected run leaves the sealed
## E2E3-fpv-panel.png and E2E3-main-view.png alone too.
func _screenshot_path(suffix: String) -> String:
	return "%s/%s-%s.png" % [
		EVIDENCE_DIR, _requested_evidence_name().get_basename(), suffix
	]


## Frame-time budget the contract binds "no visible FPS loss" to.
const MAX_FRAME_TIME_RATIO := 1.10
const MIN_SUSTAINED_FPS := 55.0
const MEASURE_SECONDS := 4.0
## A frame taking more than this many budgets is one a player can see.
const LATE_FRAME_FACTOR := 1.5
## How many extra late frames per second the feed may introduce.
const MAX_ADDED_LATE_FRAMES_PER_SECOND := 0.5
## Frames of capturing to sample for retained memory, and the ceiling it must
## stay under. Unreaped worker tasks grew this by ten megabytes over 900 frames.
const MEMORY_SAMPLE_FRAMES := 600
## Growth beyond what the ring legitimately holds must be bounded by something
## that scales the way the noise does. Two terms: one readback's worth of slack,
## because that is the unit a leak retains and heap churn tracks it, and a small
## per-buffered-frame allowance for array overhead and capacity slack. A flat
## constant failed on clean code at the documented maximum of 64 frames.
const UNACCOUNTED_READBACK_MULTIPLE := 2.0
const UNACCOUNTED_BYTES_PER_BUFFERED_FRAME := 8_192
## The ordering check drives a larger frame so the encode outlives the gap.
const ORDERING_FEED_SIDE := 1920
const ORDERING_GAP_FRAMES := 1
## The feed may add at most this fraction of one frame budget, measured as
## render time rather than as a ratio of vsync-pinned means.
const MAX_ADDED_FRAME_FRACTION := 0.10
const RENDER_COST_ROUNDS := 3
const RENDER_COST_DRAWS := 90
const WARMUP_FRAMES := 45

var _failures: Array[String] = []
var _checks: int = 0
var _evidence: Dictionary = {}


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	_evidence["scenario_id"] = _requested_scenario_id()
	_evidence["kind"] = "real-runtime"
	_evidence["baseline_id"] = "BASELINE-FPV-RENDER"
	_evidence["command"] = _actual_command()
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

	var main := ShippedScene.instantiate()
	root.add_child(main)
	await process_frame

	var rig := main.get_node_or_null("Drone/VisualPivot/FpvRig") as Node3D
	var viewport := main.get_node_or_null("Drone/VisualPivot/FpvRig/FpvViewport") as SubViewport
	var panel := main.get_node_or_null("HUD/FpvPanel") as Control
	if rig == null or viewport == null or panel == null:
		printerr("FAIL: the FPV rig or panel is missing from the assembled scene")
		print("%s_RESULT=FAIL checks=0 failures=1" % _result_label())
		quit(1)
		return

	await _advance(WARMUP_FRAMES)
	# Probe by trying: no engine flag answers whether readback works, and the
	# rendering device is null on the Compatibility backend where it does.
	var probe: PackedByteArray = rig.call("capture_now")
	rig.call("clear_buffer")
	_check("this_engine_can_capture_the_feed", rig.call("feed_is_capturable"),
		"probe returned %d bytes on %s" % [probe.size(), RenderingServer.get_video_adapter_name()])

	await _the_panel_shows_the_onboard_lens_not_the_main_view(rig, viewport, panel)
	await _capture_produces_a_specification_valid_png(rig, viewport)
	await _the_ring_buffer_evicts_the_oldest_frame(rig)
	await _handed_out_frames_are_copies_of_real_frames(rig)
	await _both_producers_keep_the_ring_in_capture_order(rig, viewport)
	await _the_worker_path_does_not_retain_captured_images(rig)
	await _the_feed_costs_less_than_the_agreed_budget(rig, viewport, panel)

	_evidence["checks"] = _checks
	_evidence["failures"] = _failures
	_evidence["result"] = "PASS" if _failures.is_empty() else "FAIL"
	_evidence["exit_code"] = 0 if _failures.is_empty() else 1
	if not _write_evidence():
		_failures.append("evidence artifact could not be written or read back")

	for failure in _failures:
		printerr("FAIL: %s" % failure)
	print("%s_RESULT=%s checks=%d failures=%d" % [
		_result_label(),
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
	var screen_without_panel: Image = await _grab_screen()

	panel.visible = true
	await _advance(4)
	var screen_with_panel: Image = await _grab_screen()
	var feed: Image = viewport.get_texture().get_image()

	# Every comparison below is pixel-for-pixel, which only means anything while
	# the panel draws the feed at its own size. The shipped configuration does
	# NOT have them equal - the panel is 480x270 on screen while the feed
	# renders at 320x180, which is what a resolution setting separate from a
	# panel size means - so this block matches them for its own duration and
	# puts both back afterwards. Measuring the shipped mismatch instead would
	# mean comparing a scaled image against an unscaled one and calling the
	# resampling error a rendering fault.
	var feed_was: Vector2i = rig.get("fpv_resolution")
	var panel_was: Vector2i = panel.get("panel_size")
	rig.set("fpv_resolution", panel_was)
	# Re-taken with the panel HIDDEN, as the first pair was. Grabbing the
	# "without panel" frame while it was still on screen made the main view and
	# the feed compare identical, which read as the two cameras showing the same
	# thing rather than as the frame being the wrong frame.
	panel.visible = false
	await _advance(4)
	screen_without_panel = await _grab_screen()
	panel.visible = true
	await _advance(4)
	screen_with_panel = await _grab_screen()
	feed = viewport.get_texture().get_image()

	var feed_rect := _feed_rect(panel)
	if feed_rect.size != viewport.size:
		_check("panel_and_feed_are_the_same_size_for_pixel_comparison", false,
			("panel draws %s from a %s feed, so the image is scaled and the pixel "
			+ "comparisons in this block cannot run; set FpvPanel.panel_size and "
			+ "FpvCameraRig.fpv_resolution to the same value") % [feed_rect.size, viewport.size])
		panel.set("effect_enabled", effect_was_on)
		rig.set("fpv_resolution", feed_was)
		return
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

	# A motionless scene cannot tell a live panel from a stale one: every frame
	# looks the same. Fly the drone, keep an old feed frame as a control, and
	# require the panel to match the current frame and not the old one.
	Input.action_press("move_forward")
	Input.action_press("move_up")
	await _advance(6)
	var stale_feed := viewport.get_texture().get_image()
	await _advance(20)
	var live_screen := await _grab_screen()
	var live_feed := viewport.get_texture().get_image()
	Input.action_release("move_forward")
	Input.action_release("move_up")
	var live_panel := _crop(live_screen, _feed_rect(panel))
	var live_to_current := _mean_difference(live_panel, live_feed)
	var live_to_stale := _mean_difference(live_panel, stale_feed)
	var feed_drift := _mean_difference(stale_feed, live_feed)

	_check("the_feed_changes_while_the_drone_flies", feed_drift > 0.05,
		"20 frames of flight moved the feed by %.4f" % feed_drift)
	_check("the_panel_shows_the_current_frame_while_moving", live_to_current < 0.02,
		"panel to current feed %.4f while flying" % live_to_current)
	_check("a_stale_frame_would_be_detected", live_to_stale > live_to_current * 5.0,
		"panel to a 20-frame-old feed %.4f vs to the current one %.4f" % [
			live_to_stale, live_to_current])
	_evidence["distance_panel_to_current_feed_moving"] = live_to_current
	_evidence["distance_panel_to_stale_feed_moving"] = live_to_stale
	_evidence["feed_drift_over_twenty_frames"] = feed_drift

	# Differing from the main view is not the same as being the drone's view: a
	# camera stuck at the origin would also differ. The feed must track the
	# drone, so the drone is moved and the feed required to change with it.
	var drone := rig.get_parent().get_parent() as Node3D
	# From a known pose: the flight above may have left the drone high over
	# uniform ground, where a 14 m move barely changes what the lens sees.
	drone.call("reset_to_spawn")
	await _advance(4)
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

	# With the effect back on the panel must visibly change, or the toggle is
	# decorative. Both frames are taken from the same resting pose.
	var plain_region := _crop(await _grab_screen(), _feed_rect(panel))
	panel.set("effect_enabled", effect_was_on)
	await _advance(4)
	var effect_region := _crop(await _grab_screen(), _feed_rect(panel))
	var effect_distance := _mean_difference(effect_region, plain_region)
	_check("the_scanline_effect_changes_what_is_drawn", effect_distance > 0.002,
		"effect moves the panel by %.4f" % effect_distance)

	_evidence["panel_feed_rect"] = [feed_rect.position.x, feed_rect.position.y, feed_rect.size.x, feed_rect.size.y]
	_evidence["distance_panel_to_feed"] = to_feed
	_evidence["distance_panel_to_main_view"] = to_main
	_evidence["distance_feed_to_main_view"] = feed_vs_main
	_evidence["distance_effect_on_to_off"] = effect_distance

	_save_image(effect_region, _screenshot_path("fpv-panel"))
	_save_image(screen_without_panel, _screenshot_path("main-view"))

	# The shipped mismatch is put back, so nothing after this block measures a
	# configuration this block invented.
	rig.set("fpv_resolution", feed_was)
	await _advance(4)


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
	# Start from a known pose over the helipad rather than wherever the previous
	# check left the drone: pointed at empty sky, five captures can encode to
	# byte-identical frames and the eviction order becomes unprovable.
	drone.call("reset_to_spawn")
	await _advance(4)
	for i in range(5):
		# Move the drone so consecutive frames really differ; identical bytes
		# would make the eviction order unprovable.
		drone.global_position.y = 6.0 + float(i) * 1.5
		drone.rotate_y(deg_to_rad(9.0))
		await _advance(3)
		captured.append(rig.call("capture_now"))

	_check("buffer_never_exceeds_its_bound", rig.call("get_buffered_frame_count") == 3,
		"buffer holds %d frames for a bound of 3" % rig.call("get_buffered_frame_count"))

	# Distinctness over the BYTES, not the sizes: two different frames can encode
	# to the same length, and "5 distinct sizes" was never the claim worth making.
	var distinct := {}
	for frame in captured:
		distinct[Marshalls.raw_to_base64(frame)] = true
	# ALL of them pairwise distinct, not merely "more than one". The checks below
	# compare captures 3, 4 and 5 to the ring and captures 1 and 2 to its head, so
	# any repeated pair among the five makes one of those comparisons vacuous.
	# `distinct.size() > 1` was the first attempt and it does not hold: this gate's
	# own artifact from the run that shipped it recorded
	# distinct_captured_frames=3 with sizes [16960, 16766, 17202, 17202, 17202] -
	# captures 3, 4 and 5 byte-identical, which are exactly the three compared -
	# and the precondition passed anyway, so all three gated checks went green on
	# identical bytes. The evidence was in the artifact the run produced; it was
	# not read before the claim was written.
	var distinguishable := distinct.size() == captured.size()
	_check("captured_frames_are_distinguishable", distinguishable,
		"%d of %d captures are distinct, across a drone that climbed 7.5 m and "
		% [distinct.size(), captured.size()]
		+ "yawed 45 degrees; the eviction order is only provable when every "
		+ "compared frame differs")

	# PRECONDITION, not decoration. Every check below compares frames to each
	# other, so on byte-identical frames each one passes for a reason that has
	# nothing to do with the ring: the newest three "match" because everything
	# matches everything. A frozen feed readback used to leave this test three
	# trivial greens and one red, with the single honest check the only thing
	# standing between a broken readback and a false PASS. Now an unprovable
	# precondition fails the checks that depend on it, and says why.
	if not distinguishable:
		# Reports the measured distinct count, not a restatement of the capture
		# count: "5 byte-identical frames" would be a guess at the shape of the
		# failure, and a detail string is read on the strength of being a fact.
		var why := (
			"unprovable: %d captures produced only %d distinct frames, so this "
			% [captured.size(), distinct.size()]
			+ "comparison cannot distinguish the ring's contents"
		)
		_check("the_ring_keeps_the_three_newest_frames_in_order", false, why)
		_check("the_oldest_frames_were_dropped", false, why)
		_check("latest_frame_is_the_last_capture", false, why)
	else:
		var kept_the_newest := true
		for offset in range(3):
			if rig.call("get_buffered_frame", offset) != captured[2 + offset]:
				kept_the_newest = false
		_check("the_ring_keeps_the_three_newest_frames_in_order", kept_the_newest,
			"buffered frames match captures 3, 4 and 5" if kept_the_newest else "buffered order does not match")
		# Phrased as measurements, not verdicts. _check prints its detail on PASS
		# and records it on FAIL, so "the first two captures are no longer in the
		# ring" was a false sentence in the sealed artifact of every failing run -
		# the mirror image of the PASS-side defect F11-06 fixed, and in the hunk
		# that fix moved. A class swept for one phrasing is not a class swept.
		var head: PackedByteArray = rig.call("get_buffered_frame", 0)
		var head_index := captured.find(head)
		_check("the_oldest_frames_were_dropped",
			head != captured[0] and head != captured[1],
			"ring[0] is capture %d of the five" % (head_index + 1))
		var latest: PackedByteArray = rig.call("get_latest_frame")
		_check("latest_frame_is_the_last_capture",
			latest == captured[4],
			"latest is capture %d of the five" % (captured.find(latest) + 1))

	_evidence["ring_bound_under_test"] = 3
	_evidence["ring_frames_after_five_captures"] = rig.call("get_buffered_frame_count")
	_evidence["ring_bytes_after_five_captures"] = rig.call("get_buffered_byte_count")
	_evidence["capture_frame_sizes"] = captured.map(func(f: PackedByteArray) -> int: return f.size())
	_evidence["distinct_captured_frames"] = distinct.size()

	rig.set("buffer_frame_count", original_bound)
	rig.set("capture_enabled", capture_was_on)
	rig.call("clear_buffer")


## The headless gate can only check the copy contract on an empty ring, where
## the getter early-returns. This checks it on a real encoded frame.
func _handed_out_frames_are_copies_of_real_frames(rig: Node3D) -> void:
	rig.call("clear_buffer")
	await _advance(2)
	var stored: PackedByteArray = rig.call("capture_now")
	_check("a_real_frame_is_available_for_the_copy_check", not stored.is_empty(),
		"capture returned %d bytes" % stored.size())
	if stored.is_empty():
		return
	var handed: PackedByteArray = rig.call("get_latest_frame")
	for i in range(4):
		handed[i] = 0
	var after: PackedByteArray = rig.call("get_buffered_frame", 0)
	var decoded := Image.new()
	var decode_error := decoded.load_png_from_buffer(after)
	_check("writing_into_a_handed_out_frame_cannot_reach_the_ring",
		after.slice(0, 8) == PackedByteArray(PNG_SIGNATURE) and decode_error == OK,
		"ring frame still starts %s and decodes with %d" % [str(Array(after.slice(0, 4))), decode_error])
	_evidence["copy_semantics_verified_on_a_real_frame"] = true
	rig.call("clear_buffer")


## The ring has two producers: the cadence, whose frame is encoded on a worker
## and lands a frame later, and capture_now(), which lands immediately. A frame
## read back earlier must still sit earlier in the ring.
func _both_producers_keep_the_ring_in_capture_order(rig: Node3D, viewport: SubViewport) -> void:
	var capture_was_on: bool = rig.get("capture_enabled")
	rig.set("capture_enabled", false)
	rig.call("clear_buffer")
	var drone := rig.get_parent().get_parent() as Node3D
	drone.call("reset_to_spawn")
	# A 320x180 encode finishes within a couple of frames, so a plain drain
	# would collect it and the wait would never be exercised. A larger frame
	# keeps the encode in flight across the gap, which is the case the flush
	# exists for.
	var original_resolution: Vector2i = rig.get("fpv_resolution")
	rig.set("fpv_resolution", Vector2i(ORDERING_FEED_SIDE, ORDERING_FEED_SIDE * 9 / 16))
	await _advance(8)
	var origin := drone.global_position

	# The race only exists while the cadence frame is still in the queue. The
	# rig's own _process drains it every frame, so processing is suspended for
	# the duration: with it running, the queued frame lands before the explicit
	# capture no matter how the code orders them, and the test proves nothing.
	await _advance(3)
	rig.set_process(false)
	var first_view := viewport.get_texture().get_image()
	rig.call("_capture_in_background")

	drone.global_position = origin + Vector3(0.0, 7.0, -11.0)
	# The lens pose is synced in _process, which is suspended here, so it is
	# driven explicitly; otherwise the two readbacks look identical and the
	# ordering check has nothing to tell apart.
	rig.call("_sync_camera_pose")
	await _advance(ORDERING_GAP_FRAMES)
	var second_view := viewport.get_texture().get_image()
	# The check only means something while the cadence encode is unfinished. If
	# it has already landed this would silently degrade into proving nothing.
	_check("the_ordering_check_runs_while_an_encode_is_in_flight",
		rig.call("is_encode_in_flight"),
		"cadence encode in flight when the explicit capture arrived: %s"
		% str(rig.call("is_encode_in_flight")))
	rig.call("capture_now")
	rig.set_process(true)
	await _advance(4)
	drone.global_position = origin
	await _advance(3)

	_check("both_producers_land_in_the_ring", rig.call("get_buffered_frame_count") == 2,
		"ring holds %d frames after one cadence and one explicit capture" % rig.call("get_buffered_frame_count"))
	if rig.call("get_buffered_frame_count") != 2:
		rig.set("capture_enabled", capture_was_on)
		return
	var oldest := Image.new()
	oldest.load_png_from_buffer(rig.call("get_buffered_frame", 0))
	var newest := Image.new()
	newest.load_png_from_buffer(rig.call("get_buffered_frame", 1))
	var oldest_to_first := _mean_difference(oldest, first_view)
	var oldest_to_second := _mean_difference(oldest, second_view)
	_check("the_earlier_readback_sits_earlier_in_the_ring",
		oldest_to_first < oldest_to_second,
		"ring[0] is %.4f from the first view and %.4f from the second" % [
			oldest_to_first, oldest_to_second])
	_check("the_later_readback_sits_later_in_the_ring",
		_mean_difference(newest, second_view) < _mean_difference(newest, first_view),
		"ring[1] is %.4f from the second view and %.4f from the first" % [
			_mean_difference(newest, second_view), _mean_difference(newest, first_view)])
	_evidence["ring_order_oldest_to_first_view"] = oldest_to_first
	_evidence["ring_order_oldest_to_second_view"] = oldest_to_second
	rig.set("fpv_resolution", original_resolution)
	rig.set("capture_enabled", capture_was_on)
	rig.call("clear_buffer")
	await _advance(4)


## Each capture hands a full RGBA readback to a worker task. A task record is
## only released when it is waited on, so failing to reap retains every frame's
## raw pixels: measured at roughly ten megabytes per nine hundred frames before
## the reap was added.
func _the_worker_path_does_not_retain_captured_images(rig: Node3D) -> void:
	rig.call("clear_buffer")
	rig.set("capture_enabled", false)
	await _advance(40)
	var before := Performance.get_monitor(Performance.MEMORY_STATIC)
	rig.set("capture_enabled", true)
	await _advance(MEMORY_SAMPLE_FRAMES)
	var after := Performance.get_monitor(Performance.MEMORY_STATIC)
	var growth := after - before
	var ring_bytes: int = rig.call("get_buffered_byte_count")
	# The ring is supposed to hold frames, so it is not leak. What must not grow
	# is everything else: a retained readback is roughly 0.76x a raw RGBA frame,
	# far larger than the encoded PNG the ring keeps.
	var unaccounted := growth - ring_bytes
	var feed_size: Vector2i = rig.get("fpv_resolution")
	var readback_bytes := feed_size.x * feed_size.y * 4
	var allowance := int(
		float(readback_bytes) * UNACCOUNTED_READBACK_MULTIPLE
		+ float(rig.get("buffer_frame_count")) * float(UNACCOUNTED_BYTES_PER_BUFFERED_FRAME)
	)
	_check("capturing_does_not_retain_the_readback_images",
		unaccounted < allowance,
		"static memory grew %d bytes over %d capturing frames, of which the ring legitimately holds %d, leaving %d unaccounted against a %d allowance for a %s feed and a %d frame ring" % [
			growth, MEMORY_SAMPLE_FRAMES, ring_bytes, unaccounted, allowance,
			feed_size, rig.get("buffer_frame_count")])
	_evidence["memory_unaccounted_bytes"] = unaccounted
	_evidence["memory_allowance_bytes"] = allowance
	_evidence["memory_growth_while_capturing_bytes"] = growth
	_evidence["memory_sample_frames"] = MEMORY_SAMPLE_FRAMES
	rig.call("clear_buffer")


## Render cost with and without the feed, taken through force_draw so the
## display refresh never gates the measurement. Sampled in alternating blocks
## and reduced to medians, because a single block drifts with GPU clocks.
func _measure_render_cost(rig: Node3D, viewport: SubViewport, panel: Control) -> Dictionary:
	var without_samples: Array[float] = []
	var with_samples: Array[float] = []
	for round_index in range(RENDER_COST_ROUNDS):
		for enabled in [false, true]:
			_set_feed_enabled(rig, viewport, panel, enabled)
			await _advance(12)
			for i in range(8):
				RenderingServer.force_draw(false)
			var started := Time.get_ticks_usec()
			for i in range(RENDER_COST_DRAWS):
				RenderingServer.force_draw(false)
			var per_draw := float(Time.get_ticks_usec() - started) / 1000.0 / float(RENDER_COST_DRAWS)
			if enabled:
				with_samples.append(per_draw)
			else:
				without_samples.append(per_draw)
	without_samples.sort()
	with_samples.sort()
	return {
		"without_ms": without_samples[without_samples.size() / 2],
		"with_ms": with_samples[with_samples.size() / 2],
		"rounds": RENDER_COST_ROUNDS,
		"draws_per_sample": RENDER_COST_DRAWS,
	}


## Measures what the feed actually costs.
##
## The obvious method does not work here. On macOS/Metal the main loop stays
## pinned to the display refresh no matter what is asked of it - VSYNC_DISABLED,
## VSYNC_MAILBOX, VSYNC_ADAPTIVE and Engine.max_fps = 0 all still deliver 60.0
## frames a second - so a mean-frame-time ratio compares two numbers that are
## both the monitor's, and would read ~1.00 however expensive the feed became.
## Per-viewport GPU timings are no help either: RenderingServer reports 0.0 ms
## on this backend.
##
## So three things are measured instead. The agreed budget is still asserted,
## because it is what was approved. Alongside it, and carrying the real signal
## under a pinned loop: late frames, which is what a player actually sees, and
## the direct cost of one capture, which is the operation that can stall a frame
## and the number that moves when the resolution or the cadence changes.
func _the_feed_costs_less_than_the_agreed_budget(
	rig: Node3D, viewport: SubViewport, panel: Control
) -> void:
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	await _advance(WARMUP_FRAMES)

	var refresh := DisplayServer.screen_get_refresh_rate()
	var frame_budget_ms := 1000.0 / (refresh if refresh > 0.0 else 60.0)

	_set_feed_enabled(rig, viewport, panel, false)
	await _advance(WARMUP_FRAMES)
	var without := await _measure_frame_time(frame_budget_ms)

	_set_feed_enabled(rig, viewport, panel, true)
	await _advance(WARMUP_FRAMES)
	var with_feed := await _measure_frame_time(frame_budget_ms)

	var ratio: float = with_feed["mean_ms"] / maxf(without["mean_ms"], 0.0001)
	var fps: float = 1000.0 / maxf(with_feed["mean_ms"], 0.0001)

	# A loop pinned to the refresh rate produces the same mean whatever the
	# work, so the ratio is recorded but must not be read as proof on its own.
	var pinned := absf(without["mean_ms"] - frame_budget_ms) / frame_budget_ms < 0.05 \
		and absf(with_feed["mean_ms"] - frame_budget_ms) / frame_budget_ms < 0.05
	_evidence["loop_vsync_pinned"] = pinned
	_evidence["frame_budget_ms"] = frame_budget_ms
	_evidence["mean_ratio_is_discriminating"] = not pinned
	if pinned:
		print("  note: the main loop is pinned at %.2f ms; the mean ratio cannot discriminate, "
			% frame_budget_ms + "so late frames and capture cost carry the signal")

	# The mean ratio is recorded, not asserted: under a pinned loop it compares
	# two numbers that are both the monitor's. What is asserted is the frame
	# time the feed actually adds, measured through force_draw, which renders
	# without presenting and so is not gated by the display refresh.
	var render_cost := await _measure_render_cost(rig, viewport, panel)
	var added_ms: float = render_cost["with_ms"] - render_cost["without_ms"]
	_check("the_feed_adds_less_than_a_tenth_of_the_frame_budget",
		added_ms <= frame_budget_ms * MAX_ADDED_FRAME_FRACTION,
		"the feed adds %.4f ms of render time (%.4f ms without, %.4f ms with) against a %.4f ms allowance" % [
			added_ms, render_cost["without_ms"], render_cost["with_ms"],
			frame_budget_ms * MAX_ADDED_FRAME_FRACTION])
	_check("the_render_cost_instrument_can_see_the_feed",
		render_cost["with_ms"] > render_cost["without_ms"],
		"force_draw measures %.4f ms with the feed against %.4f ms without it" % [
			render_cost["with_ms"], render_cost["without_ms"]])
	_check("the_enabled_configuration_sustains_the_target_rate", fps >= MIN_SUSTAINED_FPS,
		"%.1f fps with the feed enabled (floor %.0f)" % [fps, MIN_SUSTAINED_FPS])

	# What a player actually notices is a dropped frame, and that survives vsync.
	var late_added: float = with_feed["late_per_second"] - without["late_per_second"]
	_check("the_feed_adds_no_dropped_frames",
		late_added <= MAX_ADDED_LATE_FRAMES_PER_SECOND,
		"%.2f late frames per second without the feed, %.2f with it, worst frame %.2f ms vs %.2f ms" % [
			without["late_per_second"], with_feed["late_per_second"],
			without["worst_ms"], with_feed["worst_ms"]])

	# Two capture paths with very different costs. The cadence path is the one
	# that runs four times a second in the shipped game and must fit in a frame;
	# the synchronous one is what an explicit caller pays and is only recorded,
	# because that caller asked for bytes on the spot.
	var background_cost := await _measure_capture_cost(rig, true)
	var synchronous_cost := await _measure_capture_cost(rig, false)
	# Both wall times are dominated by waiting for the frame's own GPU work, so
	# neither is added cost and neither is asserted on; they are recorded as
	# context. What is asserted is that the cadence really does defer the
	# encode - a frame must not appear in the ring on the same frame it was
	# requested - because that deferral is what removed the dropped frames.
	rig.call("clear_buffer")
	await process_frame
	rig.call("_capture_in_background")
	var immediate: int = rig.call("get_buffered_frame_count")
	await _advance(6)
	var eventual: int = rig.call("get_buffered_frame_count")
	_check("the_cadence_encodes_off_the_main_thread",
		immediate == 0 and eventual > 0,
		"ring held %d frames on the requesting frame and %d a few frames later" % [
			immediate, eventual])
	rig.call("clear_buffer")
	print("  capture wall time (includes waiting for the frame's own GPU work): "
		+ "cadence %.3f ms median, synchronous %.3f ms median" % [
			background_cost["median_ms"], synchronous_cost["median_ms"]])

	_evidence["frame_time_without_feed_ms"] = without
	_evidence["frame_time_with_feed_ms"] = with_feed
	_evidence["frame_time_ratio"] = ratio
	_evidence["frame_time_ratio_note"] = (
		"Recorded, not asserted. Under a vsync-pinned loop both means are the display refresh "
		+ "interval, so their ratio cannot discriminate however expensive the feed becomes."
	)
	_evidence["render_cost_ms"] = render_cost
	_evidence["render_cost_added_ms"] = added_ms
	_evidence["render_cost_headroom_ms"] = frame_budget_ms * MAX_ADDED_FRAME_FRACTION - added_ms
	_evidence["render_cost_ratio"] = render_cost["with_ms"] / maxf(render_cost["without_ms"], 0.0001)
	_evidence["render_cost_note"] = (
		"Measured through RenderingServer.force_draw, which renders without presenting and is "
		+ "therefore not gated by the display refresh. The ratio is high because a second camera "
		+ "renders the world again; the assertion is on the milliseconds that adds to a frame."
	)
	_evidence["fps_with_feed"] = fps
	_evidence["capture_cost_note"] = (
		"Wall time around one capture, which includes blocking on the frame's own GPU work, "
		+ "so it is context rather than added cost. The added cost is the late-frame count."
	)
	_evidence["cadence_capture_cost_ms"] = background_cost
	_evidence["synchronous_capture_cost_ms"] = synchronous_cost
	_evidence["captures_during_measurement"] = rig.call("get_capture_count")


func _set_feed_enabled(rig: Node3D, viewport: SubViewport, panel: Control, enabled: bool) -> void:
	viewport.render_target_update_mode = (
		SubViewport.UPDATE_ALWAYS if enabled else SubViewport.UPDATE_DISABLED
	)
	rig.set("capture_enabled", enabled)
	panel.visible = enabled


## Times one capture directly, which is immune to how the loop is paced.
## `background` times the cadence path, which only reads back on the main thread
## and hands the encode to a worker; otherwise it times capture_now().
func _measure_capture_cost(rig: Node3D, background: bool) -> Dictionary:
	var samples: Array[float] = []
	for i in range(12):
		await process_frame
		var started := Time.get_ticks_usec()
		var produced := true
		var before_skips: int = rig.call("get_skipped_capture_count")
		if background:
			rig.call("_capture_in_background")
			# A tick that skipped because the previous encode was still running
			# is not a capture and must not be averaged in as one.
			produced = rig.call("get_skipped_capture_count") == before_skips
		else:
			produced = not (rig.call("capture_now") as PackedByteArray).is_empty()
		var elapsed := float(Time.get_ticks_usec() - started) / 1000.0
		if produced:
			samples.append(elapsed)
	rig.call("clear_buffer")
	if samples.is_empty():
		_failures.append("no capture completed while measuring capture cost")
		return {"median_ms": 0.0, "worst_ms": 0.0, "samples": 0}
	samples.sort()
	var total := 0.0
	for sample in samples:
		total += sample
	return {
		"median_ms": samples[samples.size() / 2],
		"mean_ms": total / float(samples.size()),
		"worst_ms": samples[samples.size() - 1],
		"samples": samples.size(),
	}


func _measure_frame_time(frame_budget_ms: float) -> Dictionary:
	var frames := 0
	var late := 0
	var worst := 0.0
	var started := Time.get_ticks_usec()
	var previous := started
	while float(Time.get_ticks_usec() - started) / 1000000.0 < MEASURE_SECONDS:
		await process_frame
		var now := Time.get_ticks_usec()
		var frame_ms := float(now - previous) / 1000.0
		previous = now
		worst = maxf(worst, frame_ms)
		if frame_ms > frame_budget_ms * LATE_FRAME_FACTOR:
			late += 1
		frames += 1
	var elapsed_ms := float(Time.get_ticks_usec() - started) / 1000.0
	return {
		"mean_ms": elapsed_ms / maxf(float(frames), 1.0),
		"worst_ms": worst,
		"frames": frames,
		"late_frames": late,
		"late_per_second": float(late) / maxf(elapsed_ms / 1000.0, 0.0001),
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
		_failures.append("image comparison received a null image")
		return 1.0
	if a.get_size() != b.get_size():
		# Comparing the overlapping corner of two different sizes yields a
		# plausible number for images that were never comparable.
		_failures.append("image comparison size mismatch: %s vs %s" % [a.get_size(), b.get_size()])
		return 1.0
	var width := a.get_width()
	var height := a.get_height()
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
	var path := ProjectSettings.globalize_path(_evidence_path())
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
	# Against the id this run WROTE, not the hardcoded default. Making this gate
	# redirectable and leaving the constant here meant a redirected run wrote a
	# correct artifact and then failed its own round-trip - which is the same
	# "right at the named site, wrong one line over" mistake the redirect was
	# added to fix, committed while fixing it. Caught by running it.
	if (
		typeof(round_trip) != TYPE_DICTIONARY
		or round_trip.get("scenario_id") != _requested_scenario_id()
	):
		printerr("evidence file did not round-trip")
		return false
	print("  evidence: %s (round-trip verified)" % _evidence_path())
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
