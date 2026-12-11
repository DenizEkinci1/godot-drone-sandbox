extends SceneTree
##
## E2E1 - automatic landing scenario, in a real window.
##
## Runs the assembled game with a rendering device and flies whole automatic
## landings through it: the offer appears, approval starts an approach, the
## approach closes and hands over to a descent, the descent touches down, and
## the player gets the drone back. Then the two ways out - the cancel key and a
## lost detection - are driven to their end as well.
##
## What this adds over the headless unit gate is the drawn frame. The HUD is
## checked as pixels on the screen the player actually has: the prompt is a
## visible Label inside the window with real text in it, not merely a string a
## method returned. A prompt that never draws is a landing the player is never
## offered, and no headless assertion can tell the difference.
##
## The detection client's polling is switched off deliberately. It would poll a
## detector service that is not running here and publish "unreachable", which
## the autopilot correctly treats as a lost detection - that would fight the
## detections this scenario injects. The substitution is only of the detector:
## the boxes fed in are computed by projecting the real pad through the real FPV
## camera, and everything downstream is the shipped code.
##
##   bash tools/godot.sh --path . --script res://tests/auto_landing_scenario.gd

const ShippedScene := preload("res://tests/shipped_scene.gd")
const DEFAULT_EVIDENCE_NAME := "AUTO-LANDING-E2E1.json"
const DEFAULT_SCENARIO_ID := "E2E1"
const DEFAULT_RESULT_LABEL := "AUTO_LANDING_SCENARIO"
const SCENARIO_COMMAND := "bash tools/godot.sh --path . --script res://tests/auto_landing_scenario.gd"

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

const AutopilotScript := preload("res://scripts/auto_landing_controller.gd")
const HudScript := preload("res://scripts/auto_landing_hud.gd")

var _failures: Array[String] = []
var _checks: int = 0
var _evidence: Dictionary = {}


func _initialize() -> void:
	_run.call_deferred()


func _check(name: String, passed: bool, detail: String) -> void:
	_checks += 1
	if passed:
		print("  PASS %-56s %s" % [name, detail])
	else:
		_failures.append("%s: %s" % [name, detail])
		print("  FAIL %-56s %s" % [name, detail])


func _run() -> void:
	_evidence["scenario_id"] = _requested_scenario_id()
	_evidence["kind"] = "integrated-e2e"
	_evidence["baseline_id"] = "BASELINE-AUTO-LANDING-LIVE"
	_evidence["command"] = _actual_command()
	_evidence["real_runtime"] = true
	_evidence["mock_only"] = false
	_evidence["observed_layers"] = ["entrypoint", "business-authority", "ui", "persistence"]
	_evidence["persistence_scope"] = (
		"Filesystem only: this scenario writes its proof artifact and reads it back, "
		+ "failing closed if either step fails. Nothing else is written or transmitted."
	)
	_evidence["engine_version"] = Engine.get_version_info()["string"]
	# Binds the artifact to the tree it was produced from. Without it the file
	# records what was measured but not which code produced it, and a stale
	# artifact from an earlier commit is indistinguishable from a fresh one.
	_evidence["source_commit"] = _head_commit()
	_evidence["display_server"] = DisplayServer.get_name()

	var configured := Vector2i(
		int(ProjectSettings.get_setting("display/window/size/viewport_width", 1280)),
		int(ProjectSettings.get_setting("display/window/size/viewport_height", 720)),
	)
	root.size = configured
	_evidence["screen_size"] = [configured.x, configured.y]

	# A rendering device is the whole point of this scenario. Without one the
	# HUD assertions below would be checking an undrawn tree, so it fails closed
	# rather than reporting a pass it did not earn.
	_check("the_scenario_really_has_a_rendering_device",
		DisplayServer.get_name() != "headless",
		"display server is %s" % DisplayServer.get_name())
	if DisplayServer.get_name() == "headless":
		_finish()
		return

	var main := ShippedScene.instantiate()
	root.add_child(main)
	await physics_frame
	await process_frame
	await process_frame

	var drone := main.get_node("Drone") as CharacterBody3D
	var rig := main.get_tree().get_first_node_in_group("fpv_rig") as Node3D
	var helipad := main.get_node("Helipad") as Node3D
	var autopilot := main.get_node_or_null("AutoLandingController")
	var hud := main.get_node_or_null("HUD/AutoLandingHud")
	var client := main.get_node_or_null("HUD/HelipadDetectionClient")
	if autopilot == null or hud == null or rig == null:
		_check("the_scene_ships_the_landing_feature", false,
			"autopilot=%s hud=%s rig=%s" % [autopilot != null, hud != null, rig != null])
		_finish()
		return
	if client != null:
		client.polling_enabled = false

	await _the_feed_really_renders(rig)
	await _nothing_moves_before_approval(autopilot, hud, drone, rig, helipad)
	await _a_whole_landing(autopilot, hud, drone, rig, helipad)
	await _the_player_takes_it_back(autopilot, hud, drone, rig, helipad)
	await _a_lost_detection_is_announced(autopilot, hud, drone, rig, helipad)

	main.queue_free()
	await process_frame
	_finish()


