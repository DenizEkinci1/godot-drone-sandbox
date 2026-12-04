extends SceneTree
##
## E2E1 - windowed end-to-end proof of the multi-target feature, run against
## the shipped scene with a real rendering device. Writes machine-readable
## proof to test-output/MULTI-TARGET-E2E1.json.
##
## What this covers that the headless gates cannot: the boxes and their numbers
## are real drawn pixels in a real window, the enlarged panels are measured
## where they actually land rather than where the layout arithmetic says they
## should, and the whole chain from the detection client's published set through
## the overlay, the HUD prompt and the autopilot runs in the scene the game
## ships rather than in a stub assembled for the test.
##
## The detection client's polling is switched off and its published set is
## driven directly. That is deliberate: this scenario is about what the game
## does with a set of detections, and standing up the Python service here would
## make the proof depend on a second process being installed and reachable.
## The service's own end of the contract is proven separately, over real HTTP,
## by services/helipad-detector/tests/e2e_live_service.py.

const ShippedScene := preload("res://tests/shipped_scene.gd")
const EVIDENCE_PATH := "res://test-output/MULTI-TARGET-E2E1.json"
const AutopilotScript := preload("res://scripts/auto_landing_controller.gd")
const HudScript := preload("res://scripts/auto_landing_hud.gd")
const ClientScript := preload("res://scripts/helipad_detection_client.gd")

var _failures: Array[String] = []
var _checks: int = 0
var _evidence: Dictionary = {}


func _initialize() -> void:
	_run.call_deferred()


func _check(name: String, passed: bool, detail: String) -> void:
	_checks += 1
	if passed:
		print("  PASS %-58s %s" % [name, detail])
	else:
		_failures.append("%s: %s" % [name, detail])
		print("  FAIL %-58s %s" % [name, detail])


func _run() -> void:
	_evidence["scenario_id"] = "E2E1"
	_evidence["kind"] = "integrated-e2e"
	_evidence["baseline_id"] = "BASELINE-MULTI-TARGET-LIVE"
	_evidence["command"] = "bash tools/godot.sh --path . --script res://tests/multi_target_scenario.gd"
	_evidence["real_runtime"] = true
	_evidence["mock_only"] = false
	_evidence["observed_layers"] = ["entrypoint", "business-authority", "ui"]
	_evidence["engine_version"] = Engine.get_version_info()["string"]
	_evidence["source_commit"] = _head_commit()
	_evidence["display_server"] = DisplayServer.get_name()
	var configured := Vector2i(
		ProjectSettings.get_setting("display/window/size/viewport_width"),
		ProjectSettings.get_setting("display/window/size/viewport_height"),
	)
	_evidence["screen_size"] = [configured.x, configured.y]

	# A rendering device is the whole point of this scenario. Without one the
	# pixel and layout assertions below would be checking an undrawn tree, so it
	# fails closed rather than reporting a pass it did not earn.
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
	var ground := main.get_node("Helipad") as Node3D
	var roof := main.get_node("HelipadRoofLow") as Node3D
	var autopilot := main.get_node_or_null("AutoLandingController")
	var hud := main.get_node_or_null("HUD/AutoLandingHud")
	var overlay := main.get_node_or_null("HUD/HelipadDetectionOverlay") as Control
	var client := main.get_node_or_null("HUD/HelipadDetectionClient")
	if autopilot == null or hud == null or rig == null or overlay == null or client == null:
		_check("the_scene_ships_the_multi_target_feature", false,
			"autopilot=%s hud=%s rig=%s overlay=%s client=%s" % [
				autopilot != null, hud != null, rig != null,
				overlay != null, client != null])
		_finish()
		return
	client.polling_enabled = false

	await _the_enlarged_panels_clear_the_hud(main)
	await _two_pads_are_drawn_with_their_own_numbers(main, drone, rig, ground, roof, overlay, client)
	await _a_chosen_pad_is_the_one_landed_on(main, autopilot, hud, drone, rig, ground, roof)
	await _the_player_takes_it_back(autopilot, hud, drone, rig, ground, roof)
	await _losing_the_chosen_pad_aborts_even_with_another_in_view(
		autopilot, hud, drone, rig, ground, roof)

	main.queue_free()
	await process_frame
	_finish()