func _finish() -> void:
	_evidence["checks"] = _checks
	_evidence["failures"] = _failures
	_evidence["exit_code"] = 0 if _failures.is_empty() else 1
	# The contract's closeout binding reads this field back from the artifact
	# itself, not only from the printed summary line - so the artifact has to
	# say PASS/FAIL on its own rather than leaving a reader to infer it from
	# failures being empty.
	_evidence["result"] = "PASS" if _failures.is_empty() else "FAIL"
	if not _write_evidence():
		_failures.append("evidence artifact could not be written and read back")
		_evidence["exit_code"] = 1
		_evidence["result"] = "FAIL"
	print("%s_RESULT=%s checks=%d failures=%d" % [
		_result_label(),
		"PASS" if _failures.is_empty() else "FAIL", _checks, _failures.size(),
	])
	for failure in _failures:
		printerr("FAIL: ", failure)
	quit(0 if _failures.is_empty() else 1)


## The box the detector would publish for the pad right now, clipped to the feed
## exactly as a detector reading the rendered image necessarily is.
func _live_box(rig: Node3D, helipad: Node3D) -> Rect2i:
	var camera := rig.get_node("FpvViewport/FpvCamera") as Camera3D
	var viewport := rig.get_node("FpvViewport") as SubViewport
	var minimum := Vector2(INF, INF)
	var maximum := Vector2(-INF, -INF)
	for index in range(8):
		var angle := TAU * float(index) / 8.0
		var rim := helipad.global_position + Vector3(cos(angle) * 7.0, 0.2, sin(angle) * 7.0)
		if camera.is_position_behind(rim):
			return Rect2i()
		var projected := camera.unproject_position(rim)
		minimum = Vector2(minf(minimum.x, projected.x), minf(minimum.y, projected.y))
		maximum = Vector2(maxf(maximum.x, projected.x), maxf(maximum.y, projected.y))
	var visible := Rect2(minimum, maximum - minimum).intersection(
		Rect2(Vector2.ZERO, Vector2(viewport.size))
	)
	if visible.size.x < 1.0 or visible.size.y < 1.0:
		return Rect2i()
	return Rect2i(Vector2i(visible.position.round()), Vector2i(visible.size.round()))


func _place(drone: CharacterBody3D, rig: Node3D, position: Vector3, pitch: float) -> void:
	var flat := Vector3(-position.x, 0.0, -position.z)
	if flat.length_squared() < 0.0001:
		flat = Vector3(0.0, 0.0, -1.0)
	drone.global_transform = Transform3D(Basis.looking_at(flat.normalized(), Vector3.UP), position)
	drone.velocity = Vector3.ZERO
	rig.fpv_pitch_degrees = pitch
	for _frame in range(6):
		await physics_frame
	await process_frame


## The whole feature depends on the FPV feed being a real picture.
func _the_feed_really_renders(rig: Node3D) -> void:
	var viewport := rig.get_node("FpvViewport") as SubViewport
	for _frame in range(4):
		await process_frame
	var image := viewport.get_texture().get_image()
	var drawn := image != null and image.get_width() > 0
	var brightest := 0.0
	if drawn:
		for y in range(0, image.get_height(), 8):
			for x in range(0, image.get_width(), 8):
				var pixel := image.get_pixel(x, y)
				brightest = maxf(brightest, maxf(pixel.r, maxf(pixel.g, pixel.b)))
	_check("the_fpv_feed_renders_real_pixels",
		drawn and brightest > 0.05,
		"feed %dx%d, brightest channel %.3f" % [
			image.get_width() if drawn else 0,
			image.get_height() if drawn else 0, brightest])
	_evidence["feed_size"] = [viewport.size.x, viewport.size.y]
	_evidence["feed_brightest_channel"] = brightest


## The acceptance criterion with the worst failure mode: a detection on screen,
## every movement key held down, and still nothing moves without approval.
func _nothing_moves_before_approval(
	autopilot: Node, hud: Node, drone: CharacterBody3D, rig: Node3D, helipad: Node3D
) -> void:
	await _place(drone, rig, Vector3(0.0, 25.0, 40.0), -32.0)
	var before := drone.global_position

	for action in ["move_forward", "move_back", "move_left", "move_right", "move_up", "boost"]:
		Input.action_press(action)
	for _tick in range(45):
		autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
		await physics_frame
	await process_frame
	var moved := before.distance_to(drone.global_position)
	for action in ["move_forward", "move_back", "move_left", "move_right", "move_up", "boost"]:
		Input.action_release(action)

	_check("no_automatic_movement_before_approval",
		autopilot.get_state() == AutopilotScript.State.IDLE
			and not drone.is_under_automatic_control(),
		"state = %s, automatic = %s" % [
			AutopilotScript.state_text(autopilot.get_state()),
			drone.is_under_automatic_control()])
	# The drone is still the player's, so held keys SHOULD have flown it. What
	# must not happen is the autopilot moving it.
	_check("the_drone_was_still_answering_to_the_player",
		moved > 0.5,
		"held keys moved the drone %.2f m while the offer was up" % moved)

	await _place(drone, rig, Vector3(0.0, 25.0, 40.0), -32.0)
	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	await process_frame
	var label := hud.get_node_or_null("Status") as Label
	var screen := Rect2(Vector2.ZERO, root.get_visible_rect().size)
	var on_screen := (
		label != null and label.visible
		and screen.encloses(Rect2(label.global_position, label.size))
	)
	_check("the_offer_is_actually_drawn_on_screen",
		on_screen and label.text == HudScript.PROMPT_PREFIX + "    [1]",
		"label at %s size %s inside %s, text \"%s\"" % [
			str(label.global_position) if label != null else "none",
			str(label.size) if label != null else "none",
			str(screen.size), label.text if label != null else ""])
	_evidence["prompt_rect"] = str(
		Rect2(label.global_position, label.size)) if label != null else "none"
	_evidence["prompt_text"] = label.text if label != null else ""