## The enlarged pair, measured where they actually land in a real window.
##
## Arithmetic is not enough here: the panels hide themselves when they do not
## fit, so a layout that silently vanished would satisfy any check that only
## compared numbers it computed itself.
func _the_enlarged_panels_clear_the_hud(main: Node) -> void:
	var hud_layer := main.get_node("HUD")
	var fpv := hud_layer.get_node("FpvPanel") as Control
	var history := hud_layer.get_node("DetectionHistoryPanel") as Control
	for _frame in range(4):
		await process_frame

	_check("both_enlarged_panels_are_actually_visible",
		fpv.visible and history.visible,
		"fpv visible=%s, history visible=%s" % [fpv.visible, history.visible])

	var fpv_rect: Rect2 = fpv.call("get_panel_rect")
	var history_rect := history.get_global_rect()
	_evidence["fpv_panel_rect"] = str(fpv_rect)
	_evidence["history_panel_rect"] = str(history_rect)

	_check("the_fpv_panel_is_the_enlarged_size",
		is_equal_approx(fpv_rect.size.x, 484.0) and is_equal_approx(fpv_rect.size.y, 274.0),
		"fpv panel is %s, expected 484x274" % str(fpv_rect.size))
	_check("the_history_panel_matches_its_width",
		is_equal_approx(history_rect.size.x, fpv_rect.size.x),
		"history is %.0f wide, fpv is %.0f" % [history_rect.size.x, fpv_rect.size.x])
	_check("the_two_panels_do_not_overlap_each_other",
		not fpv_rect.intersects(history_rect),
		"FPV %s, history %s" % [str(fpv_rect), str(history_rect)])

	# The persistent HUD, which is what invariant 7 names. The settings menu is
	# a centred modal and is excluded there by the user's own decision.
	# The auto-landing status band is named by invariant 7 too. It only exists
	# while it has something to say, so it is raised here rather than measured
	# as an empty rect - an unmeasured element in an overlap check is a gap, not
	# a pass.
	var band := hud_layer.get_node_or_null("AutoLandingHud") as Control
	var band_rect := Rect2()
	if band != null:
		var status := band.get_node_or_null("Status") as Control
		if status != null:
			status.visible = true
			status.text = "İniş yapılıyor    [X] İptal"
			if band.has_method("_apply_layout"):
				band.call("_apply_layout")
			for _frame in range(2):
				await process_frame
			band_rect = status.get_global_rect()
	_evidence["status_band_rect"] = str(band_rect)
	_check("the_auto_landing_status_band_was_actually_measured",
		band_rect.size.x > 0.0 and band_rect.size.y > 0.0,
		"status band measured at %s" % str(band_rect))

	var persistent := {
		"Readout": hud_layer.get_node("Readout") as Control,
		"Hint": hud_layer.get_node("Hint") as Control,
	}
	if band_rect.size.x > 0.0:
		persistent["AutoLandingStatusBand"] = null
	var collisions: Array[String] = []
	for name in persistent:
		var other: Control = persistent[name]
		var rect := band_rect if other == null else other.get_global_rect()
		if other != null and not other.visible:
			continue
		if rect.size.x <= 0.0 or rect.size.y <= 0.0:
			continue
		if fpv_rect.intersects(rect):
			collisions.append("FpvPanel x %s" % name)
		if history_rect.intersects(rect):
			collisions.append("DetectionHistoryPanel x %s" % name)
	_evidence["persistent_hud_collisions"] = collisions
	_check("neither_panel_overlaps_the_persistent_hud",
		collisions.is_empty(),
		"collisions: %s" % str(collisions))