func _a_whole_landing(
	autopilot: Node, hud: Node, drone: CharacterBody3D, rig: Node3D, helipad: Node3D
) -> void:
	await _place(drone, rig, Vector3(0.0, 25.0, 40.0), -32.0)
	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	await process_frame

	var label := hud.get_node_or_null("Status") as Label
	var approved: bool = autopilot.select(1)
	await physics_frame
	await process_frame
	_check("approval_starts_the_approach",
		approved and autopilot.get_state() == AutopilotScript.State.APPROACHING,
		"state = %s" % AutopilotScript.state_text(autopilot.get_state()))
	_check("the_approach_status_is_on_screen",
		label != null and label.visible and label.text.begins_with("Approaching"),
		"label reads \"%s\"" % (label.text if label != null else ""))

	var seen_descending := false
	var descent_text := ""
	var step := 1.0 / float(Engine.physics_ticks_per_second)
	var elapsed := 0.0
	var since := 0.4
	while elapsed < 90.0:
		since += step
		if since >= 0.4:
			since = 0.0
			var box := _live_box(rig, helipad)
			if box.size == Vector2i.ZERO:
				autopilot.report_detections([])
			else:
				autopilot.report_detections([_detection(box, 0.9)])
		await physics_frame
		elapsed += step
		if autopilot.get_state() == AutopilotScript.State.DESCENDING and not seen_descending:
			seen_descending = true
			await process_frame
			descent_text = label.text if label != null else ""
		if not autopilot.is_running():
			break
	await process_frame

	var off := Vector2(
		drone.global_position.x - helipad.global_position.x,
		drone.global_position.z - helipad.global_position.z
	).length()
	_check("the_approach_hands_over_to_a_descent",
		seen_descending and descent_text.begins_with("Landing" + HudScript.CANCEL_HINT),
		"descent status read \"%s\"" % descent_text)
	_check("the_landing_touches_down",
		autopilot.get_state() == AutopilotScript.State.LANDED,
		"ended in %s after %.1f s" % [
			AutopilotScript.state_text(autopilot.get_state()), elapsed])
	_check("it_touches_down_on_the_pad", off < 3.5,
		"%.2f m from the pad centre, against half a 7.0 m pad radius" % off)
	_check("the_completed_landing_is_announced",
		label != null and label.visible and label.text == "Landing complete",
		"label reads \"%s\"" % (label.text if label != null else ""))
	_check("manual_control_comes_back_after_touchdown",
		not drone.is_under_automatic_control(),
		"automatic = %s" % drone.is_under_automatic_control())
	_evidence["landing"] = {
		"seconds": elapsed,
		"metres_from_pad_centre": off,
		"touchdown_altitude": drone.global_position.y,
		"descent_status_text": descent_text,
	}


func _the_player_takes_it_back(
	autopilot: Node, hud: Node, drone: CharacterBody3D, rig: Node3D, helipad: Node3D
) -> void:
	autopilot.reset()
	await _place(drone, rig, Vector3(0.0, 25.0, 40.0), -32.0)
	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	await process_frame
	autopilot.select(1)

	var step := 1.0 / float(Engine.physics_ticks_per_second)
	var elapsed := 0.0
	var since := 0.4
	while elapsed < 4.0 and autopilot.is_running():
		since += step
		if since >= 0.4:
			since = 0.0
			var box := _live_box(rig, helipad)
			if box.size != Vector2i.ZERO:
				autopilot.report_detections([_detection(box, 0.9)])
		await physics_frame
		elapsed += step

	# The cancel key, pressed for real, mid-flight.
	var down := InputEventKey.new()
	down.physical_keycode = KEY_X
	down.keycode = KEY_X
	down.pressed = true
	root.push_input(down)
	await process_frame
	var up := InputEventKey.new()
	up.physical_keycode = KEY_X
	up.keycode = KEY_X
	up.pressed = false
	root.push_input(up)
	await process_frame

	var label := hud.get_node_or_null("Status") as Label
	_check("the_cancel_key_stops_a_running_landing",
		autopilot.get_state() == AutopilotScript.State.CANCELLED,
		"state = %s after %.1f s of flight" % [
			AutopilotScript.state_text(autopilot.get_state()), elapsed])
	_check("cancelling_returns_manual_control",
		not drone.is_under_automatic_control(),
		"automatic = %s" % drone.is_under_automatic_control())
	_check("the_cancellation_is_announced",
		label != null and label.visible and label.text == "Landing cancelled",
		"label reads \"%s\"" % (label.text if label != null else ""))

	# And the drone really is the player's again.
	Input.action_press("move_up")
	var before := drone.global_position
	for _frame in range(45):
		await physics_frame
	Input.action_release("move_up")
	await process_frame
	_check("the_player_can_fly_again_immediately",
		drone.global_position.y - before.y > 1.0,
		"climb key gained %.2f m in 45 frames" % (drone.global_position.y - before.y))
	_evidence["cancel"] = {
		"seconds_before_cancel": elapsed,
		"climb_after_cancel": drone.global_position.y - before.y,
	}