## Two pads in one frame, each drawn with its own number, and the numbers hold
## still while both stay in shot.
func _two_pads_are_drawn_with_their_own_numbers(
	main: Node, drone: CharacterBody3D, rig: Node3D,
	ground: Node3D, roof: Node3D, overlay: Control, client: Node
) -> void:
	await _place(drone, rig, Vector3(22.0, 52.0, 22.0), Vector3(-1.0, -0.55, -1.0).normalized(), -30.0)

	var ground_box := _live_box(rig, ground)
	var roof_box := _live_box(rig, roof)
	_check("two_pads_including_a_roof_one_are_in_shot",
		ground_box.size.x > 0 and roof_box.size.x > 0,
		"ground %s, roof %s" % [str(ground_box), str(roof_box)])
	if ground_box.size.x <= 0 or roof_box.size.x <= 0:
		return
	_evidence["ground_pad_box"] = str(ground_box)
	_evidence["roof_pad_box"] = str(roof_box)
	_evidence["roof_pad_height"] = roof.global_position.y

	# Published through the real client's own signal, so the overlay receives
	# exactly what a poll would have handed it.
	var first := _publish(client, [[ground_box, 0.91], [roof_box, 0.83]])
	for _frame in range(3):
		await process_frame

	var numbers: Array = []
	for detection in first:
		numbers.append(int(detection.number))
	_evidence["numbers_first_poll"] = numbers
	_check("each_pad_gets_its_own_number", numbers == [1, 2],
		"numbers = %s" % str(numbers))

	var labels: Array = overlay.get("_hit_labels")
	var drawn: Array = []
	for index in mini(labels.size(), first.size()):
		var label: Label = labels[index]
		if label.visible:
			drawn.append(label.text)
	_evidence["drawn_labels"] = drawn
	_check("both_boxes_are_labelled_on_screen", drawn.size() == 2,
		"drawn labels = %s" % str(drawn))
	_check("the_labels_lead_with_their_own_numbers",
		drawn.size() == 2 and drawn[0].begins_with("1 ") and drawn[1].begins_with("2 "),
		"labels = %s" % str(drawn))

	var panel: Control = main.get_node("HUD/FpvPanel")
	var panel_rect: Rect2 = panel.call("get_panel_rect")
	var inside := true
	for index in mini(labels.size(), first.size()):
		var label: Label = labels[index]
		if label.visible and not panel_rect.grow(2.0).encloses(
			Rect2(label.global_position, label.size)
		):
			inside = false
	_check("every_number_is_drawn_inside_the_feed_panel", inside,
		"all %d labels inside %s" % [first.size(), str(panel_rect)] if inside else "a label fell outside %s" % str(panel_rect))

	# Each label must sit beside its OWN box. Nothing checked this before, and
	# stacking every label on the first box passed both gates - which would put
	# the label reading "2" on pad 1, telling the player to press the key that
	# lands them somewhere else.
	var overlay_control := overlay as Control
	var misplaced: Array = []
	for index in mini(labels.size(), first.size()):
		var label: Label = labels[index]
		if not label.visible:
			continue
		var box: Rect2 = overlay_control.call("_box_in_local_space", first[index].box)
		var label_local := label.position + label.size * 0.5
		var box_centre := box.position + box.size * 0.5
		# Beside its own box means within a box-and-a-bit of that box's centre,
		# and nearer to it than to any other box in the frame.
		var own := label_local.distance_to(box_centre)
		var nearest := own
		for other_index in first.size():
			if other_index == index:
				continue
			var other: Rect2 = overlay_control.call("_box_in_local_space", first[other_index].box)
			nearest = minf(nearest, label_local.distance_to(other.position + other.size * 0.5))
		if own > nearest:
			misplaced.append("label %d is nearer another box (%.1f px vs %.1f px)"
				% [int(first[index].number), own, nearest])
	_evidence["label_placement"] = misplaced
	_check("each_number_is_drawn_beside_its_own_box", misplaced.is_empty(),
		"misplaced: %s" % str(misplaced))

	# Both pads drift a little and are reported in the opposite order. A number
	# tied to list position rather than to its pad would swap here.
	for _step in range(6):
		await process_frame
	var again := _publish(client, [
		[_live_box(rig, roof), 0.83], [_live_box(rig, ground), 0.91],
	])
	for _frame in range(2):
		await process_frame
	var second: Array = []
	for detection in again:
		second.append(int(detection.number))
	_evidence["numbers_second_poll"] = second
	_check("the_numbers_follow_their_pads_not_the_report_order",
		second == [2, 1], "numbers = %s, reported roof-first" % str(second))


## The heart of it: press one number, land at that pad, with the other in view
## the whole way.
func _a_chosen_pad_is_the_one_landed_on(
	main: Node, autopilot: Node, hud: Node, drone: CharacterBody3D,
	rig: Node3D, ground: Node3D, roof: Node3D
) -> void:
	await _place(drone, rig, Vector3(0.0, 25.0, 40.0), Vector3(0.0, 0.0, -1.0), -32.0)
	autopilot.report_detections([_detection(_live_box(rig, ground), 0.9, 1)])
	await process_frame

	var line := String(hud.call("current_line"))
	_evidence["prompt_text"] = line
	_check("the_prompt_names_the_key_to_press",
		line.begins_with(HudScript.PROMPT_PREFIX) and line.contains("[1]"),
		"line = \"%s\"" % line)

	# The KEY, through the viewport - not select() called directly. This check is
	# named for the key press and the README cites this gate for exactly that,
	# so calling the method behind it proved the wrong half: the dispatch from
	# the digit to the pad was what went unwatched for four review passes.
	await _press(KEY_1)
	_check("the_number_key_starts_the_landing",
		autopilot.is_running() and autopilot.get_selected_number() == 1,
		"after pressing 1: state %s, selected %d" % [
			AutopilotScript.state_text(autopilot.get_state()),
			autopilot.get_selected_number()])
	var chosen := ground.global_position

	# Reported on the same 0.4 s cadence the Phase 7 scenario proved a landing
	# on, advanced by physics frames alone. Reporting every rendered frame
	# instead starves the approach: it hovers just outside the 2 m descent
	# radius long enough for the no-progress watchdog to abort it.
	var step := 1.0 / float(Engine.physics_ticks_per_second)
	var elapsed := 0.0
	var since := 0.4
	var seen_descending := false
	var roof_reports := 0
	while elapsed < 90.0:
		since += step
		if since >= 0.4:
			since = 0.0
			var items: Array = []
			var box := _live_box(rig, ground)
			if box.size != Vector2i.ZERO:
				items.append(_detection(box, 0.9, 1))
			# The roof pad goes in alongside it whenever it is in shot, so
			# nothing about this landing can be explained by the autopilot only
			# ever knowing about one pad.
			var other := _live_box(rig, roof)
			if other.size != Vector2i.ZERO:
				items.append(_detection(other, 0.8, 2))
				roof_reports += 1
			autopilot.report_detections(items)
		await physics_frame
		elapsed += step
		if autopilot.get_state() == AutopilotScript.State.DESCENDING:
			seen_descending = true
		if not autopilot.is_running():
			break
	await process_frame

	var landed_at := drone.global_position
	var horizontal := Vector2(landed_at.x - chosen.x, landed_at.z - chosen.z).length()
	_evidence["landing"] = {
		"state": AutopilotScript.state_text(autopilot.get_state()),
		"abort_reason": AutopilotScript.abort_text(autopilot.get_abort_reason()),
		"seconds": elapsed,
		"drone": str(landed_at),
		"pad": str(chosen),
		"horizontal_error_m": horizontal,
		"height_above_pad_m": landed_at.y - chosen.y,
		"other_pad_reported_on_polls": roof_reports,
		"selected_number": autopilot.get_selected_number(),
	}
	_check("the_approach_handed_over_to_a_descent", seen_descending,
		"descent phase reached: %s" % seen_descending)
	_check("the_landing_completed",
		autopilot.get_state() == AutopilotScript.State.LANDED,
		"ended in %s (%s) after %.1f s" % [
			AutopilotScript.state_text(autopilot.get_state()),
			AutopilotScript.abort_text(autopilot.get_abort_reason()), elapsed])
	_check("it_came_down_on_the_pad_it_was_told_to",
		horizontal < 3.5,
		"%.2f m from the pad centre, against half a 7.0 m pad radius - the same "
		% horizontal + "bar the single-target scenario holds")
	_check("it_is_actually_on_the_ground_not_hovering",
		landed_at.y - chosen.y <= 2.0,
		"%.2f m above the pad" % (landed_at.y - chosen.y))
	_check("the_player_has_control_back",
		not drone.is_under_automatic_control(),
		"under automatic control: %s" % drone.is_under_automatic_control())
	autopilot.reset()
	await process_frame