func _a_lost_detection_is_announced(
	autopilot: Node, hud: Node, drone: CharacterBody3D, rig: Node3D, helipad: Node3D
) -> void:
	autopilot.reset()
	await _place(drone, rig, Vector3(0.0, 25.0, 60.0), -32.0)
	autopilot.report_detections([_detection(_live_box(rig, helipad), 0.9)])
	await process_frame
	autopilot.select(1)

	# Feed nothing at all: the watchdog must end this. Recorded state by state,
	# so the evidence shows the transition rather than only the final answer.
	var step := 1.0 / float(Engine.physics_ticks_per_second)
	var elapsed := 0.0
	var states: Array[int] = [autopilot.get_state()]
	while elapsed < 20.0 and autopilot.is_running():
		await physics_frame
		elapsed += step
		var state: int = autopilot.get_state()
		if states[-1] != state:
			states.append(state)
	if states[-1] != autopilot.get_state():
		states.append(autopilot.get_state())
	await process_frame
	var named := PackedStringArray()
	for state in states:
		named.append(AutopilotScript.state_text(state))

	var label := hud.get_node_or_null("Status") as Label
	_check("a_lost_detection_ends_the_landing",
		autopilot.get_state() == AutopilotScript.State.ABORTED
			and autopilot.get_abort_reason() == AutopilotScript.Abort.DETECTION_LOST,
		"%s (%s) after %.2f s" % [
			AutopilotScript.state_text(autopilot.get_state()),
			AutopilotScript.abort_text(autopilot.get_abort_reason()), elapsed])
	_check("the_abort_returns_manual_control",
		not drone.is_under_automatic_control(),
		"automatic = %s" % drone.is_under_automatic_control())
	_check("the_player_is_told_why_it_stopped",
		label != null and label.visible
			and label.text.contains("durduruldu")
			and label.text.contains("Target lost from view"),
		"label reads \"%s\"" % (label.text if label != null else ""))
	_evidence["abort"] = {
		"seconds_to_abort": elapsed,
		"reason": AutopilotScript.abort_text(autopilot.get_abort_reason()),
		"announced": label.text if label != null else "",
		"states": named,
	}


## The repository HEAD at the moment this scenario ran, or "unknown" if git
## cannot be reached - reported rather than guessed.
func _head_commit() -> String:
	var output: Array = []
	# read_stderr stays false: a git advisory on an otherwise successful run
	# would be captured alongside the SHA and written into the artifact as
	# though it were one. The shape is checked too, so anything that is not a
	# commit hash reports itself as unknown rather than as a binding.
	var status := OS.execute("git", [
		"-C", ProjectSettings.globalize_path("res://"), "rev-parse", "HEAD",
	], output, false)
	if status != 0 or output.is_empty():
		return "unknown"
	var head := String(output[0]).strip_edges()
	if not RegEx.create_from_string("^[0-9a-f]{40}$").search(head):
		return "unknown"
	return head


func _write_evidence() -> bool:
	var directory := ProjectSettings.globalize_path("res://test-output")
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
	if (
		typeof(round_trip) != TYPE_DICTIONARY
		or round_trip.get("scenario_id") != _requested_scenario_id()
	):
		printerr("evidence file did not round-trip")
		return false
	print("  evidence: %s (round-trip verified)" % _evidence_path())
	return true


## Builds one entry of the set HelipadDetectionClient publishes.
##
## The client's own inner class rather than a stand-in, so this scenario drives
## the autopilot through the same object the shipped client hands it.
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