## Cancel, from a landing that started as a choice between two pads.
func _the_player_takes_it_back(
	autopilot: Node, hud: Node, drone: CharacterBody3D,
	rig: Node3D, ground: Node3D, roof: Node3D
) -> void:
	await _place(drone, rig, Vector3(0.0, 25.0, 40.0), Vector3(0.0, 0.0, -1.0), -32.0)
	autopilot.report_detections([_detection(_live_box(rig, ground), 0.9, 1)])
	await process_frame
	if not autopilot.select(1):
		_check("a_landing_could_be_started_to_cancel", false, "select(1) refused")
		return

	for _frame in range(30):
		var box := _live_box(rig, ground)
		autopilot.report_detections([_detection(box, 0.9, 1)] if box.size.x > 0 else [])
		await physics_frame
		await process_frame

	var cancelled: bool = autopilot.cancel()
	await process_frame
	_evidence["cancel"] = {
		"returned": cancelled,
		"state": AutopilotScript.state_text(autopilot.get_state()),
		"speed": drone.velocity.length(),
	}
	_check("cancel_stops_the_landing",
		cancelled and autopilot.get_state() == AutopilotScript.State.CANCELLED,
		"returned %s, state = %s" % [
			cancelled, AutopilotScript.state_text(autopilot.get_state())])
	_check("cancel_hands_the_drone_back_stopped",
		not drone.is_under_automatic_control() and drone.velocity.length() < 0.01,
		"automatic = %s, speed = %.3f m/s" % [
			drone.is_under_automatic_control(), drone.velocity.length()])
	_check("the_hud_says_what_happened",
		not String(hud.call("current_line")).is_empty(),
		"line = \"%s\"" % hud.call("current_line"))
	autopilot.reset()
	await process_frame


## The safety case that only exists once there is more than one pad: the chosen
## pad is lost while another stays in full view, and the landing must still end.
func _losing_the_chosen_pad_aborts_even_with_another_in_view(
	autopilot: Node, hud: Node, drone: CharacterBody3D,
	rig: Node3D, ground: Node3D, roof: Node3D
) -> void:
	await _place(drone, rig, Vector3(22.0, 52.0, 22.0), Vector3(-1.0, -0.55, -1.0).normalized(), -30.0)
	var ground_box := _live_box(rig, ground)
	var roof_box := _live_box(rig, roof)
	if ground_box.size.x <= 0 or roof_box.size.x <= 0:
		_check("both_pads_visible_for_the_abort_case", false,
			"ground %s roof %s" % [str(ground_box), str(roof_box)])
		return
	autopilot.report_detections([
		_detection(ground_box, 0.9, 1), _detection(roof_box, 0.8, 2),
	])
	await process_frame
	if not autopilot.select(1):
		_check("a_landing_could_be_started_to_abort", false, "select(1) refused")
		return

	# Pad 1 is never reported again. Pad 2 is reported on every single frame.
	var frames := 0
	var roof_reports := 0
	while autopilot.is_running() and frames < 3000:
		var other := _live_box(rig, roof)
		if other.size.x > 0:
			autopilot.report_detections([_detection(other, 0.8, 2)])
			roof_reports += 1
		else:
			autopilot.report_detections([])
		await physics_frame
		await process_frame
		frames += 1

	_evidence["abort_with_another_pad_in_view"] = {
		"state": AutopilotScript.state_text(autopilot.get_state()),
		"reason": AutopilotScript.abort_text(autopilot.get_abort_reason()),
		"frames": frames,
		"other_pad_reported_on_frames": roof_reports,
	}
	_check("the_other_pad_really_was_being_reported_throughout",
		roof_reports > 0,
		"the second pad was reported on %d frames" % roof_reports)
	_check("losing_the_chosen_pad_aborts_the_landing",
		autopilot.get_state() == AutopilotScript.State.ABORTED,
		"state = %s after %d frames" % [
			AutopilotScript.state_text(autopilot.get_state()), frames])
	_check("the_abort_names_the_lost_detection",
		autopilot.get_abort_reason() == AutopilotScript.Abort.DETECTION_LOST,
		"reason = %s" % AutopilotScript.abort_text(autopilot.get_abort_reason()))
	_check("the_abort_hands_the_drone_back",
		not drone.is_under_automatic_control(),
		"under automatic control: %s" % drone.is_under_automatic_control())
	_check("the_abort_is_announced_to_the_player",
		String(hud.call("current_line")).contains(
			AutopilotScript.state_text(AutopilotScript.State.ABORTED)),
		"line = \"%s\"" % hud.call("current_line"))
	autopilot.reset()
	await process_frame


## Publishes one set through the real client and returns what it published, so
## the numbers asserted here are the ones the client actually assigned.
func _publish(client: Node, boxes: Array) -> Array:
	var items: Array = []
	for entry in boxes:
		var box: Rect2i = entry[0]
		items.append({
			"class_name": "helipad",
			"confidence": float(entry[1]),
			"box": {
				"x": box.position.x, "y": box.position.y,
				"width": box.size.x, "height": box.size.y,
			},
		})
	var first: Rect2i = boxes[0][0]
	var body := JSON.stringify({
		"target_class_name": "helipad",
		"found": true,
		"box": {
			"x": first.position.x, "y": first.position.y,
			"width": first.size.x, "height": first.size.y,
		},
		"confidence": float(boxes[0][1]),
		"detections": items,
	}).to_utf8_buffer()
	var published: Array = []
	var capture := func(detections: Array) -> void:
		published.clear()
		published.append_array(detections)
	client.detections_updated.connect(capture)
	client._request_in_flight = true
	client._on_request_completed(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), body)
	client.detections_updated.disconnect(capture)
	return published


func _detection(
	box: Rect2i, confidence: float, number: int = 1, track_id: int = -1
) -> Object:
	# See the unit gate's helper: the identity defaults to the number, so a pad
	# reported as "1" twice really is the same pad.
	return ClientScript.TrackedDetection.new(
		box, confidence, number, number if track_id < 0 else track_id
	)


func _place(
	drone: CharacterBody3D, rig: Node3D, position: Vector3,
	facing: Vector3, pitch: float
) -> void:
	drone.global_transform = Transform3D(Basis.looking_at(facing, Vector3.UP), position)
	drone.velocity = Vector3.ZERO
	rig.fpv_pitch_degrees = pitch
	# PHYSICS frames, not rendered ones. A transform written from outside the
	# physics step leaves a stale collider behind for a frame, and settling on
	# process frames alone let a landing begin from a pose the physics world had
	# not caught up with - which showed up as a touchdown 6.89 m from the pad
	# centre where the same pose settled on physics frames lands inside 2 m.
	for _frame in range(6):
		await physics_frame
	await process_frame


## The box the detector would publish for a pad from where the camera is now,
## clipped to the feed, or an empty Rect2i when the pad is not in shot.
##
## Byte-identical to the single-target scenario's own version, deliberately. An
## earlier draft here truncated the clipped rect into a Rect2i instead of
## rounding it, which biases the box centre by up to a pixel in a fixed
## direction - and since the estimator casts its ray through that centre, the
## bias accumulated over an 18 s approach into a touchdown 6.89 m from the pad
## instead of 1.76 m. Two scenarios measuring the same landing must measure it
## the same way.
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

func _head_commit() -> String:
	var output: Array = []
	var code := OS.execute("git", ["rev-parse", "HEAD"], output, true)
	if code != 0 or output.is_empty():
		return "unknown"
	return String(output[0]).strip_edges()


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
	print("MULTI_TARGET_E2E_RESULT=%s checks=%d failures=%d" % [
		"PASS" if _failures.is_empty() else "FAIL", _checks, _failures.size(),
	])
	for failure in _failures:
		print("  - %s" % failure)
	quit(_evidence["exit_code"])


func _write_evidence() -> bool:
	var directory := ProjectSettings.globalize_path("res://test-output")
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
	if typeof(round_trip) != TYPE_DICTIONARY or round_trip.get("scenario_id") != "E2E1":
		printerr("evidence file did not round-trip")
		return false
	print("  evidence: %s (round-trip verified)" % EVIDENCE_PATH)
	return true

## Pushes a real key press through the viewport, the same path the player's
## keyboard takes.
func _press(keycode: Key) -> void:
	var down := InputEventKey.new()
	down.physical_keycode = keycode
	down.keycode = keycode
	down.pressed = true
	root.push_input(down)
	await process_frame
	var up := InputEventKey.new()
	up.physical_keycode = keycode
	up.keycode = keycode
	up.pressed = false
	root.push_input(up)
	await process_frame
